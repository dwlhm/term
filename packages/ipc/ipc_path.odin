package ipc

// Socket path resolution, safe bind with stale-socket recovery, peer identity.

import "core:c"
import "core:fmt"
import "core:sys/posix"
import "core:time"

when ODIN_OS == .Darwin {
	foreign import libc "system:System.framework"
	foreign libc {
		getpeereid :: proc(fd: posix.FD, uid: ^posix.uid_t, gid: ^posix.gid_t) -> posix.result ---
	}
	SOL_LOCAL     :: 0
	LOCAL_PEERPID :: 0x002
} else {
	Peer_Cred :: struct {
		pid: posix.pid_t,
		uid: posix.uid_t,
		gid: posix.gid_t,
	}
	SO_PEERCRED :: 17
}

@(private)
_LISTEN_BACKLOG :: 16

@(private)
cstring_from :: proc(buf: []u8, path: string) -> (cstring, bool) {
	if len(path) + 1 > len(buf) do return "", false
	copy(buf, path)
	buf[len(path)] = 0
	return cstring(raw_data(buf)), true
}

@(private)
sun_path_len :: proc "contextless" () -> int { return len((posix.sockaddr_un{}).sun_path) }

// group_other_access reports any permission bit outside the owner trio.
@(private)
group_other_access :: proc "contextless" (m: posix.mode_t) -> bool {
	return card(m & posix.mode_t{.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}) != 0
}

// _probe_result finishes a non-blocking connect: poll POLLOUT then SO_ERROR.
@(private = "file")
_probe_result :: proc(fd: posix.FD) -> bool {
	pfd := posix.pollfd{fd = fd, events = {.OUT}}
	ready: c.int
	for {
		ready = posix.poll(&pfd, 1, 200)
		if ready >= 0 || posix.errno() != .EINTR do break
	}
	if ready <= 0 do return false
	so_error: c.int
	so_len := posix.socklen_t(size_of(so_error))
	if posix.getsockopt(fd, posix.SOL_SOCKET, .ERROR, &so_error, &so_len) != .OK {
		return false
	}
	return posix.Errno(so_error) == .NONE
}

// _probe connects to path once (non-blocking connect, <= 200 ms poll).
// Returns true only when a live server accepted the connection.
@(private = "file")
_probe :: proc(path: string) -> bool {
	addr: posix.sockaddr_un
	if !_fill_sockaddr(path, &addr) do return false
	fd := posix.socket(.UNIX, .STREAM)
	if fd == -1 do return false
	defer posix.close(fd)
	if !_set_nonblocking_cloexec(fd) do return false
	if posix.connect(fd, (^posix.sockaddr)(&addr), size_of(addr)) == .OK {
		return true
	}
	#partial switch posix.errno() {
	case .EINPROGRESS, .EAGAIN:
		return _probe_result(fd)
	case:
		return false
	}
}

// _probe_settled returns true if any probe succeeds. It only reports false
// when three probes 50 ms apart all fail: macOS answers ECONNREFUSED while
// a live listener's backlog is full, and a live socket must never be mistaken
// for a stale one and unlinked.
@(private)
_probe_settled :: proc(path: string) -> bool {
	for attempt in 0 ..< 3 {
		if _probe(path) do return true
		if attempt < 2 do time.sleep(50 * time.Millisecond)
	}
	return false
}

@(private = "file")
_unlink_bound :: proc(fd: posix.FD, cpath: cstring) {
	posix.close(fd)
	posix.unlink(cpath)
}

@(private = "file")
_clear_stale_socket :: proc(path: string, cpath: cstring) -> Error {
	st: posix.stat_t
	exists := posix.lstat(cpath, &st) == .OK
	if !exists && posix.errno() != .ENOENT {
		return {kind = .Start_Failed, reason = fmt.tprintf("cannot listen at %s", path)}
	}
	if !exists do return {}
	if !posix.S_ISSOCK(st.st_mode) || st.st_uid != posix.getuid() {
		return {kind = .Unsafe_Path, reason = fmt.tprintf("cannot use %s", path)}
	}
	if _probe_settled(path) {
		return {kind = .Already_Running, reason = fmt.tprintf("another server listens at %s", path)}
	}
	if posix.unlink(cpath) != .OK {
		return {kind = .Start_Failed, reason = fmt.tprintf("cannot listen at %s", path)}
	}
	return {}
}

@(private = "file")
_bind_socket :: proc(path: string, cpath: cstring, addr: ^posix.sockaddr_un) -> (fd: posix.FD, ino: u64, err: Error) {
	sock := posix.socket(.UNIX, .STREAM)
	if sock == -1 do return -1, 0, {kind = .Start_Failed, reason = fmt.tprintf("cannot listen at %s", path)}
	if !_set_nonblocking_cloexec(sock) {
		posix.close(sock)
		return -1, 0, {kind = .Start_Failed, reason = fmt.tprintf("cannot listen at %s", path)}
	}
	if posix.bind(sock, (^posix.sockaddr)(addr), size_of(addr^)) != .OK {
		posix.close(sock)
		return -1, 0, {kind = .Start_Failed, reason = fmt.tprintf("cannot listen at %s", path)}
	}
	if posix.chmod(cpath, posix.mode_t{.IRUSR, .IWUSR}) != .OK || posix.listen(sock, _LISTEN_BACKLOG) != .OK {
		_unlink_bound(sock, cpath)
		return -1, 0, {kind = .Start_Failed, reason = fmt.tprintf("cannot listen at %s", path)}
	}
	st: posix.stat_t
	if posix.lstat(cpath, &st) != .OK {
		_unlink_bound(sock, cpath)
		return -1, 0, {kind = .Start_Failed, reason = fmt.tprintf("cannot listen at %s", path)}
	}
	return sock, u64(st.st_ino), {}
}

// _bind_listener acquires <path>.lock before probing, unlinking a stale socket,
// binding, and listening. The returned lock stays held until the listener closes.
@(private)
_bind_listener :: proc(path: string) -> (fd: posix.FD, ino: u64, lock: _Lock, err: Error) {
	lock = {fd = -1}
	path_c: [256]u8
	cpath, ok := cstring_from(path_c[:], path)
	addr: posix.sockaddr_un
	if !ok || !_fill_sockaddr(path, &addr) {
		return -1, 0, lock, {kind = .Unsafe_Path, reason = fmt.tprintf("cannot use %s", path)}
	}
	if lock, err = _lock_acquire(path); err.kind != .None do return -1, 0, lock, err
	if err = _clear_stale_socket(path, cpath); err.kind != .None {
		_lock_release(&lock, path)
		return -1, 0, lock, err
	}
	if fd, ino, err = _bind_socket(path, cpath, &addr); err.kind != .None {
		_lock_release(&lock, path)
		return -1, 0, lock, err
	}
	return fd, ino, lock, {}
}

// _cleanup_stale_endpoint acquires <path>.lock, removes a stale socket if
// nobody listens on it, and unlinks <path>.lock on release.
@(private)
_cleanup_stale_endpoint :: proc(at: Endpoint) -> bool {
	path_buf: [_SUN_PATH]u8
	path, err := _endpoint_path(at, path_buf[:])
	if err.kind != .None do return false
	path_c: [256]u8
	cpath, ok := cstring_from(path_c[:], path)
	if !ok do return false
	lock, lerr := _lock_acquire(path)
	if lerr.kind != .None do return false
	defer _lock_release(&lock, path)
	return _clear_stale_socket(path, cpath).kind == .None
}

// _peer_uid returns the effective uid of the connected peer.
// Darwin: getpeereid (foreign import libc). Linux: getsockopt SO_PEERCRED.
@(private)
_peer_uid :: proc(fd: posix.FD) -> (uid: posix.uid_t, ok: bool) {
	when ODIN_OS == .Darwin {
		gid: posix.gid_t
		if getpeereid(fd, &uid, &gid) != .OK do return 0, false
		return uid, true
	} else {
		cred: Peer_Cred
		cred_len := posix.socklen_t(size_of(cred))
		opt := posix.Sock_Option(SO_PEERCRED)
		if posix.getsockopt(fd, posix.SOL_SOCKET, opt, &cred, &cred_len) != .OK do return 0, false
		return cred.uid, true
	}
}

// _peer_pid returns the process id of the connected peer (0 if unknown).
// Darwin: getsockopt(SOL_LOCAL, LOCAL_PEERPID). Linux: getsockopt SO_PEERCRED.
// Can return 0 / ok=false when the peer already terminated before credentials
// were read, or across socket abstractions that do not track peer pid.
@(private)
_peer_pid :: proc(fd: posix.FD) -> (pid: i32, ok: bool) {
	when ODIN_OS == .Darwin {
		peer_pid: posix.pid_t
		len := posix.socklen_t(size_of(peer_pid))
		opt := posix.Sock_Option(LOCAL_PEERPID)
		if posix.getsockopt(fd, SOL_LOCAL, opt, &peer_pid, &len) != .OK do return 0, false
		return i32(peer_pid), true
	} else {
		cred: Peer_Cred
		cred_len := posix.socklen_t(size_of(cred))
		opt := posix.Sock_Option(SO_PEERCRED)
		if posix.getsockopt(fd, posix.SOL_SOCKET, opt, &cred, &cred_len) != .OK do return 0, false
		return i32(cred.pid), true
	}
}

// _set_nonblocking_cloexec sets O_NONBLOCK and FD_CLOEXEC; false on failure.
@(private)
_set_nonblocking_cloexec :: proc(fd: posix.FD) -> bool {
	flags := posix.fcntl(fd, .GETFL)
	if flags == -1 do return false
	if posix.fcntl(fd, .SETFL, flags | c.int(posix.O_NONBLOCK)) == -1 do return false
	fd_flags := posix.fcntl(fd, .GETFD)
	if fd_flags == -1 do return false
	if posix.fcntl(fd, .SETFD, fd_flags | c.int(posix.FD_CLOEXEC)) == -1 do return false
	return true
}

// _fill_sockaddr fills a sockaddr_un for path (sun_len set on Darwin).
// false if path (+NUL) does not fit sun_path.
@(private)
_fill_sockaddr :: proc(path: string, addr: ^posix.sockaddr_un) -> bool {
	if addr == nil do return false
	addr^ = {}
	addr.sun_family = .UNIX
	when ODIN_OS == .Darwin {
		addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	}
	if len(path) + 1 > len(addr.sun_path) do return false
	for i in 0 ..< len(path) do addr.sun_path[i] = c.char(path[i])
	addr.sun_path[len(path)] = 0
	return true
}
