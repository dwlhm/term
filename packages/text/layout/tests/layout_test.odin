package text_layout_tests

import "core:math"
import "core:mem"
import "core:testing"
import core "../../core"
import tl ".."

FONT_PATH :: #directory + "/../../core/tests/fonts/NotoSans-Regular.ttf"

@(private = "file")
_setup :: proc(t: ^testing.T, cfg: tl.Config = {}) -> (lib: core.Library, face: core.Face, lay: tl.Layout, ok: bool) {
	if core.library_init(&lib) != .None {
		testing.fail_now(t, "library_init failed")
	}
	f, ferr := core.face_load(&lib, FONT_PATH)
	if ferr != .None {
		core.library_destroy(&lib)
		testing.fail_now(t, "face_load failed")
	}
	if tl.layout_init(&lay, cfg) != .None {
		core.library_destroy(&lib)
		testing.fail_now(t, "layout_init failed")
	}
	return lib, f, lay, true
}

@(test)
test_validation_and_capacity :: proc(t: ^testing.T) {
	bad: tl.Layout
	testing.expect_value(t, tl.layout_init(nil), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_init(&bad, tl.Config{max_codepoints = -1}), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_init(&bad, tl.Config{max_lines = -1}), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_init(&bad, tl.Config{max_glyphs = -1}), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_init(&bad, tl.Config{max_runs_per_line = -1}), tl.Error.Invalid_Argument)

	lib, face, lay, ok := _setup(t)
	if !ok do return
	defer {
		tl.layout_destroy(&lay)
		core.library_destroy(&lib)
	}

	st := core.Style{face = face, size_px = 16}
	good := [1]tl.Span{{start = 0, end = 5, style = st}}

	testing.expect_value(t, tl.layout_paragraph(nil, &lib, "Hello", good[:]), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_paragraph(&lay, nil, "Hello", good[:]), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "Hello", nil), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "Hello", good[:], {max_lines = -1}), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "Hello", good[:], {max_width = math.nan_f32()}), tl.Error.Invalid_Argument)
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "Hello", good[:], {line_height_scale = -1}), tl.Error.Invalid_Argument)

	// Gap / overlap in spans -> Invalid_Argument.
	gap := [2]tl.Span{{0, 2, st, 0}, {3, 5, st, 0}}
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "Hello", gap[:]), tl.Error.Invalid_Argument)
	short_end := [1]tl.Span{{0, 4, st, 0}}
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "Hello", short_end[:]), tl.Error.Invalid_Argument)

	// Tight capacity -> Capacity error.
	tight: tl.Layout
	testing.expect_value(t, tl.layout_init(&tight, tl.Config{max_lines = 1}), tl.Error.None)
	defer tl.layout_destroy(&tight)
	two_lines := [1]tl.Span{{0, 3, st, 0}}
	testing.expect_value(t, tl.layout_paragraph(&tight, &lib, "a\nb", two_lines[:]), tl.Error.Capacity)
}

@(test)
test_empty_and_hard_breaks :: proc(t: ^testing.T) {
	lib, face, lay, ok := _setup(t)
	if !ok do return
	defer {
		tl.layout_destroy(&lay)
		core.library_destroy(&lib)
	}

	st := core.Style{face = face, size_px = 16}

	// Empty paragraph emits 1 empty line with valid metrics.
	empty_span := [1]tl.Span{{0, 0, st, 0}}
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "", empty_span[:]), tl.Error.None)
	lines := tl.layout_lines(&lay)
	testing.expect_value(t, len(lines), 1)
	testing.expect_value(t, len(lines[0].glyphs), 0)
	testing.expect(t, lines[0].height > 0 && lines[0].ascent > 0, "empty line must have positive metrics")

	// Trailing newline produces a trailing empty line.
	s2 := [1]tl.Span{{0, 4, st, 0}}
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, "a\nb\n", s2[:]), tl.Error.None)
	lines = tl.layout_lines(&lay)
	testing.expect_value(t, len(lines), 3)
	testing.expect_value(t, lines[0].start_byte, 0)
	testing.expect_value(t, lines[0].end_byte, 1)
	testing.expect_value(t, lines[0].raw_end_byte, 2)
	testing.expect_value(t, lines[1].start_byte, 2)
	testing.expect_value(t, lines[1].end_byte, 3)
	testing.expect_value(t, lines[1].raw_end_byte, 4)
	testing.expect_value(t, lines[2].start_byte, 4)
	testing.expect_value(t, lines[2].end_byte, 4)
	testing.expect_value(t, len(lines[2].glyphs), 0)
}

@(test)
test_word_wrap_max_lines_and_ellipsis :: proc(t: ^testing.T) {
	lib, face, lay, ok := _setup(t)
	if !ok do return
	defer {
		tl.layout_destroy(&lay)
		core.library_destroy(&lib)
	}

	text :: "The quick brown fox jumps over the lazy dog"
	st := core.Style{face = face, size_px = 16}
	spans := [1]tl.Span{{0, len(text), st, 0}}

	// max_lines = 0 (unlimited/infinity): wraps into multiple lines, none truncated.
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, text, spans[:], {max_width = 110, max_lines = 0}), tl.Error.None)
	unlimited := tl.layout_lines(&lay)
	testing.expect(t, len(unlimited) >= 3, "expected at least 3 wrapped lines at max_width=110")
	for ln in unlimited {
		testing.expect(t, !ln.truncated, "unlimited max_lines must not truncate")
		testing.expect(t, ln.width <= 116.0, "wrapped line width should fit within max_width (+ hanging space)")
	}

	// max_lines = 2 with ellipsis: exactly 2 lines, second truncated and fits max_width.
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, text, spans[:], {max_width = 110, max_lines = 2, ellipsis = "..."}), tl.Error.None)
	capped := tl.layout_lines(&lay)
	testing.expect_value(t, len(capped), 2)
	testing.expect(t, !capped[0].truncated, "first line is not truncated")
	testing.expect(t, capped[1].truncated, "last capped line must be marked truncated")
	testing.expect(t, capped[1].width <= 110.5, "ellipsized line must fit max_width")

	// Emergency grapheme wrap on an unbreakable long token.
	long_word :: "Supercalifragilisticexpialidocious"
	lw_spans := [1]tl.Span{{0, len(long_word), st, 0}}
	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, long_word, lw_spans[:], {max_width = 60}), tl.Error.None)
	lw_lines := tl.layout_lines(&lay)
	testing.expect(t, len(lw_lines) >= 3, "long unbreakable word must wrap by grapheme")
	for ln in lw_lines {
		testing.expect(t, len(ln.glyphs) > 0, "each wrapped grapheme line must have glyphs")
	}
}

@(test)
test_rich_multi_span_and_alignment :: proc(t: ^testing.T) {
	lib, face, lay, ok := _setup(t)
	if !ok do return
	defer {
		tl.layout_destroy(&lay)
		core.library_destroy(&lib)
	}

	text :: "Small BIG small"
	s_small := core.Style{face = face, size_px = 14}
	s_big := core.Style{face = face, size_px = 28}
	spans := [3]tl.Span{
		{0, 6, s_small, 10},
		{6, 9, s_big, 20},
		{9, len(text), s_small, 30},
	}

	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, text, spans[:], {max_width = 400, align = .Center}), tl.Error.None)
	lines := tl.layout_lines(&lay)
	testing.expect_value(t, len(lines), 1)
	ln := lines[0]

	fm_big, ferr := core.face_metrics(&lib, s_big)
	testing.expect_value(t, ferr, core.Error.None)
	testing.expectf(t, math.abs(ln.ascent - fm_big.ascent) < 0.01, "line ascent must match tallest span")
	testing.expectf(t, math.abs(ln.x_offset - (400.0 - ln.width) * 0.5) < 0.01, "centered x_offset mismatch")

	// Verify span_index and user_id preserved on glyphs.
	seen_ids: [3]bool
	for g in ln.glyphs {
		if g.user_id == 10 do seen_ids[0] = true
		if g.user_id == 20 do seen_ids[1] = true
		if g.user_id == 30 do seen_ids[2] = true
	}
	testing.expect(t, seen_ids[0] && seen_ids[1] && seen_ids[2], "all 3 rich spans must emit glyphs with user_id")
}

@(test)
test_bidi_rtl_reordering_and_alignment :: proc(t: ^testing.T) {
	lib, face, lay, ok := _setup(t)
	if !ok do return
	defer {
		tl.layout_destroy(&lay)
		core.library_destroy(&lib)
	}
	// Enable OS fallback if available (Arabic glyphs); even without OS fallback,
	// bidi reordering and rtl flags still run on .notdef glyphs.
	_ = core.fallback_system(&lib, face)

	// RTL base paragraph: Arabic followed by Latin "abc".
	// In visual left-to-right order (UAX #9 L2), "abc" appears on the LEFT and Arabic on the RIGHT.
	text :: "\u0633\u0644\u0627\u0645 abc"
	st := core.Style{face = face, size_px = 16}
	spans := [1]tl.Span{{0, len(text), st, 1}}

	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, text, spans[:], {max_width = 300, align = .Start, base_direction = .Auto}), tl.Error.None)
	testing.expect(t, lay.base_rtl, "Arabic-leading paragraph must resolve to RTL base direction")
	lines := tl.layout_lines(&lay)
	testing.expect_value(t, len(lines), 1)
	ln := lines[0]

	// Align.Start on RTL base aligns to the right edge (x_offset == max_width - width).
	testing.expectf(t, math.abs(ln.x_offset - (300.0 - ln.width)) < 0.01,
		"RTL Start alignment x_offset=%v, want %v", ln.x_offset, 300.0 - ln.width)

	// Leftmost glyph must be LTR ('a'), rightmost glyph must be RTL (Arabic).
	testing.expect(t, len(ln.glyphs) >= 4, "expected Arabic + Latin glyphs")
	testing.expect(t, !ln.glyphs[0].rtl, "leftmost glyph in RTL+LTR line must be LTR ('abc')")
	testing.expect(t, ln.glyphs[len(ln.glyphs) - 1].rtl, "rightmost glyph in RTL+LTR line must be RTL (Arabic)")

	// Visual x positions must be non-decreasing left-to-right.
	for i in 1 ..< len(ln.glyphs) {
		testing.expect(t, ln.glyphs[i].x >= ln.glyphs[i - 1].x - 0.5, "glyph x must be visual left-to-right")
	}
}

@(test)
test_hit_test_caret_selection_and_zero_alloc :: proc(t: ^testing.T) {
	lib, face, lay, ok := _setup(t)
	if !ok do return
	defer {
		tl.layout_destroy(&lay)
		core.library_destroy(&lib)
	}

	text :: "Hello world\nSecond line"
	st := core.Style{face = face, size_px = 16}
	spans := [1]tl.Span{{0, len(text), st, 0}}

	testing.expect_value(t, tl.layout_paragraph(&lay, &lib, text, spans[:]), tl.Error.None)
	lines := tl.layout_lines(&lay)
	testing.expect_value(t, len(lines), 2)

	// Caret round-trip via hit_test on line 0 and line 1.
	c0 := tl.layout_caret_rect(&lay, 0)
	testing.expect_value(t, c0.x, f32(0))
	testing.expect_value(t, c0.y, f32(0))

	c5 := tl.layout_caret_rect(&lay, 5) // after "Hello"
	testing.expect(t, c5.x > 0, "caret at byte 5 must be > 0")
	hit5 := tl.layout_hit_test(&lay, c5.x - 1.0, c5.y + c5.h * 0.5)
	testing.expect_value(t, hit5.line_index, 0)
	testing.expect_value(t, hit5.byte_offset, 5)

	c_line2 := tl.layout_caret_rect(&lay, 12) // start of "Second line"
	testing.expect_value(t, c_line2.x, f32(0))
	testing.expectf(t, math.abs(c_line2.y - lines[1].top_y) < 0.01, "byte 12 must land on line 1")

	// Multi-line selection from byte 6 ("world") to byte 18 ("Second").
	rects_buf: [8]tl.Rect
	rects := tl.layout_selection_rects(&lay, 6, 18, rects_buf[:])
	testing.expect_value(t, len(rects), 2)
	testing.expect(t, rects[0].w > 0 && rects[1].w > 0, "both selection rects must have positive width")
	testing.expect_value(t, rects[0].y, lines[0].top_y)
	testing.expect_value(t, rects[1].y, lines[1].top_y)

	// Zero Odin heap allocations on warm layout + queries.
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

		for _ in 0 ..< 8 {
			err := tl.layout_paragraph(&lay, &lib, text, spans[:], {max_width = 120})
			testing.expect_value(t, err, tl.Error.None)
			_ = tl.layout_hit_test(&lay, 25, 10)
			_ = tl.layout_caret_rect(&lay, 6)
			_ = tl.layout_selection_rects(&lay, 2, 16, rects_buf[:])
		}
		testing.expect_value(t, track.total_allocation_count, 0)
	}
}
