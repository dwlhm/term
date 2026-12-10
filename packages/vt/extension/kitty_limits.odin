package terminal_extension

// Resource and path guards for the Kitty graphics protocol.
//
// The PTY byte stream is untrusted input: every dimension, size and path that
// arrives through an APC sequence must be validated before it is allowed to
// allocate memory, touch the file system, or reach the GPU backend.

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Protocol-independent storage bounds. A single image may not exceed
// KITTY_MAX_PIXELS, and all images (plus their animation frames) together may
// not exceed KITTY_MAX_TOTAL_PIXEL_BYTES.
KITTY_MAX_DIMENSION        :: 8192
KITTY_MAX_PIXELS           :: 16 * 1024 * 1024
KITTY_MAX_TOTAL_PIXEL_BYTES :: 128 * 1024 * 1024
KITTY_MAX_PAYLOAD_BYTES    :: 64 * 1024 * 1024
KITTY_MAX_FILE_BYTES       :: 64 * 1024 * 1024
KITTY_MAX_ANIM_FRAMES      :: 256
KITTY_MAX_PARENT_DEPTH     :: 8 // spec: "implementation must allow a chain of length at least 8" (kitty/graphics.c:83)

// Kitty_Error_Code is the wire-level error vocabulary of the protocol. Every
// failed load has an answer, as in kitty: its parser drops only a malformed
// control block, which Term's never rejects.
Kitty_Error_Code :: enum {
	None,
	Invalid_Request, // EINVAL: declared geometry zero or over the limits; a bad o=z stream
	Out_Of_Memory,   // ENOMEM: a decoded (PNG, JPEG...) image over the limits
	Out_Of_Space,    // ENOSPC
	Unsupported,     // EUNSUPPORTED
	Bad_File,        // EBADF: any failed or short read of a file medium (t=f/t/s), always the same answer
	No_Data,         // ENODATA: a direct (t=d) raw payload shorter than s*v*bytes
	Bad_Png,         // EBADPNG: compressed image data (PNG, JPEG...) that does not decode
	Not_Found,       // ENOENT: put/animation command refers to a non-existent image id/number
	No_Parent,       // ENOPARENT: relative placement refers to a missing parent image or placement
	Cycle,           // ECYCLE: relative placement would create a cycle
	Too_Deep,        // ETOODEEP: relative placement chain exceeds KITTY_MAX_PARENT_DEPTH
}

kitty_error_name :: proc(code: Kitty_Error_Code) -> string {
	switch code {
	case .Invalid_Request: return "EINVAL"
	case .Out_Of_Memory:   return "ENOMEM"
	case .Out_Of_Space:    return "ENOSPC"
	case .Unsupported:     return "EUNSUPPORTED"
	case .Bad_File:        return "EBADF"
	case .No_Data:         return "ENODATA"
	case .Bad_Png:         return "EBADPNG"
	case .Not_Found:       return "ENOENT"
	case .No_Parent:       return "ENOPARENT"
	case .Cycle:           return "ECYCLE"
	case .Too_Deep:        return "ETOODEEP"
	case .None:            return ""
	}
	return ""
}

// kitty_dims_valid rejects zero, negative, oversized and overflowing image
// geometries before any pixel buffer is allocated for them.
kitty_dims_valid :: proc(w, h: int) -> bool {
	if w <= 0 || h <= 0 do return false
	if w > KITTY_MAX_DIMENSION || h > KITTY_MAX_DIMENSION do return false
	return w * h <= KITTY_MAX_PIXELS
}

// kitty_dims_error answers geometry that kitty_dims_valid rejects, as kitty
// does (graphics.c): declared raw geometry is EINVAL ("Zero width/height not
// allowed", "Image too large"), the size a decoded image reports is ENOMEM
// (png-reader.c: "PNG image is too large"). .None when the geometry is valid.
kitty_dims_error :: proc(w, h: int, decoded: bool) -> Kitty_Error_Code {
	if kitty_dims_valid(w, h) do return .None
	return .Out_Of_Memory if decoded else .Invalid_Request
}

// _kitty_temp_dir returns the platform temporary directory without a trailing
// separator. Allocated from the temp allocator: valid for the current scope.
_kitty_temp_dir :: proc() -> string {
	dir, found := os.lookup_env("TMPDIR", context.temp_allocator)
	if !found || len(dir) == 0 do return "/tmp"
	for len(dir) > 1 && dir[len(dir) - 1] == '/' {
		dir = dir[:len(dir) - 1]
	}
	return dir
}

_kitty_path_is_relative :: proc(path: string) -> bool {
	if len(path) == 0 do return true
	if path[0] != '/' do return true
	return strings.contains(path, "/../") || strings.has_suffix(path, "/..")
}

// kitty_path_in_temp_dir reports whether path names a direct child of the
// temporary directory. Kitty only ever hands out doomed files from there, so a
// path outside it must never be deleted on behalf of the guest program.
kitty_path_in_temp_dir :: proc(path: string) -> bool {
	if _kitty_path_is_relative(path) do return false
	base := _kitty_temp_dir()
	if !strings.has_prefix(path, base) do return false
	rest := path[len(base):]
	if len(rest) > 0 && rest[0] == '/' do rest = rest[1:]
	if len(rest) == 0 do return false
	return !strings.contains(rest, "/")
}

// _kitty_path_is_readable_file accepts any absolute regular-file path that the
// guest program is entitled to read. Device nodes, FIFOs, sockets and
// directories are rejected so a hostile stream cannot block or exhaust us.
_kitty_path_is_plain_absolute :: proc(path: string) -> bool {
	if _kitty_path_is_relative(path) do return false
	if strings.contains_rune(path, 0) do return false
	return true
}

// _kitty_bounded_allocator caps a single decode pass (zlib inflate) so a
// compression bomb cannot expand past KITTY_MAX_PAYLOAD_BYTES.
_Kitty_Bounded_Allocator :: struct {
	parent: runtime.Allocator,
	used:   int,
	limit:  int,
}

_kitty_bounded_allocator_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, align: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	st := (^_Kitty_Bounded_Allocator)(allocator_data)
	if st == nil do return nil, .Invalid_Argument

	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if size < 0 || st.used + size > st.limit do return nil, .Out_Of_Memory
		mem, err := st.parent.procedure(st.parent.data, mode, size, align, old_memory, old_size, loc)
		if err == nil do st.used += len(mem)
		return mem, err
	case .Free:
		if old_memory != nil && old_size > 0 do st.used = max(0, st.used - old_size)
		return st.parent.procedure(st.parent.data, mode, size, align, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		delta := size - old_size
		if size < 0 || (delta > 0 && st.used + delta > st.limit) do return nil, .Out_Of_Memory
		mem, err := st.parent.procedure(st.parent.data, mode, size, align, old_memory, old_size, loc)
		if err == nil do st.used += delta
		return mem, err
	case .Query_Features, .Query_Info:
		return st.parent.procedure(st.parent.data, mode, size, align, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

_kitty_make_bounded_allocator :: proc(st: ^_Kitty_Bounded_Allocator, parent: runtime.Allocator, limit: int) -> runtime.Allocator {
	st.parent = parent
	st.used = 0
	st.limit = limit
	return runtime.Allocator{procedure = _kitty_bounded_allocator_proc, data = rawptr(st)}
}

// _kitty_read_regular_file reads a file a guest program named (media f, t).
// The path is checked before it is opened (spec: opening alone can have side
// effects; a FIFO would block the parser in open), following symlinks as the
// spec requires; the open never blocks or takes a controlling tty, and the
// descriptor is checked again in case the path changed in between.
_kitty_read_regular_file :: proc(path: string, allocator: runtime.Allocator, offset := 0, req_size := 0) -> (data: []u8, ok: bool) {
	if !_kitty_path_is_plain_absolute(path) do return nil, false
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
	if to_read <= 0 || to_read > KITTY_MAX_FILE_BYTES do return nil, false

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
