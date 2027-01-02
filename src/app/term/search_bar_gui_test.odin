package term

import "core:mem"
import "core:testing"
import "core:time"
import gui "../../../packages/gui"
import keymap "../../../packages/keymap"

@(private = "file")
Search_Fixture :: struct {
	km:     keymap.Keymap,
	carets: gui.Text_Carets_Measure,
	ui:     gui.Ui,
	search: Search_State,
	now:    time.Duration,
}

@(private = "file")
TOP_Y :: f32(52)
@(private = "file")
BAR_H :: f32(28)

@(private = "file")
fixture_init :: proc(t: ^testing.T, f: ^Search_Fixture) {
	_, ok := term_gui_keymap_init(&f.km, .Mac)
	testing.expect(t, ok, "gui keymap init")
	measure :: proc(_: rawptr, s: string, size: f32) -> [2]f32 {return {f32(len(s)) * 7, size * 1.25}}
	f.carets = {measure = measure}
	cfg := gui.DEFAULT_CONFIG
	cfg.keymap = &f.km
	cfg.measure_text = measure
	cfg.text_carets, cfg.text_carets_user = gui.text_carets_from_measure(&f.carets)
	testing.expect_value(t, gui.init(&f.ui, cfg), nil)
	f.search.active = true
	f.search.focus_requested = true
}

@(private = "file")
fixture_destroy :: proc(f: ^Search_Fixture) {
	search_destroy(&f.search)
	gui.destroy(&f.ui)
	keymap.keymap_destroy(&f.km)
}

@(private = "file")
step :: proc(f: ^Search_Fixture, width: f32 = 1200, top_y: f32 = TOP_Y) -> (res: Search_Bar_Result, shown: bool) {
	f.now += 16 * time.Millisecond
	gui.frame_begin(&f.ui, width, 800, f.now)
	res, shown = gui_search_bar_build(&f.ui, &f.search, top_y)
	gui.frame_end(&f.ui)
	return
}

// click presses and releases at pos and returns the release frame's result.
@(private = "file")
click :: proc(f: ^Search_Fixture, pos: [2]f32) -> Search_Bar_Result {
	gui.input_mouse_move(&f.ui, pos.x, pos.y)
	gui.input_mouse_button(&f.ui, true)
	_, _ = step(f)
	gui.input_mouse_button(&f.ui, false)
	res, _ := step(f)
	return res
}

@(private = "file")
find_text :: proc(ui: ^gui.Ui, text: string) -> (gui.Cmd, bool) {
	for c in gui.commands(ui) {
		if c.kind == .Text && c.text == text do return c, true
	}
	return {}, false
}

@(private = "file")
capsule_rect :: proc(ui: ^gui.Ui) -> gui.Layout_Rect {
	for c in gui.commands(ui) {
		if c.kind == .Shadow do return c.rect
	}
	return {}
}

// button_center: 0 = older, 1 = newer, 2 = close.
@(private = "file")
button_center :: proc(ui: ^gui.Ui, index: int) -> [2]f32 {
	r := capsule_rect(ui)
	return {r.x + r.w - 3 - 11 - f32(2 - index) * 26, r.y + r.h / 2}
}

@(test)
search_bar_matches_the_artboard_box :: proc(t: ^testing.T) {
	f: Search_Fixture
	fixture_init(t, &f)
	defer fixture_destroy(&f)
	_, _ = step(&f)
	_, _ = step(&f)

	// 10 + 13 + 8 + 150 + 8 + 38 + 8 + (3 * 22 + 2 * 4) + 3, 8 px inside the pane's corner.
	r := capsule_rect(&f.ui)
	testing.expect_value(t, r, gui.Layout_Rect{x = 1200 - 16 - 312, y = TOP_Y + 8, w = 312, h = BAR_H})
	placeholder, found := find_text(&f.ui, "Find")
	testing.expect(t, found, "placeholder is drawn")
	testing.expect_value(t, placeholder.rect.x, r.x + 31)
	// A 15 px line cannot sit on whole pixels in the exact middle of 28.
	testing.expect(t, abs(placeholder.rect.y + placeholder.rect.h / 2 - (r.y + BAR_H / 2)) <= 0.5, "text is centered")

	// The strokes of the buttons' icons sit on the buttons' centers.
	strokes: [dynamic; 8]gui.Cmd
	for c in gui.commands(&f.ui) {
		if c.rotation != 0 do append(&strokes, c)
	}
	testing.expect_value(t, len(strokes), 7) // lens handle, two chevrons, cross
	if len(strokes) == 7 {
		for i in 0 ..< 3 {
			a, b := strokes[1 + i * 2], strokes[2 + i * 2]
			testing.expect_value(t, (a.pivot + b.pivot) / 2, button_center(&f.ui, i))
			testing.expect_value(t, a.rotation, -b.rotation)
		}
		testing.expect(t, strokes[1].rotation < 0, "older points up")
		testing.expect(t, strokes[3].rotation > 0, "newer points down")
	}

	// Full screen has no top bar: the panes start at the window margin.
	_, _ = step(&f, top_y = 0)
	testing.expect_value(t, capsule_rect(&f.ui).y, f32(16))
}

@(test)
search_bar_status_follows_the_search :: proc(t: ^testing.T) {
	f: Search_Fixture
	fixture_init(t, &f)
	defer fixture_destroy(&f)
	_, _ = step(&f)
	_, none := find_text(&f.ui, "No results")
	testing.expect(t, !none, "an empty query has no status")

	append(&f.search.query_buf, "panic")
	_, _ = step(&f)
	status, found := find_text(&f.ui, "No results")
	testing.expect(t, found, "a query without a match says so")
	testing.expect_value(t, status.color, gui.Color(0xE8705FFF))
	r := capsule_rect(&f.ui)
	testing.expect_value(t, r.x + r.w, f32(1184))
	testing.expect_value(t, status.rect.y + status.rect.h / 2, r.y + BAR_H / 2)

	f.search.has_match = true
	_, _ = step(&f)
	status, found = find_text(&f.ui, "Found")
	testing.expect(t, found, "a match says so")
	testing.expect_value(t, status.color, gui.Color(0x878580FF))
}

@(test)
search_bar_buttons_click_and_keep_focus :: proc(t: ^testing.T) {
	f: Search_Fixture
	fixture_init(t, &f)
	defer fixture_destroy(&f)
	append(&f.search.query_buf, "error")
	_, _ = step(&f)
	_, _ = step(&f)

	// Without a match only close works.
	testing.expect_value(t, click(&f, button_center(&f.ui, 0)), Search_Bar_Result{})
	testing.expect_value(t, click(&f, button_center(&f.ui, 1)), Search_Bar_Result{})

	f.search.has_match = true
	_, _ = step(&f)
	testing.expect_value(t, click(&f, button_center(&f.ui, 0)), Search_Bar_Result{submit_prev = true})
	testing.expect_value(t, click(&f, button_center(&f.ui, 1)), Search_Bar_Result{submit_next = true})

	gui.input_key(&f.ui, keymap.K_ENTER, true, {})
	gui.input_key(&f.ui, keymap.K_ENTER, false, {})
	res, _ := step(&f)
	testing.expect(t, res.submit_next, "Enter still works after a click on a button")

	testing.expect_value(t, click(&f, button_center(&f.ui, 2)), Search_Bar_Result{close = true})
}

@(test)
search_bar_fits_narrow_windows :: proc(t: ^testing.T) {
	f: Search_Fixture
	fixture_init(t, &f)
	defer fixture_destroy(&f)
	_, shown := step(&f, width = 260)
	testing.expect(t, shown, "shown at 260 px")
	r := capsule_rect(&f.ui)
	testing.expect_value(t, r.x, f32(16))
	testing.expect_value(t, r.w, f32(228))
	_, shown = step(&f, width = 60)
	testing.expect(t, !shown, "hidden when there is no room")
}

@(test)
search_bar_steady_frames_do_not_allocate :: proc(t: ^testing.T) {
	f: Search_Fixture
	fixture_init(t, &f)
	defer fixture_destroy(&f)
	append(&f.search.query_buf, "error")
	for _ in 0 ..< 4 do _, _ = step(&f)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 8 do _, _ = step(&f)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
search_bar_sits_beside_popup_pill :: proc(t: ^testing.T) {
	f: Search_Fixture
	fixture_init(t, &f)
	defer fixture_destroy(&f)

	pill := gui.Layout_Rect{x = 760, y = 140, w = 120, h = 28}
	f.now += 16 * time.Millisecond
	gui.frame_begin(&f.ui, 1200, 800, f.now)
	_, shown := gui_search_bar_build(&f.ui, &f.search, TOP_Y, .Top_Right, 0, pill)
	gui.frame_end(&f.ui)
	testing.expect(t, shown, "search bar shown beside popup pill")

	r := capsule_rect(&f.ui)
	testing.expect_value(t, r.y, pill.y)
	testing.expect_value(t, r.x + r.w, pill.x - SEARCH_POPUP_GAP)
	testing.expect_value(t, r.h, BAR_H)

	// When the popup pill sits too close to the left edge, fall back to the corner.
	tight_pill := gui.Layout_Rect{x = 80, y = 140, w = 120, h = 28}
	f.now += 16 * time.Millisecond
	gui.frame_begin(&f.ui, 1200, 800, f.now)
	_, shown = gui_search_bar_build(&f.ui, &f.search, TOP_Y, .Top_Right, 0, tight_pill)
	gui.frame_end(&f.ui)
	testing.expect(t, shown, "fallback search bar shown")
	rf := capsule_rect(&f.ui)
	testing.expect_value(t, rf.y, TOP_Y + 8)
	testing.expect_value(t, rf.x + rf.w, f32(1200 - 16))
}
