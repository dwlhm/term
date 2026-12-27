package gui_tests

// Banner and Panel widgets: layout, highlight/modal variants, opacity, 0-alloc.

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"

@(private = "file")
bp_measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * 7, size * 1.2}
}

@(test)
banner_layout_and_highlight :: proc(t: ^testing.T) {
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = bp_measure
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	gui.frame_begin(&u, 800, 600, 0)
	box, shown := w.banner(&u, {
		bounds    = {100, 50, 400, 300},
		text      = "Automation active",
		highlight = true,
	})
	gui.frame_end(&u)

	testing.expect(t, shown, "banner shown")
	testing.expect(t, box.x >= 100 && box.x + box.w <= 500, "banner inside bounds horizontally")
	testing.expect_value(t, box.y, f32(58))

	has_text := false
	has_shadow := false
	for c in gui.commands(&u) {
		if c.kind == .Text && c.text == "Automation active" do has_text = true
		if c.kind == .Shadow do has_shadow = true
	}
	testing.expect(t, has_text, "banner text emitted")
	testing.expect(t, has_shadow, "banner shadow emitted")
}

@(test)
panel_card_and_modal_layout :: proc(t: ^testing.T) {
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = bp_measure
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	gui.frame_begin(&u, 800, 600, 0)
	res := w.panel(&u, {
		content_rect = {150, 120, 500, 320},
		status       = "failed",
		modal        = true,
	})
	gui.frame_end(&u)
	testing.expect_value(t, res, w.Panel_Result{})

	has_scrim := false
	has_card := false
	has_status := false
	for c in gui.commands(&u) {
		if c.kind == .Rect && c.rect == (gui.Layout_Rect{0, 0, 800, 600}) do has_scrim = true
		if c.kind == .Rect && c.rect == (gui.Layout_Rect{150, 120, 500, 320}) do has_card = true
		if c.kind == .Text && c.text == "failed" do has_status = true
	}
	testing.expect(t, has_scrim, "modal panel emits scrim")
	testing.expect(t, has_card, "the card is the content rect, without a header")
	testing.expect(t, has_status, "panel status emitted")
}

@(test)
banner_and_panel_zero_alloc_steady_state :: proc(t: ^testing.T) {
	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = bp_measure
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	for _ in 0 ..< 3 {
		gui.frame_begin(&u, 800, 600, 0)
		_ = w.panel(&u, {content_rect = {100, 100, 400, 300}, status = "failed", modal = true})
		_, _ = w.banner(&u, {bounds = {100, 100, 400, 300}, text = "Status"})
		gui.frame_end(&u)
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 10 {
			gui.frame_begin(&u, 800, 600, 0)
			_ = w.panel(&u, {content_rect = {100, 100, 400, 300}, status = "failed", modal = true})
			_, _ = w.banner(&u, {bounds = {100, 100, 400, 300}, text = "Status"})
			gui.frame_end(&u)
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}
