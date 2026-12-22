package text_core_tests

// TC3 system fallback: fallback_system on the base test font (Noto Sans, which
// has no CJK, Arabic or emoji glyphs) must find OS fonts for all of them.
// macOS: CoreText with the fonts macOS ships. Linux: Fontconfig with the fonts
// `make test-text-core-linux` installs (Noto Sans, Noto Sans CJK, Noto Sans
// Arabic in noto-fonts, Noto Color Emoji). Windows: DirectWrite with the fonts
// Windows ships (Segoe UI, Yu Gothic / Microsoft YaHei, Segoe UI Emoji with
// COLR tables, which set FT_FACE_FLAG_COLOR in FreeType 2.14.3).

import "core:mem"
import "core:testing"
import core ".."
import seg "../../segment"

SYSTEM_MIXED_TEXT :: "Latin 日本語 العربية \U0001F600\U0001F44D\U0001F3FD\u2764\uFE0F\U0001F1EE\U0001F1E9"

@(private = "file")
_glyph_at :: proc(line: core.Line, byte_offset: int) -> (core.Glyph, bool) {
	for g in line.glyphs {
		if int(g.cluster) == byte_offset do return g, true
	}
	return {}, false
}

// _is_color_glyph rasterizes g: color faces give premultiplied BGRA bitmaps.
@(private = "file")
_is_color_glyph :: proc(lib: ^core.Library, g: core.Glyph, style: core.Style) -> bool {
	bmp, err := core.glyph_raster(lib, g, style)
	return err == .None && bmp.format == .BGRA8_Premultiplied && bmp.width > 0
}

@(private = "file")
_index_of :: proc(s, sub: string) -> int {
	for i in 0 ..= len(s) - len(sub) {
		if s[i:i + len(sub)] == sub do return i
	}
	return -1
}

when ODIN_OS == .Darwin || ODIN_OS == .Linux || ODIN_OS == .Windows {

@(test)
test_system_fallback_mixed_scripts_and_emoji :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)
	base, err := core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, err, core.Error.None)
	if err != .None do return
	testing.expect_value(t, core.fallback_system(&lib, base), core.Error.None)
	// A second call is a no-op.
	testing.expect_value(t, core.fallback_system(&lib, base), core.Error.None)

	style := core.Style{face = base, size_px = 18}
	glyphs: [256]core.Glyph
	carets: [128]f32
	text := SYSTEM_MIXED_TEXT
	line, shape_err := core.shape_line(&lib, text, style, glyphs[:], carets[:])
	testing.expect_value(t, shape_err, core.Error.None)
	if shape_err != .None do return
	testing.expect_value(t, line.missing_graphemes, 0)
	testing.expect_value(t, line.over_capacity_graphemes, 0)

	graphemes := 0
	for pos := 0; pos < len(text); graphemes += 1 do pos = seg.grapheme_next(text, pos)
	testing.expect_value(t, len(line.carets), graphemes + 1)
	testing.expect_value(t, line.carets[len(line.carets) - 1], line.width)
	for g in line.glyphs do testing.expectf(t, g.glyph_id != 0, "glyph at byte %d is .notdef", g.cluster)

	latin, ok0 := _glyph_at(line, 0)
	cjk, ok1 := _glyph_at(line, _index_of(text, "日"))
	arabic, ok2 := _glyph_at(line, _index_of(text, "ع"))
	emoji, ok3 := _glyph_at(line, _index_of(text, "\U0001F600"))
	heart, ok4 := _glyph_at(line, _index_of(text, "\u2764\uFE0F"))
	testing.expect(t, ok0 && ok1 && ok2 && ok3 && ok4, "a glyph starts each probed grapheme")
	testing.expect_value(t, latin.face, base)
	testing.expect(t, cjk.face != base, "CJK comes from an OS fallback face")
	testing.expect(t, arabic.face != base, "Arabic comes from an OS fallback face")
	testing.expect(t, emoji.face != base && _is_color_glyph(&lib, emoji, style), "emoji comes from a color face")
	testing.expect(t, _is_color_glyph(&lib, heart, style), "U+2764 U+FE0F comes from a color face")

	// Faces are loaded once: shaping again adds none, and allocates nothing.
	faces_after_warmup := lib.face_count
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	prev_alloc, prev_temp := context.allocator, context.temp_allocator
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	for _ in 0 ..< 10 {
		l, e := core.shape_line(&lib, text, style, glyphs[:], carets[:])
		testing.expect_value(t, e, core.Error.None)
		testing.expect_value(t, l.missing_graphemes, 0)
	}
	// A code point no installed font has (U+10FFFD, private use) stays missing,
	// asks the OS once (miss cache), and allocates nothing after that.
	_, warm_err := core.shape_line(&lib, "a\U0010FFFD", style, glyphs[:], carets[:])
	testing.expect_value(t, warm_err, core.Error.None)
	for _ in 0 ..< 10 {
		l, e := core.shape_line(&lib, "a\U0010FFFD", style, glyphs[:], carets[:])
		testing.expect_value(t, e, core.Error.None)
		testing.expect_value(t, l.missing_graphemes, 1)
	}
	context.allocator, context.temp_allocator = prev_alloc, prev_temp
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, lib.face_count, faces_after_warmup)
}

@(test)
test_system_fallback_over_capacity_reported :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib, core.Config{max_faces = 1}), core.Error.None)
	defer core.library_destroy(&lib)
	base, err := core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, err, core.Error.None)
	if err != .None do return
	testing.expect_value(t, core.fallback_system(&lib, base), core.Error.None)

	style := core.Style{face = base, size_px = 18}
	glyphs: [64]core.Glyph
	carets: [64]f32
	for _ in 0 ..< 3 { // the miss cache keeps reporting it
		line, e := core.shape_line(&lib, "ab日本", style, glyphs[:], carets[:])
		testing.expect_value(t, e, core.Error.None)
		testing.expect_value(t, line.missing_graphemes, 2)
		testing.expect_value(t, line.over_capacity_graphemes, 2)
	}
	testing.expect_value(t, lib.face_count, 1)
}

}
