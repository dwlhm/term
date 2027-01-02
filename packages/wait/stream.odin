package wait

// OS-neutral facade for wait_one, Stream (stdio/pipe byte streams), and
// last_os_error_text. All OS mechanics live in packages/wait/driver/<os>.

wait_one :: proc(src: Source, want: Want, timeout_ms: i32) -> (ready: Want, reason: Ended_Reason, status: Wait_One_Status) {
	if !source_valid(src) do return {}, .Invalid, .Error
	if _driver == nil || _driver.wait_one == nil do return {}, .None, .Error
	return _driver.wait_one(src, want, timeout_ms)
}

std_stream :: proc(kind: Std_Stream_Kind) -> Stream {
	if _driver == nil || _driver.std_stream == nil do return {}
	return _driver.std_stream(kind)
}

stream_valid :: proc "contextless" (s: Stream) -> bool {
	return s._raw != 0
}

stream_dup :: proc(s: Stream) -> (Stream, Error) {
	if !stream_valid(s) do return {}, .Closed
	if _driver == nil || _driver.stream_dup == nil do return {}, .Unsupported
	return _driver.stream_dup(s)
}

stream_set_nonblocking :: proc(s: Stream, nb: bool) -> Error {
	if !stream_valid(s) do return .Closed
	if _driver == nil || _driver.stream_set_nonblocking == nil do return .Unsupported
	return _driver.stream_set_nonblocking(s, nb)
}

stream_is_tty :: proc(s: Stream) -> bool {
	if !stream_valid(s) do return false
	if _driver == nil || _driver.stream_is_tty == nil do return false
	return _driver.stream_is_tty(s)
}

stream_is_tty_or_pipe :: proc(s: Stream) -> bool {
	if !stream_valid(s) do return false
	if _driver == nil || _driver.stream_is_tty_or_pipe == nil do return false
	return _driver.stream_is_tty_or_pipe(s)
}

stream_wait_source :: proc(s: Stream) -> Source {
	if !stream_valid(s) do return {}
	if _driver == nil || _driver.stream_wait_source == nil do return {}
	return _driver.stream_wait_source(s)
}

stream_read :: proc(s: Stream, buf: []u8) -> (n: int, eof: bool, would_block: bool, err: Error) {
	if !stream_valid(s) do return 0, true, false, .None
	if len(buf) == 0 do return 0, false, false, .None
	if _driver == nil || _driver.stream_read == nil do return 0, false, false, .Unsupported
	return _driver.stream_read(s, buf)
}

stream_write :: proc(s: Stream, data: []u8) -> (n: int, would_block: bool, err: Error) {
	if !stream_valid(s) do return 0, false, .Closed
	if len(data) == 0 do return 0, false, .None
	if _driver == nil || _driver.stream_write == nil do return 0, false, .Unsupported
	return _driver.stream_write(s, data)
}

// stream_write_all writes every byte of data to a blocking stream. On a
// non-blocking stream that would block (possibly after a partial write), it
// returns .Busy without reporting the partial count.
stream_write_all :: proc(s: Stream, data: []u8) -> Error {
	if !stream_valid(s) do return .Closed
	if len(data) == 0 do return .None
	rest := data
	for len(rest) > 0 {
		n, wb, err := stream_write(s, rest)
		if err != .None do return err
		if wb do return .Busy
		if n <= 0 do return .System
		rest = rest[n:]
	}
	return .None
}

// stream_close closes owned streams and always zeroes s^; borrowed streams
// (e.g. std_stream) are cleared without closing the underlying OS handle.
stream_close :: proc(s: ^Stream) {
	if s == nil || !stream_valid(s^) do return
	if s._owned && _driver != nil && _driver.stream_close != nil {
		_driver.stream_close(s)
	}
	s^ = {}
}

last_os_error_text :: proc(buf: []u8) -> string {
	if len(buf) == 0 || _driver == nil || _driver.last_os_error_text == nil do return ""
	return _driver.last_os_error_text(buf)
}
