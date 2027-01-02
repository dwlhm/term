package ipc

// _Listener: a bound unix socket on a Poll_Set, shared by Link and Server.
// Peers of another uid are closed at once. EMFILE and the like stop polling
// the listener for _ACCEPT_BACKOFF_NS (a full fd table keeps it readable, so
// polling on would spin), then accepting resumes. An ended watch or any other
// accept error breaks it: on_broken runs once and the listener holds no fd.
// Closing unlinks the socket path only while it is still the inode we bound.

import "core:sys/posix"
import "core:time"
import wait "../wait"

@(private)
_ACCEPT_BACKOFF_NS :: 100 * 1_000_000

@(private = "file")
_ACCEPT_PER_ROUND :: 64 // fairness: the rest wait for the next round

@(private)
_Listener :: struct {
	set:       wait.Poll_Set, // zero = closed
	fd:        posix.FD,
	watch:     wait.Watch,
	ino:       u64,
	lock:      _Lock,
	path:      [_SUN_PATH]u8,
	path_len:  int,
	on_accept: proc(data: rawptr, fd: posix.FD), // fd: ours, same uid, not yet nonblocking
	on_broken: proc(data: rawptr),
	data:      rawptr,
}

@(private)
_listener_open :: proc(l: ^_Listener, set: wait.Poll_Set, path: string, on_accept: proc(data: rawptr, fd: posix.FD), on_broken: proc(data: rawptr), data: rawptr) -> Error {
	fd, ino, lock, err := _bind_listener(path)
	if err.kind != .None do return err
	l^ = {set = set, fd = fd, ino = ino, lock = lock, on_accept = on_accept, on_broken = on_broken, data = data}
	l.path_len = copy(l.path[:], path)
	if l.watch, err = _poll_watch_fd(&l.set, fd, _listener_ready, l, on_due = _listener_resume); err.kind != .None {
		_listener_close(l)
		return err
	}
	return {}
}

@(private)
_listener_close :: proc(l: ^_Listener) {
	if l.set == {} do return
	wait.unwatch(&l.set, l.watch)
	if l.fd >= 0 do posix.close(l.fd)
	path := string(l.path[:l.path_len])
	_unlink_if_ours(path, l.ino)
	_lock_release(&l.lock, path)
	l^ = {}
}

@(private = "file")
_listener_ready :: proc(data: rawptr, ev: wait.Event, reason: wait.Ended_Reason) {
	l := (^_Listener)(data)
	if ev == .Ended {
		_listener_broken(l, reason != .Invalid)
		return
	}
	for _ in 0 ..< _ACCEPT_PER_ROUND {
		fd := posix.accept(l.fd, nil, nil)
		if fd >= 0 {
			_listener_take(l, fd)
			continue
		}
		#partial switch posix.errno() {
		case .EINTR, .ECONNABORTED: continue
		case .EAGAIN:               return
		case .EMFILE, .ENFILE, .ENOBUFS, .ENOMEM:
			wait.set_want(&l.set, l.watch, {})
			wait.set_due(&l.set, l.watch, time.tick_now()._nsec + _ACCEPT_BACKOFF_NS)
			return
		case .EBADF: _listener_broken(l, false)
		case:        _listener_broken(l, true)
		}
		return
	}
}

@(private = "file")
_listener_take :: proc(l: ^_Listener, fd: posix.FD) {
	uid, ok := _peer_uid(fd)
	if !ok || uid != posix.getuid() {
		posix.close(fd)
		return
	}
	l.on_accept(l.data, fd)
}

@(private = "file")
_listener_resume :: proc(data: rawptr) {
	l := (^_Listener)(data)
	wait.set_want(&l.set, l.watch, {.Readable})
}

// _listener_broken forgets the fd; it is closed only when it is still ours
// (after Invalid/EBADF the number may already belong to someone else).
@(private = "file")
_listener_broken :: proc(l: ^_Listener, close_fd: bool) {
	wait.unwatch(&l.set, l.watch)
	l.watch = 0
	if close_fd do posix.close(l.fd)
	l.fd = -1
	l.on_broken(l.data)
}
