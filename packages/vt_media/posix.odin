package vt_media

// The POSIX Media_Loader for packages/vt: how a Kitty transfer by file (t=f),
// temporary file (t=t) or shared memory (t=s) reaches its bytes, and every
// check that keeps a hostile PTY stream from reaching what it must not
// (core spec, Media_Loader). The engine itself touches no file system.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

import extension "../vt/extension"

// loader is the POSIX Media_Loader; it keeps no state of its own.
loader :: proc() -> extension.Media_Loader {
	return {load = _load}
}

@(private = "file")
_load :: proc(user: rawptr, req: extension.Media_Request, allocator: runtime.Allocator) -> (data: []u8, ok: bool) {
	switch req.kind {
	case .File:      return _load_file(req, false, allocator)
	case .Temp_File: return _load_file(req, true, allocator)
	case .Shm:       return _load_shm(req, allocator)
	}
	return nil, false
}

// TEMP_FILE_MARKER: the Kitty spec (medium t) deletes a temporary file only
// when its path names tty-graphics-protocol and it lives in a temporary
// directory: a guest program must never be able to make the terminal unlink
// an arbitrary user file.
TEMP_FILE_MARKER :: "tty-graphics-protocol"

@(private = "file")
_load_file :: proc(req: extension.Media_Request, is_temp: bool, allocator: runtime.Allocator) -> (data: []u8, ok: bool) {
	// Spec (medium t): delete only a file in a temporary directory whose path
	// names tty-graphics-protocol; anything else is read and left alone.
	delete_after := is_temp && path_in_temp_dir(req.name) && strings.contains(req.name, TEMP_FILE_MARKER)
	defer if delete_after do os.remove(req.name)
	return read_regular_file(req.name, allocator, req.offset, req.size, req.limit)
}

// shm_name_allowed: a transfer into an image bound to a surface may only name
// an object this user's app created for this session:
// /term-shm-<uid>-<session id>-<name>, with no further slash.
shm_name_allowed :: proc(name: string, session_id: u32) -> bool {
	prefix := fmt.tprintf("/term-shm-%d-%d-", posix.getuid(), session_id)
	if !strings.has_prefix(name, prefix) || len(name) == len(prefix) do return false
	return !strings.contains_rune(name[len(prefix):], '/')
}

// _load_shm maps a POSIX shared memory object of this user, copies the
// requested bytes and unlinks it. Every failure answers false, which the
// engine reports as kitty's one file error (EBADF).
@(private = "file")
_load_shm :: proc(req: extension.Media_Request, allocator: runtime.Allocator) -> (data: []u8, ok: bool) {
	if len(req.name) == 0 do return nil, false
	if req.bound && !shm_name_allowed(req.name, req.session_id) do return nil, false

	c_name := strings.clone_to_cstring(req.name, context.temp_allocator)
	fd := posix.shm_open(c_name, posix.O_Flags{}, {})
	if fd < 0 do return nil, false
	defer posix.close(fd)

	// Only an object of this user is read and unlinked: the stream must not
	// make the terminal remove another user's shared memory.
	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK || info.st_uid != posix.getuid() do return nil, false
	defer posix.shm_unlink(c_name)

	// Clamp the mapping to the real object size and to the payload ceiling: a
	// size larger than the object would otherwise SIGBUS on first touch.
	real_size := int(info.st_size)
	if real_size <= 0 || real_size > req.limit || req.offset < 0 || req.offset >= real_size do return nil, false
	if req.discard do return nil, true
	available := real_size - req.offset
	want := available if req.size <= 0 else min(req.size, available)
	map_len := req.offset + want

	ptr := posix.mmap(nil, uint(map_len), posix.Prot_Flags{.READ}, posix.Map_Flags{.SHARED}, fd, 0)
	if uintptr(ptr) == ~uintptr(0) do return nil, false
	defer posix.munmap(ptr, uint(map_len))

	out := make([]u8, want, allocator)
	copy(out, ([^]u8)(ptr)[req.offset:map_len])
	return out, true
}

// temp_dir returns the platform temporary directory without a trailing
// separator. Allocated from the temp allocator: valid for the current scope.
temp_dir :: proc() -> string {
	dir, found := os.lookup_env("TMPDIR", context.temp_allocator)
	if !found || len(dir) == 0 do return "/tmp"
	for len(dir) > 1 && dir[len(dir) - 1] == '/' {
		dir = dir[:len(dir) - 1]
	}
	return dir
}

@(private = "file")
_path_is_relative :: proc(path: string) -> bool {
	if len(path) == 0 do return true
	if path[0] != '/' do return true
	return strings.contains(path, "/../") || strings.has_suffix(path, "/..")
}

// path_in_temp_dir reports whether path names a direct child of the
// temporary directory. Kitty only ever hands out doomed files from there, so a
// path outside it must never be deleted on behalf of the guest program.
path_in_temp_dir :: proc(path: string) -> bool {
	if _path_is_relative(path) do return false
	base := temp_dir()
	if !strings.has_prefix(path, base) do return false
	rest := path[len(base):]
	if len(rest) > 0 && rest[0] == '/' do rest = rest[1:]
	if len(rest) == 0 do return false
	return !strings.contains(rest, "/")
}

// _path_is_plain_absolute accepts any absolute path without a NUL that the
// guest program is entitled to name; read_regular_file checks the rest.
@(private = "file")
_path_is_plain_absolute :: proc(path: string) -> bool {
	if _path_is_relative(path) do return false
	if strings.contains_rune(path, 0) do return false
	return true
}

// read_regular_file reads a file a guest program named (media f, t).
// The path is checked before it is opened (spec: opening alone can have side
// effects; a FIFO would block the parser in open), following symlinks as the
// spec requires; the open never blocks or takes a controlling tty, and the
// descriptor is checked again in case the path changed in between. Device
// nodes, FIFOs, sockets and directories are refused so a hostile stream
// cannot block or exhaust the terminal; more than limit bytes is refused.
read_regular_file :: proc(path: string, allocator: runtime.Allocator, offset := 0, req_size := 0, limit := 0) -> (data: []u8, ok: bool) {
	if !_path_is_plain_absolute(path) do return nil, false
	cpath := strings.clone_to_cstring(path, context.temp_allocator)

	before: posix.stat_t
	if posix.stat(cpath, &before) != .OK || !posix.S_ISREG(before.st_mode) do return nil, false

	fd := posix.open(cpath, {.NONBLOCK, .NOCTTY, .CLOEXEC})
	if fd < 0 do return nil, false
	defer posix.close(fd)

	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK || !posix.S_ISREG(info.st_mode) do return nil, false
	if info.st_dev != before.st_dev || info.st_ino != before.st_ino do return nil, false
	file_size := int(info.st_size)
	if file_size <= 0 || offset < 0 || offset >= file_size do return nil, false

	available := file_size - offset
	to_read := available
	if req_size > 0 && req_size < to_read do to_read = req_size
	if to_read <= 0 || (limit > 0 && to_read > limit) do return nil, false

	buf := make([]u8, to_read, allocator)
	got := 0
	for got < to_read {
		n := posix.pread(fd, raw_data(buf[got:]), uint(to_read - got), posix.off_t(offset + got))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do break
		got += int(n)
	}
	if got != to_read {
		delete(buf, allocator)
		return nil, false
	}
	return buf, true
}
