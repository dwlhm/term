package terminal_extension

// Resource and path guards for the Kitty graphics protocol.
//
// The PTY byte stream is untrusted input: every dimension, size and path that
// arrives through an APC sequence must be validated before it is allowed to
// allocate memory, touch the file system, or reach the GPU backend.

import "base:runtime"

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

