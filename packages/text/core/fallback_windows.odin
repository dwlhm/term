#+build windows
package text_core

// fallback_system on Windows: DirectWrite IDWriteFontFallback::MapCharacters
// (Windows 8.1+, dwrite_2.h). Every COM IID and vtable slot is verified in
// ffi/dwrite_windows.odin against MinGW-w64 v12.0.0 dwrite.h / dwrite_2.h.
//
// Contract notes from Microsoft Learn DirectWrite documentation:
//   - IDWriteFontFallback::MapCharacters: baseFontCollection == nil uses the
//     system font collection; baseFamilyName == nil skips base-family matching;
//     mappedFont == nil when no font can render the characters.
//   - IDWriteLocalFontFileLoader::GetFilePathLengthFromKey returns the length
//     in WCHARs excluding the NUL terminator; GetFilePathFromKey takes the
//     buffer capacity including the NUL terminator (length + 1).

import "base:runtime"
import win32 "core:sys/windows"
import "core:unicode/utf8"
import "ffi"

@(private = "file")
MAX_QUERY_UNITS :: 256 // UTF-16 code units of one grapheme sent to DirectWrite
@(private = "file")
MAX_FONT_FILES :: 8

@(private = "file")
DWrite_State :: struct {
	allocator: runtime.Allocator,
	factory:   ^ffi.IDWriteFactory2,
	fallback:  ^ffi.IDWriteFontFallback,
}

@(private = "file")
EMPTY_WCHAR := [1]win32.WCHAR{0}

@(private = "file")
Text_Source :: struct {
	using base: ffi.IDWriteTextAnalysisSource,
	text:       [^]win32.WCHAR,
	text_len:   u32,
}

@(private = "file")
text_source_vtable := ffi.IDWriteTextAnalysisSource_VTable{
	iunknown_vtable = {
		QueryInterface = _ts_query_interface,
		AddRef         = _ts_add_ref,
		Release        = _ts_release,
	},
	GetTextAtPosition            = _ts_get_text_at_position,
	GetTextBeforePosition        = _ts_get_text_before_position,
	GetParagraphReadingDirection = _ts_get_paragraph_reading_direction,
	GetLocaleName                = _ts_get_locale_name,
	GetNumberSubstitution        = _ts_get_number_substitution,
}

@(private = "file")
_ts_query_interface :: proc "system" (this: ^win32.IUnknown, riid: win32.REFIID, ppvObject: ^rawptr) -> win32.HRESULT {
	if ppvObject == nil do return transmute(win32.HRESULT)u32(win32.E_POINTER)
	if riid != nil && (riid^ == win32.IUnknown_UUID^ || riid^ == ffi.IID_IDWriteTextAnalysisSource) {
		ppvObject^ = this
		return win32.S_OK
	}
	ppvObject^ = nil
	return transmute(win32.HRESULT)u32(win32.E_NOINTERFACE)
}

@(private = "file")
_ts_add_ref :: proc "system" (this: ^win32.IUnknown) -> win32.ULONG {
	return 1
}

@(private = "file")
_ts_release :: proc "system" (this: ^win32.IUnknown) -> win32.ULONG {
	return 1
}

@(private = "file")
_ts_get_text_at_position :: proc "system" (
	this:         ^ffi.IDWriteTextAnalysisSource,
	textPosition: u32,
	textString:   ^[^]win32.WCHAR,
	textLength:   ^u32,
) -> win32.HRESULT {
	s := (^Text_Source)(this)
	if textPosition >= s.text_len {
		textString^ = nil
		textLength^ = 0
		return win32.S_OK
	}
	textString^ = s.text[textPosition:]
	textLength^ = s.text_len - textPosition
	return win32.S_OK
}

@(private = "file")
_ts_get_text_before_position :: proc "system" (
	this:         ^ffi.IDWriteTextAnalysisSource,
	textPosition: u32,
	textString:   ^[^]win32.WCHAR,
	textLength:   ^u32,
) -> win32.HRESULT {
	s := (^Text_Source)(this)
	if textPosition == 0 || textPosition > s.text_len {
		textString^ = nil
		textLength^ = 0
		return win32.S_OK
	}
	textString^ = s.text
	textLength^ = textPosition
	return win32.S_OK
}

@(private = "file")
_ts_get_paragraph_reading_direction :: proc "system" (
	this: ^ffi.IDWriteTextAnalysisSource,
) -> ffi.DWRITE_READING_DIRECTION {
	return .LEFT_TO_RIGHT
}

@(private = "file")
_ts_get_locale_name :: proc "system" (
	this:         ^ffi.IDWriteTextAnalysisSource,
	textPosition: u32,
	textLength:   ^u32,
	localeName:   ^[^]win32.WCHAR,
) -> win32.HRESULT {
	s := (^Text_Source)(this)
	textLength^ = s.text_len - textPosition if textPosition < s.text_len else 0
	localeName^ = raw_data(EMPTY_WCHAR[:])
	return win32.S_OK
}

@(private = "file")
_ts_get_number_substitution :: proc "system" (
	this:               ^ffi.IDWriteTextAnalysisSource,
	textPosition:       u32,
	textLength:         ^u32,
	numberSubstitution: ^rawptr,
) -> win32.HRESULT {
	s := (^Text_Source)(this)
	textLength^ = s.text_len - textPosition if textPosition < s.text_len else 0
	numberSubstitution^ = nil
	return win32.S_OK
}

@(private)
_os_fallback_init :: proc(lib: ^Library, entry: ^Face_Entry) -> Error {
	unk: ^win32.IUnknown
	if win32.FAILED(ffi.DWriteCreateFactory(.SHARED, &ffi.IID_IDWriteFactory2, &unk)) || unk == nil {
		return .Init_Failed
	}
	factory := (^ffi.IDWriteFactory2)(unk)

	fb: ^ffi.IDWriteFontFallback
	if win32.FAILED(factory->GetSystemFontFallback(&fb)) || fb == nil {
		factory->Release()
		return .Init_Failed
	}

	state, alloc_err := new(DWrite_State, lib.allocator)
	if alloc_err != nil {
		fb->Release()
		factory->Release()
		return .Init_Failed
	}
	state^ = {
		allocator = lib.allocator,
		factory   = factory,
		fallback  = fb,
	}
	entry.os_font = rawptr(state)
	return .None
}

@(private)
_os_fallback_release :: proc(entry: ^Face_Entry) {
	if entry.os_font == nil do return
	state := (^DWrite_State)(entry.os_font)
	if state.fallback != nil do state.fallback->Release()
	if state.factory != nil do state.factory->Release()
	free(state, state.allocator)
	entry.os_font = nil
}

@(private = "file")
_utf16_append :: proc(units: []win32.WCHAR, n: ^int, r: rune) -> bool {
	if r >= 0x10000 {
		if n^ + 2 > len(units) do return false
		v := u32(r) - 0x10000
		units[n^] = win32.WCHAR(0xD800 + (v >> 10))
		units[n^ + 1] = win32.WCHAR(0xDC00 + (v & 0x3FF))
		n^ += 2
	} else {
		if n^ + 1 > len(units) do return false
		units[n^] = win32.WCHAR(r)
		n^ += 1
	}
	return true
}

// _utf16_to_utf8 decodes UTF-16 code units into dst without heap allocations.
@(private = "file")
_utf16_to_utf8 :: proc(src: []win32.WCHAR, dst: []u8) -> (string, bool) {
	out := 0
	for i := 0; i < len(src); {
		u := u32(src[i])
		i += 1
		r: rune
		if u >= 0xD800 && u <= 0xDBFF {
			if i >= len(src) do return "", false
			lo := u32(src[i])
			if lo < 0xDC00 || lo > 0xDFFF do return "", false
			i += 1
			r = rune(0x10000 + (((u - 0xD800) << 10) | (lo - 0xDC00)))
		} else if u >= 0xDC00 && u <= 0xDFFF {
			return "", false
		} else {
			r = rune(u)
		}
		enc, n := utf8.encode_rune(r)
		if out + n > len(dst) do return "", false
		copy(dst[out:out + n], enc[:n])
		out += n
	}
	return string(dst[:out]), true
}

// _os_query asks DirectWrite's system font fallback for a font that maps
// grapheme, resolves it to a local font file path and TTC face index, and
// writes the UTF-8 path into path_buf.
// want_color is not passed to DirectWrite: MapCharacters picks the emoji font
// (e.g. Segoe UI Emoji) for emoji presentation sequences itself, and the caller
// checks FT_FACE_FLAG_COLOR on the loaded face.
@(private)
_os_query :: proc(lib: ^Library, entry: ^Face_Entry, grapheme: string, want_color: bool, path_buf: []u8) -> (path: string, index: int, found: bool) {
	if entry.os_font == nil || len(grapheme) == 0 do return "", 0, false
	state := (^DWrite_State)(entry.os_font)
	return _dwrite_map_grapheme(state.fallback, grapheme, path_buf)
}

@(private)
_dwrite_map_grapheme :: proc(fallback: ^ffi.IDWriteFontFallback, grapheme: string, path_buf: []u8) -> (path: string, index: int, found: bool) {
	if fallback == nil || len(grapheme) == 0 do return "", 0, false

	units: [MAX_QUERY_UNITS]win32.WCHAR
	n_units := 0
	for i := 0; i < len(grapheme); {
		r, size := utf8.decode_rune_in_string(grapheme[i:])
		i += size
		if r == utf8.RUNE_ERROR && size == 1 do return "", 0, false
		if !_utf16_append(units[:], &n_units, r) do return "", 0, false
	}
	if n_units == 0 do return "", 0, false

	src := Text_Source{
		base     = {vtable = &text_source_vtable},
		text     = raw_data(units[:]),
		text_len = u32(n_units),
	}

	mapped_len: u32
	mapped_font: ^ffi.IDWriteFont
	scale: f32
	hr := fallback->MapCharacters(
		&src.base,
		0,
		u32(n_units),
		nil, // system font collection
		nil, // no base family preference
		.NORMAL,
		.NORMAL,
		.NORMAL,
		&mapped_len,
		&mapped_font,
		&scale,
	)
	if win32.FAILED(hr) || mapped_font == nil do return "", 0, false
	defer mapped_font->Release()

	face: ^ffi.IDWriteFontFace
	if win32.FAILED(mapped_font->CreateFontFace(&face)) || face == nil do return "", 0, false
	defer face->Release()

	file_count: u32
	if win32.FAILED(face->GetFiles(&file_count, nil)) || file_count == 0 || file_count > MAX_FONT_FILES {
		return "", 0, false
	}
	files: [MAX_FONT_FILES]^ffi.IDWriteFontFile
	if win32.FAILED(face->GetFiles(&file_count, raw_data(files[:]))) || file_count == 0 || files[0] == nil {
		return "", 0, false
	}
	defer {
		for i in 0 ..< file_count {
			if files[i] != nil do files[i]->Release()
		}
	}

	face_index := int(face->GetIndex())

	ref_key: rawptr
	ref_key_size: u32
	if win32.FAILED(files[0]->GetReferenceKey(&ref_key, &ref_key_size)) || ref_key == nil {
		return "", 0, false
	}

	loader: ^ffi.IDWriteFontFileLoader
	if win32.FAILED(files[0]->GetLoader(&loader)) || loader == nil do return "", 0, false
	defer loader->Release()

	local_loader_raw: rawptr
	if win32.FAILED(loader->QueryInterface(&ffi.IID_IDWriteLocalFontFileLoader, &local_loader_raw)) || local_loader_raw == nil {
		return "", 0, false
	}
	local_loader := (^ffi.IDWriteLocalFontFileLoader)(local_loader_raw)
	defer local_loader->Release()

	wpath_len: u32
	if win32.FAILED(local_loader->GetFilePathLengthFromKey(ref_key, ref_key_size, &wpath_len)) || wpath_len == 0 {
		return "", 0, false
	}
	wpath: [MAX_OS_PATH_BYTES]win32.WCHAR
	if int(wpath_len) >= len(wpath) do return "", 0, false
	if win32.FAILED(local_loader->GetFilePathFromKey(ref_key, ref_key_size, raw_data(wpath[:]), wpath_len + 1)) {
		return "", 0, false
	}

	utf8_path, ok := _utf16_to_utf8(wpath[:wpath_len], path_buf)
	if !ok || len(utf8_path) == 0 do return "", 0, false
	return utf8_path, face_index, true
}
