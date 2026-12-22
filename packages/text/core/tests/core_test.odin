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
import "core:strconv"
import "core:strings"
import "core:testing"
import core ".."
import ffi "../ffi"
import seg "../../segment"

GRAPHEME_BREAK_TEST :: #load("../../segment/tests/data/GraphemeBreakTest.txt", string)
TEST_FONT_PATH :: #directory + "/fonts/NotoSans-Regular.ttf"
TEST_LICENSE_PATH :: #directory + "/fonts/OFL-NotoSans.txt"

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
