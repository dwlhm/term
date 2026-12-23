#+build darwin
package text_core

// fallback_system on macOS: CoreText per-string font cascading. Quotes are from
// the macOS 27.2 SDK headers (MacOSX27.2.sdk/System/Library/Frameworks/
// CoreText.framework/Headers):
//   CTFontManager.h:78-89 CTFontManagerCreateFontDescriptorsFromURL "Returns an
//     array of font descriptors representing each of the fonts in the specified
//     URL. Note: these font descriptors are not available through font
//     descriptor matching. ... An array of CTFontDescriptors or NULL if there
//     are no valid fonts."
//   CTFont.h:187-203 CTFontCreateWithFontDescriptor "Returns a new font
//     reference that best matches the font descriptor."
//   CTFont.h:514-540 CTFontCreateForString "Returns a new font reference that
//     can best map the given string range based on the current font. ... This
//     function is to be used when the current font does not cover the given
//     range of the string. The current font itself will not be returned, but
//     preference is given to fonts in its cascade list. ... This function
//     returns the best substitute font that can encode the specified string
//     range."
//   CTFont.h:820-847 CTFontGetGlyphsForCharacters "A return value of true
//     indicates that the font mapped all characters. ... Non-BMP characters
//     must be encoded as surrogate pairs."
//   CTFont.h:603-617 CTFontCopyAttribute "returns a retained reference to an
//     arbitrary attribute. If the requested attribute is not present, NULL is
//     returned."; CTFontDescriptor.h:57-61 kCTFontURLAttribute "The value
//     associated with this key is a CFURLRef."
//   CTFont.h:687-697 CTFontCopyPostScriptName "returns a retained reference to
//     the PostScript name of the font."
// Every Create/Copy result is released with CFRelease (ffi/coretext_darwin.odin).

import "core:strings"
import "ffi"

@(private = "file")
MAX_QUERY_UNITS :: 256 // UTF-16 code units of one grapheme sent to CoreText
@(private = "file")
MAX_PS_NAME_BYTES :: 256
// The Last Resort font maps every code point to a placeholder: "if a font
// cannot represent any particular Unicode character, the appropriate "missing"
// glyph from the Last Resort fonts is displayed instead"
// (https://github.com/unicode-org/last-resort-font README.md, Description).
// CoreText answers with it when no font covers a string, and its glyphs pass
// CTFontGetGlyphsForCharacters, so it is rejected by name: macOS 27.2 ships it
// as /System/Library/Fonts/LastResort.otf with PostScript name "LastResort"
// (name table ID 6, read with fontTools); the Unicode builds are
// "LastResort-Regular" and "LastResortHE-Regular".
@(private = "file")
LAST_RESORT_PS_PREFIX :: "LastResort"

// _os_fallback_init creates entry's CTFont from its own file (or from the
// system UI font for memory-loaded faces without a disk path), so CoreText
// cascades from that face (it need not be an installed font).
@(private)
_os_fallback_init :: proc(lib: ^Library, entry: ^Face_Entry) -> Error {
	if len(entry.path) == 0 {
		// kCTFontUIFontUser = 0 (MacOSX27.2.sdk/.../CTFont.h:301)
		font := ffi.CTFontCreateUIFontForLanguage(0, 12.0, nil)
		if font == nil do return .Init_Failed
		entry.os_font = rawptr(font)
		return .None
	}
	path_len := len(entry.path)
	url := ffi.CFURLCreateFromFileSystemRepresentation(nil, raw_data(entry.path), ffi.CFIndex(path_len), 0)
	if url == nil do return .Invalid_Font
	defer ffi.CFRelease(ffi.CFTypeRef(url))

	descs := ffi.CTFontManagerCreateFontDescriptorsFromURL(url)
	if descs == nil do return .Invalid_Font
	defer ffi.CFRelease(ffi.CFTypeRef(descs))

	count := int(ffi.CFArrayGetCount(descs))
	if count <= 0 do return .Invalid_Font

	// The descriptor order is not documented to follow the face index of a
	// collection, so a collection face is matched by PostScript name.
	want_ps := ffi.FT_Get_Postscript_Name(entry.ft_face)
	for i in 0 ..< count {
		desc := ffi.CTFontDescriptorRef(ffi.CFArrayGetValueAtIndex(descs, ffi.CFIndex(i)))
		font := ffi.CTFontCreateWithFontDescriptor(desc, 12.0, nil)
		if font == nil do continue
		if count == 1 || (want_ps != nil && _ct_ps_name_is(font, string(want_ps))) {
			entry.os_font = rawptr(font)
			return .None
		}
		ffi.CFRelease(ffi.CFTypeRef(font))
	}
	return .Invalid_Font
}

@(private)
_os_fallback_release :: proc(entry: ^Face_Entry) {
	if entry.os_font != nil {
		ffi.CFRelease(ffi.CFTypeRef(entry.os_font))
		entry.os_font = nil
	}
}

@(private = "file")
_ct_ps_name_is :: proc(font: ffi.CTFontRef, want: string) -> bool {
	buf: [MAX_PS_NAME_BYTES]u8
	name, ok := _ct_ps_name(font, buf[:])
	return ok && name == want
}

@(private = "file")
_ct_ps_name :: proc(font: ffi.CTFontRef, buf: []u8) -> (string, bool) {
	ps := ffi.CTFontCopyPostScriptName(font)
	if ps == nil do return "", false
	defer ffi.CFRelease(ffi.CFTypeRef(ps))
	if ffi.CFStringGetCString(ps, raw_data(buf), ffi.CFIndex(len(buf)), ffi.kCFStringEncodingUTF8) == 0 {
		return "", false
	}
	n := 0
	for n < len(buf) && buf[n] != 0 do n += 1
	return string(buf[:n]), true
}

@(private = "file")
_utf16_append :: proc(units: []u16, n: ^int, r: rune) -> bool {
	if r >= 0x10000 {
		if n^ + 2 > len(units) do return false
		v := u32(r) - 0x10000
		units[n^] = u16(0xD800 + (v >> 10))
		units[n^ + 1] = u16(0xDC00 + (v & 0x3FF))
		n^ += 2
	} else {
		if n^ + 1 > len(units) do return false
		units[n^] = u16(r)
		n^ += 1
	}
	return true
}

// _os_query asks CoreText for a font that maps grapheme, starting from the
// base face's cascade: first the font CTFontCreateForString picks, then each
// font of CTFontCopyDefaultCascadeListForLanguages (CTFont.h:668-681: "Return an
// ordered list of CTFontDescriptorRef's for font fallback derived from the
// system default fallback according to the given language preferences"). A
// candidate is taken only when CTFontGetGlyphsForCharacters maps every code
// point that needs a glyph and FreeType can load a face of its file that maps
// them too: macOS 27.2 picks PingFangSC-Regular for CJK, whose file
// (PingFangUI.ttc) FreeType 2.14.3 does not open (FT_New_Face error 2), so the
// cascade's next CJK font is used instead.
// want_color is not passed to CoreText: it picks the emoji font for emoji
// presentation sequences itself, and the caller checks the face it gets.
@(private)
_os_query :: proc(lib: ^Library, entry: ^Face_Entry, grapheme: string, want_color: bool, path_buf: []u8) -> (path: string, index: int, found: bool) {
	if entry.os_font == nil do return "", 0, false
	base := ffi.CTFontRef(entry.os_font)

	units: [MAX_QUERY_UNITS]u16
	n_units := 0
	needed: [MAX_QUERY_UNITS]u16
	n_needed := 0
	for r in grapheme {
		if !_utf16_append(units[:], &n_units, r) do return "", 0, false
		if needs_glyph(r) && !_utf16_append(needed[:], &n_needed, r) do return "", 0, false
	}

	str := ffi.CFStringCreateWithCharacters(nil, raw_data(units[:]), ffi.CFIndex(n_units))
	if str == nil do return "", 0, false
	defer ffi.CFRelease(ffi.CFTypeRef(str))

	if font := ffi.CTFontCreateForString(base, str, ffi.CFRange{0, ffi.CFIndex(n_units)}); font != nil {
		path, index, found = _darwin_ct_candidate(lib.ft_lib, font, grapheme, needed[:n_needed], .Any, path_buf)
		ffi.CFRelease(ffi.CFTypeRef(font))
		if found do return
	}

	cascade := ffi.CTFontCopyDefaultCascadeListForLanguages(base, nil)
	if cascade == nil do return "", 0, false
	defer ffi.CFRelease(ffi.CFTypeRef(cascade))
	for i in 0 ..< int(ffi.CFArrayGetCount(cascade)) {
		desc := ffi.CTFontDescriptorRef(ffi.CFArrayGetValueAtIndex(cascade, ffi.CFIndex(i)))
		font := ffi.CTFontCreateWithFontDescriptor(desc, 12.0, nil)
		if font == nil do continue
		path, index, found = _darwin_ct_candidate(lib.ft_lib, font, grapheme, needed[:n_needed], .Any, path_buf)
		ffi.CFRelease(ffi.CFTypeRef(font))
		if found do return
	}
	return "", 0, false
}

// _darwin_ct_candidate checks one CoreText font: it must not be the Last Resort
// font, must map needed, have a file URL, and FreeType must load a face of that
// file that covers grapheme and satisfies want: the face with CoreText's
// PostScript name, else the first covering face (CoreText may name a font by a
// PostScript name its file does not hold).
@(private)
_darwin_ct_candidate :: proc(
	ft_lib:   ffi.FT_Library,
	font:     ffi.CTFontRef,
	grapheme: string,
	needed:   []u16,
	want:     Color_Want,
	path_buf: []u8,
) -> (path: string, index: int, found: bool) {
	if len(needed) > 0 {
		glyphs: [MAX_QUERY_UNITS]ffi.CGGlyph
		if !ffi.CTFontGetGlyphsForCharacters(font, raw_data(needed), raw_data(glyphs[:]), ffi.CFIndex(len(needed))) {
			return "", 0, false
		}
	}

	ps_buf: [MAX_PS_NAME_BYTES]u8
	ps, ps_ok := _ct_ps_name(font, ps_buf[:])
	if ps_ok && strings.has_prefix(ps, LAST_RESORT_PS_PREFIX) do return "", 0, false

	url := ffi.CTFontCopyAttribute(font, ffi.kCTFontURLAttribute)
	if url == nil do return "", 0, false
	defer ffi.CFRelease(url)
	if len(path_buf) < 2 || ffi.CFURLGetFileSystemRepresentation(ffi.CFURLRef(url), 1, raw_data(path_buf), ffi.CFIndex(len(path_buf))) == 0 {
		return "", 0, false
	}
	n := 0
	for n < len(path_buf) && path_buf[n] != 0 do n += 1
	path = string(path_buf[:n])

	if ps_ok {
		if idx, ok := _ft_face_index_for_ps(ft_lib, path, ps); ok && _ft_face_covers(ft_lib, path, idx, grapheme, want) {
			return path, idx, true
		}
	}
	index, found = _ft_first_covering_face(ft_lib, path, grapheme, want)
	return path, index, found
}

@(private = "file")
_c_path :: proc(path: string, buf: []u8) -> (cstring, bool) {
	if len(path) == 0 || len(path) >= len(buf) do return nil, false
	copy(buf, path)
	buf[len(path)] = 0
	return cstring(raw_data(buf)), true
}

// _ft_num_faces returns the number of faces in the font file at path
// (freetype VER-2-14-3 include/freetype/freetype.h:2659-2660: "For any
// negative value of face_index, face->num_faces gives the number of faces
// within the font file.").
@(private = "file")
_ft_num_faces :: proc(ft_lib: ffi.FT_Library, path: cstring) -> int {
	probe: ffi.FT_Face
	if ffi.FT_New_Face(ft_lib, path, -1, &probe) != 0 || probe == nil do return 0
	n := int(probe.num_faces)
	ffi.FT_Done_Face(probe)
	return min(n, 0x10000)
}

// _ft_face_covers opens face face_index of path with FreeType and checks that
// it maps every code point of grapheme that needs a glyph and matches want.
@(private = "file")
_ft_face_covers :: proc(ft_lib: ffi.FT_Library, path: string, face_index: int, grapheme: string, want: Color_Want) -> bool {
	cpath: [MAX_OS_PATH_BYTES + 1]u8
	cp, ok := _c_path(path, cpath[:])
	if !ok do return false
	f: ffi.FT_Face
	if ffi.FT_New_Face(ft_lib, cp, ffi.FT_Long(face_index), &f) != 0 || f == nil do return false
	defer ffi.FT_Done_Face(f)
	is_color := f.face_flags & ffi.FT_FACE_FLAG_COLOR != 0
	switch want {
	case .Any:
	case .Color:    if !is_color do return false
	case .No_Color: if is_color do return false
	}
	probe_entry := Face_Entry{ft_face = f}
	return _face_covers(&probe_entry, grapheme)
}

@(private = "file")
_ft_first_covering_face :: proc(ft_lib: ffi.FT_Library, path: string, grapheme: string, want: Color_Want) -> (int, bool) {
	cpath: [MAX_OS_PATH_BYTES + 1]u8
	cp, ok := _c_path(path, cpath[:])
	if !ok do return 0, false
	for i in 0 ..< _ft_num_faces(ft_lib, cp) {
		if _ft_face_covers(ft_lib, path, i, grapheme, want) do return i, true
	}
	return 0, false
}

// _ft_face_index_for_ps finds the FreeType face_index of the face (or named
// instance of a variable face) in the font file at path whose PostScript name
// is ps.
//
// freetype VER-2-14-3 include/freetype/freetype.h:
//   2637-2649 "Bits 0-15 are the index of the face in the font file ...
//     [Since 2.6.1] Bits 16-30 ... specifying the named instance index for the
//     current face index (starting with value~1; value~0 makes FreeType ignore
//     named instances)."
//   2660-2663 "For the negative value '-(N+1)' (with 'N' a non-negative 16-bit
//     value), bits 16-30 in face->style_flags give the number of named
//     instances in face 'N' if we have a variation font (or zero otherwise)."
//   4482-4515 FT_Get_Postscript_Name: "Special PostScript names for named
//     instances are only returned if the named instance is set with
//     FT_Set_Named_Instance".
@(private = "file")
_ft_face_index_for_ps :: proc(ft_lib: ffi.FT_Library, path: string, ps: string) -> (int, bool) {
	cpath: [MAX_OS_PATH_BYTES + 1]u8
	cp, path_ok := _c_path(path, cpath[:])
	if !path_ok do return 0, false

	for i in 0 ..< _ft_num_faces(ft_lib, cp) {
		if _ft_ps_name_is(ft_lib, cp, i, ps) do return i, true
		probe: ffi.FT_Face
		if ffi.FT_New_Face(ft_lib, cp, ffi.FT_Long(-(i + 1)), &probe) != 0 || probe == nil do continue
		instances := int((probe.style_flags >> 16) & 0x7FFF)
		ffi.FT_Done_Face(probe)
		for j in 1 ..= instances {
			idx := i | (j << 16)
			if _ft_ps_name_is(ft_lib, cp, idx, ps) do return idx, true
		}
	}
	return 0, false
}

@(private = "file")
_ft_ps_name_is :: proc(ft_lib: ffi.FT_Library, path: cstring, face_index: int, ps: string) -> bool {
	f: ffi.FT_Face
	if ffi.FT_New_Face(ft_lib, path, ffi.FT_Long(face_index), &f) != 0 || f == nil do return false
	defer ffi.FT_Done_Face(f)
	name := ffi.FT_Get_Postscript_Name(f)
	return name != nil && string(name) == ps
}
