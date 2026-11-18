package platform_ipc

import "core:sys/posix"
import "core:time"

RELEASE_WAIT :: time.Second // client_release: longest wait for a half-read frame

// client_release ends the client but keeps its connection: the socket goes
// back to the caller, open (non-blocking) and past HELLO, for another
// process to speak on from there (a transport hands it to an adapter).
// Notices already read are dropped (the new owner asks for what it needs);
// a frame half read is waited for, so the socket is handed over between
// frames. Refused, the client staying as it was, while anything else is
// half done: a started request, bytes waiting to go, an open channel or a
// received fd.
client_release :: proc(c: ^Client) -> (posix.FD, Error) {
	k := _client(c)
	if k == nil do return -1, {kind = .Closed, reason = "the client is not open"}
	s := &k.conn
	for t in k.tickets do if t.used do return -1, {kind = .Busy, reason = "a started request has not been answered"}
	for ch in s.chans do if ch.used do return -1, {kind = .Busy, reason = "a channel is open"}
	due := time.tick_now()._nsec + i64(RELEASE_WAIT)
	for {
		for f in stream_next(s) {
			o := _classify(k, f, 0, 0)
			if e, is_fd := o.ev.(Stream_Fd); is_fd do posix.close(e.fd)
		}
		if !s.open || s.err != .None do return -1, {kind = .Closed, reason = "the connection ended"}
		if s.fd_in_len > 0 do return -1, {kind = .Busy, reason = "an fd came that was not taken"}
		if s.in_len == s.in_used && !stream_wants_write(s) do break
		if _client_wait(k, due) == .Timeout do return -1, {kind = .Timeout, reason = "the connection did not reach a frame's end"}
	}
	context.allocator = k.allocator
	fd := stream_conn_release(s)
	for w in k.wake do if w >= 0 do posix.close(w)
	free(k)
	c^ = {}
	return fd, {}
}
