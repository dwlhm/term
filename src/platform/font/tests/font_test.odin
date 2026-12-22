package platform_font_tests

import "core:os"
import "core:strings"
import "core:testing"
import font "../"
import tc "../../../../packages/text/core"
import ffi "../../../../packages/text/core/ffi"

@test
test_resolve_font_path :: proc(t: ^testing.T) {
	geist_mono, gm_ok := font.resolve_font_path("assets/fonts/GeistMonoNerdFont-Regular.otf", context.temp_allocator)
	testing.expect(t, gm_ok, "assets/fonts/GeistMonoNerdFont-Regular.otf should resolve")
	testing.expect(t, os.is_file(geist_mono), "resolved GeistMonoNerdFont path must exist on disk")

	geist_sans, gs_ok := font.resolve_font_path("assets/fonts/Geist-Regular.ttf", context.temp_allocator)
	testing.expect(t, gs_ok, "assets/fonts/Geist-Regular.ttf should resolve")
	testing.expect(t, os.is_file(geist_sans), "resolved Geist-Regular path must exist on disk")

	resolved, ok := font.resolve_font_path("assets/fonts/MapleMono-NF-Regular.ttf", context.temp_allocator)
	testing.expect(t, ok, "assets/fonts/MapleMono-NF-Regular.ttf should resolve")
	testing.expect(t, os.is_file(resolved), "resolved font path must exist on disk")

	fallback_res, fok := font.resolve_font_path("assets/fonts/SymbolsNerdFontMono-Regular.ttf", context.temp_allocator)
	testing.expect(t, fok, "assets/fonts/SymbolsNerdFontMono-Regular.ttf should resolve")
	testing.expect(t, os.is_file(fallback_res), "resolved symbols font must exist on disk")

	_, nok := font.resolve_font_path("assets/fonts/NonExistentFont-xyz.ttf", context.temp_allocator)
	testing.expect(t, !nok, "non-existent font must return false")
}

@test
test_font_context_lifecycle :: proc(t: ^testing.T) {
	fc: font.Font_Context
	ok := font.font_context_init(&fc, 24.0, .Mono)
	testing.expect(t, ok, "font_context_init should succeed with bundled/system fonts")
	testing.expect(t, fc.has_font, "font_context must have primary font")
	testing.expect(t, strings.has_suffix(fc.active_path, "GeistMonoNerdFont-Regular.otf"), "primary terminal font must be GeistMonoNerdFont-Regular.otf")
	defer font.font_context_destroy(&fc)

	// Verify primary font has standard ASCII codepoints and Nerd Font PUA
	testing.expect(t, font.font_has_codepoint(&fc, 'A'), "font must have ASCII 'A'")
	testing.expect(t, font.font_has_codepoint(&fc, 'z'), "font must have ASCII 'z'")
	testing.expect(t, font.font_has_codepoint(&fc, 0xE0B0), "font must have Powerline PUA U+E0B0")

	ui_fc: font.Font_Context
	ui_ok := font.font_context_init(&ui_fc, 24.0, .Sans)
	testing.expect(t, ui_ok, "UI font_context_init (.Sans) should succeed")
	testing.expect(t, strings.has_suffix(ui_fc.active_path, "Geist-Regular.ttf"), "primary UI font must be Geist-Regular.ttf")
	defer font.font_context_destroy(&ui_fc)
	testing.expect(t, font.font_has_codepoint(&ui_fc, 'M'), "UI font must have ASCII 'M'")
	testing.expect(t, font.font_has_codepoint(&ui_fc, 0x2715), "UI font chain must cover U+2715 close glyph")

	ui_gam: font.Glyph_Atlas_Manager
	testing.expect(t, font.glyph_atlas_init(&ui_gam, &ui_fc), "UI glyph_atlas_init must succeed")
	defer font.glyph_atlas_destroy(&ui_gam)
	slot_i, _ := font.glyph_atlas_lookup_slot('i')
	slot_w, _ := font.glyph_atlas_lookup_slot('W')
	testing.expect(t, ui_gam.atlas.slots[slot_i].advance < ui_gam.atlas.slots[slot_w].advance,
		"Geist Sans UI atlas must record proportional advance ('i' < 'W')")
}

@test
test_os_font_discovery_and_cascade :: proc(t: ^testing.T) {
	// 1. Operating system fixed-pitch font
	fixed_path, ok := font.platform_query_os_fixed_pitch_font(context.temp_allocator)
	testing.expect(t, ok, "platform_query_os_fixed_pitch_font must resolve on this OS")
	testing.expect(t, os.is_file(fixed_path), "resolved OS fixed pitch font must exist on disk")

	// 2. Operating system cascade list
	cascades := font.platform_query_os_cascade_fonts(12, context.temp_allocator)
	testing.expect(t, len(cascades) > 0, "platform_query_os_cascade_fonts must return at least 1 font")
	for p in cascades {
		testing.expect(t, os.is_file(p), "each cascade font path must exist on disk")
	}
}

@test
test_arabic_coverage_via_os_cascade :: proc(t: ^testing.T) {
	fc: font.Font_Context
	ok := font.font_context_init(&fc, 24.0)
	testing.expect(t, ok, "font_context_init must succeed")
	defer font.font_context_destroy(&fc)

	// Arabic BEH (U+0628) and NOON (U+0646) must resolve via the OS cascade (e.g. Geeza Pro)
	testing.expect(t, font.font_has_codepoint(&fc, 0x0628), "Arabic BEH must be covered via dynamic fallback")
	testing.expect(t, font.font_has_codepoint(&fc, 0x0646), "Arabic NOON must be covered via dynamic fallback")

	// Arabic presentation forms (e.g. BEH isolated / initial U+FE8F / U+FE91)
	testing.expect(t, font.font_has_codepoint(&fc, 0xFE8F), "Arabic presentation form must be covered")
}

@test
test_arabic_harfbuzz_shaping :: proc(t: ^testing.T) {
	fc: font.Font_Context
	ok := font.font_context_init(&fc, 24.0)
	testing.expect(t, ok, "font_context_init must succeed")
	defer font.font_context_destroy(&fc)

	// Find the text/core face covering Arabic BEH
	face := font._font_face_for_codepoint(&fc, 0x0628)
	testing.expect(t, face != 0, "must have a font face covering Arabic")
	if face == 0 do return

	// Shape a 2-letter Arabic connected sequence: BEH (0x0628) + YEH (0x064A) via packages/text/core
	style := tc.Style{face = face, size_px = fc.pixel_size, direction = .RTL}
	line, serr := tc.shape_line(&fc.lib, "\u0628\u064a", style)
	testing.expect_value(t, serr, tc.Error.None)
	testing.expect(t, len(line.glyphs) > 0, "shaped Arabic sequence must produce glyphs")

	// Verify contextual joining: the shaped glyph IDs must differ from raw unshaped BEH
	unshaped_beh := tc.face_glyph_index(&fc.lib, face, 0x0628)
	beh_changed := false
	for g in line.glyphs {
		if g.cluster == 0 && g.glyph_id != unshaped_beh {
			beh_changed = true
			break
		}
	}
	testing.expect(t, beh_changed || len(line.glyphs) != 2,
		"HarfBuzz must shape connected Arabic contextual forms instead of isolated glyphs")
}

@test
test_lazy_codepoint_discovery :: proc(t: ^testing.T) {
	when ODIN_OS != .Darwin do return
	fc: font.Font_Context
	testing.expect(t, font.font_context_init(&fc, 24.0), "font_context_init must succeed")
	defer font.font_context_destroy(&fc)
	testing.expect(t, fc.fallback_count <= font.FALLBACK_INIT_LIMIT, "startup cascade must leave slots for lazy discovery")

	// Media-control glyphs (U+23F4..23FA) live only in STIXTwoMath, outside the startup cascade.
	for cp in ([]u32{0x23F5, 0x23F4, 0x23FA, 0x23BF}) {
		testing.expectf(t, font.font_has_codepoint(&fc, cp), "U+%04X must resolve via per-codepoint discovery", cp)
	}

	pixels := make([]u8, 128 * 128)
	defer delete(pixels)
	font.font_rasterize_codepoint(&fc, 0x23F5, pixels, 128, 0, 0, 128, 128)
	inked := false
	for p in pixels do if p > 0 { inked = true; break }
	testing.expect(t, inked, "U+23F5 must rasterize visible ink")
}

@test
test_unresolvable_codepoint_is_cached_miss :: proc(t: ^testing.T) {
	fc: font.Font_Context
	testing.expect(t, font.font_context_init(&fc, 24.0), "font_context_init must succeed")
	defer font.font_context_destroy(&fc)

	before := fc.fallback_count
	// U+0378 is unassigned: no font may claim it, and repeated lookups must not grow the chain.
	for _ in 0..<3 {
		testing.expect(t, !font.font_has_codepoint(&fc, 0x0378), "unassigned codepoint must miss")
	}
	testing.expect(t, !font.font_has_codepoint(&fc, 0xD800), "lone surrogate must miss")
	testing.expect_value(t, fc.fallback_count, before)
	testing.expect_value(t, fc.miss_cache[0x0378 % font.FONT_MISS_CACHE_SIZE], u32(0x0378 + 1))

	// Cluster whose base has no face falls through to the codepoint path without re-locking.
	pixels := make([]u8, 64 * 64)
	defer delete(pixels)
	font.font_rasterize_cluster_into(&fc, []rune{0x0378, 0x0301}, pixels, 64, 0, 0, 64, 64, false)
}

@test
test_text_chain_excludes_color_faces :: proc(t: ^testing.T) {
	fc: font.Font_Context
	testing.expect(t, font.font_context_init(&fc, 24.0), "font_context_init must succeed")
	defer font.font_context_destroy(&fc)

	// Text-default symbols (⏺ ➡) must resolve to an outline face: sbix glyphs rasterize blank.
	pixels := make([]u8, 128 * 128)
	defer delete(pixels)
	for cp in ([]u32{0x23FA, 0x27A1}) {
		testing.expectf(t, font.font_has_codepoint(&fc, cp), "U+%04X must resolve", cp)
		for &p in pixels do p = 0
		font.font_rasterize_codepoint(&fc, cp, pixels, 128, 0, 0, 128, 128)
		inked := false
		for p in pixels do if p > 0 { inked = true; break }
		testing.expectf(t, inked, "U+%04X must rasterize visible ink", cp)
	}
	for i in 0..<fc.fallback_count {
		testing.expectf(t, !tc.face_is_color(&fc.lib, fc.fallbacks[i]), "color face in text chain: %s", fc.fallback_paths[i])
	}
}

@test
test_emoji_cluster_presentation :: proc(t: ^testing.T) {
	testing.expect(t, font.is_emoji_cluster([]rune{0x23FA, 0xFE0F}), "VS16 requests emoji presentation")
	testing.expect(t, !font.is_emoji_cluster([]rune{0x231A, 0xFE0E}), "VS15 forces text presentation on ⌚")
	testing.expect(t, !font.is_emoji_cluster([]rune{0x00A9, 0x0301}), "© with a combining mark stays text")
	testing.expect(t, font.is_emoji_cluster([]rune{0x1F3F3, 0xFE0F, 0x200D, 0x1F308}), "ZWJ flag sequence is emoji")
}

// Per-code-point discovery: CoreText on macOS, Fontconfig on Linux (TC3; before
// it, Linux always failed). On Linux the font must also load in FreeType at
// face 0 (what Term's _try_append_fallback loads) and map the code point.
@test
test_query_font_for_codepoint_cjk :: proc(t: ^testing.T) {
	path, ok := font.platform_query_font_for_codepoint(0x65E5, context.temp_allocator, .Mono)
	testing.expect(t, ok, "a font for U+65E5 must be found")
	testing.expect(t, os.is_file(path), "the font for U+65E5 must exist on disk")

	when ODIN_OS == .Linux {
		lib: ffi.FT_Library
		testing.expect_value(t, ffi.FT_Init_FreeType(&lib), ffi.FT_Error(0))
		defer ffi.FT_Done_FreeType(lib)
		face: ffi.FT_Face
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		testing.expect_value(t, ffi.FT_New_Face(lib, cpath, 0, &face), ffi.FT_Error(0))
		if face == nil do return
		defer ffi.FT_Done_Face(face)
		testing.expect(t, ffi.FT_Get_Char_Index(face, 0x65E5) != 0, "face 0 must map U+65E5")

		_, bad_ok := font.platform_query_font_for_codepoint(0xD800, context.temp_allocator, .Mono)
		testing.expect(t, !bad_ok, "a surrogate code point has no font")
		_, none_ok := font.platform_query_font_for_codepoint(0x10FFFD, context.temp_allocator, .Mono)
		testing.expect(t, !none_ok, "no installed font maps U+10FFFD (private use)")
	}
}

when ODIN_OS == .Darwin {
@test
test_darwin_cjk_fallback_freetype_loadable :: proc(t: ^testing.T) {
	lib: ffi.FT_Library
	testing.expect_value(t, ffi.FT_Init_FreeType(&lib), ffi.FT_Error(0))
	defer ffi.FT_Done_FreeType(lib)

	cjk_cps := []u32{0x65E5, 0x672C, 0x4E2D} // '日', '本', '中'
	for style in ([]font.Font_Style_Class{.Mono, .Sans}) {
		for cp in cjk_cps {
			path, ok := font.darwin_query_font_for_codepoint(cp, context.temp_allocator, style)
			testing.expectf(t, ok, "darwin_query_font_for_codepoint(U+%04X, %v) must succeed", cp, style)
			if !ok do continue

			cpath := strings.clone_to_cstring(path, context.temp_allocator)
			face: ffi.FT_Face
			ft_err := ffi.FT_New_Face(lib, cpath, 0, &face)
			testing.expectf(t, ft_err == 0 && face != nil,
				"U+%04X (%v) returned %q which FreeType failed to open (err=%v)", cp, style, path, ft_err)
			if face != nil {
				defer ffi.FT_Done_Face(face)
				testing.expectf(t, ffi.FT_Get_Char_Index(face, ffi.FT_ULong(cp)) != 0,
					"U+%04X (%v) returned %q face 0 which does not map the codepoint", cp, style, path)
				testing.expectf(t, face.face_flags & ffi.FT_FACE_FLAG_COLOR == 0,
					"U+%04X (%v) returned color face %q", cp, style, path)
			}
		}
	}

	// Reject surrogates and unmapped private-use / unassigned codepoints
	_, bad_ok := font.darwin_query_font_for_codepoint(0xD800, context.temp_allocator, .Mono)
	testing.expect(t, !bad_ok, "a surrogate codepoint must not resolve")
	_, none_ok := font.darwin_query_font_for_codepoint(0x0378, context.temp_allocator, .Mono)
	testing.expect(t, !none_ok, "unassigned U+0378 must not resolve")

	// End-to-end Font_Context coverage and rasterization
	fc: font.Font_Context
	testing.expect(t, font.font_context_init(&fc, 24.0, .Mono), "font_context_init must succeed")
	defer font.font_context_destroy(&fc)
	pixels := make([]u8, 128 * 128)
	defer delete(pixels)
	for cp in cjk_cps {
		testing.expectf(t, font.font_has_codepoint(&fc, cp), "Font_Context must cover U+%04X", cp)
		for &p in pixels do p = 0
		font.font_rasterize_codepoint(&fc, cp, pixels, 128, 0, 0, 128, 128, true)
		inked := false
		for p in pixels do if p > 0 { inked = true; break }
		testing.expectf(t, inked, "U+%04X must rasterize visible ink", cp)
	}
}
}

@test
test_emoji_atlas_backed_by_text_core :: proc(t: ^testing.T) {
	ea: font.Emoji_Atlas_Manager
	testing.expect(t, font.emoji_atlas_init(&ea, 24.0), "emoji_atlas_init must succeed")
	defer font.emoji_atlas_destroy(&ea)
	if !ea.has_font do return

	testing.expect(t, font.emoji_atlas_has_codepoint(&ea, 0x1F600), "emoji font must cover U+1F600")
	g, ok := font.emoji_atlas_get(&ea, 0x1F600)
	testing.expect(t, ok, "emoji_atlas_get(U+1F600) must succeed")
	testing.expect(t, g.width > 0 && g.height > 0, "emoji bitmap must have positive dimensions")
	testing.expect(t, ea.gpu_dirty, "packing an emoji must mark atlas dirty")

	// ZWJ sequence (man astronaut: 1F468 200D 1F680).
	zwj := [?]rune{0x1F468, 0x200D, 0x1F680}
	gz, okz := font.emoji_atlas_get_runes(&ea, zwj[:])
	testing.expect(t, okz, "ZWJ emoji sequence must shape and rasterize via text/core")
	testing.expect(t, gz.width > 0 && gz.height > 0, "ZWJ emoji must have positive dimensions")

	// Reset at a new size reuses the loaded text/core face without reloading from disk.
	testing.expect(t, font.emoji_atlas_reset(&ea, 32.0), "emoji_atlas_reset must succeed")
	g2, ok2 := font.emoji_atlas_get(&ea, 0x1F600)
	testing.expect(t, ok2 && g2.width > 0 && g2.height > 0, "emoji_atlas_get after reset must succeed")
}

@test
test_font_context_set_primary_font :: proc(t: ^testing.T) {
	fc: font.Font_Context
	testing.expect(t, font.font_context_init(&fc, 24.0, .Mono), "font_context_init must succeed")
	defer font.font_context_destroy(&fc)

	maple, ok := font.resolve_font_path("assets/fonts/MapleMono-NF-Regular.ttf", context.temp_allocator)
	testing.expect(t, ok, "MapleMono-NF-Regular.ttf must resolve")
	if !ok do return

	testing.expect(t, font.font_context_set_primary_font(&fc, maple, 28.0), "switching primary font must succeed")
	testing.expect(t, strings.has_suffix(fc.active_path, "MapleMono-NF-Regular.ttf"), "active_path must update")
	testing.expect_value(t, fc.pixel_size, f32(28.0))
	testing.expect(t, fc.metrics.cell_width > 0 && fc.metrics.cell_height > 0, "metrics must be recomputed")
	testing.expect(t, !font.font_context_set_primary_font(&fc, "assets/fonts/DoesNotExist.ttf", 28.0),
		"missing font must fail without clobbering active_path")
	testing.expect(t, strings.has_suffix(fc.active_path, "MapleMono-NF-Regular.ttf"), "active_path must stay intact on error")
}
