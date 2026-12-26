package gui_tests

// Panel widget: the default look (artboard 9h), theme overrides, opacity,
// title centering and rejected input.

import "core:testing"
import gui ".."
import w "../widgets"

@(private = "file")
CONTENT :: gui.Layout_Rect{150, 120, 500, 320}

@(private = "file")
measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 7, size * 1.2}
}

@(private = "file")
draw :: proc(t: ^testing.T, u: ^gui.Ui, props: w.Panel_Props) -> (frame, header: gui.Layout_Rect, shown: bool) {
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = measure
	testing.expect_value(t, gui.init(u, cfg), nil)
	gui.frame_begin(u, 800, 600, 0)
	frame, header, shown = w.panel(u, props)
	gui.frame_end(u)
	return
}

@(private = "file")
find :: proc(u: ^gui.Ui, kind: gui.Cmd_Kind, color: gui.Color) -> (gui.Cmd, bool) {
	for c in gui.commands(u) {
		if c.kind == kind && c.color == color do return c, true
	}
	return {}, false
}

@(test)
panel_default_look :: proc(t: ^testing.T) {
	u: gui.Ui
	frame, header, shown := draw(t, &u, {content_rect = CONTENT, modal = true})
	defer gui.destroy(&u)

	testing.expect(t, shown, "panel shown")
	testing.expect_value(t, frame, CONTENT)
	testing.expect_value(t, header, gui.Layout_Rect{})

	scrim, has_scrim := find(&u, .Rect, 0x11111B9E)
	testing.expect(t, has_scrim, "scrim")
	testing.expect_value(t, scrim.rect, gui.Layout_Rect{0, 0, 800, 600})

	face, has_face := find(&u, .Rect, 0x1E1E2EFF)
	testing.expect(t, has_face, "face")
	testing.expect_value(t, face.rect, CONTENT)
	testing.expect_value(t, face.radius, f32(10))
	testing.expect_value(t, face.top_highlight, gui.Color(0xFFFFFF1A))
	testing.expect_value(t, face.bottom_shade, gui.Color(0))

	border, has_border := find(&u, .Border, 0xFFFFFF14)
	testing.expect(t, has_border, "border")
	testing.expect_value(t, border.border_width, f32(1))

	drop, has_drop := find(&u, .Shadow, 0x00000099)
	testing.expect(t, has_drop, "drop shadow")
	testing.expect_value(t, drop.shadow, gui.Shadow{offset = {0, 20}, blur = 56, color = 0x00000099})

	outline, has_outline := find(&u, .Shadow, 0x00000080)
	testing.expect(t, has_outline, "outline")
	testing.expect_value(t, outline.rect, CONTENT)
	testing.expect_value(t, outline.radius, f32(10))
	testing.expect_value(t, outline.shadow, gui.Shadow{spread = 1, color = 0x00000080})
}

@(test)
panel_theme_override_and_opacity :: proc(t: ^testing.T) {
	u: gui.Ui
	_, _, _ = draw(t, &u, {
		content_rect = CONTENT,
		opacity      = 0.5,
		theme        = {outline = 0x112233FF, bottom_shade = 0x000000FF},
	})
	defer gui.destroy(&u)

	_, has_outline := find(&u, .Shadow, 0x11223380)
	testing.expect(t, has_outline, "own outline, faded")
	face, has_face := find(&u, .Rect, 0x1E1E2E80)
	testing.expect(t, has_face, "default face, faded")
	testing.expect_value(t, face.bottom_shade, gui.Color(0x00000080))
	_, has_scrim := find(&u, .Rect, 0x11111B4F)
	testing.expect(t, !has_scrim, "no scrim unless modal")
}

@(test)
panel_title_is_centered_in_header :: proc(t: ^testing.T) {
	u: gui.Ui
	_, header, _ := draw(t, &u, {content_rect = CONTENT, title = "Inspect"})
	defer gui.destroy(&u)

	title, ok := find(&u, .Text, 0xCDD6F4FF)
	testing.expect(t, ok, "title")
	mid := title.rect.y + title.rect.h / 2
	testing.expect(t, abs(mid - (header.y + header.h / 2)) <= 0.5, "title is vertically centered")
}

@(test)
panel_without_size_draws_nothing :: proc(t: ^testing.T) {
	for rect in ([?]gui.Layout_Rect{{}, {10, 10, 0, 50}, {10, 10, 50, -1}}) {
		u: gui.Ui
		_, _, shown := draw(t, &u, {content_rect = rect, title = "Inspect", modal = true})
		testing.expect(t, !shown, "not shown")
		testing.expect_value(t, len(gui.commands(&u)), 0)
		gui.destroy(&u)
	}
}
