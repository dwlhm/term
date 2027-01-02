package feature_client_vt

// The client's side of the link: attach with frames and semantic input,
// typing, the host's size, detaching.

import "core:mem/virtual"
import "core:time"
import ss "../../../packages/state_sync"
import vt "../../../packages/state_sync/vt"
import wire "../../../packages/state_sync/wire"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import pty "../../../packages/pty"
import codec "../../../packages/ipc/codec"
import wait "../../../packages/wait"

// _open links and attaches; cl.end = .Not_Served when the core serves no state sync.
@(private)
_open :: proc(cl: ^Client, id: u32) -> (err: ipc.Error) {
	cols, rows, xp, yp, sized := pty.tty_size(cl.tty_dev)
	if !sized do cols, rows = 80, 24
	cl.size = {cols = cols, rows = rows, xpixel = xp, ypixel = yp}
	if err = rt.session_open(&cl.link, .Cli, false); err.kind != .None do return
	_ = ss.mirror_init(&cl.mirror, CLIENT_VT_HISTORY)
	_ = virtual.arena_init_growing(&cl.arena)
	b: [64]u8
	w := codec.wire_writer(b[:])
	caps := ss.Caps{.State_Sync, .Semantic_Input}
	proto.enc_attach(&w, {id = id, size = cl.size, caps = transmute(u64)caps, budget_min = CLIENT_VT_HISTORY.min, budget_max = CLIENT_VT_HISTORY.max, model = ss.model_pack(ss.MODEL_VERSION)})
	a: ipc.Answer
	if a, err = ipc.client_call(&cl.link, proto.MSG_ATTACH, codec.wire_bytes_written(&w)); err.kind != .None do return
	r := codec.wire_reader(a.body)
	_, cl.channel = codec.wr_u32(&r), codec.wr_u32(&r)
	if .State_Sync not_in transmute(ss.Caps)codec.wr_u64(&r) do cl.end = .Not_Served
	return
}

@(private)
_bridge_stop :: proc(cl: ^Client) {
	wait.unwatch(&cl.set, cl.bridge_out_w)
	wait.unwatch(&cl.set, cl.bridge_in_w)
	cl.bridge_out_w, cl.bridge_in_w = 0, 0
	rt.bridge_proc_stop(&cl.bridge)
	cl.bridge_in_len = 0
}

@(private)
_close :: proc(cl: ^Client) {
	_bridge_stop(cl)
	wait.destroy(&cl.set)
	ipc.client_close(&cl.link)
	ss.mirror_destroy(&cl.mirror)
	virtual.arena_destroy(&cl.arena)
	delete(cl.stream)
	delete(cl.msg)
	delete(cl.out)
	delete(cl.events)
}

// _bridge_announce sends `OSC 8402 ; 1 ; A ; <own_pubkey>` once after entering
// raw mode if at least one peer is pinned locally. Non-Term terminals silently
// ignore unknown OSC sequences.
@(private)
_bridge_announce :: proc(cl: ^Client) {
	if !rt.bridge_has_any_pin() do return
	key_buf: [64]u8
	own_key, ok := rt.bridge_own_pubkey(key_buf[:])
	if !ok do return
	ann_buf: [128]u8
	ann := rt.bridge_format_announce(ann_buf[:], own_key)
	if len(ann) == 0 do return
	append(&cl.out, ..ann)
	_flush(cl)
}

// _on_keys reads stdin, strips in-band OSC 8402 bridge frames before detach/VT
// input processing, and forwards keyboard bytes to the core.
@(private)
_on_keys :: proc(cl: ^Client) {
	buf: [4096]u8
	n, eof, wb, err := wait.stream_read(cl.in_s, buf[:])
	if eof || err != .None {
		cl.end = .Terminal_Gone
		return
	}
	if wb || n <= 0 do return
	filtered := make([dynamic]u8, 0, n + 1, context.temp_allocator)
	rt.osc_scanner_feed(&cl.osc, buf[:n], &filtered, _on_client_osc, cl)
	if cl.osc.esc_pending {
		cl.esc_deadline_ns = time.tick_now()._nsec + 15 * 1_000_000
	} else {
		cl.esc_deadline_ns = 0
	}
	if len(filtered) == 0 do return
	_send_keys(cl, filtered[:])
}

@(private)
_flush_pending_esc :: proc(cl: ^Client) {
	esc := make([dynamic]u8, 0, 16, context.temp_allocator)
	cl.esc_deadline_ns = 0
	if rt.osc_scanner_flush_esc(&cl.osc, &esc) && len(esc) > 0 {
		_send_keys(cl, esc[:])
	}
}

@(private = "file")
_send_keys :: proc(cl: ^Client, bytes: []u8) {
	keep := make([dynamic]u8, 0, len(bytes) + 1, context.temp_allocator)
	if detach_filter(&cl.detach, bytes, &keep) do cl.end = .Detached
	if len(keep) == 0 do return
	msg := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(ss.Raw_Input{bytes = keep[:]}, 0, &msg)
	_ = ipc.client_stream_send(&cl.link, cl.channel, proto.MSG_V_EVENT, msg[:])
}

@(private = "file")
_on_client_osc :: proc(user: rawptr, payload: string) {
	cl := (^Client)(user)
	if !cl.bridge.active {
		pubkey, ok := rt.bridge_parse_announce(payload)
		if !ok do return
		now_ns := time.tick_now()._nsec
		if now_ns < cl.bridge_cooldown_ns do return
		peer_buf: [64]u8
		peer, found := rt.bridge_find_peer_by_key(pubkey, peer_buf[:])
		if !found {
			cl.bridge_cooldown_ns = now_ns + 200 * 1_000_000
			return
		}
		if !rt.bridge_proc_start(&cl.bridge, .Acceptor, peer) {
			cl.bridge_cooldown_ns = now_ns + 5 * 1_000_000_000
			return
		}
		cl.bridge_in_len = 0
		return
	}
	osc_buf: [rt.BRIDGE_OSC_MAX]u8
	frame := rt.bridge_format_osc(osc_buf[:], payload)
	if len(frame) == 0 do return
	_bridge_write_in(cl, frame)
}

@(private = "file")
_bridge_write_in :: proc(cl: ^Client, data: []u8) {
	if !cl.bridge.active || len(data) == 0 do return
	rest := data
	if cl.bridge_in_len == 0 {
		for len(rest) > 0 {
			n, wb, broken := rt.bridge_proc_write_in(&cl.bridge, rest)
			if n > 0 {
				rest = rest[n:]
				continue
			}
			if wb do break
			if broken {
				_bridge_stop(cl)
				return
			}
			break
		}
	}
	if len(rest) == 0 do return
	if cl.bridge_in_len + len(rest) > len(cl.bridge_in_buf) {
		_bridge_stop(cl)
		cl.bridge_cooldown_ns = time.tick_now()._nsec + 5 * 1_000_000_000
		return
	}
	copy(cl.bridge_in_buf[cl.bridge_in_len:], rest)
	cl.bridge_in_len += len(rest)
}

@(private)
_bridge_flush_in :: proc(cl: ^Client) {
	if !cl.bridge.active do return
	for cl.bridge_in_len > 0 {
		n, wb, broken := rt.bridge_proc_write_in(&cl.bridge, cl.bridge_in_buf[:cl.bridge_in_len])
		if n > 0 {
			rem := cl.bridge_in_len - n
			if rem > 0 do copy(cl.bridge_in_buf[:rem], cl.bridge_in_buf[n:cl.bridge_in_len])
			cl.bridge_in_len = rem
			continue
		}
		if wb do break
		if broken {
			_bridge_stop(cl)
			return
		}
		break
	}
}

@(private)
_bridge_read_out :: proc(cl: ^Client) {
	if !cl.bridge.active do return
	buf: [16 * 1024]u8
	for {
		n, eof, wb := rt.bridge_proc_read_out(&cl.bridge, buf[:])
		if n > 0 {
			append(&cl.out, ..buf[:n])
			continue
		}
		if wb do break
		if eof {
			_bridge_stop(cl)
			break
		}
		break
	}
	if len(cl.out) > 0 do _flush(cl)
}

// _follow_size tells the core and the encoder when the host was resized.
@(private)
_follow_size :: proc(cl: ^Client) {
	cols, rows, xp, yp, ok := pty.tty_size(cl.tty_dev)
	if !ok || (cols == cl.size.cols && rows == cl.size.rows) do return
	cl.size = {cols = cols, rows = rows, xpixel = xp, ypixel = yp}
	b: [8]u8
	w := codec.wire_writer(b[:])
	proto.enc_size(&w, cl.size)
	_ = ipc.client_stream_send(&cl.link, cl.channel, proto.MSG_V_RESIZE, codec.wire_bytes_written(&w))
	vt.vt_resize(&cl.v, int(rows), int(cols)) // the next frame (a new epoch at the new size) redraws all
}
