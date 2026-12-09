package terminal_extension

import "base:runtime"
import "core:bytes"
import "core:c"
import "core:fmt"
import "core:compress/zlib"
import "core:image"
import "core:image/png"
import "core:os"
import "core:strings"
import "core:sys/posix"
import stbi "vendor:stb/image"

// _kitty_decompress_zlib inflates zlib or raw deflate compressed streams into
// a freshly allocated buffer; ok is false when the stream does not inflate
// (an empty one included), which kitty answers EINVAL (graphics.c
// inflate_zlib: "Failed to inflate image data").
_kitty_decompress_zlib :: proc(data: []u8, allocator: runtime.Allocator) -> (res: []u8, ok: bool) {
	if len(data) == 0 do return nil, false
	// Inflate through a bounded allocator so a compression bomb aborts at the
	// payload ceiling instead of expanding without limit.
	limiter: _Kitty_Bounded_Allocator
	bounded := _kitty_make_bounded_allocator(&limiter, allocator, KITTY_MAX_PAYLOAD_BYTES)

	buf: bytes.Buffer
	bytes.buffer_init_allocator(&buf, 0, len(data) * 4, bounded)
	defer bytes.buffer_destroy(&buf)

	err := zlib.inflate(input = data, buf = &buf)
	if err != nil {
		bytes.buffer_reset(&buf)
		err_raw := zlib.inflate(input = data, buf = &buf, raw = true)
		if err_raw != nil do return nil, false
	}
	if bytes.buffer_length(&buf) > KITTY_MAX_PAYLOAD_BYTES do return nil, false
	res = make([]u8, bytes.buffer_length(&buf), allocator)
	copy(res, bytes.buffer_to_bytes(&buf))
	return res, true
}

// _kitty_format_bytes_per_pixel validates the f= format key (spec: 8, 16, 24, 32, 100;
// 0 defaults to 32 as in kitty graphics.c:942). Returns bpp=0 for PNG (100).
_kitty_format_bytes_per_pixel :: proc(format: int) -> (bpp: int, ok: bool) {
	switch format {
	case 8:     return 1, true
	case 16:    return 2, true
	case 24:    return 3, true
	case 0, 32: return 4, true
	case 100:   return 0, true
	}
	return 0, false
}

// _convert_rgb_to_rgba converts 24-bit RGB pixel buffer to 32-bit RGBA (alpha = 255).
_convert_rgb_to_rgba :: proc(src: []u8, w, h: int, allocator: runtime.Allocator) -> []u8 {
	total_pixels := w * h
	if total_pixels <= 0 do return nil
	dst := make([]u8, total_pixels * 4, allocator)
	px_count := min(total_pixels, len(src) / 3)
	for i in 0..<px_count {
		dst[i * 4 + 0] = src[i * 3 + 0]
		dst[i * 4 + 1] = src[i * 3 + 1]
		dst[i * 4 + 2] = src[i * 3 + 2]
		dst[i * 4 + 3] = 255
	}
	return dst
}

// _convert_indexed_to_rgba expands f=8 (1 byte/px, opaque) or f=16 (2 bytes/px, index+alpha)
// into 32-bit RGBA using the terminal's current palette and theme colors.
_convert_indexed_to_rgba :: proc(src: []u8, w, h, bpp: int, colors: ^Osc_Color_Config, allocator: runtime.Allocator) -> []u8 {
	total_pixels := w * h
	if total_pixels <= 0 || (bpp != 1 && bpp != 2) do return nil
	dst := make([]u8, total_pixels * 4, allocator)
	px_count := min(total_pixels, len(src) / bpp)
	for i in 0..<px_count {
		idx := src[i * bpp]
		rgb := osc_color_indexed_rgb(colors, idx)
		dst[i * 4 + 0] = rgb[0]
		dst[i * 4 + 1] = rgb[1]
		dst[i * 4 + 2] = rgb[2]
		dst[i * 4 + 3] = 255 if bpp == 1 else src[i * bpp + 1]
	}
	return dst
}

// _kitty_strip_apple_chunks strips Apple-proprietary chunks (e.g. iDOT, CgBI) from PNG byte streams
// to prevent decoder rejections on macOS screenshots.
_kitty_strip_apple_chunks :: proc(data: []u8, allocator: runtime.Allocator) -> []u8 {
	if len(data) < 8 || string(data[:8]) != "\x89PNG\r\n\x1a\n" do return data
	has_apple := false
	offset := 8
	for offset + 8 <= len(data) {
		len_chunk := int(data[offset])<<24 | int(data[offset+1])<<16 | int(data[offset+2])<<8 | int(data[offset+3])
		if offset + 8 + len_chunk + 4 > len(data) do break
		type_chunk := string(data[offset+4:offset+8])
		if type_chunk == "iDOT" || type_chunk == "CgBI" {
			has_apple = true
			break
		}
		offset += 8 + len_chunk + 4
		if type_chunk == "IEND" do break
	}
	if !has_apple do return data

	filtered := make([dynamic]u8, 0, len(data), allocator)
	append(&filtered, ..data[:8])
	offset = 8
	for offset + 8 <= len(data) {
		len_chunk := int(data[offset])<<24 | int(data[offset+1])<<16 | int(data[offset+2])<<8 | int(data[offset+3])
		total_len := 8 + len_chunk + 4
		if offset + total_len > len(data) do break
		type_chunk := string(data[offset+4:offset+8])
		if type_chunk != "iDOT" && type_chunk != "CgBI" {
			append(&filtered, ..data[offset : offset + total_len])
		}
		offset += total_len
		if type_chunk == "IEND" do break
	}
	return filtered[:]
}

// _kitty_load_png decodes PNG bytes safely handling Apple screenshots.
_kitty_load_png :: proc(data: []u8, allocator: runtime.Allocator) -> (^image.Image, image.Error) {
	clean_data := _kitty_strip_apple_chunks(data, allocator)
	defer if len(clean_data) > 0 && len(clean_data) != len(data) do delete(clean_data, allocator)
	img, err := png.load_from_bytes(clean_data, image.Options{.alpha_add_if_missing}, allocator)
	if err != nil && img != nil {
		// The loader hands back its half-built image with the error.
		image.destroy(img, allocator)
		img = nil
	}
	return img, err
}

// _kitty_short_data_error answers raw data shorter than s*v*bytes as kitty
// does (graphics.c process_image_data, ABRT_INSUFFICIENT_DATA): ENODATA for
// a direct transfer, and for a file medium (is_file_transmission: t=f, t, s)
// the one file error, so a reply never tells the size of a file the client
// could not read itself (spec: "smaller than the client claimed").
_kitty_short_data_error :: proc(state: ^Kitty_Extension) -> Kitty_Error_Code {
	switch state.current_medium {
	case 'f', 't', 's': return .Bad_File
	}
	return .No_Data
}

// _kitty_load_image_from_bytes decodes PNG, JPEG, or raw RGB/RGBA buffers with auto-detection.
// pixels is non-nil exactly when err is .None: err says why nothing was
// decoded, so the finish step answers that reason (kitty_dims_error).
// data is what the medium delivered (the payload, the file or the shm
// object): o=z inflates it here, for every medium, before it is interpreted
// (spec: "decompress before interpreting the pixel data").
_kitty_load_image_from_bytes :: proc(state: ^Kitty_Extension, data: []u8) -> (pixels: []u8, width, height: int, err: Kitty_Error_Code) {
	if state == nil do return nil, 0, 0, .Invalid_Request

	data := data
	compressed := state.current_compression == 'z'
	if compressed {
		inflated, ok := _kitty_decompress_zlib(data, state.allocator)
		if !ok do return nil, 0, 0, .Invalid_Request
		data = inflated
	}
	defer if compressed do delete(data, state.allocator)

	bpp, fmt_ok := _kitty_format_bytes_per_pixel(state.current_format)
	if !fmt_ok do return nil, 0, 0, .Invalid_Request

	// Check if data is a compressed image format (PNG, JPEG, WebP, BMP, GIF via magic bytes or f=100).
	// Explicit raw formats (f=8, f=16, f=24) are never magic-byte auto-detected.
	is_compressed := (state.current_format == 100) ||
		((state.current_format == 32 || state.current_format == 0) && (
			(len(data) >= 8 && string(data[:8]) == "\x89PNG\r\n\x1a\n") ||
			(len(data) >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF) ||
			(len(data) >= 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP") ||
			(len(data) >= 2 && data[0] == 'B' && data[1] == 'M')))

	if is_compressed {
		// The size is in the header: refuse an image over the limits before
		// decoding it at all, as kitty does (png-reader.c checks it right
		// after png_read_info, before inflating).
		w_c, h_c, comp_c: c.int
		if stbi.info_from_memory(raw_data(data), c.int(len(data)), &w_c, &h_c, &comp_c) != 0 {
			if e := kitty_dims_error(int(w_c), int(h_c), decoded = true); e != .None do return nil, 0, 0, e
		}
		// Use stb_image to decode all formats, including progressive JPEGs and all PNG variants
		stb_pixels := stbi.load_from_memory(raw_data(data), c.int(len(data)), &w_c, &h_c, &comp_c, 4)
		if stb_pixels != nil {
			defer stbi.image_free(stb_pixels)
			w := int(w_c)
			h := int(h_c)
			if e := kitty_dims_error(w, h, decoded = true); e != .None do return nil, 0, 0, e
			total_bytes := w * h * 4
			px := make([]u8, total_bytes, state.allocator)
			copy(px, ([^]u8)(stb_pixels)[:total_bytes])
			return px, w, h, .None
		}

		// Fallback to core:image/png if stb_image failed on apple png chunks
		img, img_err := _kitty_load_png(data, state.allocator)
		if img_err == nil && img != nil {
			defer image.destroy(img, state.allocator)
			if e := kitty_dims_error(img.width, img.height, decoded = true); e != .None do return nil, 0, 0, e
			px := make([]u8, len(img.pixels.buf), state.allocator)
			copy(px, img.pixels.buf[:])
			return px, img.width, img.height, .None
		}
		// png-reader.c read_png_error_handler: whatever libpng rejects.
		return nil, 0, 0, .Bad_Png
	}

	w := state.current_width
	h := state.current_height
	// Raw transfers declare their geometry up front: reject implausible sizes
	// before allocating, then refuse data that does not fill w*h, as kitty
	// does, so a stored image is always whole (and a surface bound to the
	// image keeps its last whole frame). Inflated data must be exactly the
	// size (inflate_zlib: "Image data size post inflation does not match
	// expected size", and a longer stream does not end in the buffer).
	if e := kitty_dims_error(w, h, decoded = false); e != .None do return nil, 0, 0, e
	required := w * h * bpp
	if compressed && len(data) != required do return nil, 0, 0, .Invalid_Request
	if len(data) < required do return nil, 0, 0, _kitty_short_data_error(state)

	switch state.current_format {
	case 8, 16:
		return _convert_indexed_to_rgba(data[:required], w, h, bpp, state.colors, state.allocator), w, h, .None
	case 24:
		return _convert_rgb_to_rgba(data[:required], w, h, state.allocator), w, h, .None
	}

	dst := make([]u8, required, state.allocator)
	copy(dst, data[:required])
	return dst, w, h, .None
}

// _kitty_load_file reads an image from disk (regular file 'f' or temp file 't').
// A temp file is deleted afterwards, but only when it really lives in the
// temporary directory: a guest program must never be able to make the terminal
// unlink an arbitrary user file.
KITTY_TEMP_FILE_MARKER :: "tty-graphics-protocol"

_kitty_load_file :: proc(state: ^Kitty_Extension, file_path: string, is_temp: bool) -> (pixels: []u8, width, height: int, err: Kitty_Error_Code) {
	if state == nil do return nil, 0, 0, .Invalid_Request
	// Spec (medium t): delete only a file in a temporary directory whose path
	// names tty-graphics-protocol; anything else is read and left alone.
	delete_after := is_temp && kitty_path_in_temp_dir(file_path) && strings.contains(file_path, KITTY_TEMP_FILE_MARKER)
	defer if delete_after do os.remove(file_path)

	data, ok := _kitty_read_regular_file(file_path, state.allocator, state.current_file_offset, state.current_shm_size)
	if !ok {
		// One answer for every failure (spec): which check failed is not told.
		return nil, 0, 0, .Bad_File
	}
	defer delete(data, state.allocator)

	return _kitty_load_image_from_bytes(state, data)
}

// kitty_shm_name_allowed: a transfer into an image bound to a surface may only
// name an object this user's app created for this session:
// /term-shm-<uid>-<session id>-<name>, with no further slash.
kitty_shm_name_allowed :: proc(name: string, session_id: u32) -> bool {
	prefix := fmt.tprintf("/term-shm-%d-%d-", posix.getuid(), session_id)
	if !strings.has_prefix(name, prefix) || len(name) == len(prefix) do return false
	return !strings.contains_rune(name[len(prefix):], '/')
}

// _kitty_load_shm maps a POSIX shared memory object, reads pixel data, and unlinks it.
// Every failure to read the object, a short one included, answers the one
// file error EBADF, as kitty's load_image_data_from_file and read_img_file
// do (FAIL_IMAGE_FILE / FABRT); a name refused for a bound image is the
// refused path (is_ok_to_read_image_path) and answers the same.
_kitty_load_shm :: proc(state: ^Kitty_Extension, shm_name: string) -> (pixels: []u8, width, height: int, err: Kitty_Error_Code) {
	if state == nil do return nil, 0, 0, .Invalid_Request
	if len(shm_name) == 0 do return nil, 0, 0, .Bad_File

	if kitty_is_pinned(state, state.current_id) && !kitty_shm_name_allowed(shm_name, state.session_id) do return nil, 0, 0, .Bad_File

	c_name := strings.clone_to_cstring(shm_name, context.temp_allocator)
	fd := posix.shm_open(c_name, posix.O_Flags{}, {})
	if fd < 0 do return nil, 0, 0, .Bad_File
	defer posix.close(fd)

	// Only an object of this user is read and unlinked: the stream must not
	// make the terminal remove another user's shared memory.
	info: posix.stat_t
	if posix.fstat(fd, &info) != .OK || info.st_uid != posix.getuid() do return nil, 0, 0, .Bad_File
	defer posix.shm_unlink(c_name)

	// Clamp the mapping to the real object size and to the payload ceiling: an
	// S= value larger than the object would otherwise SIGBUS on first touch.
	real_size := int(info.st_size)
	offset := state.current_file_offset
	if real_size <= 0 || real_size > KITTY_MAX_PAYLOAD_BYTES || offset < 0 || offset >= real_size do return nil, 0, 0, .Bad_File
	available := real_size - offset

	w := state.current_width
	h := state.current_height
	bytes_per_px, fmt_ok := _kitty_format_bytes_per_pixel(state.current_format)
	if !fmt_ok do return nil, 0, 0, .Invalid_Request
	// Data that is decoded further (o=z, PNG) is read whole, as kitty does
	// (max_to_read = MAX_DATA_SZ); raw data needs only its declared size.
	whole := state.current_compression == 'z' || state.current_format == 100
	// Without S the size comes from the declared geometry: refuse it (and an
	// overflowing w*h) before it is used, as a direct transfer would.
	if state.current_shm_size <= 0 && !whole {
		if e := kitty_dims_error(w, h, decoded = false); e != .None do return nil, 0, 0, e
	}
	requested := available
	if state.current_shm_size > 0 do requested = state.current_shm_size
	else if !whole do requested = w * h * bytes_per_px
	// An object smaller than the data is short: the load answers EBADF.
	expected_bytes := min(requested, available)
	map_len := offset + expected_bytes

	ptr := posix.mmap(nil, uint(map_len), posix.Prot_Flags{.READ}, posix.Map_Flags{.SHARED}, fd, 0)
	if uintptr(ptr) == ~uintptr(0) do return nil, 0, 0, .Bad_File
	defer posix.munmap(ptr, uint(map_len))

	src := ([^]u8)(ptr)[offset:map_len]
	return _kitty_load_image_from_bytes(state, src)
}

// _kitty_parse_ctrl_params extracts control key-value pairs from a Kitty graphics control string.
_kitty_parse_ctrl_params :: proc(state: ^Kitty_Extension, ctrl_str: string) -> (action: u8, more: u8) {
	if state == nil do return 't', 0

	is_chunk_continuation := state.in_chunk_transmission || len(state.chunk_buf) > 0
	if !is_chunk_continuation {
		state.current_action = 't' // a missing: the spec's default, t
		state.current_id = 0
	}
	// Keys may come in any order, but c, r, s, v, X and Y mean different
	// things per action: read a= first.
	scan := ctrl_str
	for part in strings.split_iterator(&scan, ",") {
		if len(part) >= 3 && part[0] == 'a' && part[1] == '=' do state.current_action = part[2]
	}
	action = state.current_action
	more = 0

	it := ctrl_str
	for len(it) > 0 {
		part: string
		comma_idx := strings.index_byte(it, ',')
		if comma_idx >= 0 {
			part = it[:comma_idx]
			it = it[comma_idx + 1:]
		} else {
			part = it
			it = ""
		}
		eq_idx := strings.index_byte(part, '=')
		if eq_idx < 1 do continue
		k := part[0]
		v := part[eq_idx + 1:]
		switch k {
		case 'a':
			if len(v) > 0 {
				action = v[0]
				state.current_action = v[0]
			}
		case 'm': if len(v) > 0 do more = v[0] - '0'
		case 'o': if len(v) > 0 do state.current_compression = v[0]
		case 't': if len(v) > 0 do state.current_medium = v[0]
		case 'd': if len(v) > 0 do state.current_delete = v[0]
		case 'C':
			if state.current_action == 'c' do state.current_composition = u8(_parse_int_val(v))
			else do state.current_cursor_move = _parse_int_val(v)
		case 'U': state.current_virtual = _parse_int_val(v)
		case 'i': state.current_id = u32(_parse_int_val(v))
		case 'I': state.current_image_number = u32(_parse_int_val(v))
		case 'p': state.current_placement = u32(_parse_int_val(v))
		case 'q': state.current_quiet = _parse_int_val(v)
		case 'f': state.current_format = _parse_int_val(v)
		case 's':
			if state.current_action == 'a' do state.current_anim_state = _parse_int_val(v)
			else do state.current_width = _parse_int_val(v)
		case 'v':
			if state.current_action == 'a' do state.current_anim_loops = _parse_int_val(v)
			else do state.current_height = _parse_int_val(v)
		case 'c':
			switch state.current_action {
			case 'f', 'c': state.current_base_frame = _parse_int_val(v)
			case 'a': state.current_frame_num = _parse_int_val(v)
			case: state.current_cols = _parse_int_val(v)
			}
		case 'r':
			switch state.current_action {
			case 'f', 'c', 'd': state.current_frame_num = _parse_int_val(v)
			case 'a': state.current_edit_frame = _parse_int_val(v)
			case: state.current_rows = _parse_int_val(v)
			}
		case 'x': state.current_src_x = _parse_int_val(v)
		case 'y': state.current_src_y = _parse_int_val(v)
		case 'w': state.current_src_w = _parse_int_val(v)
		case 'h': state.current_src_h = _parse_int_val(v)
		case 'z':
			val := _parse_signed_val(v)
			state.current_z = val
			state.current_gap = val
		case 'X':
			if state.current_action == 'f' do state.current_composition = u8(_parse_int_val(v))
			else do state.current_offset_x = _parse_int_val(v)
		case 'Y':
			if state.current_action == 'f' do state.current_frame_bg = u32(_parse_int_val(v))
			else do state.current_offset_y = _parse_int_val(v)
		case 'S': state.current_shm_size = _parse_int_val(v)
		case 'O': state.current_file_offset = _parse_int_val(v)
		case 'P': state.current_parent_id = u32(_parse_int_val(v))
		case 'Q': state.current_parent_placement = u32(_parse_int_val(v))
		case 'H': state.current_parent_offset_x = _parse_signed_val(v)
		case 'V': state.current_parent_offset_y = _parse_signed_val(v)
		}
	}
	return action, more
}

// _kitty_decode_payload loads what the decoded payload names: the data
// itself, or a file or shm object's name. o=z applies to the data, not to the
// name (_kitty_load_image_from_bytes inflates it).
_kitty_decode_payload :: proc(state: ^Kitty_Extension, payload: []u8) -> (px: []u8, w, h: int, err: Kitty_Error_Code) {
	if _, ok := _kitty_format_bytes_per_pixel(state.current_format); !ok {
		return nil, 0, 0, .Invalid_Request
	}
	switch state.current_medium {
	case 's': return _kitty_load_shm(state, string(payload))
	case 'f': return _kitty_load_file(state, string(payload), false)
	case 't': return _kitty_load_file(state, string(payload), true)
	case:     return _kitty_load_image_from_bytes(state, payload)
	}
}

