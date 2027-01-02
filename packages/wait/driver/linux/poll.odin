#+build linux
package wait_linux

// Wait driver on Linux: poll(2) over the preallocated pollfd table with the
// wake pipe in slot 0.

import "base:runtime"
import "core:c"
import "core:sys/posix"
import wait "../.."
import wait_posix "../posix"

@(private = "file")
_State :: struct {
	wake:      wait_posix.Wake_Pipe,
	pfds:      []posix.pollfd, // [0] = wake.r, [1:] = items with an os_handle
	idx:       []int,          // idx[j] is the index in items for pfds[j]
	capacity:  int,
	allocator: runtime.Allocator,
}

@(private = "file")
_DRIVER := wait.Driver{
	open                   = _open,
	close                  = _close,
	sleep                  = _sleep,
	wake                   = wait_posix.wake_signal,
	wait_one               = wait_posix.wait_one,
	std_stream             = wait_posix.std_stream,
	stream_dup             = wait_posix.stream_dup,
	stream_set_nonblocking = wait_posix.stream_set_nonblocking,
	stream_is_tty          = wait_posix.stream_is_tty,
	stream_is_tty_or_pipe  = wait_posix.stream_is_tty_or_pipe,
	stream_wait_source     = wait_posix.stream_wait_source,
	stream_read            = wait_posix.stream_read,
	stream_write           = wait_posix.stream_write,
	stream_close           = wait_posix.stream_close,
	last_os_error_text     = wait_posix.last_os_error_text,
}

register :: proc "contextless" () {
	wait.register(&_DRIVER)
}

@(private = "file")
_open :: proc(capacity: int, allocator: runtime.Allocator) -> (rawptr, wait.Wake_Token, wait.Error) {
	wake, tok, err := wait_posix.wake_open()
	if err != .None do return nil, {}, err

	s := new(_State, allocator)
	s^ = {
		wake      = wake,
		pfds      = make([]posix.pollfd, capacity + 1, allocator),
		idx       = make([]int, capacity + 1, allocator),
		capacity  = capacity,
		allocator = allocator,
	}
	return s, tok, .None
}

@(private = "file")
_close :: proc(raw: rawptr) {
	s := (^_State)(raw)
	wait_posix.wake_close(&s.wake)
	delete(s.pfds, s.allocator)
	delete(s.idx, s.allocator)
	free(s, s.allocator)
}

@(private = "file")
_sleep :: proc(raw: rawptr, items: []wait.Item, timeout_ms: i32) -> (woken: bool) {
	s := (^_State)(raw)
	if len(items) > s.capacity do return false

	s.pfds[0] = {fd = s.wake.r, events = {.IN}}
	n, nval := 1, 0
	for &it, i in items {
		fd, ok := wait_posix.source_fd(it.src)
		if !ok do continue // armed-only source: leave ready/ended untouched
		it.ready = {}
		it.ended = .None
		if fd < 0 {
			it.ended = .Invalid
			nval += 1
			continue
		}
		ev: posix.Poll_Event
		if .Readable in it.want do ev += {.IN}
		if .Writable in it.want do ev += {.OUT}
		s.pfds[n] = {fd = fd, events = ev}
		s.idx[n] = i
		n += 1
	}

	ms := c.int(0) if nval > 0 else c.int(timeout_ms)
	rc := posix.poll(raw_data(s.pfds[:n]), posix.nfds_t(n), ms)
	if rc < 0 {
		if posix.errno() == .EINTR do return wait_posix.wake_drain(&s.wake)
		return false
	}
	if rc == 0 do return false

	if .IN in s.pfds[0].revents {
		woken = wait_posix.wake_drain(&s.wake)
	}
	for j in 1 ..< n {
		rev := s.pfds[j].revents
		if rev == {} do continue
		it := &items[s.idx[j]]
		if .IN in rev do it.ready += {.Readable}
		if .OUT in rev do it.ready += {.Writable}
		switch {
		case .NVAL in rev: it.ended = .Invalid
		case .ERR in rev:  it.ended = .Error
		case .HUP in rev:  it.ended = .Hangup
		}
	}
	return
}
