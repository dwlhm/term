package feature_client_vt

// The client's side of the link: attach with frames and semantic input,
// typing, the host's size, detaching.

import "core:mem/virtual"
import "core:sys/posix"
import ss "../../../packages/state_sync"
import vt "../../../packages/state_sync/vt"
import wire "../../../packages/state_sync/wire"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import pty "../../../packages/pty"
import codec "../../../packages/ipc/codec"

// _open links and attaches; cl.end = .Not_Served when the core serves no state sync.
@(private)
_open :: proc(cl: ^Client, id: u32) -> (err: ipc.Error) {
	cols, rows, xp, yp, sized := pty.tty_size(cl.out_fd)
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
_close :: proc(cl: ^Client) {
	ipc.client_close(&cl.link)
	ss.mirror_destroy(&cl.mirror)
	virtual.arena_destroy(&cl.arena)
	delete(cl.stream)
	delete(cl.msg)
	delete(cl.out)
	delete(cl.events)
}

// _on_keys reads what was typed and sends it on, but for a detach.
@(private)
_on_keys :: proc(data: rawptr) {
	cl := (^Client)(data)
	buf: [4096]u8
	n := posix.read(cl.in_fd, raw_data(buf[:]), len(buf))
	if n <= 0 {
		if n == 0 do cl.end = .Terminal_Gone
		return
	}
	keep := make([dynamic]u8, 0, n + 1, context.temp_allocator)
	if detach_filter(&cl.detach, buf[:n], &keep) do cl.end = .Detached
	if len(keep) == 0 do return
	msg := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(ss.Raw_Input{bytes = keep[:]}, 0, &msg)
	_ = ipc.client_stream_send(&cl.link, cl.channel, proto.MSG_V_EVENT, msg[:])
}

// _follow_size tells the core and the encoder when the host was resized.
@(private)
_follow_size :: proc(cl: ^Client) {
	cols, rows, xp, yp, ok := pty.tty_size(cl.out_fd)
	if !ok || (cols == cl.size.cols && rows == cl.size.rows) do return
	cl.size = {cols = cols, rows = rows, xpixel = xp, ypixel = yp}
	b: [8]u8
	w := codec.wire_writer(b[:])
	proto.enc_size(&w, cl.size)
	_ = ipc.client_stream_send(&cl.link, cl.channel, proto.MSG_V_RESIZE, codec.wire_bytes_written(&w))
	vt.vt_resize(&cl.v, int(rows), int(cols)) // the next frame (a new epoch at the new size) redraws all
}
