#+build darwin, linux
package wait_posix

// Shared Unix helpers for the darwin and linux wait drivers: the wake pipe
// and the fd <-> wait.Source bridge (Unix os_handle is fd + 1, so fd 0 stays
// distinct from 0 = none).

import "core:c"
import "core:sys/posix"
import wait "../.."

Wake_Pipe :: struct {
	r: posix.FD,
	w: posix.FD,
}

@(private = "file")
_FD_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

// fd_source wraps an OS fd as a wait.Source; negative fds become invalid.
fd_source :: proc "contextless" (fd: posix.FD) -> wait.Source {
	if fd < 0 do return {}
	return wait.source_make(&_FD_OPS, uintptr(fd) + 1)
}

// source_fd extracts an OS fd from src; ok is false when src has no os_handle.
source_fd :: proc "contextless" (s: wait.Source) -> (fd: posix.FD, ok: bool) {
	h := wait.source_os_handle(s)
	if h == 0 do return -1, false
	return posix.FD(h - 1), true
}

// wake_open creates a non-blocking, close-on-exec self-pipe for Poll_Set wakes.
wake_open :: proc() -> (p: Wake_Pipe, tok: wait.Wake_Token, err: wait.Error) {
	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK do return {-1, -1}, {}, .System
	if !_set_nonblocking_cloexec(fds[0]) || !_set_nonblocking_cloexec(fds[1]) {
		posix.close(fds[1])
		posix.close(fds[0])
		return {-1, -1}, {}, .System
	}
	return {r = fds[0], w = fds[1]}, {uintptr(fds[1]) + 1}, .None
}

// wake_close closes the write end before the read end so no stale write sees a
// closed read end and both descriptors are reclaimed; safe to call twice.
wake_close :: proc(p: ^Wake_Pipe) {
	if p == nil do return
	if p.w >= 0 do posix.close(p.w)
	if p.r >= 0 do posix.close(p.r)
	p^ = {-1, -1}
}

// wake_signal wakes a set from a signal handler or another thread without
// touching the set itself; async-signal-safe and errno-preserving.
wake_signal :: proc "contextless" (tok: wait.Wake_Token) {
	if tok._raw == 0 do return
	saved := posix.errno()
	b := u8(1)
	_ = posix.write(posix.FD(tok._raw - 1), &b, 1) // a full non-blocking pipe already wakes the set
	posix.errno(saved)
}

// wake_drain reads all pending wake bytes; returns true if at least one byte was read.
wake_drain :: proc(p: ^Wake_Pipe) -> (drained: bool) {
	buf: [64]u8
	for {
		n := posix.read(p.r, raw_data(buf[:]), len(buf))
		if n > 0 {
			drained = true
			continue
		}
		if n < 0 && posix.errno() == .EINTR do continue
		break
	}
	return
}

@(private = "file")
_set_nonblocking_cloexec :: proc(fd: posix.FD) -> bool {
	flags := posix.fcntl(fd, .GETFL)
	if flags == -1 do return false
	if posix.fcntl(fd, .SETFL, flags | c.int(posix.O_NONBLOCK)) == -1 do return false
	fd_flags := posix.fcntl(fd, .GETFD)
	if fd_flags == -1 do return false
	if posix.fcntl(fd, .SETFD, fd_flags | c.int(posix.FD_CLOEXEC)) == -1 do return false
	return true
}
