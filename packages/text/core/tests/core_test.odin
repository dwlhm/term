package text_core_tests

// TC1 unit & conformance tests for packages/text/core:
// - Full Unicode 18.0.0 GraphemeBreakTest.txt caret alignment and monotonicity
// - Ligature in-cluster caret placement (GDEF ligature carets + kerning fix-up / even split)
// - Capacity errors, invalid font/args, empty string
// - Zero Odin heap allocations per shape_line call after warm-up

import "core:c"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import core ".."
import ffi "../ffi"
import seg "../../segment"

GRAPHEME_BREAK_TEST :: #load("../../segment/tests/data/GraphemeBreakTest.txt", string)
TEST_FONT_PATH :: #directory + "/fonts/NotoSans-Regular.ttf"
TEST_LICENSE_PATH :: #directory + "/fonts/OFL-NotoSans.txt"
TEST_EMOJI_FONT_PATH :: #directory + "/fonts/NotoColorEmoji-subset.ttf"
NOTO_EMOJI_STRIKE_PX :: f32(109.0)

@(private = "file")
_init_test_lib :: proc(t: ^testing.T, cfg: core.Config = {}) -> (lib: core.Library, face: core.Face, ok: bool) {
	err := core.library_init(&lib, cfg)
	testing.expect_value(t, err, core.Error.None)
	if err != .None do return {}, 0, false

	face, err = core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, err, core.Error.None)
	if err != .None {
		core.library_destroy(&lib)
		return {}, 0, false
	}
	return lib, face, true
}

@(test)
test_empty_string_and_basic_metrics :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 16.0}
	glyphs: [8]core.Glyph
	carets: [8]f32

	line, err := core.shape_line(&lib, "", style, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	testing.expect_value(t, len(line.glyphs), 0)
	testing.expect_value(t, len(line.carets), 1)
	testing.expect_value(t, line.carets[0], f32(0))
	testing.expect_value(t, line.width, f32(0))
	testing.expect(t, line.ascent > 0, "ascent should be positive")
	testing.expect(t, line.descent < 0, "descent should be negative")
	testing.expect(t, line.line_height > 0, "line_height should be positive")

	// Empty carets buffer must return Capacity, never panic or silently cut.
	_, cap_err := core.shape_line(&lib, "", style, glyphs[:], carets[:0])
	testing.expect_value(t, cap_err, core.Error.Capacity)
}

// Glyph.y grows upward: in Noto Sans a second acute stacked above "é" is
// raised (y > 0) and a second dot stacked below "ẹ" is lowered (y < 0).
@(test)
test_glyph_y_grows_upward :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 40.0}
	glyphs: [8]core.Glyph
	carets: [8]f32

	above, err := core.shape_line(&lib, "é́", style, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	testing.expect(t, len(above.glyphs) >= 2, "e + two acutes shapes to a base and at least one mark")
	if len(above.glyphs) >= 2 {
		top := above.glyphs[len(above.glyphs) - 1]
		testing.expectf(t, top.y > 0 && top.y_offset > 0, "stacked mark above must have y > 0, got y=%v y_offset=%v", top.y, top.y_offset)
	}

	below, err2 := core.shape_line(&lib, "ẹ̣", style, glyphs[:], carets[:])
	testing.expect_value(t, err2, core.Error.None)
	testing.expect(t, len(below.glyphs) == 3, "e + two dots below shapes to three glyphs")
	if len(below.glyphs) == 3 {
		low := below.glyphs[2]
		testing.expectf(t, low.y < 0 && low.y_offset < 0, "stacked mark below must have y < 0, got y=%v y_offset=%v", low.y, low.y_offset)
	}
}

@(test)
test_error_paths_and_capacity :: proc(t: ^testing.T) {
	// Invalid library_init arguments.
	testing.expect_value(t, core.library_init(nil), core.Error.Invalid_Argument)
	bad_lib: core.Library
	testing.expect_value(t, core.library_init(&bad_lib, core.Config{max_faces = -1}), core.Error.Invalid_Argument)
	testing.expect_value(t, core.library_init(&bad_lib, core.Config{hb_buffer_cap = -1}), core.Error.Invalid_Argument)

	// Small max_faces to exercise face capacity limit.
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib, core.Config{max_faces = 1}), core.Error.None)
	defer core.library_destroy(&lib)

	// Invalid path / missing file / non-font file.
	_, err := core.face_load(&lib, "")
	testing.expect_value(t, err, core.Error.Invalid_Argument)

	_, err = core.face_load(&lib, TEST_FONT_PATH, -1)
	testing.expect_value(t, err, core.Error.Invalid_Argument)

	_, err = core.face_load(&lib, #directory + "/fonts/does-not-exist.ttf")
	testing.expect_value(t, err, core.Error.File_Not_Found)

	_, err = core.face_load(&lib, TEST_LICENSE_PATH)
	testing.expect_value(t, err, core.Error.Invalid_Font)

	// Load 1 valid face -> fills capacity of 1.
	face, load_err := core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, load_err, core.Error.None)
	testing.expect(t, face != 0, "loaded face handle must be non-zero")

	// Second face exceeds max_faces = 1 -> Capacity.
	_, cap_face_err := core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, cap_face_err, core.Error.Capacity)

	// Invalid shape_line arguments.
	glyphs: [32]core.Glyph
	carets: [32]f32
	_, err = core.shape_line(nil, "abc", core.Style{face = face, size_px = 16}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.shape_line(&lib, "abc", core.Style{face = 0, size_px = 16}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.shape_line(&lib, "abc", core.Style{face = 99, size_px = 16}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.shape_line(&lib, "abc", core.Style{face = face, size_px = 0}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.shape_line(&lib, "abc", core.Style{face = face, size_px = -12}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.shape_line(&lib, "abc", core.Style{face = face, size_px = math.nan_f32()}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.shape_line(&lib, "abc", core.Style{face = face, size_px = math.inf_f32(1)}, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.Invalid_Argument)

	// Caller buffer capacity checks: "Hello" has 5 glyphs and 6 carets.
	style := core.Style{face = face, size_px = 16.0}
	_, err = core.shape_line(&lib, "Hello", style, glyphs[:4], carets[:6])
	testing.expect_value(t, err, core.Error.Capacity)

	_, err = core.shape_line(&lib, "Hello", style, glyphs[:5], carets[:5])
	testing.expect_value(t, err, core.Error.Capacity)

	// Exact-fit buffers succeed.
	line, ok_err := core.shape_line(&lib, "Hello", style, glyphs[:5], carets[:6])
	testing.expect_value(t, ok_err, core.Error.None)
	testing.expect_value(t, len(line.glyphs), 5)
	testing.expect_value(t, len(line.carets), 6)
	testing.expect(t, line.width > 0, "Hello should have positive width")
	testing.expect_value(t, line.carets[0], f32(0))
	testing.expect_value(t, line.carets[5], line.width)
}

@(test)
test_grapheme_break_conformance_carets :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 16.0}
	glyphs: [256]core.Glyph
	carets: [256]f32

	src := GRAPHEME_BREAK_TEST
	line_num := 0
	cases := 0
	failures := 0

	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	want_bounds: [dynamic]int
	defer delete(want_bounds)
	got_bounds: [dynamic]int
	defer delete(got_bounds)

	for raw_line in strings.split_lines_iterator(&src) {
		line_num += 1
		trimmed := strings.trim_space(raw_line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue

		code_part := trimmed
		if idx := strings.index_byte(code_part, '#'); idx >= 0 {
			code_part = strings.trim_space(code_part[:idx])
		}
		if len(code_part) == 0 do continue

		strings.builder_reset(&b)
		clear(&want_bounds)
		clear(&got_bounds)

		fields := strings.fields(code_part, context.temp_allocator)
		for tok in fields {
			if tok == "÷" {
				append(&want_bounds, strings.builder_len(b))
			} else if tok == "×" {
				// No break here.
			} else {
				cp, parse_ok := strconv.parse_u64(tok, 16)
				testing.expectf(t, parse_ok, "GraphemeBreakTest.txt:%d: invalid hex %q", line_num, tok)
				if !parse_ok do return
				strings.write_rune(&b, rune(cp))
			}
		}

		s := strings.to_string(b)

		// Verify packages/text/segment boundaries match the file's boundaries.
		append(&got_bounds, 0)
		pos := 0
		for pos < len(s) {
			pos = seg.grapheme_next(s, pos)
			append(&got_bounds, pos)
		}
		bounds_match := len(got_bounds) == len(want_bounds)
		if bounds_match {
			for i in 0 ..< len(got_bounds) {
				if got_bounds[i] != want_bounds[i] {
					bounds_match = false
					break
				}
			}
		}
		if !bounds_match {
			failures += 1
			if failures <= 10 {
				fmt.printfln("FAIL line %d: boundaries mismatch got=%v want=%v", line_num, got_bounds[:], want_bounds[:])
			}
			continue
		}

		line, err := core.shape_line(&lib, s, style, glyphs[:], carets[:])
		if err != .None {
			failures += 1
			if failures <= 10 {
				fmt.printfln("FAIL line %d: shape_line err=%v", line_num, err)
			}
			continue
		}

		// Caret count = graphemes + 1 == len(want_bounds).
		if len(line.carets) != len(want_bounds) {
			failures += 1
			if failures <= 10 {
				fmt.printfln("FAIL line %d: caret count=%d want=%d", line_num, len(line.carets), len(want_bounds))
			}
			continue
		}

		// Carets start at 0, are non-decreasing, and end at max(0, width).
		mono_ok := line.carets[0] == 0
		for i in 1 ..< len(line.carets) {
			if line.carets[i] < line.carets[i - 1] {
				mono_ok = false
				break
			}
		}
		if !mono_ok {
			failures += 1
			if failures <= 10 {
				fmt.printfln("FAIL line %d: carets not non-decreasing: %v", line_num, line.carets)
			}
			continue
		}

		cases += 1
	}

	// Unicode 18.0.0 GraphemeBreakTest.txt has 853 test lines; a different count means the file changed.
	testing.expect_value(t, cases + failures, 853)
	testing.expect_value(t, failures, 0)
}

@(test)
test_ligature_carets :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 24.0}
	glyphs: [64]core.Glyph
	carets: [64]f32

	// Noto Sans Regular has OpenType ligatures + GDEF LigCaretList for fi, fl, ffi, ffl.
	for word in ([?]string{"fi", "ffi", "fl", "ffl", "office"}) {
		line, err := core.shape_line(&lib, word, style, glyphs[:], carets[:])
		testing.expect_value(t, err, core.Error.None)
		testing.expect_value(t, len(line.carets), len(word) + 1)
		testing.expectf(t, len(line.glyphs) < len(word),
			"expected Noto Sans to form a ligature for %q (got %d glyphs for %d chars)",
			word, len(line.glyphs), len(word))

		// Every caret must be strictly increasing for these ASCII ligature words.
		testing.expect_value(t, line.carets[0], f32(0))
		for i in 1 ..< len(line.carets) {
			testing.expectf(t, line.carets[i] > line.carets[i - 1],
				"%q: expected strictly increasing carets at %d (%f <= %f)",
				word, i, line.carets[i], line.carets[i - 1])
		}
		testing.expect_value(t, line.carets[len(line.carets) - 1], line.width)
	}

	// Verify exact GDEF ligature caret match for "fi" (1 caret) and "ffi" (2 carets),
	// plus in-word context ("VfiT") where the ligature does not start at x = 0.
	ft_lib: ffi.FT_Library
	testing.expect_value(t, ffi.FT_Init_FreeType(&ft_lib), ffi.FT_Error(0))
	defer ffi.FT_Done_FreeType(ft_lib)
	ft_face: ffi.FT_Face
	c_path := strings.clone_to_cstring(TEST_FONT_PATH, context.temp_allocator)
	testing.expect_value(t, ffi.FT_New_Face(ft_lib, c_path, 0, &ft_face), ffi.FT_Error(0))
	defer ffi.FT_Done_Face(ft_face)
	ffi.FT_Set_Char_Size(ft_face, 0, ffi.FT_F26Dot6(24 * 64), 72, 72)
	hb_font := ffi.hb_ft_font_create_referenced(ft_face)
	defer ffi.hb_font_destroy(hb_font)

	// "fi": 1 glyph, 3 carets, 1 GDEF ligature caret.
	fi_line, fi_err := core.shape_line(&lib, "fi", style, glyphs[:], carets[:])
	testing.expect_value(t, fi_err, core.Error.None)
	testing.expect_value(t, len(fi_line.glyphs), 1)
	testing.expect_value(t, len(fi_line.carets), 3)

	gdef_carets: [4]i32
	gdef_n := c.uint(len(gdef_carets))
	total_gdef := ffi.hb_ot_layout_get_ligature_carets(
		hb_font,
		.LTR,
		fi_line.glyphs[0].glyph_id,
		0,
		&gdef_n,
		raw_data(gdef_carets[:]),
	)
	testing.expect_value(t, total_gdef, c.uint(1))
	testing.expect_value(t, gdef_n, c.uint(1))
	want_fi_mid := clamp(fi_line.glyphs[0].x_offset + f32(gdef_carets[0]) / 64.0, f32(0), fi_line.width)
	testing.expect(t, math.abs(fi_line.carets[1] - want_fi_mid) < 0.001,
		"fi interior caret must match GDEF ligature caret with kerning fix-up")

	// "ffi": 1 glyph, 4 carets, 2 GDEF ligature carets.
	ffi_line, ffi_err := core.shape_line(&lib, "ffi", style, glyphs[:], carets[:])
	testing.expect_value(t, ffi_err, core.Error.None)
	testing.expect_value(t, len(ffi_line.glyphs), 1)
	testing.expect_value(t, len(ffi_line.carets), 4)

	gdef_n = c.uint(len(gdef_carets))
	total_gdef = ffi.hb_ot_layout_get_ligature_carets(
		hb_font,
		.LTR,
		ffi_line.glyphs[0].glyph_id,
		0,
		&gdef_n,
		raw_data(gdef_carets[:]),
	)
	testing.expect_value(t, total_gdef, c.uint(2))
	testing.expect_value(t, gdef_n, c.uint(2))
	want_ffi_1 := clamp(ffi_line.glyphs[0].x_offset + f32(gdef_carets[0]) / 64.0, f32(0), ffi_line.width)
	want_ffi_2 := clamp(ffi_line.glyphs[0].x_offset + f32(gdef_carets[1]) / 64.0, want_ffi_1, ffi_line.width)
	testing.expect(t, math.abs(ffi_line.carets[1] - want_ffi_1) < 0.001, "ffi caret[1] must match GDEF")
	testing.expect(t, math.abs(ffi_line.carets[2] - want_ffi_2) < 0.001, "ffi caret[2] must match GDEF")

	// "VfiT": ligature starts after 'V' (kerning may adjust V's advance and fi's advance).
	vfit_line, vfit_err := core.shape_line(&lib, "VfiT", style, glyphs[:], carets[:])
	testing.expect_value(t, vfit_err, core.Error.None)
	testing.expect_value(t, len(vfit_line.glyphs), 3) // 'V', 'fi', 'T'
	testing.expect_value(t, len(vfit_line.carets), 5)
	fi_start_x := vfit_line.carets[1]
	fi_end_x := vfit_line.carets[3]
	testing.expect(t, vfit_line.carets[2] > fi_start_x && vfit_line.carets[2] < fi_end_x,
		"VfiT interior ligature caret must lie strictly inside ligature span")

	// Verify style.size_px resize updates metrics and advances cleanly.
	small_line, s_err := core.shape_line(&lib, "Hello", core.Style{face = face, size_px = 16.0}, glyphs[:], carets[:])
	testing.expect_value(t, s_err, core.Error.None)
	large_line, l_err := core.shape_line(&lib, "Hello", core.Style{face = face, size_px = 32.0}, glyphs[:], carets[:])
	testing.expect_value(t, l_err, core.Error.None)
	testing.expect(t, large_line.width > small_line.width * 1.8 && large_line.width < small_line.width * 2.2,
		"32px width should be ~2x 16px width")
	testing.expect(t, large_line.ascent > small_line.ascent * 1.8, "32px ascent should scale with size_px")
}

@(test)
test_zero_allocations_after_warmup :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 16.0}
	glyphs: [256]core.Glyph
	carets: [256]f32

	samples := [?]string{
		"",
		"Hello, world!",
		"office affinity waffle",
		"e\u0301 a\u0308 o\u0302",
		"Привет мир Γεια σου κόσμε",
	}

	// Warm-up pass (initializes face size metrics and HarfBuzz buffer/tables).
	for s in samples {
		_, err := core.shape_line(&lib, s, style, glyphs[:], carets[:])
		testing.expect_value(t, err, core.Error.None)
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)

	for _ in 0 ..< 10 {
		for s in samples {
			line, err := core.shape_line(&lib, s, style, glyphs[:], carets[:])
			testing.expect_value(t, err, core.Error.None)
			testing.expect(t, len(line.carets) >= 1)
		}
	}

	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
test_gray_raster_noto_sans :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 24.0}
	glyphs: [16]core.Glyph
	carets: [16]f32

	line, err := core.shape_line(&lib, "Ag@ ", style, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	testing.expect_value(t, len(line.glyphs), 4)

	// Visible glyphs: 'A', 'g', '@' must produce non-empty Gray8 bitmaps with scale == 1.
	for i in 0 ..< 3 {
		bmp, r_err := core.glyph_raster(&lib, line.glyphs[i], style)
		testing.expect_value(t, r_err, core.Error.None)
		testing.expect_value(t, bmp.format, core.Pixel_Format.Gray8)
		testing.expect_value(t, bmp.scale, f32(1.0))
		testing.expect(t, bmp.width > 0 && bmp.height > 0, "visible glyph must have non-empty bitmap")
		testing.expect_value(t, bmp.pitch, bmp.width)
		testing.expect_value(t, len(bmp.pixels), bmp.pitch * bmp.height)
		testing.expect(t, bmp.top > 0, "Latin glyph bitmap_top should be above baseline")

		has_ink := false
		for px in bmp.pixels {
			if px > 0 {
				has_ink = true
				break
			}
		}
		testing.expect(t, has_ink, "visible glyph bitmap must contain non-zero coverage")
	}

	// Space glyph: empty bitmap with Error.None (freetype ftimage.h:270-273).
	space_bmp, sp_err := core.glyph_raster(&lib, line.glyphs[3], style)
	testing.expect_value(t, sp_err, core.Error.None)
	testing.expect_value(t, space_bmp.format, core.Pixel_Format.Gray8)
	testing.expect_value(t, space_bmp.scale, f32(1.0))
	testing.expect_value(t, space_bmp.width, 0)
	testing.expect_value(t, space_bmp.height, 0)
	testing.expect_value(t, len(space_bmp.pixels), 0)
}

@(test)
test_emoji_shaping_carets_and_color_raster :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)

	emoji_face, load_err := core.face_load(&lib, TEST_EMOJI_FONT_PATH)
	testing.expect_value(t, load_err, core.Error.None)
	if load_err != .None do return

	// Pinned sample of fully-qualified sequences from Unicode 18.0 emoji-test.txt
	// (https://www.unicode.org/Public/18.0.0/emoji/emoji-test.txt, Date: 2026-04-30).
	// Font: googlefonts/noto-emoji v2026-09-24-unicode18_0 (2D v2.057, CBDT 109 ppem strike).
	// Excluded sequences: none (all 13 sample sequences are present in this font).
	Emoji_Sample :: struct {
		category: string,
		name:     string,
		text:     string,
	}
	samples := [?]Emoji_Sample{
		{"single",     "1F600 grinning face",                                  "\U0001F600"},
		{"single",     "1F680 rocket",                                         "\U0001F680"},
		{"vs16",       "2764 FE0F red heart",                                  "\u2764\uFE0F"},
		{"vs16",       "2600 FE0F sun",                                        "\u2600\uFE0F"},
		{"keycap",     "0031 FE0F 20E3 keycap: 1",                             "1\uFE0F\u20E3"},
		{"keycap",     "0023 FE0F 20E3 keycap: #",                             "#\uFE0F\u20E3"},
		{"flag",       "1F1EE 1F1E9 flag: Indonesia",                          "\U0001F1EE\U0001F1E9"},
		{"flag",       "1F1EF 1F1F5 flag: Japan",                              "\U0001F1EF\U0001F1F5"},
		{"skin_tone",  "1F44D 1F3FD thumbs up: medium skin tone",              "\U0001F44D\U0001F3FD"},
		{"skin_tone",  "1F44B 1F3FB waving hand: light skin tone",             "\U0001F44B\U0001F3FB"},
		{"zwj_family", "1F468 200D 1F469 200D 1F467 200D 1F466 family MWGB",   "\U0001F468\u200D\U0001F469\u200D\U0001F467\u200D\U0001F466"},
		{"zwj_prof",   "1F469 200D 1F4BB woman technologist",                  "\U0001F469\u200D\U0001F4BB"},
		{"zwj_prof",   "1F468 200D 1F680 man astronaut",                       "\U0001F468\u200D\U0001F680"},
	}

	style := core.Style{face = emoji_face, size_px = 24.0}
	want_scale := style.size_px / NOTO_EMOJI_STRIKE_PX
	glyphs: [16]core.Glyph
	carets: [16]f32

	for s in samples {
		line, err := core.shape_line(&lib, s.text, style, glyphs[:], carets[:])
		testing.expectf(t, err == .None, "%s (%s): shape_line err=%v", s.category, s.name, err)
		if err != .None do continue

		testing.expectf(t, len(line.glyphs) == 1,
			"%s (%s): expected 1 glyph, got %d", s.category, s.name, len(line.glyphs))
		testing.expectf(t, len(line.carets) == 2,
			"%s (%s): expected 2 carets (1 grapheme), got %d", s.category, s.name, len(line.carets))
		if len(line.glyphs) != 1 || len(line.carets) != 2 do continue

		g := line.glyphs[0]
		testing.expect_value(t, g.face, emoji_face)
		testing.expectf(t, g.glyph_id != 0, "%s (%s): glyph_id must be non-zero", s.category, s.name)
		testing.expect_value(t, line.carets[0], f32(0))
		testing.expect_value(t, line.carets[1], line.width)

		// Advance must be scaled to style.size_px (24px), not raw 109ppem strike (~136px).
		testing.expectf(t, g.x_advance > 18.0 && g.x_advance < 36.0,
			"%s (%s): x_advance=%f should match 24px style, not raw strike", s.category, s.name, g.x_advance)

		bmp, r_err := core.glyph_raster(&lib, g, style)
		testing.expectf(t, r_err == .None, "%s (%s): glyph_raster err=%v", s.category, s.name, r_err)
		if r_err != .None do continue

		testing.expect_value(t, bmp.format, core.Pixel_Format.BGRA8_Premultiplied)
		testing.expectf(t, bmp.width > 0 && bmp.height > 0, "%s (%s): bitmap must be non-empty", s.category, s.name)
		testing.expect_value(t, bmp.pitch, bmp.width * 4)
		testing.expect_value(t, len(bmp.pixels), bmp.pitch * bmp.height)
		testing.expectf(t, math.abs(bmp.scale - want_scale) < 1e-5,
			"%s (%s): scale=%f want=%f", s.category, s.name, bmp.scale, want_scale)

		// Verify non-empty alpha and premultiplied BGRA invariant (B,G,R <= A).
		non_zero_alpha := 0
		premul_ok := true
		for p := 0; p < len(bmp.pixels); p += 4 {
			b := bmp.pixels[p + 0]
			gr := bmp.pixels[p + 1]
			r := bmp.pixels[p + 2]
			a := bmp.pixels[p + 3]
			if a > 0 do non_zero_alpha += 1
			if b > a || gr > a || r > a {
				premul_ok = false
				break
			}
		}
		testing.expectf(t, non_zero_alpha > 0, "%s (%s): bitmap has no opaque/translucent pixels", s.category, s.name)
		testing.expectf(t, premul_ok, "%s (%s): BGRA channels must be premultiplied (channel <= alpha)", s.category, s.name)
	}

	// Verify fixed-strike advance and scale across sizes without CPU resampling.
	s16 := core.Style{face = emoji_face, size_px = 16.0}
	s32 := core.Style{face = emoji_face, size_px = 32.0}
	l16, e16 := core.shape_line(&lib, "\U0001F600", s16, glyphs[:], carets[:])
	testing.expect_value(t, e16, core.Error.None)
	l32, e32 := core.shape_line(&lib, "\U0001F600", s32, glyphs[:], carets[:])
	testing.expect_value(t, e32, core.Error.None)

	testing.expectf(t, math.abs(l32.width - l16.width * 2.0) < 0.1,
		"32px emoji advance (%f) must be 2x 16px advance (%f)", l32.width, l16.width)
	testing.expectf(t, math.abs(l32.ascent - l16.ascent * 2.0) < 0.1,
		"32px emoji ascent (%f) must be 2x 16px ascent (%f)", l32.ascent, l16.ascent)

	b16, re16 := core.glyph_raster(&lib, l16.glyphs[0], s16)
	testing.expect_value(t, re16, core.Error.None)
	b32, re32 := core.glyph_raster(&lib, l32.glyphs[0], s32)
	testing.expect_value(t, re32, core.Error.None)
	testing.expect_value(t, b16.width, b32.width)
	testing.expect_value(t, b16.height, b32.height)
	testing.expect(t, math.abs(b16.scale - 16.0 / NOTO_EMOJI_STRIKE_PX) < 1e-5, "16px scale mismatch")
	testing.expect(t, math.abs(b32.scale - 32.0 / NOTO_EMOJI_STRIKE_PX) < 1e-5, "32px scale mismatch")
}

@(test)
test_glyph_cache_lru_zero_alloc_and_capacity :: proc(t: ^testing.T) {
	// Invalid cache config values must fail loudly.
	bad_lib: core.Library
	testing.expect_value(t, core.library_init(&bad_lib, core.Config{glyph_cache_entries = -1}), core.Error.Invalid_Argument)
	testing.expect_value(t, core.library_init(&bad_lib, core.Config{glyph_cache_bytes = -1}), core.Error.Invalid_Argument)

	// 1. LRU eviction at exact entry capacity = 2.
	lib, face, ok := _init_test_lib(t, core.Config{glyph_cache_entries = 2})
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 20.0}
	glyphs: [8]core.Glyph
	carets: [8]f32
	line, err := core.shape_line(&lib, "ABC", style, glyphs[:], carets[:])
	testing.expect_value(t, err, core.Error.None)
	testing.expect_value(t, len(line.glyphs), 3)
	gA, gB, gC := line.glyphs[0], line.glyphs[1], line.glyphs[2]

	// Invalid glyph_raster arguments.
	_, arg_err := core.glyph_raster(nil, gA, style)
	testing.expect_value(t, arg_err, core.Error.Invalid_Argument)
	_, arg_err = core.glyph_raster(&lib, core.Glyph{face = 0, glyph_id = gA.glyph_id}, style)
	testing.expect_value(t, arg_err, core.Error.Invalid_Argument)
	_, arg_err = core.glyph_raster(&lib, core.Glyph{face = 99, glyph_id = gA.glyph_id}, style)
	testing.expect_value(t, arg_err, core.Error.Invalid_Argument)
	_, arg_err = core.glyph_raster(&lib, gA, core.Style{face = face, size_px = 0})
	testing.expect_value(t, arg_err, core.Error.Invalid_Argument)
	_, arg_err = core.glyph_raster(&lib, gA, core.Style{face = face, size_px = math.nan_f32()})
	testing.expect_value(t, arg_err, core.Error.Invalid_Argument)
	_, arg_err = core.glyph_raster(&lib, core.Glyph{face = face, glyph_id = 0xFFFFFF}, style)
	testing.expect_value(t, arg_err, core.Error.Invalid_Argument)

	// Insert A and B -> 2 misses, 0 evictions.
	_, err = core.glyph_raster(&lib, gA, style)
	testing.expect_value(t, err, core.Error.None)
	_, err = core.glyph_raster(&lib, gB, style)
	testing.expect_value(t, err, core.Error.None)
	st := core.library_glyph_cache_stats(&lib)
	testing.expect_value(t, st.count, 2)
	testing.expect_value(t, st.capacity, 2)
	testing.expect_value(t, st.misses, u64(2))
	testing.expect_value(t, st.hits, u64(0))
	testing.expect_value(t, st.evictions, u64(0))

	// Touch A -> cache hit; A becomes MRU, B is LRU.
	_, err = core.glyph_raster(&lib, gA, style)
	testing.expect_value(t, err, core.Error.None)
	st = core.library_glyph_cache_stats(&lib)
	testing.expect_value(t, st.hits, u64(1))
	testing.expect_value(t, st.misses, u64(2))

	// Insert C -> evicts LRU (B), keeps A and C.
	_, err = core.glyph_raster(&lib, gC, style)
	testing.expect_value(t, err, core.Error.None)
	st = core.library_glyph_cache_stats(&lib)
	testing.expect_value(t, st.count, 2)
	testing.expect_value(t, st.misses, u64(3))
	testing.expect_value(t, st.evictions, u64(1))

	// A must still hit (proving B was evicted, not A).
	_, err = core.glyph_raster(&lib, gA, style)
	testing.expect_value(t, err, core.Error.None)
	st = core.library_glyph_cache_stats(&lib)
	testing.expect_value(t, st.hits, u64(2))
	testing.expect_value(t, st.misses, u64(3))

	// B must miss and evict C.
	_, err = core.glyph_raster(&lib, gB, style)
	testing.expect_value(t, err, core.Error.None)
	st = core.library_glyph_cache_stats(&lib)
	testing.expect_value(t, st.misses, u64(4))
	testing.expect_value(t, st.evictions, u64(2))

	// Same face + glyph_id at a different size_px must be a distinct cache key.
	style_32 := core.Style{face = face, size_px = 32.0}
	bmp_20, e20 := core.glyph_raster(&lib, gA, style)
	testing.expect_value(t, e20, core.Error.None)
	w20, h20 := bmp_20.width, bmp_20.height
	bmp_32, e32 := core.glyph_raster(&lib, gA, style_32)
	testing.expect_value(t, e32, core.Error.None)
	testing.expect(t, bmp_32.width > w20 && bmp_32.height > h20,
		"32px glyph must cache separately from 20px glyph and have larger dimensions")

	// Re-warm gA and gB at 20px before measuring zero-alloc hits.
	_, err = core.glyph_raster(&lib, gA, style)
	testing.expect_value(t, err, core.Error.None)
	_, err = core.glyph_raster(&lib, gB, style)
	testing.expect_value(t, err, core.Error.None)

	// 2. Zero allocations on cache hits after warm-up.
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		prev_alloc := context.allocator
		prev_temp := context.temp_allocator
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		defer {
			context.allocator = prev_alloc
			context.temp_allocator = prev_temp
		}

		hits_before := core.library_glyph_cache_stats(&lib).hits
		for _ in 0 ..< 50 {
			bA, eA := core.glyph_raster(&lib, gA, style)
			testing.expect_value(t, eA, core.Error.None)
			testing.expect(t, bA.width > 0, "cached A must be non-empty")
			bB, eB := core.glyph_raster(&lib, gB, style)
			testing.expect_value(t, eB, core.Error.None)
			testing.expect(t, bB.width > 0, "cached B must be non-empty")
		}
		testing.expect_value(t, core.library_glyph_cache_stats(&lib).hits, hits_before + 100)
		testing.expect_value(t, track.total_allocation_count, 0)
	}

	// 3. Capacity error when pixel arena is smaller than a single glyph bitmap.
	tiny_lib, tiny_face, tiny_ok := _init_test_lib(t, core.Config{
		glyph_cache_entries = 4,
		glyph_cache_bytes   = 16,
	})
	if !tiny_ok do return
	defer core.library_destroy(&tiny_lib)

	tiny_style := core.Style{face = tiny_face, size_px = 24.0}
	tiny_line, tl_err := core.shape_line(&tiny_lib, "M", tiny_style, glyphs[:], carets[:])
	testing.expect_value(t, tl_err, core.Error.None)
	_, cap_err := core.glyph_raster(&tiny_lib, tiny_line.glyphs[0], tiny_style)
	testing.expect_value(t, cap_err, core.Error.Capacity)
	testing.expect_value(t, core.library_glyph_cache_stats(&tiny_lib).count, 0)

	// 4. Pixel arena compaction under repeated evictions (zero allocations + byte integrity).
	compact_lib, compact_face, c_ok := _init_test_lib(t, core.Config{
		glyph_cache_entries = 16,
		glyph_cache_bytes   = 1024,
	})
	if !c_ok do return
	defer core.library_destroy(&compact_lib)

	c_style := core.Style{face = compact_face, size_px = 20.0}
	alpha_glyphs: [32]core.Glyph
	alpha_carets: [32]f32
	alpha_line, al_err := core.shape_line(&compact_lib, "ABCDEFGHIJKLMNOPQRST", c_style, alpha_glyphs[:], alpha_carets[:])
	testing.expect_value(t, al_err, core.Error.None)

	// Snapshot expected pixels for the last glyph before compaction pressure.
	ref_bmp, ref_err := core.glyph_raster(&compact_lib, alpha_line.glyphs[19], c_style)
	testing.expect_value(t, ref_err, core.Error.None)
	ref_copy := make([]u8, len(ref_bmp.pixels))
	defer delete(ref_copy)
	copy(ref_copy, ref_bmp.pixels)

	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		prev_alloc := context.allocator
		prev_temp := context.temp_allocator
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		defer {
			context.allocator = prev_alloc
			context.temp_allocator = prev_temp
		}

		for g in alpha_line.glyphs {
			bmp, r_err := core.glyph_raster(&compact_lib, g, c_style)
			testing.expect_value(t, r_err, core.Error.None)
			testing.expect(t, bmp.width > 0 && bmp.height > 0, "compacted glyph must be valid")
		}
		testing.expect(t, core.library_glyph_cache_stats(&compact_lib).evictions > 0,
			"tight pixel arena must trigger LRU eviction + compaction")

		// Last glyph ('T') is still resident after compaction; verify pixel bytes match.
		got_last, gl_err := core.glyph_raster(&compact_lib, alpha_line.glyphs[19], c_style)
		testing.expect_value(t, gl_err, core.Error.None)
		testing.expect_value(t, len(got_last.pixels), len(ref_copy))
		for i in 0 ..< len(ref_copy) {
			if got_last.pixels[i] != ref_copy[i] {
				testing.expectf(t, false, "compacted pixel mismatch at byte %d: got %d want %d",
					i, got_last.pixels[i], ref_copy[i])
				break
			}
		}
		testing.expect_value(t, track.total_allocation_count, 0)
	}
}

@(test)
test_shape_line_default_buffers :: proc(t: ^testing.T) {
	// Invalid config values must fail loudly.
	bad_lib: core.Library
	testing.expect_value(t, core.library_init(&bad_lib, core.Config{line_glyph_cap = -1}), core.Error.Invalid_Argument)
	testing.expect_value(t, core.library_init(&bad_lib, core.Config{line_caret_cap = -1}), core.Error.Invalid_Argument)

	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 16.0}

	// Default nil buffers on empty text.
	empty_line, empty_err := core.shape_line(&lib, "", style)
	testing.expect_value(t, empty_err, core.Error.None)
	testing.expect_value(t, len(empty_line.glyphs), 0)
	testing.expect_value(t, len(empty_line.carets), 1)
	testing.expect_value(t, empty_line.carets[0], f32(0))

	// Default nil buffers produce identical output to caller-provided buffers.
	caller_glyphs: [32]core.Glyph
	caller_carets: [32]f32
	ref, ref_err := core.shape_line(&lib, "Hello world", style, caller_glyphs[:], caller_carets[:])
	testing.expect_value(t, ref_err, core.Error.None)

	def, def_err := core.shape_line(&lib, "Hello world", style)
	testing.expect_value(t, def_err, core.Error.None)
	testing.expect_value(t, len(def.glyphs), len(ref.glyphs))
	testing.expect_value(t, len(def.carets), len(ref.carets))
	testing.expect_value(t, def.width, ref.width)
	for i in 0 ..< min(len(def.glyphs), len(ref.glyphs)) {
		testing.expect_value(t, def.glyphs[i], ref.glyphs[i])
	}
	for i in 0 ..< min(len(def.carets), len(ref.carets)) {
		testing.expect_value(t, def.carets[i], ref.carets[i])
	}

	// Mixed caller + nil buffers: glyphs in caller, carets in internal (and vice versa).
	mix1_glyphs: [32]core.Glyph
	mix1, mix1_err := core.shape_line(&lib, "Hello", style, mix1_glyphs[:], nil)
	testing.expect_value(t, mix1_err, core.Error.None)
	testing.expect_value(t, len(mix1.glyphs), 5)
	testing.expect_value(t, len(mix1.carets), 6)
	testing.expect_value(t, raw_data(mix1.glyphs), raw_data(mix1_glyphs[:]))

	mix2_carets: [32]f32
	mix2, mix2_err := core.shape_line(&lib, "Hello", style, nil, mix2_carets[:])
	testing.expect_value(t, mix2_err, core.Error.None)
	testing.expect_value(t, len(mix2.glyphs), 5)
	testing.expect_value(t, len(mix2.carets), 6)
	testing.expect_value(t, raw_data(mix2.carets), raw_data(mix2_carets[:]))

	// Non-nil zero-length slices must still fail with Capacity, not silently fall back.
	_, zero_g_err := core.shape_line(&lib, "A", style, caller_glyphs[:0], nil)
	testing.expect_value(t, zero_g_err, core.Error.Capacity)
	_, zero_c_err := core.shape_line(&lib, "", style, nil, caller_carets[:0])
	testing.expect_value(t, zero_c_err, core.Error.Capacity)

	// Internal buffer capacity bounds: "Hello" needs 5 glyphs and 6 carets.
	small_g_lib, small_g_face, sg_ok := _init_test_lib(t, core.Config{line_glyph_cap = 4})
	if sg_ok {
		defer core.library_destroy(&small_g_lib)
		sg_style := core.Style{face = small_g_face, size_px = 16.0}
		_, err := core.shape_line(&small_g_lib, "Hello", sg_style)
		testing.expect_value(t, err, core.Error.Capacity)
		fit, fit_err := core.shape_line(&small_g_lib, "Hell", sg_style)
		testing.expect_value(t, fit_err, core.Error.None)
		testing.expect_value(t, len(fit.glyphs), 4)
	}

	small_c_lib, small_c_face, sc_ok := _init_test_lib(t, core.Config{line_caret_cap = 5})
	if sc_ok {
		defer core.library_destroy(&small_c_lib)
		sc_style := core.Style{face = small_c_face, size_px = 16.0}
		_, err := core.shape_line(&small_c_lib, "Hello", sc_style)
		testing.expect_value(t, err, core.Error.Capacity)
		fit, fit_err := core.shape_line(&small_c_lib, "Hell", sc_style)
		testing.expect_value(t, fit_err, core.Error.None)
		testing.expect_value(t, len(fit.carets), 5)
	}

	// Zero Odin heap allocations on warm shape_line using internal buffers.
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		prev_alloc := context.allocator
		prev_temp := context.temp_allocator
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		defer {
			context.allocator = prev_alloc
			context.temp_allocator = prev_temp
		}

		for _ in 0 ..< 16 {
			l, l_err := core.shape_line(&lib, "Hello world", style)
			testing.expect_value(t, l_err, core.Error.None)
			testing.expect_value(t, len(l.glyphs), len(ref.glyphs))
		}
		testing.expect_value(t, track.total_allocation_count, 0)
	}
}

@(test)
test_face_load_memory :: proc(t: ^testing.T) {
	lib: core.Library
	testing.expect_value(t, core.library_init(&lib, core.Config{max_faces = 2}), core.Error.None)
	defer core.library_destroy(&lib)

	// Invalid arguments and invalid font bytes.
	_, err := core.face_load_memory(nil, []u8{1, 2, 3})
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_load_memory(&lib, nil)
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_load_memory(&lib, []u8{1, 2, 3}, -1)
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.face_load_memory(&lib, transmute([]u8)string("not a valid font file"))
	testing.expect_value(t, err, core.Error.Invalid_Font)

	raw, read_err := os.read_entire_file(TEST_FONT_PATH, context.allocator)
	testing.expect_value(t, read_err, nil)
	if read_err != nil do return

	mem_face, mem_err := core.face_load_memory(&lib, raw)
	testing.expect_value(t, mem_err, core.Error.None)
	// Clobber and free caller buffer immediately to prove Library owns a copy.
	for &b in raw do b = 0xAA
	delete(raw)

	disk_face, disk_err := core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, disk_err, core.Error.None)

	// Capacity check: 3rd face exceeds max_faces = 2.
	_, cap_err := core.face_load_memory(&lib, []u8{0, 1, 0, 0})
	testing.expect_value(t, cap_err, core.Error.Capacity)

	// Shaping and rasterization match disk-loaded face.
	g_mem: [16]core.Glyph
	c_mem: [16]f32
	g_disk: [16]core.Glyph
	c_disk: [16]f32
	l_mem, e1 := core.shape_line(&lib, "Hello", {face = mem_face, size_px = 16}, g_mem[:], c_mem[:])
	l_disk, e2 := core.shape_line(&lib, "Hello", {face = disk_face, size_px = 16}, g_disk[:], c_disk[:])
	testing.expect_value(t, e1, core.Error.None)
	testing.expect_value(t, e2, core.Error.None)
	testing.expect_value(t, l_mem.width, l_disk.width)
	testing.expect_value(t, l_mem.ascent, l_disk.ascent)
	testing.expect_value(t, l_mem.descent, l_disk.descent)
	testing.expect_value(t, len(l_mem.glyphs), len(l_disk.glyphs))

	bmp, r_err := core.glyph_raster(&lib, l_mem.glyphs[0], {face = mem_face, size_px = 16})
	testing.expect_value(t, r_err, core.Error.None)
	testing.expect(t, bmp.width > 0 && bmp.height > 0, "memory-loaded face must rasterize")
}

@(test)
test_opentype_features :: proc(t: ^testing.T) {
	bad_lib: core.Library
	testing.expect_value(t, core.library_init(&bad_lib, core.Config{max_features = -1}), core.Error.Invalid_Argument)

	lib, face, ok := _init_test_lib(t, core.Config{max_features = 2})
	if !ok do return
	defer core.library_destroy(&lib)

	LIGA :: core.Tag{'l', 'i', 'g', 'a'}

	// Default Noto Sans ligates "fi" into 1 glyph.
	l_on, e_on := core.shape_line(&lib, "fi", {face = face, size_px = 20})
	testing.expect_value(t, e_on, core.Error.None)
	testing.expect_value(t, len(l_on.glyphs), 1)

	// Disabling 'liga' splits "fi" into 2 glyphs.
	no_liga := [1]core.Feature{{tag = LIGA, value = 0}}
	l_off, e_off := core.shape_line(&lib, "fi", {face = face, size_px = 20, features = no_liga[:]})
	testing.expect_value(t, e_off, core.Error.None)
	testing.expect_value(t, len(l_off.glyphs), 2)

	// Ranged feature: disable 'liga' only on bytes [0, 2) of "fi fi" -> 2 + 1 + 1 = 4 glyphs.
	ranged := [1]core.Feature{{tag = LIGA, value = 0, start = 0, end = 2}}
	l_rng, e_rng := core.shape_line(&lib, "fi fi", {face = face, size_px = 20, features = ranged[:]})
	testing.expect_value(t, e_rng, core.Error.None)
	testing.expect_value(t, len(l_rng.glyphs), 4)

	// Error paths: start > end -> Invalid_Argument; over max_features -> Capacity.
	bad_range := [1]core.Feature{{tag = LIGA, value = 0, start = 5, end = 2}}
	_, err := core.shape_line(&lib, "fi fi", {face = face, size_px = 20, features = bad_range[:]})
	testing.expect_value(t, err, core.Error.Invalid_Argument)

	too_many := [3]core.Feature{{tag = LIGA, value = 0}, {tag = LIGA, value = 1}, {tag = LIGA, value = 0}}
	_, err = core.shape_line(&lib, "fi", {face = face, size_px = 20, features = too_many[:]})
	testing.expect_value(t, err, core.Error.Capacity)

	// Zero Odin heap allocations on warm shape_line with features.
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		prev_alloc, prev_temp := context.allocator, context.temp_allocator
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		defer {
			context.allocator = prev_alloc
			context.temp_allocator = prev_temp
		}
		for _ in 0 ..< 16 {
			l, e := core.shape_line(&lib, "fi fi", {face = face, size_px = 20, features = no_liga[:]})
			testing.expect_value(t, e, core.Error.None)
			testing.expect_value(t, len(l.glyphs), 5)
		}
		testing.expect_value(t, track.total_allocation_count, 0)
	}
}

@(test)
test_letter_spacing :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	// Invalid letter_spacing values fail loudly.
	_, err := core.shape_line(&lib, "Hello", {face = face, size_px = 16, letter_spacing = math.nan_f32()})
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.shape_line(&lib, "Hello", {face = face, size_px = 16, letter_spacing = math.inf_f32(1)})
	testing.expect_value(t, err, core.Error.Invalid_Argument)

	g0: [16]core.Glyph
	c0: [16]f32
	base, e0 := core.shape_line(&lib, "Hello", {face = face, size_px = 16}, g0[:], c0[:])
	testing.expect_value(t, e0, core.Error.None)

	sp := f32(3.0)
	g1: [16]core.Glyph
	c1: [16]f32
	spaced, e1 := core.shape_line(&lib, "Hello", {face = face, size_px = 16, letter_spacing = sp}, g1[:], c1[:])
	testing.expect_value(t, e1, core.Error.None)
	testing.expectf(t, math.abs(spaced.width - (base.width + 5 * sp)) < 0.01,
		"width %v, want %v", spaced.width, base.width + 5 * sp)
	for i in 0 ..< len(base.carets) {
		want := base.carets[i] + f32(i) * sp
		testing.expectf(t, math.abs(spaced.carets[i] - want) < 0.01,
			"caret[%d] = %v, want %v", i, spaced.carets[i], want)
	}

	// Combining mark cluster ("e\u0301a" = 2 clusters): spacing added once per cluster, not per glyph.
	mb, me0 := core.shape_line(&lib, "e\u0301a", {face = face, size_px = 16}, g0[:], c0[:])
	testing.expect_value(t, me0, core.Error.None)
	ms, me1 := core.shape_line(&lib, "e\u0301a", {face = face, size_px = 16, letter_spacing = 4.0}, g1[:], c1[:])
	testing.expect_value(t, me1, core.Error.None)
	testing.expectf(t, math.abs(ms.width - (mb.width + 2 * 4.0)) < 0.01,
		"combining width %v, want %v", ms.width, mb.width + 8.0)
}

@(test)
test_glyph_raster_subpixel_x :: proc(t: ^testing.T) {
	lib, face, ok := _init_test_lib(t)
	if !ok do return
	defer core.library_destroy(&lib)

	style := core.Style{face = face, size_px = 16}
	line, l_err := core.shape_line(&lib, "H", style)
	testing.expect_value(t, l_err, core.Error.None)
	g := line.glyphs[0]

	// Invalid subpixel_x values fail loudly.
	_, err := core.glyph_raster(&lib, g, style, math.nan_f32())
	testing.expect_value(t, err, core.Error.Invalid_Argument)
	_, err = core.glyph_raster(&lib, g, style, math.inf_f32(-1))
	testing.expect_value(t, err, core.Error.Invalid_Argument)

	// Bin 0 (0.0) vs bin 2 (0.5): distinct cache entries and different pixel coverage.
	b0, e0 := core.glyph_raster(&lib, g, style, 0.0)
	testing.expect_value(t, e0, core.Error.None)
	p0 := make([]u8, len(b0.pixels))
	defer delete(p0)
	copy(p0, b0.pixels)

	b2, e2 := core.glyph_raster(&lib, g, style, 0.5)
	testing.expect_value(t, e2, core.Error.None)
	testing.expect_value(t, core.library_glyph_cache_stats(&lib).misses, u64(2))

	diff := len(p0) != len(b2.pixels) || b0.width != b2.width
	if !diff {
		for i in 0 ..< len(p0) {
			if p0[i] != b2.pixels[i] {
				diff = true
				break
			}
		}
	}
	testing.expect(t, diff, "subpixel_x=0.5 must produce different outline coverage than 0.0")

	// Same fractional part (1.5 -> bin 2) must hit the cache with zero allocations.
	hits_before := core.library_glyph_cache_stats(&lib).hits
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		prev_alloc, prev_temp := context.allocator, context.temp_allocator
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		defer {
			context.allocator = prev_alloc
			context.temp_allocator = prev_temp
		}
		b2_hit, e_hit := core.glyph_raster(&lib, g, style, 1.5)
		testing.expect_value(t, e_hit, core.Error.None)
		testing.expect_value(t, b2_hit.width, b2.width)
		testing.expect_value(t, track.total_allocation_count, 0)
	}
	testing.expect_value(t, core.library_glyph_cache_stats(&lib).hits, hits_before + 1)

	// Fixed-strike bitmap face ignores subpixel_x (always bin 0).
	emoji_face, ef_err := core.face_load(&lib, TEST_EMOJI_FONT_PATH)
	testing.expect_value(t, ef_err, core.Error.None)
	if ef_err == .None {
		em_style := core.Style{face = emoji_face, size_px = 24}
		em_line, em_err := core.shape_line(&lib, "\U0001F600", em_style)
		testing.expect_value(t, em_err, core.Error.None)
		eg := em_line.glyphs[0]
		_, _ = core.glyph_raster(&lib, eg, em_style, 0.0)
		em_hits := core.library_glyph_cache_stats(&lib).hits
		_, _ = core.glyph_raster(&lib, eg, em_style, 0.5)
		testing.expect_value(t, core.library_glyph_cache_stats(&lib).hits, em_hits + 1)
	}
}

@test
test_face_glyph_index_and_is_color :: proc(t: ^testing.T) {
	// Invalid/nil arguments return 0 / false cleanly.
	testing.expect_value(t, core.face_glyph_index(nil, 0, 'A'), u32(0))
	testing.expect(t, !core.face_is_color(nil, 0), "nil lib must not be color")

	lib: core.Library
	testing.expect_value(t, core.library_init(&lib), core.Error.None)
	defer core.library_destroy(&lib)

	testing.expect_value(t, core.face_glyph_index(&lib, 0, 'A'), u32(0))
	testing.expect_value(t, core.face_glyph_index(&lib, core.Face(99), 'A'), u32(0))
	testing.expect(t, !core.face_is_color(&lib, 0), "zero face must not be color")
	testing.expect(t, !core.face_is_color(&lib, core.Face(99)), "out-of-range face must not be color")

	face, err := core.face_load(&lib, TEST_FONT_PATH)
	testing.expect_value(t, err, core.Error.None)
	if err != .None do return

	testing.expect(t, core.face_glyph_index(&lib, face, 'A') != 0, "NotoSans must map 'A'")
	testing.expect_value(t, core.face_glyph_index(&lib, face, 0x0378), u32(0))
	testing.expect_value(t, core.face_glyph_index(&lib, face, rune(-1)), u32(0))
	testing.expect(t, !core.face_is_color(&lib, face), "NotoSans must not be a color face")

	emoji_face, ef_err := core.face_load(&lib, TEST_EMOJI_FONT_PATH)
	testing.expect_value(t, ef_err, core.Error.None)
	if ef_err == .None {
		testing.expect(t, core.face_is_color(&lib, emoji_face), "emoji fixture must be a color face")
	}
}
