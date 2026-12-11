package feature_session_client

// Session_Link procs of an attached session (UI thread): input, replies,
// resize and credit are queued for the IO thread, which sends them on the
// session's channel. Before the core confirmed the attach, typed input and
// the latest size are held on the link and sent when it binds.

import "core:sync"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import session "../session"
import ss "../../../packages/state_sync"
import wire "../../../packages/state_sync/wire"
import pal "../../../packages/vt/palette"
import codec "../../../packages/ipc/codec"

// _link_write types bytes into the session: a Raw_Input the core sanitizes (D7).
@(private)
_link_write :: proc(user: rawptr, data: []u8) {
	msg := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(ss.Raw_Input{bytes = data}, 0, &msg)
	_link_send(user, proto.MSG_V_EVENT, msg[:])
}

@(private = "file")
_link_send :: proc(user: rawptr, kind: u8, data: []u8) {
	l := (^Client_Link)(user)
	c := l.client
	sync.mutex_lock(&c.mutex)
	switch l.state {
	case .Pending:
		_hold(l, kind, data)
	case .Attached:
		for off := 0; ; off += ipc.STREAM_DATA_CHUNK { // an empty frame is sent once
			_queue_stream(c, l, kind, data[off:min(len(data), off + ipc.STREAM_DATA_CHUNK)])
			if off + ipc.STREAM_DATA_CHUNK >= len(data) do break
		}
	case .Free, .Closed:
	}
	sync.mutex_unlock(&c.mutex)
	ipc.client_interrupt(&c.link)
}

// _link_frame_ack tells the core a state-sync frame was applied.
@(private)
_link_frame_ack :: proc(user: rawptr, seq: u64) {
	b: [8]u8
	w := codec.wire_writer(b[:])
	codec.ww_u64(&w, seq)
	_link_send(user, proto.MSG_V_FRAME_ACK, codec.wire_bytes_written(&w))
}

// _link_history_req asks the core for state-sync history lines [from, to).
@(private)
_link_history_req :: proc(user: rawptr, from, to: i64) {
	b: [16]u8
	w := codec.wire_writer(b[:])
	codec.ww_i64(&w, from)
	codec.ww_i64(&w, to)
	_link_send(user, proto.MSG_V_HISTORY_REQ, codec.wire_bytes_written(&w))
}

// _link_image_req asks the core for state-sync image pixels by hash.
@(private)
_link_image_req :: proc(user: rawptr, hashes: []u64) {
	b: [8 * proto.IMAGE_REQ_MAX]u8
	w := codec.wire_writer(b[:])
	for h in hashes[:min(len(hashes), proto.IMAGE_REQ_MAX)] do codec.ww_u64(&w, h)
	_link_send(user, proto.MSG_V_IMAGE_REQ, codec.wire_bytes_written(&w))
}

// _link_event sends one encoded state-sync input.
@(private)
_link_event :: proc(user: rawptr, msg: []u8) {
	_link_send(user, proto.MSG_V_EVENT, msg)
}

@(private)
_link_resize :: proc(user: rawptr, size: proto.Size_Msg) {
	l := (^Client_Link)(user)
	c := l.client
	b: [8]u8
	w := codec.wire_writer(b[:])
	proto.enc_size(&w, size)
	sync.mutex_lock(&c.mutex)
	switch l.state {
	case .Pending:  l.pending_size = size
	case .Attached: _queue_stream(c, l, proto.MSG_V_RESIZE, codec.wire_bytes_written(&w))
	case .Free, .Closed:
	}
	sync.mutex_unlock(&c.mutex)
	ipc.client_interrupt(&c.link)
}

@(private)
_link_consumed :: proc(user: rawptr, n: int) {
	l := (^Client_Link)(user)
	c := l.client
	b := _u32(u32(n))
	sync.mutex_lock(&c.mutex)
	if l.state == .Attached do _rec_push(&c.ops, u8(_Op.Ack), _link_key(c, l), b[:])
	sync.mutex_unlock(&c.mutex)
	ipc.client_interrupt(&c.link)
}

// client_takeover takes sess back from the automation that holds it (the
// person confirmed it in the window). The core ends the lease.
client_takeover :: proc(c: ^Client, sess: ^session.Terminal_Session) {
	l := client_link_of(c, sess)
	if l != nil do _link_send(l, proto.MSG_V_TAKEOVER, nil)
}

// client_set_theme records the colours this viewer draws where a program set
// none and tells the core on every attached session (V_THEME); a session
// attached later gets it when its attach binds. The core answers OSC 4/10/
// 11/12 queries with the theme of the attach that leads the session.
client_set_theme :: proc(c: ^Client, p: pal.Palette) {
	theme := proto.Theme{foreground = p.foreground, background = p.background, cursor = p.cursor, palette = p.palette}
	b: [proto.THEME_BYTES]u8
	w := codec.wire_writer(b[:])
	proto.enc_theme(&w, theme)
	sync.mutex_lock(&c.mutex)
	changed := !c.has_theme || c.theme != theme
	c.theme, c.has_theme = theme, true
	if changed {
		for &l in c.links do if l.state == .Attached do _queue_stream(c, &l, proto.MSG_V_THEME, codec.wire_bytes_written(&w))
	}
	sync.mutex_unlock(&c.mutex)
	if changed && c.io != nil do ipc.client_interrupt(&c.link)
}

// _queue_stream queues one frame for l's channel (c.mutex held). A full
// queue drops it: the IO thread is that far behind.
@(private = "file")
_queue_stream :: proc(c: ^Client, l: ^Client_Link, kind: u8, data: []u8) {
	k := [1]u8{kind}
	_rec_push(&c.ops, u8(_Op.Stream), _link_key(c, l), k[:], data)
}

// _hold keeps a message sent before the core confirmed the attach, as
// [kind][u32 len][data]; one that no longer fits is dropped.
@(private = "file")
_hold :: proc(l: ^Client_Link, kind: u8, data: []u8) {
	if l.pending_len + 5 + len(data) > len(l.pending) do return
	b := l.pending[l.pending_len:]
	n := u32(len(data))
	b[0], b[1], b[2], b[3], b[4] = kind, u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24)
	copy(b[5:], data)
	l.pending_len += 5 + len(data)
}

// _link_release_held sends what _hold kept, in order (c.mutex held).
@(private)
_link_release_held :: proc(c: ^Client, l: ^Client_Link) {
	for at := 0; at < l.pending_len; {
		b := l.pending[at:l.pending_len]
		n := int(b[1]) | int(b[2]) << 8 | int(b[3]) << 16 | int(b[4]) << 24
		_ = ipc.client_stream_send(&c.link, l.channel, b[0], b[5:][:n])
		at += 5 + n
	}
	l.pending_len = 0
}
