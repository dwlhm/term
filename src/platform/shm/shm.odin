package platform_shm

// Read-only pixel handoff between local processes by fd (the session core to
// its viewers, D10). The object is anonymous: its random name is unlinked
// before shm_create returns, so only fd holders can reach it; the creator's
// mapping and writable fd are gone too, so nobody can write it.

import "base:intrinsics"
import "core:crypto"
import "core:fmt"
import "core:sys/posix"

MAX_BYTES :: 256 << 20 // larger than any image a core keeps

// shm_create returns a read-only fd of a new anonymous object holding data;
// the caller closes it (after passing it on). The only writable fd is closed
// before returning, so an fd handed out, or kept and handed out again, can
// neither be written nor resized by its holders. ok = false: data is empty or
// too big, or the system refused.
shm_create :: proc(data: []u8) -> (fd: posix.FD, ok: bool) {
	if len(data) == 0 || len(data) > MAX_BYTES do return -1, false
	name, rw := _open_anonymous()
	if rw < 0 do return -1, false
	defer {
		posix.shm_unlink(name)
		posix.close(rw)
	}
	if posix.ftruncate(rw, posix.off_t(len(data))) != .OK do return -1, false
	ptr := posix.mmap(nil, uint(len(data)), {.READ, .WRITE}, {.SHARED}, rw, 0)
	if ptr == posix.MAP_FAILED do return -1, false
	copy(([^]u8)(ptr)[:len(data)], data)
	posix.munmap(ptr, uint(len(data)))
	fd = _shm_open(name, {}, {})
	return fd, fd >= 0
}

// shm_map_read maps size bytes of fd read-only. The object must hold at
// least size bytes (the system may round it up to a page, never more), or
// touching the mapping would fault. The caller keeps fd and munmaps.
shm_map_read :: proc(fd: posix.FD, size: int) -> (bytes: []u8, ok: bool) {
	if size <= 0 || size > MAX_BYTES do return nil, false
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) && !_is_shm(st) do return nil, false
	page := int(posix.sysconf(._PAGESIZE))
	if int(st.st_size) < size || int(st.st_size) >= size + max(page, 4096) do return nil, false
	ptr := posix.mmap(nil, uint(size), {.READ}, {.SHARED}, fd, 0)
	if ptr == posix.MAP_FAILED do return nil, false
	return ([^]u8)(ptr)[:size], true
}

// _open_anonymous creates a shm object under a random name (O_EXCL: never
// one somebody else made); the caller unlinks the name. Darwin allows 31
// characters, so the name carries 96 random bits.
@(private = "file")
_open_anonymous :: proc() -> (name: cstring, fd: posix.FD) {
	for _ in 0 ..< 4 {
		r: [2]u64
		crypto.rand_bytes(([^]u8)(&r)[:size_of(r)])
		name = fmt.ctprintf("/tpx%016x%08x", r[0], u32(r[1])) // 96 bits: 28 characters
		fd = _shm_open(name, {.RDWR, .CREAT, .EXCL}, {.IRUSR, .IWUSR})
		if fd >= 0 do return
		if posix.errno() != .EEXIST do return
	}
	return name, -1
}

// _shm_open: shm_open with mode as the platform takes it. On Darwin it is a
// C vararg, so the mode goes as an int; elsewhere it is a mode_t
// (core:sys/posix sys_mman.odin declares both).
@(private = "file")
_shm_open :: proc(name: cstring, flags: posix.O_Flags, mode: posix.mode_t) -> posix.FD {
	when ODIN_OS == .Darwin {
		return posix.shm_open(name, flags, u32(transmute(intrinsics.type_bit_set_underlying_type(posix.mode_t))mode)) // a C int
	} else {
		return posix.shm_open(name, flags, mode)
	}
}

// _is_shm: Darwin reports a shm object as neither a regular file nor a
// FIFO; what matters is that it is no device, socket, directory or link.
@(private = "file")
_is_shm :: proc(st: posix.stat_t) -> bool {
	return !posix.S_ISDIR(st.st_mode) && !posix.S_ISCHR(st.st_mode) && !posix.S_ISBLK(st.st_mode) &&
		!posix.S_ISSOCK(st.st_mode) && !posix.S_ISLNK(st.st_mode) && !posix.S_ISFIFO(st.st_mode)
}
