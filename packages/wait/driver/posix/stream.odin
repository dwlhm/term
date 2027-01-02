#+build darwin, linux
package wait_posix

// Shared Unix implementations of wait_one, Stream (stdio/pipe), and
// last_os_error_text.

import "core:c"
import "core:sys/posix"
import "core:time"
import wait "../.."

// fd_stream wraps an OS fd as a wait.Stream (fd + 1 sentinel; negative -> invalid).
fd_stream :: proc "contextless" (fd: posix.FD, owned := false) -> wait.Stream {
	if fd < 0 do return {}
	return {_raw = uintptr(fd) + 1, _owned = owned}
}

// stream_fd extracts an OS fd from s; ok is false when s is invalid.
stream_fd :: proc "contextless" (s: wait.Stream) -> (fd: posix.FD, ok: bool) {
	if s._raw == 0 do return -1, false
	return posix.FD(s._raw - 1), true
}

wait_one :: proc(src: wait.Source, want: wait.Want, timeout_ms: i32) -> (ready: wait.Want, reason: wait.Ended_Reason, status: wait.Wait_One_Status) {
	fd, ok := source_fd(src)
	if !ok || fd < 0 do return {}, .Invalid, .Error
	ev: posix.Poll_Event
	if .Readable in want do ev += {.IN}
	if .Writable in want do ev += {.OUT}
	pfd := posix.pollfd{fd = fd, events = ev}

	has_due := timeout_ms > 0
	due_ns: i64
	if has_due do due_ns = time.tick_now()._nsec + i64(timeout_ms) * 1_000_000

	for {
		ms := c.int(timeout_ms)
		if has_due {
			rem_ns := due_ns - time.tick_now()._nsec
			if rem_ns <= 0 do return {}, .None, .Timeout
			ms = c.int((rem_ns + 999_999) / 1_000_000)
		}
		rc := posix.poll(&pfd, 1, ms)
		if rc < 0 {
			if posix.errno() == .EINTR do continue
			return {}, .Error, .Error
		}
		if rc == 0 do return {}, .None, .Timeout
		rev := pfd.revents
		if .IN in rev do ready += {.Readable}
		if .OUT in rev do ready += {.Writable}
		switch {
		case .NVAL in rev: reason = .Invalid
		case .ERR in rev:  reason = .Error
		case .HUP in rev:  reason = .Hangup
		}
		return ready, reason, .Ready
	}
}

std_stream :: proc(kind: wait.Std_Stream_Kind) -> wait.Stream {
	switch kind {
	case .In:  return fd_stream(posix.STDIN_FILENO, owned = false)
	case .Out: return fd_stream(posix.STDOUT_FILENO, owned = false)
	case .Err: return fd_stream(posix.STDERR_FILENO, owned = false)
	}
	return {}
}

stream_dup :: proc(s: wait.Stream) -> (wait.Stream, wait.Error) {
	fd, ok := stream_fd(s)
	if !ok do return {}, .Closed
	dup_fd := posix.dup(fd)
	if dup_fd < 0 do return {}, .System
	if fd_flags := posix.fcntl(dup_fd, .GETFD); fd_flags >= 0 {
		_ = posix.fcntl(dup_fd, .SETFD, fd_flags | c.int(posix.FD_CLOEXEC))
	}
	return fd_stream(dup_fd, owned = true), .None
}

stream_set_nonblocking :: proc(s: wait.Stream, nb: bool) -> wait.Error {
	fd, ok := stream_fd(s)
	if !ok do return .Closed
	flags := posix.fcntl(fd, .GETFL)
	if flags == -1 do return .System
	next := flags | c.int(posix.O_NONBLOCK) if nb else flags & ~c.int(posix.O_NONBLOCK)
	if posix.fcntl(fd, .SETFL, next) == -1 do return .System
	return .None
}

stream_is_tty :: proc(s: wait.Stream) -> bool {
	fd, ok := stream_fd(s)
	if !ok do return false
	return bool(posix.isatty(fd))
}

stream_is_tty_or_pipe :: proc(s: wait.Stream) -> bool {
	fd, ok := stream_fd(s)
	if !ok do return false
	if posix.isatty(fd) do return true
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK do return false
	return posix.S_ISFIFO(st.st_mode) || posix.S_ISSOCK(st.st_mode)
}

stream_wait_source :: proc(s: wait.Stream) -> wait.Source {
	fd, ok := stream_fd(s)
	if !ok do return {}
	return fd_source(fd)
}

stream_read :: proc(s: wait.Stream, buf: []u8) -> (n: int, eof: bool, would_block: bool, err: wait.Error) {
	fd, ok := stream_fd(s)
	if !ok do return 0, true, false, .None
	if len(buf) == 0 do return 0, false, false, .None
	for {
		r := posix.read(fd, raw_data(buf), uint(len(buf)))
		if r > 0 do return int(r), false, false, .None
		if r == 0 do return 0, true, false, .None
		e := posix.errno()
		if e == .EINTR do continue
		if e == .EAGAIN || e == .EWOULDBLOCK do return 0, false, true, .None
		return 0, false, false, .System
	}
}

stream_write :: proc(s: wait.Stream, data: []u8) -> (n: int, would_block: bool, err: wait.Error) {
	fd, ok := stream_fd(s)
	if !ok do return 0, false, .Closed
	if len(data) == 0 do return 0, false, .None
	for {
		r := posix.write(fd, raw_data(data), uint(len(data)))
		if r > 0 do return int(r), false, .None
		if r == 0 do return 0, true, .None
		e := posix.errno()
		if e == .EINTR do continue
		if e == .EAGAIN || e == .EWOULDBLOCK do return 0, true, .None
		return 0, false, .System
	}
}

stream_close :: proc(s: ^wait.Stream) {
	if s == nil do return
	if s._owned {
		if fd, ok := stream_fd(s^); ok do posix.close(fd)
	}
	s^ = {}
}

last_os_error_text :: proc(buf: []u8) -> string {
	if len(buf) == 0 do return ""
	msg := string(posix.strerror(posix.errno()))
	k := copy(buf, msg)
	return string(buf[:k])
}
