package platform_ipc

// Stream operations on Server: open, send data, send fd, pending count,
// finish, and close. Placed here to keep api_server.odin within 250 lines.

import "core:sys/posix"

server_stream_open :: proc(s: ^Server, peer: Peer, credited: bool) -> (channel: u32, ok: bool) {
	slot := _peer_of(_server(s), peer)
	if slot == nil do return 0, false
	slot.next_channel = max(slot.next_channel + 1, 1)
	if !stream_channel_open(&slot.conn, slot.next_channel, credited) do return 0, false
	return slot.next_channel, true
}

// server_stream_data: false = the reader is too far behind; send a repaint.
// The bytes go out on the next poll_set_wait, so what a round queues leaves
// in whole frames and a reader that is behind costs no write per call.
server_stream_data :: proc(s: ^Server, peer: Peer, channel: u32, bytes: []u8) -> bool {
	slot := _peer_of(_server(s), peer)
	if slot == nil do return true
	ok := stream_data(&slot.conn, channel, bytes)
	_peer_arm(slot)
	return ok
}

// server_stream_pending: bytes queued on a stream channel and not yet
// written (0 for a peer or channel that is gone). A sender of bulk data keeps
// it low, so what is urgent never meets a full queue (STREAM_MAX_PENDING).
server_stream_pending :: proc(s: ^Server, peer: Peer, channel: u32) -> int {
	slot := _peer_of(_server(s), peer)
	if slot == nil do return 0
	ch := stream_channel(&slot.conn, channel)
	return ch.pending.len if ch != nil else 0
}

// server_stream_fd sends a message of kind with a duplicate of fd (the caller
// keeps fd) on a stream channel; only a client that set accept_fds takes it,
// any other drops the link. false = the peer is gone or too many fds wait.
server_stream_fd :: proc(s: ^Server, peer: Peer, channel: u32, kind: u8, fd: posix.FD, body: []u8) -> bool {
	slot := _peer_of(_server(s), peer)
	if slot == nil do return false
	ok := stream_send_fd(&slot.conn, kind, channel, fd, body)
	_peer_arm(slot)
	return ok
}

server_stream_finish :: proc(s: ^Server, peer: Peer, channel: u32) {
	if slot := _peer_of(_server(s), peer); slot != nil {
		stream_channel_finish(&slot.conn, channel)
		_peer_flush(slot)
	}
}

server_stream_close :: proc(s: ^Server, peer: Peer, channel: u32, reason := "") {
	if slot := _peer_of(_server(s), peer); slot != nil {
		stream_channel_close(&slot.conn, channel, reason)
		_peer_flush(slot)
	}
}
