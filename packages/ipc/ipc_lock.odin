package ipc

// Endpoint lock: non-blocking exclusive flock on <socket>.lock held for the
// listener's lifetime, so two auto-started servers can never race on bind or
// unlink each other's socket. The OS releases the lock if the holder dies.

import "core:c"
import "core:fmt"
import "core:sys/posix"

// open_nofollow returns the architecture-accurate O_NOFOLLOW flag.
// Odin's core:sys/posix/fcntl.odin hardcodes Linux x86_64 O_NOFOLLOW (0o400000),
// which is O_LARGEFILE on Linux arm64 (arch/arm64/include/uapi/asm/fcntl.h: 0o100000).
open_nofollow :: proc "contextless" () -> posix.O_Flags {
	when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
		return transmute(posix.O_Flags)c.int(0o100000)
	} else {
		return {.NOFOLLOW}
	}
}

@(private = "file")
_LOCK_EX :: c.int(2)
@(private = "file")
_LOCK_NB :: c.int(4)
@(private = "file")
_LOCK_RETRIES :: 16

when ODIN_OS == .Darwin {
	foreign import _lock_libc "system:System.framework"
} else {
	foreign import _lock_libc "system:c"
}
@(default_calling_convention = "c")
foreign _lock_libc {
	@(link_name = "flock")
	_sys_flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

@(private)
_Lock :: struct {
	fd:  posix.FD,
	dev: u64,
	ino: u64,
}

@(private = "file")
_lock_path :: proc(buf: []u8, path: string) -> (cstring, bool) {
	suffix :: ".lock"
	if len(path) + len(suffix) + 1 > len(buf) do return "", false
	copy(buf, path)
	copy(buf[len(path):], suffix)
	buf[len(path) + len(suffix)] = 0
	return cstring(raw_data(buf)), true
}

@(private = "file")
_flock_nb :: proc(fd: posix.FD) -> bool {
	for {
		if _sys_flock(fd, _LOCK_EX | _LOCK_NB) == 0 do return true
		if posix.errno() != .EINTR do return false
	}
}

@(private = "file")
_lock_open_one :: proc(lpath: cstring, path: string) -> (fd: posix.FD, st: posix.stat_t, retry: bool, err: Error) {
	fd = posix.open(lpath, {.RDWR, .CREAT, .CLOEXEC} | open_nofollow(), {.IRUSR, .IWUSR})
	if fd < 0 {
		e := posix.errno()
		if e == .EINTR do return -1, {}, true, {}
		if e == .ELOOP || e == .EISDIR do return -1, {}, false, {kind = .Unsafe_Path, reason = fmt.tprintf("cannot use %s.lock", path)}
		return -1, {}, false, {kind = .Start_Failed, reason = fmt.tprintf("cannot lock %s", path)}
	}
	if posix.fstat(fd, &st) != .OK {
		posix.close(fd)
		return -1, {}, false, {kind = .Start_Failed, reason = fmt.tprintf("cannot lock %s", path)}
	}
	if !posix.S_ISREG(st.st_mode) || st.st_uid != posix.getuid() || group_other_access(st.st_mode) {
		posix.close(fd)
		return -1, {}, false, {kind = .Unsafe_Path, reason = fmt.tprintf("cannot use %s.lock", path)}
	}
	return fd, st, false, {}
}

// _lock_acquire takes a non-blocking exclusive flock on <path>.lock and
// verifies the path still refers to the locked inode before returning.
@(private)
_lock_acquire :: proc(path: string) -> (lk: _Lock, err: Error) {
	lk = {fd = -1}
	lbuf: [_SUN_PATH + 16]u8
	lpath, ok := _lock_path(lbuf[:], path)
	if !ok do return lk, {kind = .Unsafe_Path, reason = fmt.tprintf("cannot use %s", path)}
	for _ in 0 ..< _LOCK_RETRIES {
		fd, st, retry, oerr := _lock_open_one(lpath, path)
		if retry do continue
		if oerr.kind != .None do return lk, oerr
		if !_flock_nb(fd) {
			e := posix.errno()
			posix.close(fd)
			if e == .EWOULDBLOCK || e == .EAGAIN do return lk, {kind = .Already_Running, reason = fmt.tprintf("another server listens at %s", path)}
			return lk, {kind = .Start_Failed, reason = fmt.tprintf("cannot lock %s", path)}
		}
		cur: posix.stat_t
		if posix.lstat(lpath, &cur) == .OK && cur.st_dev == st.st_dev && cur.st_ino == st.st_ino {
			return {fd = fd, dev = u64(st.st_dev), ino = u64(st.st_ino)}, {}
		}
		posix.close(fd)
	}
	return lk, {kind = .Already_Running, reason = fmt.tprintf("another server listens at %s", path)}
}

// _lock_release unlinks <path>.lock while still holding the lock (only if the
// inode is still ours), then closes the fd to release the flock.
@(private)
_lock_release :: proc(lk: ^_Lock, path: string) {
	if lk.fd < 0 do return
	lbuf: [_SUN_PATH + 16]u8
	if lpath, ok := _lock_path(lbuf[:], path); ok {
		st: posix.stat_t
		if posix.lstat(lpath, &st) == .OK && u64(st.st_dev) == lk.dev && u64(st.st_ino) == lk.ino {
			posix.unlink(lpath)
		}
	}
	posix.close(lk.fd)
	lk^ = {fd = -1}
}
