package gui_tests

// Banner: the look of the default theme, text placement and truncation.

import "core:testing"
import gui ".."
import w "../widgets"

@(private = "file")
RUNE_W :: f32(6.5) // fractional totals: the pill rounds its text width up

@(private = "file")
measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * RUNE_W, size * 1.2}
}

@(private = "file")
find :: proc(u: ^gui.Ui, kind: gui.Cmd_Kind) -> (cmd: gui.Cmd, ok: bool) {
	for c in gui.commands(u) do if c.kind == kind do return c, true
	return {}, false
}

@(private = "file")
draw :: proc(u: ^gui.Ui, props: w.Banner_Props) -> (box: gui.Layout_Rect, shown: bool) {
	gui.frame_begin(u, 800, 600, 0)
	box, shown = w.banner(u, props)
	gui.frame_end(u)
	return
}

@(private = "file")
near :: proc(a, b: f32) -> bool {
	return abs(a - b) <= 1 // layout may snap to whole pixels
}

@(test)
banner_default_look :: proc(t: ^testing.T) {
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	for highlight in ([2]bool{false, true}) {
		box, shown := draw(&u, {bounds = {100, 50, 400, 300}, text = "Typing", highlight = highlight})
		testing.expect(t, shown)
		testing.expect_value(t, box, gui.Layout_Rect{416, 58, 76, 28}) // 39 text + 37 around it

		pill, has_pill := find(&u, .Rect) // the pill is the first box
		testing.expect(t, has_pill)
		testing.expect_value(t, pill.rect, box)
		testing.expect_value(t, pill.color, gui.Color(0x313244FF))
		testing.expect_value(t, pill.top_highlight, gui.Color(0xFFFFFF14))
		testing.expect_value(t, pill.bottom_shade, gui.Color(0))
		testing.expect_value(t, pill.radius, f32(14))

		border, has_border := find(&u, .Border)
		testing.expect(t, has_border)
		testing.expect_value(t, border.color, gui.Color(0xFFFFFF0F))

		shadow, has_shadow := find(&u, .Shadow)
		testing.expect(t, has_shadow)
		testing.expect_value(t, shadow.shadow.offset, [2]f32{0, 2})
		testing.expect_value(t, shadow.shadow.blur, f32(8))
		testing.expect_value(t, shadow.color, gui.Color(0x00000066))

		text, has_text := find(&u, .Text)
		testing.expect(t, has_text)
		testing.expect_value(t, text.font_size, f32(11))
		testing.expect(t, near(text.rect.y + text.rect.h / 2, box.y + box.h / 2), "text is centered vertically")
	}
}

@(test)
banner_long_text_is_cut_at_the_padding :: proc(t: ^testing.T) {
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	bounds := gui.Layout_Rect{100, 50, 200, 300}
	box, shown := draw(&u, {bounds = bounds, text = "a message much longer than the pane it is shown on"})
	testing.expect(t, shown)
	testing.expect_value(t, box.x, bounds.x + 8)
	testing.expect_value(t, box.w, bounds.w - 16)
	clip, clipped := find(&u, .Clip_Push)
	testing.expect(t, clipped)
	testing.expect(t, near(clip.rect.x + clip.rect.w, box.x + box.w - 12), "text stops at the right padding")
}

@(test)
banner_without_room_or_text_is_not_shown :: proc(t: ^testing.T) {
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	_, narrow := draw(&u, {bounds = {0, 0, 56, 300}, text = "Typing"})
	testing.expect(t, !narrow)
	_, empty := draw(&u, {bounds = {0, 0, 400, 300}})
	testing.expect(t, !empty)
	testing.expect_value(t, len(gui.commands(&u)), 0)
}
