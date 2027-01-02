#+build darwin
package wait_darwin

// Wait driver on Darwin: one kqueue kept across rounds plus a wake pipe
// registered once at open. Every round re-adds its interests, so an fd closed
// under the set comes back as Invalid (EBADF) and a reused fd number is
// registered again.

import "base:runtime"
import "core:c"
import "core:sys/kqueue"
import "core:sys/posix"
import wait "../.."
import wait_posix "../posix"

@(private = "file")
_POLL_MAX_FD :: 1 << 16 // table bound when RLIMIT_NOFILE is unlimited

@(private = "file")
_WAKE_UDATA :: rawptr(uintptr(1))

@(private = "file")
_Fd_State :: struct {
	regs:  wait.Want, // {.Readable, .Writable} registered in kqueue
	round: u32,
}

@(private = "file")
_State :: struct {
	kq:        kqueue.KQ,
	wake:      wait_posix.Wake_Pipe,
	round:     u32,
	table:     []_Fd_State, // indexed by fd, below RLIMIT_NOFILE
	capacity:  int,
	active:    []posix.FD, // fds with registrations: active[:active_n]
	active_n:  int,
	next:      []posix.FD, // next round's list (swapped in)
	changes:   []kqueue.KEvent,
	events:    []kqueue.KEvent,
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
	kq, kerr := kqueue.kqueue()
	if kerr != nil do return nil, {}, .System
	if fd_flags := posix.fcntl(posix.FD(kq), .GETFD); fd_flags != -1 {
		_ = posix.fcntl(posix.FD(kq), .SETFD, fd_flags | c.int(posix.FD_CLOEXEC))
	}

	wake, tok, werr := wait_posix.wake_open()
	if werr != .None {
		posix.close(posix.FD(kq))
		return nil, {}, werr
	}

	wake_ev := [1]kqueue.KEvent{
		{ident = uintptr(wake.r), filter = .Read, flags = {.Add}, udata = _WAKE_UDATA},
	}
	if _, reg_err := kqueue.kevent(kq, wake_ev[:], nil, nil); reg_err != nil {
		posix.close(posix.FD(kq))
		wait_posix.wake_close(&wake)
		return nil, {}, .System
	}

	rl: posix.rlimit
	limit := _POLL_MAX_FD
	if posix.getrlimit(.NOFILE, &rl) == .OK && rl.rlim_cur < posix.rlim_t(_POLL_MAX_FD) {
		limit = int(rl.rlim_cur)
	}

	s := new(_State, allocator)
	s^ = {
		kq        = kq,
		wake      = wake,
		table     = make([]_Fd_State, limit, allocator),
		capacity  = capacity,
		active    = make([]posix.FD, 2 * capacity, allocator),
		next      = make([]posix.FD, 2 * capacity, allocator),
		// Per fd: up to two adds and two deletes; plus 1 event slot for the wake pipe.
		changes   = make([]kqueue.KEvent, 4 * capacity, allocator),
		events    = make([]kqueue.KEvent, 4 * capacity + 1, allocator),
		allocator = allocator,
	}
	return s, tok, .None
}

@(private = "file")
_close :: proc(raw: rawptr) {
	s := (^_State)(raw)
	posix.close(posix.FD(s.kq))
	wait_posix.wake_close(&s.wake)
	delete(s.table, s.allocator)
	delete(s.active, s.allocator)
	delete(s.next, s.allocator)
	delete(s.changes, s.allocator)
	delete(s.events, s.allocator)
	free(s, s.allocator)
}

@(private = "file")
_sleep :: proc(raw: rawptr, items: []wait.Item, timeout_ms: i32) -> (woken: bool) {
	s := (^_State)(raw)
	if len(items) > s.capacity do return false
	s.round += 1
	if s.round == 0 do s.round = 1
	ch, nval := _register(s, items)
	ch = _unregister_gone(s, ch)

	ts: posix.timespec
	tsp: ^posix.timespec
	if timeout_ms >= 0 && nval == 0 {
		ts = {tv_sec = posix.time_t(timeout_ms / 1000), tv_nsec = c.long(timeout_ms % 1000) * 1_000_000}
	}
	if timeout_ms >= 0 || nval > 0 do tsp = &ts // an invalid fd answers at once

	n, err := kqueue.kevent(s.kq, s.changes[:ch], s.events[:], tsp)
	if err != nil {
		if err == .EINTR do return wait_posix.wake_drain(&s.wake)
		return false
	}
	return _deliver(s, items, s.events[:n])
}

// _register queues this round's adds (and deletes of interests an fd dropped),
// skips items without an os_handle, and builds the next active list.
@(private = "file")
_register :: proc(s: ^_State, items: []wait.Item) -> (ch, nval: int) {
	n := 0
	for &it, i in items {
		fd, ok := wait_posix.source_fd(it.src)
		if !ok do continue // armed-only source: leave ready/ended untouched
		it.ready = {}
		it.ended = .None
		if fd < 0 || int(fd) >= len(s.table) {
			it.ended = .Invalid
			nval += 1
			continue
		}
		st := &s.table[fd]
		want := it.want & {.Readable, .Writable}
		udata := rawptr(uintptr(i + 2))
		if .Readable in want do ch = _change(s, ch, fd, .Read, {.Add}, udata)
		if .Writable in want do ch = _change(s, ch, fd, .Write, {.Add}, udata)
		ch = _delete(s, ch, fd, st.regs - want)
		if st.round != s.round && want != {} {
			s.next[n] = fd
			n += 1
		}
		st.regs, st.round = want, s.round
	}
	for fd in s.active[:s.active_n] {
		if s.table[fd].round == s.round do continue
		s.next[n] = fd
		n += 1
	}
	s.active, s.next = s.next, s.active
	s.active_n = n
	return
}

// _unregister_gone deletes every registration of an fd this round did not name,
// and drops it (and fds left without interest) from the active list.
@(private = "file")
_unregister_gone :: proc(s: ^_State, ch_in: int) -> int {
	ch, kept := ch_in, 0
	for fd in s.active[:s.active_n] {
		st := &s.table[fd]
		if st.round != s.round {
			ch = _delete(s, ch, fd, st.regs)
			st.regs = {}
			st.round = 0
		}
		if st.regs == {} {
			st.round = 0
			continue
		}
		s.active[kept] = fd
		kept += 1
	}
	s.active_n = kept
	return ch
}

@(private = "file")
_delete :: proc(s: ^_State, ch: int, fd: posix.FD, gone: wait.Want) -> int {
	ch := ch
	if .Readable in gone do ch = _change(s, ch, fd, .Read, {.Delete}, nil)
	if .Writable in gone do ch = _change(s, ch, fd, .Write, {.Delete}, nil)
	return ch
}

@(private = "file")
_change :: proc(s: ^_State, ch: int, fd: posix.FD, filter: kqueue.Filter, flags: kqueue.Flags, udata: rawptr) -> int {
	s.changes[ch] = {ident = uintptr(fd), filter = filter, flags = flags, udata = udata}
	return ch + 1
}

// _deliver maps kevents back to items (udata 0 = delete error, 1 = wake pipe,
// i + 2 = items[i]). Precedence for Ended_Reason: Invalid > Error > Hangup.
@(private = "file")
_deliver :: proc(s: ^_State, items: []wait.Item, events: []kqueue.KEvent) -> (woken: bool) {
	for e in events {
		if e.udata == _WAKE_UDATA {
			if wait_posix.wake_drain(&s.wake) do woken = true
			continue
		}
		raw_u := uintptr(e.udata)
		if raw_u < 2 do continue
		i := int(raw_u - 2)
		if i >= len(items) do continue
		it := &items[i]
		switch {
		case .Error in e.flags && e.data == c.long(posix.Errno.EBADF):
			// The kernel holds nothing for a closed fd: forget its interests too,
			// or next round's delete fails at once and wakes an idle wait.
			it.ended = .Invalid
			if fd, ok := wait_posix.source_fd(it.src); ok && fd >= 0 && int(fd) < len(s.table) {
				s.table[fd].regs = {}
				s.table[fd].round = 0
			}
		case .Error in e.flags:
			if it.ended != .Invalid do it.ended = .Error
			if fd, ok := wait_posix.source_fd(it.src); ok && fd >= 0 && int(fd) < len(s.table) {
				if e.filter == .Read do s.table[fd].regs -= {.Readable}
				if e.filter == .Write do s.table[fd].regs -= {.Writable}
				if s.table[fd].regs == {} do s.table[fd].round = 0
			}
		case e.filter == .Read:
			it.ready += {.Readable}
		case e.filter == .Write:
			it.ready += {.Writable}
		}
		if .EOF in e.flags && .Error not_in e.flags && it.ended == .None {
			it.ended = .Hangup
		}
	}
	return
}
