package ipc

// The listening side of a Link: accepted peers wait in a fixed number of
// pending slots until their HELLO is complete. Anything that is not a HELLO
// is closed at once, a HELLO not complete by hello_ms is closed then, and a
// new peer with every slot taken closes the oldest. A good HELLO replaces
// the current peer: Link_Down for the old one, then Link_Up.

import "core:c"
import "core:sys/posix"
import wait "../wait"

@(private)
_Pending :: struct {
	link:  ^_Link,
	fd:    posix.FD,
	watch: wait.Watch, // 0 = slot free
	seq:   u64,
	n:     int,
	buf:   [STREAM_HEADER + HELLO_MAX]u8,
}

@(private)
_link_accept :: proc(data: rawptr, fd: posix.FD) {
	k := (^_Link)(data)
	slot := &k.pending[0]
	for &pd in k.pending {
		if pd.watch == 0 {
			slot = &pd
			break
		}
		if pd.seq < slot.seq do slot = &pd
	}
	if slot.watch != 0 do _pending_drop(slot) // every slot taken: the oldest yields
	k.seq += 1
	if !_set_nonblocking_cloexec(fd) {
		posix.close(fd)
		return
	}
	watch, err := _poll_watch_fd(&k.set, fd, _pending_ready, slot, due_ns = _link_hello_due(k), on_due = _pending_late)
	if err.kind != .None {
		posix.close(fd)
		return
	}
	slot^ = {link = k, fd = fd, watch = watch, seq = k.seq}
}

// _link_broken: the listener is gone; one Down, then nothing more.
@(private)
_link_broken :: proc(data: rawptr) {
	k := (^_Link)(data)
	for &pd in k.pending do if pd.watch != 0 do _pending_drop(&pd)
	if k.conn.open do _link_detach(k)
	_link_push(k, Link_Down{err = {kind = .Listener_Broken, reason = "the link can no longer accept"}})
	k.ended = true
}

@(private)
_pending_drop :: proc(pd: ^_Pending) {
	wait.unwatch(&pd.link.set, pd.watch)
	if pd.fd >= 0 do posix.close(pd.fd)
	pd^ = {link = pd.link}
}

@(private = "file")
_pending_late :: proc(data: rawptr) {
	pd := (^_Pending)(data)
	if pd.watch != 0 do _pending_drop(pd)
}

@(private = "file")
_pending_ready :: proc(data: rawptr, ev: wait.Event, reason: wait.Ended_Reason) {
	pd := (^_Pending)(data)
	if ev == .Ended { // what it sent was read just before, and was no whole HELLO
		if reason == .Invalid do pd.fd = -1 // may be someone else's by now
		_pending_drop(pd)
		return
	}
	for pd.n < len(pd.buf) {
		got := posix.recv(pd.fd, &pd.buf[pd.n], c.size_t(len(pd.buf) - pd.n), {})
		if got > 0 {
			pd.n += int(got)
			continue
		}
		if got < 0 && posix.errno() == .EINTR do continue
		if got < 0 && posix.errno() == .EAGAIN do break
		_pending_drop(pd) // EOF or error before a whole HELLO
		return
	}
	_pending_check(pd)
}

// _pending_check closes garbage as soon as the header shows it, and
// promotes a whole, matching HELLO.
@(private = "file")
_pending_check :: proc(pd: ^_Pending) {
	k := pd.link
	if pd.n < STREAM_HEADER do return
	kind, channel, length, valid := stream_parse_header(pd.buf[:pd.n])
	if !valid || kind != k.proto.hello_kind || channel != 0 || length > HELLO_MAX {
		_pending_drop(pd)
		return
	}
	end := STREAM_HEADER + length
	if pd.n < end do return
	h, ok := hello_decode(pd.buf[STREAM_HEADER:end])
	if !ok || int(h.role) >= 64 || int(h.role) not_in k.proto.roles || !version_match(h.version, k.proto.version) {
		_pending_drop(pd)
		return
	}
	_link_promote(k, pd, end)
}

@(private = "file")
_link_promote :: proc(k: ^_Link, pd: ^_Pending, hello_end: int) {
	if k.conn.open do _link_lost(k, {kind = .Closed, reason = "a newer peer took the link"}, replaced = true)
	fd, extra := pd.fd, pd.buf[hello_end:pd.n]
	wait.unwatch(&k.set, pd.watch)
	defer pd^ = {link = k}
	if !_link_attach(k, fd, extra, 0) do return
	k.up = true
	_link_push(k, Link_Up{})
	_link_send_hello(k, k.opts.role)
}
