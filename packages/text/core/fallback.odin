package text_core

// Font fallback (TC3): per-face fallback chains and per-grapheme face choice.
//
// A face's chain is the face itself, then the faces fallback_append added, then
// (after fallback_system) the faces the OS named for graphemes the chain
// missed, each loaded on first need and appended. A grapheme takes the first
// face in the chain that has a glyph for each code point that needs one
// (props.odin: needs_glyph). Presentation (props.odin: grapheme_presentation)
// changes the order:
//   - Emoji: color faces (FT_FACE_FLAG_COLOR) in chain order first, then the OS
//     asked for a color face, then the whole chain in order.
//   - Text_Forced (U+FE0E): non-color faces in chain order first, then the OS
//     asked for a non-color face, then the whole chain in order.
//   - Text: the whole chain in order.
// When nothing covers the grapheme it is shaped with the style face and counted
// as missing (Line.missing_graphemes); an OS face that cannot be loaded because
// the face table is full is also counted in Line.over_capacity_graphemes.
//
// OS answers that gave no usable face are remembered in Library.miss_cache, a
// fixed-size direct-mapped cache, so a missing grapheme does not ask the OS on
// every shape_line call. Adding a face to any chain clears it.

import "ffi"
import "core:unicode/utf8"

FALLBACK_MISS_CACHE_SIZE :: 256
// The longest file path an OS fallback answer may have (bytes, without NUL).
@(private)
MAX_OS_PATH_BYTES :: 4096

Resolve_Status :: enum u8 {
	Found,
	Missing,
	Over_Capacity,
}

@(private)
Fallback_Miss :: struct {
	key:    u64, // 0 = empty slot
	status: Resolve_Status,
}

@(private)
Color_Want :: enum u8 {
	Any,
	Color,
	No_Color,
}

// fallback_append appends face to base's fallback chain. Appending a face that
// is already in the chain does nothing.
@(require_results)
fallback_append :: proc(lib: ^Library, base: Face, face: Face) -> Error {
	if lib == nil || lib.ft_lib == nil do return .Invalid_Argument
	if !_face_valid(lib, base) || !_face_valid(lib, face) || base == face do return .Invalid_Argument
	entry := &lib.faces[int(base) - 1]
	if err := _chain_reserve(lib, entry); err != .None do return err
	return _chain_add(lib, entry, face)
}

// fallback_system makes shape_line ask the OS for a face when no face in
// base's chain covers a grapheme: CoreText on macOS (fallback_darwin.odin),
// Fontconfig on Linux (fallback_linux.odin); .Unsupported elsewhere. Faces the
// OS names are loaded on first need, within Config.max_faces, and appended to
// base's chain. Calling it again for the same base does nothing.
@(require_results)
fallback_system :: proc(lib: ^Library, base: Face) -> Error {
	if lib == nil || lib.ft_lib == nil || !_face_valid(lib, base) do return .Invalid_Argument
	entry := &lib.faces[int(base) - 1]
	if entry.system do return .None
	if err := _chain_reserve(lib, entry); err != .None do return err
	if err := _os_fallback_init(lib, entry); err != .None do return err
	entry.system = true
	lib.miss_cache = {}
	return .None
}

@(private)
_face_valid :: proc(lib: ^Library, face: Face) -> bool {
	return face != 0 && int(face) <= lib.face_count
}

// _chain_reserve allocates entry's chain once, outside shape_line: a chain
// holds each other face at most once, so len(lib.faces) - 1 slots suffice.
@(private = "file")
_chain_reserve :: proc(lib: ^Library, entry: ^Face_Entry) -> Error {
	if entry.chain != nil do return .None
	n := max(1, len(lib.faces) - 1)
	chain, alloc_err := make([]Face, n, lib.allocator)
	if alloc_err != nil do return .Init_Failed
	entry.chain = chain
	return .None
}

@(private = "file")
_chain_add :: proc(lib: ^Library, entry: ^Face_Entry, face: Face) -> Error {
	for f in entry.chain[:entry.chain_len] {
		if f == face do return .None
	}
	if entry.chain_len >= len(entry.chain) do return .Capacity
	entry.chain[entry.chain_len] = face
	entry.chain_len += 1
	lib.miss_cache = {}
	return .None
}

@(private = "file")
_face_is_color :: proc(entry: ^Face_Entry) -> bool {
	return entry.ft_face.face_flags & ffi.FT_FACE_FLAG_COLOR != 0
}

// _face_covers reports whether entry maps every code point of grapheme that
// needs a glyph (freetype VER-2-14-3 include/freetype/freetype.h:4166-4199,
// FT_Get_Char_Index: "The glyph index. 0~means 'undefined character code'.").
@(private)
_face_covers :: proc(entry: ^Face_Entry, grapheme: string) -> bool {
	for i := 0; i < len(grapheme); {
		r, size := utf8.decode_rune_in_string(grapheme[i:])
		i += size
		if r == utf8.RUNE_ERROR && size == 1 do return false // invalid UTF-8
		if !needs_glyph(r) do continue
		if ffi.FT_Get_Char_Index(entry.ft_face, ffi.FT_ULong(r)) == 0 do return false
	}
	return true
}

@(private = "file")
_wants :: proc(entry: ^Face_Entry, want: Color_Want) -> bool {
	switch want {
	case .Any:      return true
	case .Color:    return _face_is_color(entry)
	case .No_Color: return !_face_is_color(entry)
	}
	return false
}

// _chain_find returns the first face of base's chain (base first) that covers
// grapheme and matches want, or 0.
@(private = "file")
_chain_find :: proc(lib: ^Library, base: Face, grapheme: string, want: Color_Want) -> Face {
	entry := &lib.faces[int(base) - 1]
	if _wants(entry, want) && _face_covers(entry, grapheme) do return base
	for f in entry.chain[:entry.chain_len] {
		fe := &lib.faces[int(f) - 1]
		if _wants(fe, want) && _face_covers(fe, grapheme) do return f
	}
	return 0
}

// _resolve_grapheme picks the face for one grapheme (rules at the top of
// this file). A Missing or Over_Capacity grapheme gets base.
@(private)
_resolve_grapheme :: proc(lib: ^Library, base: Face, grapheme: string) -> (Face, Resolve_Status) {
	first, n := utf8.decode_rune_in_string(grapheme)
	second: rune = -1
	if n < len(grapheme) {
		second, _ = utf8.decode_rune_in_string(grapheme[n:])
	}
	entry := &lib.faces[int(base) - 1]

	want := Color_Want.Any
	switch grapheme_presentation(first, second) {
	case .Emoji:       want = .Color
	case .Text_Forced: want = .No_Color
	case .Text:
	}
	over_capacity := false
	if want != .Any {
		if f := _chain_find(lib, base, grapheme, want); f != 0 do return f, .Found
		if entry.system {
			f, st := _os_face(lib, base, grapheme, want)
			if st == .Found do return f, .Found
			over_capacity = st == .Over_Capacity
		}
	}
	if f := _chain_find(lib, base, grapheme, .Any); f != 0 do return f, .Found
	if entry.system {
		f, st := _os_face(lib, base, grapheme, .Any)
		if st == .Found do return f, .Found
		over_capacity = over_capacity || st == .Over_Capacity
	}
	return base, .Over_Capacity if over_capacity else .Missing
}

// _miss_key hashes (base, want, grapheme) with FNV-1a 64; never 0.
@(private = "file")
_miss_key :: proc(base: Face, want: Color_Want, grapheme: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	mix :: #force_inline proc(h: u64, b: u8) -> u64 {return (h ~ u64(b)) * 0x100000001b3}
	for i in 0 ..< 4 do h = mix(h, u8(u32(base) >> (u32(i) * 8)))
	h = mix(h, u8(want))
	for i in 0 ..< len(grapheme) do h = mix(h, grapheme[i])
	return h | 1
}

// _os_face asks the OS which font covers grapheme, loads it (or finds it
// already loaded) and appends it to base's chain. A face that does not match
// want is still appended (it covers the grapheme), but this query reports
// Missing so the caller goes on to the whole chain.
@(private = "file")
_os_face :: proc(lib: ^Library, base: Face, grapheme: string, want: Color_Want) -> (Face, Resolve_Status) {
	key := _miss_key(base, want, grapheme)
	slot := &lib.miss_cache[key % FALLBACK_MISS_CACHE_SIZE]
	if slot.key == key do return 0, slot.status

	entry := &lib.faces[int(base) - 1]
	path_buf: [MAX_OS_PATH_BYTES]u8
	path, index, found := _os_query(lib, entry, grapheme, want == .Color, path_buf[:])
	if !found {
		slot^ = {key, .Missing}
		return 0, .Missing
	}

	face := Face(0)
	for i in 0 ..< lib.face_count {
		if lib.faces[i].face_index == index && lib.faces[i].path == path {
			face = Face(i + 1)
			break
		}
	}
	if face == 0 {
		if lib.face_count >= len(lib.faces) {
			slot^ = {key, .Over_Capacity}
			return 0, .Over_Capacity
		}
		loaded, load_err := face_load(lib, path, index)
		if load_err != .None {
			slot^ = {key, .Missing}
			return 0, .Missing
		}
		face = loaded
	}

	fe := &lib.faces[int(face) - 1]
	if face == base || !_face_covers(fe, grapheme) {
		slot^ = {key, .Missing}
		return 0, .Missing
	}
	if err := _chain_add(lib, entry, face); err != .None {
		// _chain_reserve sized the chain for every face; a full chain is a bug.
		panic("text/core: fallback chain full")
	}
	if !_wants(fe, want) {
		// _chain_add cleared the cache; remember the mismatch for this want.
		lib.miss_cache[key % FALLBACK_MISS_CACHE_SIZE] = {key, .Missing}
		return 0, .Missing
	}
	return face, .Found
}
