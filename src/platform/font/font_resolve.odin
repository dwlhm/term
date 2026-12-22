package platform_font

// Per-Codepoint Face Resolution & Lazy OS Fallback Discovery
// Platform Font Subsystem (src/platform/font/*).
//
// Invariant: the startup cascade cannot cover all of Unicode, so a codepoint
// missing from every loaded face asks the OS which font covers it and appends
// that face once. Misses the OS cannot satisfy are remembered in a fixed-size
// direct-mapped cache so blank cells never re-query the OS per frame.
// Callers must hold `fc.font_mutex` (the async rasterizer shares the chain).

import "core:strings"
import tc "../../../packages/text/core"

FONT_MISS_CACHE_SIZE :: 256
// Slots left free after startup for codepoints discovered on demand.
FALLBACK_INIT_LIMIT :: MAX_FALLBACKS - 12

_font_face_for_codepoint :: proc(fc: ^Font_Context, cp: u32) -> tc.Face {
	if fc == nil || !fc.lib_ready do return 0
	if fc.has_font && tc.face_glyph_index(&fc.lib, fc.primary_face, rune(cp)) != 0 do return fc.primary_face
	for i in 0 ..< fc.fallback_count {
		if tc.face_glyph_index(&fc.lib, fc.fallbacks[i], rune(cp)) != 0 do return fc.fallbacks[i]
	}
	return _discover_face_for_codepoint(fc, cp)
}

@(private = "file")
_discover_face_for_codepoint :: proc(fc: ^Font_Context, cp: u32) -> tc.Face {
	if !fc.has_font || cp < 0x20 || cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF) do return 0
	slot := &fc.miss_cache[cp % FONT_MISS_CACHE_SIZE]
	if slot^ == cp + 1 do return 0

	path, ok := platform_query_font_for_codepoint(cp, context.allocator, fc.style_class)
	defer delete(path)
	if ok && _try_append_fallback(fc, path) {
		face := fc.fallbacks[fc.fallback_count - 1]
		if tc.face_glyph_index(&fc.lib, face, rune(cp)) != 0 do return face
	}
	slot^ = cp + 1
	return 0
}

// _try_append_fallback loads `path` into the next free fallback slot unless it
// is already in the chain or is a color-bitmap face (sbix/CBDT glyphs rasterize
// blank in the grayscale atlas; color emoji go through Emoji_Atlas_Manager).
// A new face can cover earlier misses, so it resets the miss cache.
_try_append_fallback :: proc(fc: ^Font_Context, path: string) -> bool {
	if fc.fallback_count >= MAX_FALLBACKS || len(path) == 0 || !fc.lib_ready do return false
	if path == fc.active_path do return false
	for i in 0 ..< fc.fallback_count {
		if fc.fallback_paths[i] == path do return false
	}
	face, err := tc.face_load(&fc.lib, path)
	if err != .None do return false
	if tc.face_is_color(&fc.lib, face) {
		return false
	}
	fc.fallbacks[fc.fallback_count] = face
	fc.fallback_paths[fc.fallback_count] = strings.clone(path)
	fc.fallback_count += 1
	fc.miss_cache = {}
	return true
}
