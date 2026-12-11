package ipc

// A channel's DATA is a run of messages its owner pushes whole (a state-sync
// frame each). When a slow reader's backlog is dropped, only whole messages
// go: the one already partly written goes out to its end, so the reader
// never sees a message cut in two and every later one still parses.

import "core:sys/posix"
import "core:testing"
import codec "codec"

@(private = "file")
_message :: proc(tag: u8, n: int) -> []u8 {
	m := make([]u8, 4 + n, context.temp_allocator)
	codec.put_u32(m, u32(n))
	for &b in m[4:] do b = tag
	return m
}

@(test)
test_a_dropped_backlog_never_cuts_a_message :: proc(t: ^testing.T) {
	fds: [2]posix.FD
	if !testing.expect(t, posix.socketpair(.UNIX, .STREAM, {}, &fds) == .OK, "socketpair") do return
	core, viewer: Stream_Conn
	testing.expect(t, stream_conn_init(&core, fds[0], 1 << 16) && stream_conn_init(&viewer, fds[1], 1 << 16), "conns")
	defer { stream_conn_destroy(&core); stream_conn_destroy(&viewer) }
	testing.expect(t, stream_channel_open(&core, 1, false), "channel")

	testing.expect(t, stream_data(&core, 1, _message('x', 3 << 20)), "X queued")
	stream_flush(&core) // the socket takes part of X
	testing.expect(t, !stream_data(&core, 1, _message('y', 2 << 20)), "Y does not fit: the backlog is dropped")
	sent := 0
	for _ in 0 ..< 6 do if stream_data(&core, 1, _message('z', 100)) do sent += 1

	stream: [dynamic]u8
	defer delete(stream)
	for _ in 0 ..< 4000 {
		stream_flush(&core)
		stream_fill(&viewer)
		for {
			f, ok := stream_next(&viewer)
			if !ok do break
			if f.kind == STREAM_DATA do append(&stream, ..f.payload)
		}
		if !stream_wants_write(&core) do break
	}
	// Parse what arrived: whole messages, each one tag throughout.
	tags: [dynamic]u8
	defer delete(tags)
	off, whole := 0, true
	for off + 4 <= len(stream) {
		n := int(codec.get_u32(stream[off:]))
		if off + 4 + n > len(stream) {
			whole = false
			break
		}
		body := stream[off + 4:off + 4 + n]
		for b in body do if b != body[0] {
			whole = false
			break
		}
		append(&tags, body[0] if n > 0 else 0)
		off += 4 + n
	}
	testing.expectf(t, whole && off == len(stream), "every message arrives whole (%d of %d bytes parsed)", off, len(stream))
	testing.expectf(t, len(tags) == 1 + sent && tags[0] == 'x', "X to its end, then the %d after the drop: %v", sent, tags[:])
}
