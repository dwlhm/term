package term

import "core:mem"
import "core:testing"
import "core:time"
import gui "../../../packages/gui"
import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"

@(private = "file")
W :: f32(1200)
@(private = "file")
H :: f32(800)
@(private = "file")
PANE :: gui.Layout_Rect{8, 46, 1184, 746}
@(private = "file")
SHORTCUT :: "KEYS" // any text: the pill must show what the caller passes
@(private = "file")
SURFACE :: gui.Color(0x1C1B1AFF)
@(private = "file")
RED :: gui.Color(0xE8705FFF)
@(private = "file")
FAILED :: Zoom_Pill_Hidden{pane_id = 7, name = "zsh", status_label = "failed", status_color = RED}

@(private = "file")
Pill_Fixture :: struct {
	ui:  gui.Ui,
	now: time.Duration,
}

@(private = "file")
pill_init :: proc(t: ^testing.T, f: ^Pill_Fixture) {
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, s: string, size: f32) -> [2]f32 {return {f32(len(s)) * 7, 14}}
	testing.expect_value(t, gui.init(&f.ui, cfg), nil)
}

@(private = "file")
pill_step :: proc(f: ^Pill_Fixture, hidden: Maybe(Zoom_Pill_Hidden) = nil, pane := PANE, count := 3, shortcut := SHORTCUT) -> Zoom_Pill_Result {
	f.now += 16 * time.Millisecond
	gui.frame_begin(&f.ui, W, H, f.now)
	res := gui_zoom_pill_build(&f.ui, pane, count, shortcut, hidden)
	gui.frame_end(&f.ui)
	return res
}

@(private = "file")
pill_click :: proc(f: ^Pill_Fixture, pos: [2]f32, hidden: Maybe(Zoom_Pill_Hidden) = nil) -> Zoom_Pill_Result {
	gui.input_mouse_move(&f.ui, pos.x, pos.y)
	gui.input_mouse_button(&f.ui, true)
	_ = pill_step(f, hidden)
	gui.input_mouse_button(&f.ui, false)
	return pill_step(f, hidden)
}

@(private = "file")
find_cmd :: proc(ui: ^gui.Ui, kind: gui.Cmd_Kind, text := "") -> (gui.Cmd, bool) {
	for c in gui.commands(ui) {
		if c.kind == kind && c.text == text do return c, true
	}
	return {}, false
}

@(private = "file")
center :: proc(r: gui.Layout_Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

@(test)
zoom_pill_matches_the_artboard :: proc(t: ^testing.T) {
	f: Pill_Fixture
	pill_init(t, &f)
	defer gui.destroy(&f.ui)
	_ = pill_step(&f)

	box, found := find_cmd(&f.ui, .Rect)
	testing.expect(t, found, "pill is drawn")
	testing.expect_value(t, box.color, SURFACE)
	testing.expect_value(t, box.top_highlight, gui.Color(0xFFFFFF14))
	testing.expect_value(t, box.bottom_shade, gui.Color(0x00000059))
	testing.expect_value(t, box.radius, f32(14))
	testing.expect_value(t, box.rect.h, f32(28))
	// 8 px inside the pane's bottom right corner.
	testing.expect_value(t, box.rect.x + box.rect.w, PANE.x + PANE.w - 8)
	testing.expect_value(t, box.rect.y + box.rect.h, PANE.y + PANE.h - 8)
	border, _ := find_cmd(&f.ui, .Border)
	testing.expect_value(t, border.color, gui.Color(0xFFFFFF0F))
	shadow, _ := find_cmd(&f.ui, .Shadow)
	testing.expect_value(t, shadow.shadow, gui.Shadow{offset = {0, 2}, blur = 8, color = 0x00000066})

	for s in ([?]string{"1 of 3 panes", "Show All", SHORTCUT}) {
		c, ok := find_cmd(&f.ui, .Text, s)
		testing.expectf(t, ok, "%q is drawn", s)
		testing.expect_value(t, c.font_size, f32(11))
		testing.expect_value(t, center(c.rect).y, center(box.rect).y)
	}

	_ = pill_step(&f, FAILED)
	border, _ = find_cmd(&f.ui, .Border)
	testing.expect_value(t, border.color, gui.Color(0xE8705F42))
	box, _ = find_cmd(&f.ui, .Rect)
	for s in ([?]string{"zsh", "failed"}) {
		c, ok := find_cmd(&f.ui, .Text, s)
		testing.expectf(t, ok, "%q is drawn", s)
		testing.expect_value(t, center(c.rect).y, center(box.rect).y)
	}
}

@(test)
zoom_pill_reports_clicks :: proc(t: ^testing.T) {
	f: Pill_Fixture
	pill_init(t, &f)
	defer gui.destroy(&f.ui)
	_ = pill_step(&f, FAILED)

	name, _ := find_cmd(&f.ui, .Text, "zsh")
	button, _ := find_cmd(&f.ui, .Text, "Show All")
	count, _ := find_cmd(&f.ui, .Text, "1 of 3 panes")
	testing.expect_value(t, pill_click(&f, center(name.rect), FAILED), Zoom_Pill_Result{hidden_clicked = true, hidden_pane_id = 7})
	testing.expect_value(t, pill_step(&f, FAILED), Zoom_Pill_Result{})
	testing.expect_value(t, pill_click(&f, center(button.rect), FAILED), Zoom_Pill_Result{show_all_clicked = true})

	hovered := false
	for c in gui.commands(&f.ui) do hovered ||= c.kind == .Rect && c.color == 0x343331FF && c.rect.h == 22
	testing.expect(t, hovered, "the button lights up under the pointer")

	// The rest of the pill does nothing, but keeps the click from the pane.
	testing.expect_value(t, pill_click(&f, center(count.rect), FAILED), Zoom_Pill_Result{})
	testing.expect(t, gui.pointer_over_ui(&f.ui, center(count.rect)), "the pill takes the pointer")
}

@(test)
zoom_pill_edge_cases :: proc(t: ^testing.T) {
	f: Pill_Fixture
	pill_init(t, &f)
	defer gui.destroy(&f.ui)

	for count in ([?]int{-1, 0, 1}) {
		_ = pill_step(&f, count = count)
		testing.expect_value(t, len(gui.commands(&f.ui)), 0)
	}
	_ = pill_step(&f, pane = {})
	testing.expect_value(t, len(gui.commands(&f.ui)), 0)

	_ = pill_step(&f, count = max(int), shortcut = "")
	_, whole := find_cmd(&f.ui, .Text, "1 of 9223372036854775807 panes")
	testing.expect(t, whole, "the largest count fits the buffer")

	// In a narrow pane the pill stays inside and Show All stays whole.
	long := FAILED
	long.name = "a-very-long-pane-name-that-can-not-fit-in-the-pill"
	narrow := gui.Layout_Rect{100, 100, 220, 200}
	_ = pill_step(&f, long, pane = narrow)
	box, _ := find_cmd(&f.ui, .Rect)
	testing.expect_value(t, box.rect.x, narrow.x + 8)
	testing.expect_value(t, box.rect.x + box.rect.w, narrow.x + narrow.w - 8)
	button, _ := find_cmd(&f.ui, .Text, "Show All")
	testing.expect(t, button.rect.x >= box.rect.x && button.rect.x + button.rect.w <= box.rect.x + box.rect.w, "Show All is inside")
}

@(test)
zoom_pill_steady_frames_do_not_allocate :: proc(t: ^testing.T) {
	f: Pill_Fixture
	pill_init(t, &f)
	defer gui.destroy(&f.ui)
	for _ in 0 ..< 4 do _ = pill_step(&f, FAILED)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 8 do _ = pill_step(&f, FAILED)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
divider_lines_meet_and_hide_under_a_zoomed_pane :: proc(t: ^testing.T) {
	tabs: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tabs)
	defer tabs_feat.tabs_manager_destroy(&tabs)
	_, _ = tabs_feat.tabs_manager_create_tab(&tabs, "t", 1)
	_, tab := tabs_feat.tabs_manager_get_active(&tabs)
	root := tab.split_tree
	chrome_splits.split_node_split(root, .Horizontal, 0.5, 2)
	chrome_splits.split_node_split(root.right, .Vertical, 0.5, 3)
	// Physical pixels at density 2: 808 x 608 logical with a gap of 8.
	chrome_splits.split_layout_uniform_gaps(root, {0, 0, 1616, 1216}, 16)

	mux: mux_feat.Multiplexer
	defer delete(mux.panes)
	append(&mux.panes, mux_feat.Pane_Entry{id = 1}, mux_feat.Pane_Entry{id = 2}, mux_feat.Pane_Entry{id = 3})

	u: gui.Ui
	testing.expect_value(t, gui.init(&u, gui.DEFAULT_CONFIG), nil)
	defer gui.destroy(&u)
	build :: proc(u: ^gui.Ui, tabs: ^tabs_feat.Tabs_Manager, mux: ^mux_feat.Multiplexer) -> []gui.Cmd {
		anim: Divider_Anim_State
		gui.frame_begin(u, 808, 608, 0)
		gui_pane_overlays_build(u, nil, tabs, mux, nil, &anim, nil, 2.0)
		gui.frame_end(u)
		return gui.commands(u)
	}

	lines := build(&u, &tabs, &mux)
	testing.expect_value(t, len(lines), 2)
	if len(lines) == 2 {
		testing.expect_value(t, lines[0].rect, gui.Layout_Rect{404, 0, 1, 608})
		testing.expect_value(t, lines[1].rect, gui.Layout_Rect{405, 304, 403, 1})
		for l in lines do testing.expect_value(t, l.color, gui.Color(0x343331FF))
	}
	testing.expect(t, !gui.pointer_over_ui(&u, {404, 100}), "a line leaves the pointer to the divider drag")

	mux.zoomed_pane_id = 2
	testing.expect_value(t, len(build(&u, &tabs, &mux)), 0)
	mux.zoomed_pane_id = 99 // a pane of another tab
	testing.expect_value(t, len(build(&u, &tabs, &mux)), 2)
}
