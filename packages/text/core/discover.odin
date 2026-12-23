package text_core

// Cross-platform OS font discovery: default system font, name lookup,
// fallback cascade list, and per-codepoint discovery.
//
// Backends:
//   - macOS:   CoreText (discover_darwin.odin)
//   - Linux:   Fontconfig (discover_linux.odin)
//   - Windows: DirectWrite (discover_windows.odin)
//   - Other:   no-op stubs (discover_other.odin)

// System_Font_Class selects between the OS default monospace and sans-serif
// UI font classes.
System_Font_Class :: enum u8 {
	Mono,
	Sans,
}

// Font_Match identifies an installed font file and its FreeType face index.
Font_Match :: struct {
	path:       string,
	face_index: int,
}

// system_font_default resolves the OS default font for class and writes its
// file path into path_buf (without NUL). Returns ok=false if unavailable or
// path_buf is too small.
@(require_results)
system_font_default :: proc(class: System_Font_Class, path_buf: []u8) -> (match: Font_Match, ok: bool) {
	if len(path_buf) == 0 do return {}, false
	return _os_font_default(class, path_buf)
}

// system_font_by_name resolves an installed font by family or PostScript name
// and writes its file path into path_buf (without NUL). Returns ok=false if
// name is empty, not installed, or path_buf is too small.
@(require_results)
system_font_by_name :: proc(name: string, path_buf: []u8) -> (match: Font_Match, ok: bool) {
	if len(name) == 0 || len(path_buf) == 0 do return {}, false
	return _os_font_by_name(name, path_buf)
}

// system_font_cascade returns up to max_count deduplicated OS fallback fonts
// for class. Each Font_Match.path and the returned slice are allocated with
// allocator.
@(require_results)
system_font_cascade :: proc(class: System_Font_Class, max_count: int, allocator := context.allocator) -> []Font_Match {
	if max_count <= 0 do return nil
	return _os_font_cascade(class, max_count, allocator)
}

// system_font_for_codepoint asks the OS which installed font maps cp,
// respecting want_color (true = color/emoji face, false = non-color outline
// face). Passing an initialized lib reuses its FT_Library when FreeType
// verification is needed; lib may be nil. The path is written into path_buf
// (without NUL).
@(require_results)
system_font_for_codepoint :: proc(
	lib:        ^Library,
	cp:         rune,
	class:      System_Font_Class,
	want_color: bool,
	path_buf:   []u8,
) -> (match: Font_Match, ok: bool) {
	if cp < 0 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) do return {}, false
	if len(path_buf) == 0 do return {}, false
	return _os_font_for_codepoint(lib, cp, class, want_color, path_buf)
}
