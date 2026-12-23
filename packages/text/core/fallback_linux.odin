#+build linux
package text_core

// fallback_system on Linux: Fontconfig. The calls and their ownership rules
// are quoted from fontconfig 2.18.3 doc/*.fncs in ffi/fontconfig_linux.odin.

import "core:c"
import "core:unicode/utf8"
import "ffi"

@(private = "file")
MAX_FAMILY_BYTES :: 256

// _os_fallback_init loads the default Fontconfig configuration once per process
// (doc/fcinit.fncs FcInit: "If the default configuration has already been
// loaded, this routine does nothing and returns FcTrue.").
@(private)
_os_fallback_init :: proc(lib: ^Library, entry: ^Face_Entry) -> Error {
	if ffi.FcInit() == ffi.FcFalse do return .Init_Failed
	return .None
}

@(private)
_os_fallback_release :: proc(entry: ^Face_Entry) {}

// _os_query asks Fontconfig for a font that covers grapheme, sorted by
// closeness to the base face's family (FT family_name).
@(private)
_os_query :: proc(lib: ^Library, entry: ^Face_Entry, grapheme: string, want_color: bool, path_buf: []u8) -> (path: string, index: int, found: bool) {
	family := ""
	if entry.ft_face.family_name != nil do family = string(entry.ft_face.family_name)
	return fontconfig_font_for_text(grapheme, family, want_color, path_buf)
}

// fontconfig_font_for_text returns the file and face index of the font
// Fontconfig ranks first for family (may be empty) among the fonts that map
// every code point of text that needs a glyph (props.odin: needs_glyph).
// want_color adds color=true to the pattern; fontconfig 2.18.3 src/fcmatch.c:359-373
// ranks COLOR before CHARSET and FAMILY in "Canonical match priority order".
// The path is written into path_buf (NUL not included); found is false when
// no font covers text, text is invalid UTF-8, or path_buf is too small.
// Shared with src/platform/font (Term's per-code-point discovery).
fontconfig_font_for_text :: proc(text: string, family: string, want_color: bool, path_buf: []u8) -> (path: string, index: int, found: bool) {
	return _fontconfig_query_text(text, family, .Color if want_color else .Any, path_buf)
}

@(private)
_fontconfig_query_text :: proc(text: string, family: string, want: Color_Want, path_buf: []u8) -> (path: string, index: int, found: bool) {
	if len(text) == 0 do return "", 0, false
	if ffi.FcInit() == ffi.FcFalse do return "", 0, false

	pat := ffi.FcPatternCreate()
	if pat == nil do return "", 0, false
	defer ffi.FcPatternDestroy(pat)

	if len(family) > 0 {
		if len(family) >= MAX_FAMILY_BYTES do return "", 0, false
		fam: [MAX_FAMILY_BYTES]u8
		copy(fam[:], family)
		if ffi.FcPatternAddString(pat, ffi.FC_FAMILY, raw_data(fam[:])) == ffi.FcFalse do return "", 0, false
	}

	cs := ffi.FcCharSetCreate()
	if cs == nil do return "", 0, false
	needed := 0
	for i := 0; i < len(text); {
		r, size := utf8.decode_rune_in_string(text[i:])
		i += size
		if r == utf8.RUNE_ERROR && size == 1 {
			ffi.FcCharSetDestroy(cs)
			return "", 0, false
		}
		if !needs_glyph(r) do continue
		if ffi.FcCharSetAddChar(cs, ffi.FcChar32(r)) == ffi.FcFalse {
			ffi.FcCharSetDestroy(cs)
			return "", 0, false
		}
		needed += 1
	}
	// FcPatternAdd saves the value (doc/fcpattern.fncs), so our reference is
	// released right after.
	added := ffi.FcPatternAddCharSet(pat, ffi.FC_CHARSET, cs)
	ffi.FcCharSetDestroy(cs)
	if added == ffi.FcFalse do return "", 0, false

	if want == .Color && ffi.FcPatternAddBool(pat, ffi.FC_COLOR, ffi.FcTrue) == ffi.FcFalse do return "", 0, false
	if ffi.FcConfigSubstitute(nil, pat, .Pattern) == ffi.FcFalse do return "", 0, false
	ffi.FcDefaultSubstitute(pat)

	// trim = FcFalse: a font that covers the whole grapheme must not be elided
	// because earlier fonts together already covered its code points.
	result: ffi.FcResult
	set := ffi.FcFontSort(nil, pat, ffi.FcFalse, nil, &result)
	if set == nil do return "", 0, false
	defer ffi.FcFontSetDestroy(set)

	for i in 0 ..< int(set.nfont) {
		font := set.fonts[i]
		if want == .No_Color {
			is_col: ffi.FcBool
			if ffi.FcPatternGetBool(font, ffi.FC_COLOR, 0, &is_col) == .Match && is_col == ffi.FcTrue do continue
		}
		if needed > 0 {
			fcs: ^ffi.FcCharSet
			if ffi.FcPatternGetCharSet(font, ffi.FC_CHARSET, 0, &fcs) != .Match || fcs == nil do continue
			if !_charset_covers(fcs, text) do continue
		}
		file: [^]ffi.FcChar8
		if ffi.FcPatternGetString(font, ffi.FC_FILE, 0, &file) != .Match || file == nil do continue
		idx: c.int
		if ffi.FcPatternGetInteger(font, ffi.FC_INDEX, 0, &idx) != .Match do idx = 0
		n := 0
		for file[n] != 0 do n += 1
		if n == 0 || n >= len(path_buf) do continue
		copy(path_buf, file[:n])
		// FC_INDEX is passed to FT_New_Face unchanged.
		return string(path_buf[:n]), int(idx), true
	}
	return "", 0, false
}

@(private = "file")
_charset_covers :: proc(fcs: ^ffi.FcCharSet, text: string) -> bool {
	for r in text {
		if !needs_glyph(r) do continue
		if ffi.FcCharSetHasChar(fcs, ffi.FcChar32(r)) == ffi.FcFalse do return false
	}
	return true
}
