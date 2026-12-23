#+build darwin
package text_core

// OS font discovery on macOS via CoreText.
// Reuses _darwin_ct_candidate from fallback_darwin.odin so per-codepoint
// discovery shares LastResort rejection, PingFangUI.ttc FreeType validation,
// and PostScript-name face_index resolution.

import "base:runtime"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import "ffi"

@(private = "file")
_darwin_ui_font_type :: proc(class: System_Font_Class) -> u32 {
	// CTFont.h (macOS 27.2 SDK):301-302:
	// kCTFontUIFontUser = 0, kCTFontUIFontUserFixedPitch = 1
	return 0 if class == .Sans else 1
}

@(private = "file")
_darwin_url_to_buf :: proc(url: ffi.CFURLRef, path_buf: []u8) -> (string, bool) {
	if url == nil || len(path_buf) < 2 do return "", false
	if ffi.CFURLGetFileSystemRepresentation(url, 1, raw_data(path_buf), ffi.CFIndex(len(path_buf))) == 0 {
		return "", false
	}
	n := 0
	for n < len(path_buf) && path_buf[n] != 0 do n += 1
	p := string(path_buf[:n])
	if len(p) == 0 || !os.is_file(p) do return "", false
	return p, true
}

@(private = "file")
_darwin_desc_to_buf :: proc(desc: ffi.CTFontDescriptorRef, path_buf: []u8) -> (string, bool) {
	if desc == nil do return "", false
	attr := ffi.CTFontDescriptorCopyAttribute(desc, ffi.kCTFontURLAttribute)
	if attr == nil do return "", false
	defer ffi.CFRelease(attr)
	return _darwin_url_to_buf(ffi.CFURLRef(attr), path_buf)
}

@(private)
_os_font_default :: proc(class: System_Font_Class, path_buf: []u8) -> (Font_Match, bool) {
	font := ffi.CTFontCreateUIFontForLanguage(_darwin_ui_font_type(class), 14.0, nil)
	if font == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(font))

	if url := ffi.CTFontCopyAttribute(font, ffi.kCTFontURLAttribute); url != nil {
		defer ffi.CFRelease(url)
		if p, ok := _darwin_url_to_buf(ffi.CFURLRef(url), path_buf); ok {
			return Font_Match{path = p, face_index = 0}, true
		}
	}

	ps := ffi.CTFontCopyPostScriptName(font)
	if ps == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(ps))

	desc := ffi.CTFontDescriptorCreateWithNameAndSize(ps, 14.0)
	if desc == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(desc))

	if p, ok := _darwin_desc_to_buf(desc, path_buf); ok {
		return Font_Match{path = p, face_index = 0}, true
	}
	return {}, false
}

@(private)
_os_font_by_name :: proc(name: string, path_buf: []u8) -> (Font_Match, bool) {
	name_buf: [256]u8
	c_name: cstring
	if len(name) < len(name_buf) {
		copy(name_buf[:], name)
		name_buf[len(name)] = 0
		c_name = cstring(raw_data(name_buf[:]))
	} else {
		c_name = strings.clone_to_cstring(name, context.temp_allocator)
	}
	name_cf := ffi.CFStringCreateWithCString(nil, c_name, ffi.kCFStringEncodingUTF8)
	if name_cf == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(name_cf))

	desc := ffi.CTFontDescriptorCreateWithNameAndSize(name_cf, 14.0)
	if desc == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(desc))

	if p, ok := _darwin_desc_to_buf(desc, path_buf); ok {
		return Font_Match{path = p, face_index = 0}, true
	}
	return {}, false
}

@(private)
_os_font_cascade :: proc(class: System_Font_Class, max_count: int, allocator: runtime.Allocator) -> []Font_Match {
	font := ffi.CTFontCreateUIFontForLanguage(_darwin_ui_font_type(class), 14.0, nil)
	if font == nil do return nil
	defer ffi.CFRelease(ffi.CFTypeRef(font))

	cascade := ffi.CTFontCopyDefaultCascadeListForLanguages(font, nil)
	if cascade == nil do return nil
	defer ffi.CFRelease(ffi.CFTypeRef(cascade))

	total := int(ffi.CFArrayGetCount(cascade))
	results := make([dynamic]Font_Match, 0, max_count, allocator)
	seen := make(map[string]bool, context.temp_allocator)
	defer delete(seen)

	buf: [MAX_OS_PATH_BYTES]u8
	for i in 0 ..< total {
		if len(results) >= max_count do break
		desc := ffi.CTFontDescriptorRef(ffi.CFArrayGetValueAtIndex(cascade, ffi.CFIndex(i)))
		if p, ok := _darwin_desc_to_buf(desc, buf[:]); ok {
			if strings.has_suffix(p, "LastResort.otf") do continue
			if !seen[p] {
				cloned := strings.clone(p, allocator)
				seen[cloned] = true
				append(&results, Font_Match{path = cloned, face_index = 0})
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
	enc, enc_n := utf8.encode_rune(cp)
	grapheme := string(enc[:enc_n])

	units: [2]u16
	n := 1
	if cp >= 0x10000 {
		v := u32(cp) - 0x10000
		units = {u16(0xD800 + (v >> 10)), u16(0xDC00 + (v & 0x3FF))}
		n = 2
	} else {
		units[0] = u16(cp)
	}

	str := ffi.CFStringCreateWithCharacters(nil, raw_data(units[:]), ffi.CFIndex(n))
	if str == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(str))

	base := ffi.CTFontCreateUIFontForLanguage(_darwin_ui_font_type(class), 14.0, nil)
	if base == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(base))

	ft_lib: ffi.FT_Library
	owned_ft := false
	if lib != nil && lib.ft_lib != nil {
		ft_lib = lib.ft_lib
	} else {
		if ffi.FT_Init_FreeType(&ft_lib) != 0 || ft_lib == nil do return {}, false
		owned_ft = true
	}
	defer if owned_ft {
		ffi.FT_Done_FreeType(ft_lib)
	}

	want := Color_Want.Color if want_color else Color_Want.No_Color

	if font := ffi.CTFontCreateForString(base, str, ffi.CFRange{0, ffi.CFIndex(n)}); font != nil {
		path, idx, found := _darwin_ct_candidate(ft_lib, font, grapheme, units[:n], want, path_buf)
		ffi.CFRelease(ffi.CFTypeRef(font))
		if found do return Font_Match{path = path, face_index = idx}, true
	}

	cascade := ffi.CTFontCopyDefaultCascadeListForLanguages(base, nil)
	if cascade == nil do return {}, false
	defer ffi.CFRelease(ffi.CFTypeRef(cascade))

	total := int(ffi.CFArrayGetCount(cascade))
	for i in 0 ..< total {
		desc := ffi.CTFontDescriptorRef(ffi.CFArrayGetValueAtIndex(cascade, ffi.CFIndex(i)))
		font := ffi.CTFontCreateWithFontDescriptor(desc, 14.0, nil)
		if font == nil do continue
		path, idx, found := _darwin_ct_candidate(ft_lib, font, grapheme, units[:n], want, path_buf)
		ffi.CFRelease(ffi.CFTypeRef(font))
		if found do return Font_Match{path = path, face_index = idx}, true
	}
	return {}, false
}
