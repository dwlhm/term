#+build darwin
package platform_font

// Native Apple CoreText & Cocoa Font Discovery
// Platform Font Subsystem (src/platform/font/*).

import "base:runtime"
import "core:os"
import "core:strings"
import ffi "../../../packages/text/core/ffi"

// The CoreFoundation and CoreText bindings live in packages/text/core/ffi
// (coretext_darwin.odin), shared with text/core's fallback_system.

@(private = "file")
_darwin_url_to_path :: proc(url: ffi.CFURLRef, allocator: runtime.Allocator) -> (string, bool) {
	if url == nil do return "", false
	buf: [1024]u8
	if ffi.CFURLGetFileSystemRepresentation(url, 1, raw_data(buf[:]), len(buf)) != 0 {
		n := 0
		for n < len(buf) && buf[n] != 0 do n += 1
		p := string(buf[:n])
		if os.is_file(p) do return strings.clone(p, allocator), true
	}
	return "", false
}

@(private = "file")
_darwin_desc_to_path :: proc(desc: ffi.CTFontDescriptorRef, allocator: runtime.Allocator) -> (string, bool) {
	if desc == nil do return "", false
	attr := ffi.CTFontDescriptorCopyAttribute(desc, ffi.kCTFontURLAttribute)
	if attr == nil do return "", false
	defer ffi.CFRelease(attr)
	return _darwin_url_to_path(ffi.CFURLRef(attr), allocator)
}

darwin_query_font_by_name :: proc(name: string, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	if len(name) == 0 do return "", false
	c_name := strings.clone_to_cstring(name, context.temp_allocator)
	name_cf := ffi.CFStringCreateWithCString(nil, c_name, ffi.kCFStringEncodingUTF8)
	if name_cf == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(name_cf))

	desc := ffi.CTFontDescriptorCreateWithNameAndSize(name_cf, 14.0)
	if desc == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(desc))

	return _darwin_desc_to_path(desc, allocator)
}

@(private = "file")
_darwin_ui_font_type :: proc(style: Font_Style_Class) -> u32 {
	// CTFont.h (macOS 27.2 SDK):301-302: kCTFontUIFontUser = 0, kCTFontUIFontUserFixedPitch = 1
	return 0 if style == .Sans else 1
}

darwin_query_os_default_font :: proc(style: Font_Style_Class = .Mono, allocator := context.temp_allocator) -> (path: string, ok: bool) {
	font := ffi.CTFontCreateUIFontForLanguage(_darwin_ui_font_type(style), 14.0, nil)
	if font == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(font))

	if url := ffi.CTFontCopyAttribute(font, ffi.kCTFontURLAttribute); url != nil {
		defer ffi.CFRelease(url)
		if p, url_ok := _darwin_url_to_path(ffi.CFURLRef(url), allocator); url_ok {
			return p, true
		}
	}

	ps := ffi.CTFontCopyPostScriptName(font)
	if ps == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(ps))

	desc := ffi.CTFontDescriptorCreateWithNameAndSize(ps, 14.0)
	if desc == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(desc))

	return _darwin_desc_to_path(desc, allocator)
}

darwin_query_os_fixed_pitch_font :: proc(allocator := context.temp_allocator) -> (path: string, ok: bool) {
	return darwin_query_os_default_font(.Mono, allocator)
}

darwin_query_os_cascade_fonts :: proc(max_count: int, allocator := context.temp_allocator, style: Font_Style_Class = .Mono) -> []string {
	if max_count <= 0 do return nil

	font := ffi.CTFontCreateUIFontForLanguage(_darwin_ui_font_type(style), 14.0, nil)
	if font == nil do return nil
	defer ffi.CFRelease(ffi.CFTypeRef(font))

	cascade := ffi.CTFontCopyDefaultCascadeListForLanguages(font, nil)
	if cascade == nil do return nil
	defer ffi.CFRelease(ffi.CFTypeRef(cascade))

	total := int(ffi.CFArrayGetCount(cascade))
	results := make([dynamic]string, 0, max_count, allocator)
	seen := make(map[string]bool, context.temp_allocator)
	defer delete(seen)

	for i in 0..<total {
		if len(results) >= max_count do break
		desc := ffi.CTFontDescriptorRef(ffi.CFArrayGetValueAtIndex(cascade, ffi.CFIndex(i)))
		if path, ok := _darwin_desc_to_path(desc, allocator); ok {
			if !seen[path] {
				seen[path] = true
				append(&results, path)
			}
		}
	}
	return results[:]
}

@(private = "file")
LAST_RESORT_PS_PREFIX :: "LastResort"

@(private = "file")
_darwin_is_last_resort :: proc(font: ffi.CTFontRef) -> bool {
	// CTFont.h (macOS 27.2 SDK):687-697 CTFontCopyPostScriptName returns a
	// retained CFStringRef. Last Resort maps every codepoint to a placeholder
	// glyph with PostScript name "LastResort" / "LastResort-Regular" /
	// "LastResortHE-Regular".
	ps := ffi.CTFontCopyPostScriptName(font)
	if ps == nil do return false
	defer ffi.CFRelease(ffi.CFTypeRef(ps))
	buf: [256]u8
	if ffi.CFStringGetCString(ps, raw_data(buf[:]), ffi.CFIndex(len(buf)), ffi.kCFStringEncodingUTF8) == 0 {
		return false
	}
	n := 0
	for n < len(buf) && buf[n] != 0 do n += 1
	return strings.has_prefix(string(buf[:n]), LAST_RESORT_PS_PREFIX)
}

// _darwin_validate_candidate verifies that a CoreText font candidate:
//   1. Maps `units` in CoreText (CTFont.h:842-846 CTFontGetGlyphsForCharacters).
//   2. Is not the LastResort placeholder font.
//   3. Resolves to an on-disk file that FreeType can open at face 0 (matching
//      _try_append_fallback -> font_rasterizer_init), is non-color
//      (FT_FACE_FLAG_COLOR == 0), and maps `cp` via FT_Get_Char_Index.
@(private = "file")
_darwin_validate_candidate :: proc(
	ft_lib: ffi.FT_Library,
	font: ffi.CTFontRef,
	cp: u32,
	units: []u16,
	allocator: runtime.Allocator,
) -> (path: string, ok: bool) {
	glyphs: [2]ffi.CGGlyph
	if !ffi.CTFontGetGlyphsForCharacters(font, raw_data(units), raw_data(glyphs[:]), ffi.CFIndex(len(units))) {
		return "", false
	}
	if _darwin_is_last_resort(font) do return "", false

	url := ffi.CTFontCopyAttribute(font, ffi.kCTFontURLAttribute)
	if url == nil do return "", false
	defer ffi.CFRelease(url)

	buf: [1024]u8
	if ffi.CFURLGetFileSystemRepresentation(ffi.CFURLRef(url), 1, raw_data(buf[:]), len(buf)) == 0 {
		return "", false
	}
	n := 0
	for n < len(buf) && buf[n] != 0 do n += 1
	p := string(buf[:n])
	if len(p) == 0 || strings.has_suffix(p, "LastResort.otf") || !os.is_file(p) {
		return "", false
	}

	ft_face: ffi.FT_Face
	if ffi.FT_New_Face(ft_lib, cstring(raw_data(buf[:])), 0, &ft_face) != 0 || ft_face == nil {
		return "", false
	}
	defer ffi.FT_Done_Face(ft_face)

	if ft_face.face_flags & ffi.FT_FACE_FLAG_COLOR != 0 do return "", false
	if ffi.FT_Get_Char_Index(ft_face, ffi.FT_ULong(cp)) == 0 do return "", false

	return strings.clone(p, allocator), true
}

// darwin_query_font_for_codepoint asks CoreText's per-character fallback which
// installed font covers `cp`, rejecting LastResort and any candidate FreeType
// cannot open or map at face 0 (e.g. macOS 27.2's PingFangUI.ttc, which
// CTFontCreateForString returns for CJK but FreeType 2.14.3 fails to open with
// FT_New_Face error 2).
//
// CoreText sources (MacOSX27.2.sdk/System/Library/Frameworks/CoreText.framework/Headers/CTFont.h):
//   - CTFontCreateForString (lines 536-539): best substitute font for a string range.
//   - CTFontCopyDefaultCascadeListForLanguages (lines 668-681): ordered list of
//     CTFontDescriptorRef fallbacks derived from the system default cascade.
darwin_query_font_for_codepoint :: proc(cp: u32, allocator := context.temp_allocator, style: Font_Style_Class = .Mono) -> (path: string, ok: bool) {
	if cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) do return "", false

	units: [2]u16
	n := 1
	if cp >= 0x10000 {
		v := cp - 0x10000
		units = {u16(0xD800 + (v >> 10)), u16(0xDC00 + (v & 0x3FF))}
		n = 2
	} else {
		units[0] = u16(cp)
	}
	str := ffi.CFStringCreateWithCharacters(nil, raw_data(units[:]), ffi.CFIndex(n))
	if str == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(str))

	base := ffi.CTFontCreateUIFontForLanguage(_darwin_ui_font_type(style), 14.0, nil)
	if base == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(base))

	ft_lib: ffi.FT_Library
	if ffi.FT_Init_FreeType(&ft_lib) != 0 do return "", false
	defer ffi.FT_Done_FreeType(ft_lib)

	if font := ffi.CTFontCreateForString(base, str, ffi.CFRange{0, ffi.CFIndex(n)}); font != nil {
		defer ffi.CFRelease(ffi.CFTypeRef(font))
		if p, valid := _darwin_validate_candidate(ft_lib, font, cp, units[:n], allocator); valid {
			return p, true
		}
	}

	cascade := ffi.CTFontCopyDefaultCascadeListForLanguages(base, nil)
	if cascade == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(cascade))

	total := int(ffi.CFArrayGetCount(cascade))
	for i in 0 ..< total {
		desc := ffi.CTFontDescriptorRef(ffi.CFArrayGetValueAtIndex(cascade, ffi.CFIndex(i)))
		font := ffi.CTFontCreateWithFontDescriptor(desc, 14.0, nil)
		if font == nil do continue
		p, valid := _darwin_validate_candidate(ft_lib, font, cp, units[:n], allocator)
		ffi.CFRelease(ffi.CFTypeRef(font))
		if valid do return p, true
	}
	return "", false
}
