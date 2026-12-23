#+build linux
package text_core

// OS font discovery on Linux via Fontconfig.
// Uses the Fontconfig bindings in ffi/fontconfig_linux.odin and shares
// _fontconfig_query_text with fallback_linux.odin.

import "base:runtime"
import "core:c"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import "ffi"

@(private = "file")
_linux_generic_family :: proc(class: System_Font_Class) -> string {
	// fontconfig 2.18.3 doc/fontconfig-user.sgml:569-570 genericfamily constants
	return "sans-serif" if class == .Sans else "monospace"
}

@(private = "file")
_fc_pattern_extract :: proc(font: ^ffi.FcPattern, path_buf: []u8) -> (Font_Match, bool) {
	file: [^]ffi.FcChar8
	if ffi.FcPatternGetString(font, ffi.FC_FILE, 0, &file) != .Match || file == nil do return {}, false
	idx: c.int
	if ffi.FcPatternGetInteger(font, ffi.FC_INDEX, 0, &idx) != .Match do idx = 0
	n := 0
	for file[n] != 0 do n += 1
	if n == 0 || n >= len(path_buf) do return {}, false
	copy(path_buf, file[:n])
	p := string(path_buf[:n])
	if !os.is_file(p) do return {}, false
	return Font_Match{path = p, face_index = int(idx)}, true
}

@(private = "file")
_fc_pattern_matches_family :: proc(font: ^ffi.FcPattern, want: string) -> bool {
	for i := c.int(0); ; i += 1 {
		fam: [^]ffi.FcChar8
		if ffi.FcPatternGetString(font, ffi.FC_FAMILY, i, &fam) != .Match || fam == nil do break
		n := 0
		for fam[n] != 0 do n += 1
		if strings.equal_fold(string(fam[:n]), want) do return true
	}
	return false
}

@(private = "file")
_fc_sort_for_family :: proc(family: string, trim: ffi.FcBool) -> ^ffi.FcFontSet {
	if len(family) == 0 || len(family) >= 256 do return nil
	if ffi.FcInit() == ffi.FcFalse do return nil

	pat := ffi.FcPatternCreate()
	if pat == nil do return nil
	defer ffi.FcPatternDestroy(pat)

	fam: [256]u8
	copy(fam[:], family)
	if ffi.FcPatternAddString(pat, ffi.FC_FAMILY, raw_data(fam[:])) == ffi.FcFalse do return nil
	if ffi.FcConfigSubstitute(nil, pat, .Pattern) == ffi.FcFalse do return nil
	ffi.FcDefaultSubstitute(pat)

	result: ffi.FcResult
	return ffi.FcFontSort(nil, pat, trim, nil, &result)
}

@(private)
_os_font_default :: proc(class: System_Font_Class, path_buf: []u8) -> (Font_Match, bool) {
	set := _fc_sort_for_family(_linux_generic_family(class), ffi.FcTrue)
	if set == nil do return {}, false
	defer ffi.FcFontSetDestroy(set)

	for i in 0 ..< int(set.nfont) {
		if m, ok := _fc_pattern_extract(set.fonts[i], path_buf); ok {
			return m, true
		}
	}
	return {}, false
}

@(private)
_os_font_by_name :: proc(name: string, path_buf: []u8) -> (Font_Match, bool) {
	set := _fc_sort_for_family(name, ffi.FcTrue)
	if set == nil do return {}, false
	defer ffi.FcFontSetDestroy(set)

	for i in 0 ..< int(set.nfont) {
		font := set.fonts[i]
		if !_fc_pattern_matches_family(font, name) do continue
		if m, ok := _fc_pattern_extract(font, path_buf); ok {
			return m, true
		}
	}
	return {}, false
}

@(private)
_os_font_cascade :: proc(class: System_Font_Class, max_count: int, allocator: runtime.Allocator) -> []Font_Match {
	set := _fc_sort_for_family(_linux_generic_family(class), ffi.FcTrue)
	if set == nil do return nil
	defer ffi.FcFontSetDestroy(set)

	results := make([dynamic]Font_Match, 0, max_count, allocator)
	Seen_Key :: struct {
		path:       string,
		face_index: int,
	}
	seen := make(map[Seen_Key]bool, context.temp_allocator)
	defer delete(seen)

	buf: [MAX_OS_PATH_BYTES]u8
	for i in 0 ..< int(set.nfont) {
		if len(results) >= max_count do break
		if m, ok := _fc_pattern_extract(set.fonts[i], buf[:]); ok {
			key := Seen_Key{m.path, m.face_index}
			if !seen[key] {
				cloned := strings.clone(m.path, allocator)
				seen[Seen_Key{cloned, m.face_index}] = true
				append(&results, Font_Match{path = cloned, face_index = m.face_index})
			}
		}
	}
	return results[:]
}

@(private)
_os_font_for_codepoint :: proc(
	lib:        ^Library,
	cp:         rune,
	class:      System_Font_Class,
	want_color: bool,
	path_buf:   []u8,
) -> (Font_Match, bool) {
	enc, n := utf8.encode_rune(cp)
	want := Color_Want.Color if want_color else Color_Want.No_Color
	path, idx, found := _fontconfig_query_text(string(enc[:n]), _linux_generic_family(class), want, path_buf)
	if !found do return {}, false
	return Font_Match{path = path, face_index = idx}, true
}
