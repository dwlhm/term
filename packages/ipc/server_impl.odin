package ipc

// What a Server holds behind its handle (spec 7.6): the listener and
// max_peers peer slots, each a Stream_Conn reserved at open with its table
// of open requests, plus a queue of Joined/Left/Down events that server_next
// hands out before the requests. A peer joins only after a matching HELLO;
// a full server answers HELLO + FAIL Busy and closes. Requests:
// server_req.odin.

import "base:runtime"
import "core:c"
import "core:sys/posix"
import "core:time"
import codec "codec"

@(private)
_Peer_State :: enum u8 {
	Free,
	Hello,  // accepted, HELLO not seen yet
	Joined,
}

@(private)
_Open_Req :: struct {
	req:  u32,
	kind: u8,
	used: bool,
}

@(private)
_Peer_Slot :: struct {
	srv:          ^_Server,
	conn:         Stream_Conn,
	watch:        Fd_Watch, // 0 once closing
	gen:          u16,
	state:        _Peer_State,
	role:         u8, // from its HELLO
	pid:          i32, // from accept
	closing:      bool, // gone: what it sent is still handed out, then it is dropped
	open:         []_Open_Req,
	next_channel: u32,
}

@(private)
_Server :: struct {
	set:       Poll_Set,
	proto:     codec.Protocol,
	opts:      Server_Opts,
	listener:  _Listener,
	peers:     []_Peer_Slot,
	events:    []Server_Event,
	ev_head:   int,
	ev_len:    int,
	turn:      int,
	down:      bool,
	line:      ^_Line, // .Line: everything lives there (line_impl.odin)
	allocator: runtime.Allocator,
}

@(private)
_server :: proc(s: ^Server) -> ^_Server { return (^_Server)(s._impl) }

// _HELLO_SPARE: slots beyond max_peers for peers still saying HELLO, so a
// full server reads a newcomer's HELLO before it answers Busy (closing a unix
// socket with unread input resets it, and the refusal would be lost), and a
// silent connection never takes a real peer's place.
@(private)
_HELLO_SPARE :: 2

@(private)
_server_accept :: proc(data: rawptr, fd: posix.FD) {
	k := (^_Server)(data)
	pid, _ := _peer_pid(fd)
	for &slot in k.peers {
		if slot.state != .Free do continue
		_socket_buffers(fd)
		if !stream_conn_attach(&slot.conn, fd) do return
		due := time.tick_now()._nsec + i64(k.opts.hello_ms) * 1_000_000
		watch, err := poll_set_watch(&k.set, fd, _peer_ready, &slot, due_ns = due, on_due = _peer_late)
		if err.kind != .None {
			stream_conn_detach(&slot.conn)
			return
		}
		slot.watch, slot.state, slot.pid = watch, .Hello, pid
		return
	}
	_refuse_fd(k, fd, FAIL_BUSY, k.opts.busy_reason)
}

// _refuse_fd answers a peer that has no slot with HELLO + FAIL and closes:
// a few bytes into an empty socket buffer, so one non-blocking send.
@(private = "file")
_refuse_fd :: proc(k: ^_Server, fd: posix.FD, code: u8, reason: string) {
	buf: [STREAM_HEADER * 2 + HELLO_MAX + 512]u8
	n := _refusal(k, buf[:], code, reason)
	posix.send(fd, raw_data(buf[:]), c.size_t(n), {.NOSIGNAL})
	posix.close(fd)
}

// _refusal lays out HELLO + FAIL(req 0, code, reason) in buf.
@(private)
_refusal :: proc(k: ^_Server, buf: []u8, code: u8, reason: string) -> int {
	hb: [HELLO_MAX]u8
	hello := hello_encode(hb[:], k.proto.version, 0)
	stream_put_header(buf, k.proto.hello_kind, 0, len(hello))
	n := STREAM_HEADER + copy(buf[STREAM_HEADER:], hello)
	fb: [512]u8
	fail := _fail_body(fb[:], 0, code, reason)
	stream_put_header(buf[n:], k.proto.fail_kind, 0, len(fail))
	return n + STREAM_HEADER + copy(buf[n + STREAM_HEADER:], fail)
}

@(private)
_fail_body :: proc(buf: []u8, req: u32, code: u8, reason: string) -> []u8 {
	w := codec.wire_writer(buf)
	codec.ww_u32(&w, req)
	codec.ww_u8(&w, code)
	codec.ww_str(&w, reason[:min(len(reason), len(buf) - 9)])
	return codec.wire_bytes_written(&w)
}

@(private = "file")
_peer_ready :: proc(data: rawptr, ev: Fd_Event, reason: Ended_Reason) {
	slot := (^_Peer_Slot)(data)
	switch ev {
	case .Readable:
		if stream_fill(&slot.conn) != .None {
			_peer_gone(slot)
			return
		}
		// No error: it said something (stream_fill compacts first, so buffer
		// lengths cannot tell).
		if slot.state == .Joined do _peer_idle_from_now(slot)
		if slot.state == .Hello do _peer_hello(slot)
		if slot.state != .Free do _peer_flush(slot)
	case .Writable:
		_peer_flush(slot)
	case .Ended:
		// Invalid: the fd number may already belong to someone else, so it is
		// neither read nor closed.
		if reason == .Invalid do slot.conn.open, slot.conn.err = false, .Socket_Failed
		if stream_fill(&slot.conn) != .None || slot.state != .Joined || !_peer_watch_again(slot) do _peer_gone(slot)
	}
}

// _peer_watch_again: the watch ended, but the socket may hold more than
// fitted. The next round reads it: reading outside poll_set_wait would move
// the bodies of requests the owner still holds.
@(private = "file")
_peer_watch_again :: proc(slot: ^_Peer_Slot) -> bool {
	watch, err := poll_set_watch(&slot.srv.set, slot.conn.fd, _peer_ready, slot, on_due = _peer_late)
	slot.watch = watch
	return err.kind == .None
}

// _peer_gone: nothing more can be read. What is buffered is handed out by
// server_next, which then drops the peer.
@(private = "file")
_peer_gone :: proc(slot: ^_Peer_Slot) {
	if slot.state != .Joined || slot.conn.in_used == slot.conn.in_len {
		_peer_drop(slot)
		return
	}
	slot.closing = true
	poll_set_unwatch(&slot.srv.set, slot.watch)
	slot.watch = 0
}

@(private = "file")
// _peer_late: no HELLO in time, or a joined peer idle past idle_ms.
_peer_late :: proc(data: rawptr) {
	slot := (^_Peer_Slot)(data)
	if slot.state != .Free do _peer_drop(slot)
}

// _peer_idle_from_now restarts a joined peer's idle clock.
@(private = "file")
_peer_idle_from_now :: proc(slot: ^_Peer_Slot) {
	k := slot.srv
	if k.opts.idle_ms <= 0 || int(slot.role) in k.opts.no_idle_roles do return
	poll_set_due(&k.set, slot.watch, time.tick_now()._nsec + i64(k.opts.idle_ms) * 1_000_000)
}

// _peer_hello admits a peer whose first frame is a matching HELLO.
@(private = "file")
_peer_hello :: proc(slot: ^_Peer_Slot) {
	k := slot.srv
	f, ok := stream_next(&slot.conn)
	if !ok {
		if slot.conn.err == .Bad_Frame do _peer_drop(slot)
		return
	}
	h, good := hello_decode(f.payload)
	switch {
	case f.kind != k.proto.hello_kind || f.channel != 0 || !good:
		_peer_drop(slot)
	case !version_match(h.version, k.proto.version):
		_peer_refuse(slot, FAIL_VERSION, version_reason(k.proto.name, h.version, k.proto.version))
	case int(h.role) >= 64 || int(h.role) not_in k.proto.roles:
		_peer_refuse(slot, FAIL_BAD_REQUEST, "this role may not connect")
	case _joined(k) >= k.opts.max_peers:
		_peer_refuse(slot, FAIL_BUSY, k.opts.busy_reason)
	case h.role != k.opts.reserve_role && _joined_other(k) >= k.opts.max_peers - k.opts.reserve:
		_peer_refuse(slot, FAIL_BUSY, k.opts.busy_reason) // the rest is kept for reserve_role
	case:
		hb: [HELLO_MAX]u8
		stream_send(&slot.conn, k.proto.hello_kind, 0, hello_encode(hb[:], k.proto.version, 0))
		slot.state, slot.role = .Joined, h.role
		poll_set_due(&k.set, slot.watch, 0)
		_peer_idle_from_now(slot)
		_server_push(k, Peer_Joined{_peer_handle(slot), h.role, slot.pid})
	}
}

@(private = "file")
_joined :: proc(k: ^_Server) -> (n: int) {
	for slot in k.peers do if slot.state == .Joined do n += 1
	return
}

// _joined_other: joined peers not of the reserved role.
@(private = "file")
_joined_other :: proc(k: ^_Server) -> (n: int) {
	for slot in k.peers do if slot.state == .Joined && slot.role != k.opts.reserve_role do n += 1
	return
}

@(private = "file")
_peer_refuse :: proc(slot: ^_Peer_Slot, code: u8, reason: string) {
	buf: [STREAM_HEADER * 2 + HELLO_MAX + 512]u8
	n := _refusal(slot.srv, buf[:], code, reason)
	posix.send(slot.conn.fd, raw_data(buf[:]), c.size_t(n), {.NOSIGNAL})
	_peer_drop(slot)
}

// _peer_flush writes what it can; a peer that cannot keep up is dropped.
@(private)
_peer_flush :: proc(slot: ^_Peer_Slot) {
	if stream_flush(&slot.conn) != .None || slot.conn.err == .Overflow {
		_peer_drop(slot)
		return
	}
	_peer_arm(slot)
}

// _peer_arm waits for room to write while something is queued (no-op for a
// closing peer: it has no watch).
@(private)
_peer_arm :: proc(slot: ^_Peer_Slot) {
	poll_set_want(&slot.srv.set, slot.watch, {.Readable, .Writable} if stream_wants_write(&slot.conn) else {.Readable})
}

// _peer_drop frees the slot; a joined peer is reported as Peer_Left and its
// Peer handle goes stale (gen).
@(private)
_peer_drop :: proc(slot: ^_Peer_Slot) {
	if slot.state == .Free do return
	k := slot.srv
	if slot.state == .Joined do _server_push(k, Peer_Left{_peer_handle(slot)})
	poll_set_unwatch(&k.set, slot.watch)
	stream_conn_detach(&slot.conn)
	for &o in slot.open do o = {}
	slot.watch, slot.state, slot.closing, slot.next_channel, slot.pid = 0, .Free, false, 0, 0
	slot.gen += 1
}

// _server_broken: the listener is gone; peers go quietly, Server_Down once.
@(private)
_server_broken :: proc(data: rawptr) {
	k := (^_Server)(data)
	for &slot in k.peers {
		slot.state = .Hello if slot.state == .Joined else slot.state // no Peer_Left after Down
		_peer_drop(&slot)
	}
	k.ev_len = 0
	_server_push(k, Server_Down{{kind = .Listener_Broken, reason = "the server can no longer accept"}})
	k.down = true
}
