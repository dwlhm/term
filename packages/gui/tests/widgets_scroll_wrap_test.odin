package gui_tests

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"

@(test)
scroll_area_scrolls_clamps_and_clips :: proc(t: ^testing.T) {
	ui: gui.Ui
	testing.expect_value(t, gui.init(&ui), nil)
	defer gui.destroy(&ui)

	build :: proc(ui: ^gui.Ui, item_count: int) -> w.Scroll_Area {
		gui.frame_begin(ui, 300, 120, 0)
		sa: w.Scroll_Area
		if s, ok := w.scroll_area(ui, {width = gui.px(200), height = gui.px(100)}); ok {
			sa = s
			for i in 0 ..< item_count {
				if w.box(ui, {height = gui.px(30), shrink = 0}, key = u64(i)) {}
			}
		}
		gui.frame_end(ui)
		return sa
	}

	// Frame 1 & 2: warm up layout rects (10 items * 30px = 300px in 100px view -> max_offset = 200).
	_ = build(&ui, 10)
	sa := build(&ui, 10)
	testing.expect_value(t, sa.view_h, f32(100))
	testing.expect_value(t, sa.content_h, f32(300))
	testing.expect_value(t, sa.max_offset, f32(200))
	testing.expect_value(t, sa.offset, f32(0))

	// Commands include Clip_Push/Clip_Pop and scrollbar thumb Rect.
	has_clip := false
	has_thumb := false
	for cmd in gui.commands(&ui) {
		if cmd.kind == .Clip_Push do has_clip = true
		if cmd.kind == .Rect && cmd.rect.w == 6 do has_thumb = true
	}
	testing.expect(t, has_clip, "scroll_area must emit Clip_Push")
	testing.expect(t, has_thumb, "overflowing scroll_area must emit scrollbar thumb")

	// Hover inside viewport and scroll down by 80px.
	gui.input_mouse_move(&ui, 50, 50)
	gui.input_scroll(&ui, 0, 80)
	sa = build(&ui, 10)
	testing.expect_value(t, sa.offset, f32(80))

	// Scroll past bottom -> clamped at max_offset (200).
	gui.input_scroll(&ui, 0, 500)
	sa = build(&ui, 10)
	testing.expect_value(t, sa.offset, f32(200))

	// Scroll past top -> clamped at 0.
	gui.input_scroll(&ui, 0, -500)
	sa = build(&ui, 10)
	testing.expect_value(t, sa.offset, f32(0))

	// Drag scrollbar thumb down: thumb is at right edge (x in [192, 198], y in [2, 34]).
	gui.input_mouse_move(&ui, 195, 10)
	gui.input_mouse_button(&ui, true)
	sa = build(&ui, 10)
	// Move mouse down 32px (half of travel = 96 - 32 = 64px) -> offset ~100px.
	gui.input_mouse_move(&ui, 195, 42)
	sa = build(&ui, 10)
	testing.expect(t, sa.offset > 90 && sa.offset < 110, "dragging scrollbar thumb must advance offset proportionally")
	// Release mouse button -> further moves must not change offset.
	dragged_off := sa.offset
	gui.input_mouse_button(&ui, false)
	_ = build(&ui, 10)
	gui.input_mouse_move(&ui, 195, 90)
	sa = build(&ui, 10)
	testing.expect_value(t, sa.offset, dragged_off)
	// Reset to top for alloc test.
	gui.input_mouse_move(&ui, 50, 50)
	gui.input_scroll(&ui, 0, -500)
	_ = build(&ui, 10)

	// Zero heap allocations on warm frames.
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		prev_a, prev_t := context.allocator, context.temp_allocator
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		defer {
			context.allocator = prev_a
			context.temp_allocator = prev_t
		}
		for _ in 0 ..< 5 {
			gui.input_scroll(&ui, 0, 10)
			_ = build(&ui, 10)
		}
		testing.expect_value(t, track.total_allocation_count, 0)
	}
}

@(test)
text_wrapped_splits_lines_newlines_and_long_tokens :: proc(t: ^testing.T) {
	ui: gui.Ui
	testing.expect_value(t, gui.init(&ui), nil)
	defer gui.destroy(&ui)

	// Built-in estimate at font_size=10 is 6px/rune -> max_width=60 fits ~10 chars/line.
	// Includes UAX #14 hyphen break, CJK break, mandatory newline, and unbreakable token.
	text :: "alpha-beta gamma\n日本語テスト文字列\nSupercalifragilistic"
	gui.frame_begin(&ui, 200, 200, 0)
	w.text_wrapped(&ui, text, {font_size = 10, max_width = 60})
	gui.frame_end(&ui)

	text_cmds := 0
	for cmd in gui.commands(&ui) {
		if cmd.kind == .Text {
			text_cmds += 1
			testing.expect(t, cmd.rect.w <= 60.5, "wrapped text line must fit within max_width")
		}
	}
	testing.expect(t, text_cmds >= 5, "expected wrapped lines for hyphen, CJK, newline, and unbreakable token")

	// Empty string emits no draw commands and does not panic.
	gui.frame_begin(&ui, 200, 200, 0)
	w.text_wrapped(&ui, "", {font_size = 10, max_width = 60})
	gui.frame_end(&ui)
	empty_cmds := 0
	for cmd in gui.commands(&ui) {
		if cmd.kind == .Text do empty_cmds += 1
	}
	testing.expect_value(t, empty_cmds, 0)

	// Zero heap allocations on warm frames.
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		prev_a, prev_t := context.allocator, context.temp_allocator
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		defer {
			context.allocator = prev_a
			context.temp_allocator = prev_t
		}
		for _ in 0 ..< 5 {
			gui.frame_begin(&ui, 200, 200, 0)
			w.text_wrapped(&ui, text, {font_size = 10, max_width = 60})
			gui.frame_end(&ui)
		}
		testing.expect_value(t, track.total_allocation_count, 0)
	}
}
