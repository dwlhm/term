#+build windows
package text_core

// OS font discovery on Windows via DirectWrite.
// Reuses _dwrite_map_grapheme from fallback_windows.odin for per-codepoint
// discovery.

import "base:runtime"
import win32 "core:sys/windows"
import "core:unicode/utf8"
import "ffi"

@(private)
_os_font_default :: proc(class: System_Font_Class, path_buf: []u8) -> (Font_Match, bool) {
	return {}, false
}

@(private)
_os_font_by_name :: proc(name: string, path_buf: []u8) -> (Font_Match, bool) {
	return {}, false
}

@(private)
_os_font_cascade :: proc(class: System_Font_Class, max_count: int, allocator: runtime.Allocator) -> []Font_Match {
	return nil
}

@(private)
_os_font_for_codepoint :: proc(
	lib:        ^Library,
	cp:         rune,
	class:      System_Font_Class,
	want_color: bool,
	path_buf:   []u8,
) -> (Font_Match, bool) {
	unk: ^win32.IUnknown
	if win32.FAILED(ffi.DWriteCreateFactory(.SHARED, &ffi.IID_IDWriteFactory2, &unk)) || unk == nil {
		return {}, false
	}
	factory := (^ffi.IDWriteFactory2)(unk)
	defer factory->Release()

	fb: ^ffi.IDWriteFontFallback
	if win32.FAILED(factory->GetSystemFontFallback(&fb)) || fb == nil {
		return {}, false
	}
	defer fb->Release()

	enc, n := utf8.encode_rune(cp)
	path, idx, found := _dwrite_map_grapheme(fb, string(enc[:n]), path_buf)
	if !found do return {}, false

	if lib != nil && lib.ft_lib != nil {
		cpath: [MAX_OS_PATH_BYTES + 1]u8
		if len(path) >= len(cpath) do return {}, false
		copy(cpath[:], path)
		cpath[len(path)] = 0
		f: ffi.FT_Face
		if ffi.FT_New_Face(lib.ft_lib, cstring(raw_data(cpath[:])), ffi.FT_Long(idx), &f) != 0 || f == nil {
			return {}, false
		}
		defer ffi.FT_Done_Face(f)
		is_color := f.face_flags & ffi.FT_FACE_FLAG_COLOR != 0
		if want_color != is_color do return {}, false
		if ffi.FT_Get_Char_Index(f, ffi.FT_ULong(cp)) == 0 do return {}, false
	}

	return Font_Match{path = path, face_index = idx}, true
}
