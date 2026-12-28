package gui_tests

// Command Palette widget: input, navigation, click activation, scrim close, 0-alloc.

import "core:mem"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

@(private = "file")
pal_measure :: proc(_: rawptr, text: string, size: f32) -> [2]f32 {
	runes := 0
	for _ in text do runes += 1
	return {f32(runes) * 7, size * 1.2}
}

@(private = "file")
pal_init :: proc(t: ^testing.T, u: ^gui.Ui, km: ^keymap.Keymap, carets: ^gui.Text_Carets_Measure) {
	keymap.keymap_init(km)
	gui.commands_register(km)
	w.text_commands_register(km)
	layers := [1]keymap.Layer{{name = "text", bindings = w.text_keys(.Mac)}}
	_ = keymap.keymap_build(km, .Mac, layers[:])
	carets^ = {measure = pal_measure}
	cfg := gui.DEFAULT_CONFIG
	cfg.keymap = km
	cfg.measure_text = pal_measure
	cfg.text_carets, cfg.text_carets_user = gui.text_carets_from_measure(carets)
	testing.expect_value(t, gui.init(u, cfg), nil)
	gui.input_mouse_move(u, -1, -1)
}

@(test)
palette_input_nav_and_activation :: proc(t: ^testing.T) {
	km: keymap.Keymap
	carets: gui.Text_Carets_Measure
	u: gui.Ui
	pal_init(t, &u, &km, &carets)
	defer {
		gui.destroy(&u)
		keymap.keymap_destroy(&km)
	}

	query: [dynamic]u8
	defer delete(query)
	rows := [3]w.Palette_Row{
		{kind = .Header, title = "Tabs"},
		{kind = .Item, id = 101, title = "New Tab", subtitle = "Open a tab", shortcut = "Cmd+T"},
		{kind = .Item, id = 102, title = "Close Tab", subtitle = "Close active", shortcut = "Cmd+W"},
	}
	hints := [2]w.Palette_Hint{{key = "Enter", label = "Run"}, {key = "Esc", label = "Close"}}
	props := w.Palette_Props{
		query       = &query,
		placeholder = "Search…",
		rows        = rows[:],
		selected    = 1,
		hints       = hints[:],
		opacity     = 1,
	}

	step := proc(u: ^gui.Ui, p: w.Palette_Props) -> w.Palette_Result {
		gui.frame_begin(u, 1000, 700, 0)
		res := w.palette(u, p)
		gui.frame_end(u)
		return res
	}

	_ = step(&u, props)
	testing.expect(t, gui.modal_active(&u), "palette is modal")

	gui.input_text(&u, "tab")
	res := step(&u, props)
	testing.expect(t, res.query_changed, "typing reports query_changed")
	testing.expect_value(t, string(query[:]), "tab")

	gui.input_key(&u, keymap.K_DOWN, true, {})
	gui.input_key(&u, keymap.K_DOWN, false, {})
	res = step(&u, props)
	testing.expect_value(t, res.nav_delta, 1)

	props.selected = 2
	gui.input_key(&u, keymap.K_ENTER, true, {})
	gui.input_key(&u, keymap.K_ENTER, false, {})
	res = step(&u, props)
	testing.expect(t, res.activated, "enter activates selected item")
	testing.expect_value(t, res.activated_index, 2)
	testing.expect_value(t, res.activated_id, u64(102))

	gui.input_key(&u, keymap.K_ESCAPE, true, {})
	gui.input_key(&u, keymap.K_ESCAPE, false, {})
	res = step(&u, props)
	testing.expect(t, res.esc_pressed, "esc reported")
}

@(private = "file")
Pal_Harness :: struct {
	km:     keymap.Keymap,
	carets: gui.Text_Carets_Measure,
	ui:     gui.Ui,
	size:   [2]f32,
	query:  [dynamic]u8,
	props:  w.Palette_Props,
}

@(private = "file")
pal_open :: proc(t: ^testing.T, h: ^Pal_Harness, rows: []w.Palette_Row, hints: []w.Palette_Hint = nil) {
	pal_init(t, &h.ui, &h.km, &h.carets)
	h.size = {1280, 800}
	h.props = {query = &h.query, placeholder = "Search", rows = rows, hints = hints, opacity = 1}
	for _ in 0 ..< 3 do _ = pal_frame(h)
}

@(private = "file")
pal_close :: proc(h: ^Pal_Harness) {
	gui.destroy(&h.ui)
	keymap.keymap_destroy(&h.km)
	delete(h.query)
}

@(private = "file")
pal_frame :: proc(h: ^Pal_Harness) -> w.Palette_Result {
	gui.frame_begin(&h.ui, h.size.x, h.size.y, 0)
	res := w.palette(&h.ui, h.props)
	gui.frame_end(&h.ui)
	return res
}

@(private = "file")
pal_click :: proc(h: ^Pal_Harness, p: [2]f32) -> w.Palette_Result {
	gui.input_mouse_move(&h.ui, p.x, p.y)
	_ = pal_frame(h)
	gui.input_mouse_button(&h.ui, true)
	_ = pal_frame(h)
	gui.input_mouse_button(&h.ui, false)
	return pal_frame(h)
}

@(private = "file")
pal_text :: proc(h: ^Pal_Harness, s: string) -> (gui.Cmd, bool) {
	for c in gui.commands(&h.ui) do if c.kind == .Text && c.text == s do return c, true
	return {}, false
}

@(private = "file")
pal_cmd :: proc(h: ^Pal_Harness, kind: gui.Cmd_Kind, color: gui.Color) -> (found: gui.Cmd, count: int) {
	for c in gui.commands(&h.ui) do if c.kind == kind && c.color == color {
		if count == 0 do found = c
		count += 1
	}
	return
}

@(private = "file")
pal_center :: proc(r: gui.Layout_Rect) -> [2]f32 {return {r.x + r.w / 2, r.y + r.h / 2}}

@(private = "file")
pal_centered :: proc(t: ^testing.T, inner, outer: gui.Layout_Rect, loc := #caller_location) {
	d := pal_center(inner) - pal_center(outer)
	testing.expectf(t, abs(d.x) <= 1 && abs(d.y) <= 1, "text %v is not centered in %v", inner, outer, loc = loc)
	testing.expectf(t, inner.w <= outer.w && inner.h <= outer.h, "text %v is larger than %v", inner, outer, loc = loc)
}

@(test)
palette_layout_matches_artboard :: proc(t: ^testing.T) {
	rows: [8]w.Palette_Row
	for &r, i in rows do r = {kind = .Item, id = u64(i + 1), title = "Action", subtitle = "Detail", shortcut = "K"}
	rows[0].title = "First"
	hints := [2]w.Palette_Hint{{key = "R", label = "Run"}, {key = "esc", label = "Close"}}
	h: Pal_Harness
	pal_open(t, &h, rows[:], hints[:])
	defer pal_close(&h)
	theme := w.PALETTE_THEME_DEFAULT

	ring, rings := pal_cmd(&h, .Border, theme.input_ring)
	testing.expect_value(t, rings, 1)
	testing.expect_value(t, ring.rect, gui.Layout_Rect{380, 60, 520, 32})
	testing.expect_value(t, ring.radius, 16)
	testing.expect_value(t, ring.border_width, 1.5)

	// Six rows of 32 with 1px gaps in 5px of padding, 8px below the capsule.
	card, _ := pal_cmd(&h, .Rect, theme.panel_bg)
	testing.expect_value(t, card.rect, gui.Layout_Rect{380, 100, 520, 207})
	testing.expect_value(t, card.radius, 12)
	testing.expect_value(t, card.top_highlight, theme.panel_top_hl)
	testing.expect_value(t, card.bottom_shade, theme.panel_bottom_sh)
	outline, _ := pal_cmd(&h, .Border, theme.panel_outline)
	testing.expect_value(t, outline.rect, gui.Layout_Rect{379, 99, 522, 209})

	// One flat selected row; only it shows its subtitle.
	sel, sels := pal_cmd(&h, .Rect, theme.row_selected_bg)
	testing.expect_value(t, sels, 1)
	testing.expect_value(t, sel.rect, gui.Layout_Rect{385, 105, 510, 32})
	testing.expect_value(t, sel.radius, 8)
	title, title_ok := pal_text(&h, "First")
	testing.expect(t, title_ok, "title drawn")
	testing.expect_value(t, title.font_weight, gui.Font_Weight.Medium)
	testing.expect(t, abs(pal_center(title.rect).y - pal_center(sel.rect).y) <= 1, "title is centered in its row")
	details := 0
	for c in gui.commands(&h.ui) do if c.kind == .Text && c.text == "Detail" do details += 1
	testing.expect_value(t, details, 1)
	shortcut, _ := pal_text(&h, "K")
	testing.expect_value(t, shortcut.rect.x + shortcut.rect.w, 885)

	// Hint pills end at the card's right edge, each label before its keycap.
	pills: [2]gui.Cmd
	caps: [2]gui.Cmd
	pill_n, cap_n := 0, 0
	for c in gui.commands(&h.ui) {
		if c.kind != .Rect do continue
		if c.color == theme.hint_bg && pill_n < 2 {
			pills[pill_n] = c
			pill_n += 1
		}
		if c.color == theme.keycap_bg && cap_n < 2 {
			caps[cap_n] = c
			cap_n += 1
		}
	}
	testing.expect_value(t, pill_n, 2)
	testing.expect_value(t, cap_n, 2)
	testing.expect_value(t, pills[0].rect.y, 315)
	testing.expect_value(t, pills[0].rect.h, 30)
	testing.expect_value(t, pills[1].rect.x + pills[1].rect.w, 900)
	testing.expect_value(t, pills[1].rect.x - (pills[0].rect.x + pills[0].rect.w), 8)
	for hint, i in hints {
		keycap, _ := pal_text(&h, hint.key)
		pal_centered(t, keycap.rect, caps[i].rect)
		text, _ := pal_text(&h, hint.label)
		testing.expect(t, text.rect.x + text.rect.w <= caps[i].rect.x, "label comes before its keycap")
	}
}

@(test)
palette_empty_state :: proc(t: ^testing.T) {
	h: Pal_Harness
	pal_open(t, &h, nil)
	defer pal_close(&h)

	card, _ := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.panel_bg)
	testing.expect_value(t, card.rect.h, 44)
	text, ok := pal_text(&h, "No results")
	testing.expect(t, ok, "default empty text")
	pal_centered(t, text.rect, card.rect)

	h.props.empty_text = "Nothing here"
	_ = pal_frame(&h)
	_, ok = pal_text(&h, "Nothing here")
	testing.expect(t, ok, "custom empty text")

	gui.input_key(&h.ui, keymap.K_ENTER, true, {})
	gui.input_key(&h.ui, keymap.K_ENTER, false, {})
	testing.expect(t, !pal_frame(&h).activated, "enter without rows activates nothing")
}

@(test)
palette_scrolls_to_selection_and_by_wheel :: proc(t: ^testing.T) {
	rows: [40]w.Palette_Row
	for &r, i in rows do r = {kind = .Item, id = u64(i + 1), title = "Action"}
	rows[0] = {kind = .Header, title = "Section"}
	rows[39].title = "Last"
	h: Pal_Harness
	pal_open(t, &h, rows[:])
	defer pal_close(&h)

	drawn := 0
	for c in gui.commands(&h.ui) do if c.kind == .Text && c.text == "Action" do drawn += 1
	testing.expectf(t, drawn <= 8, "only the rows in view are built, got %d", drawn)

	h.props.selected = 39
	_ = pal_frame(&h)
	card, _ := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.panel_bg)
	sel, sels := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.row_selected_bg)
	testing.expect_value(t, sels, 1)
	testing.expect(t, abs(sel.rect.y + sel.rect.h - (card.rect.y + card.rect.h - 5)) < 0.01, "last row ends at the card's padding")

	p := pal_center(card.rect)
	gui.input_mouse_move(&h.ui, p.x, p.y)
	_ = pal_frame(&h)
	gui.input_scroll(&h.ui, 0, -100000)
	_ = pal_frame(&h)
	_ = pal_frame(&h)
	_, top := pal_text(&h, "Section")
	_, bottom := pal_text(&h, "Last")
	testing.expect(t, top && !bottom, "the wheel scrolls back to the top")
}

@(test)
palette_clicks :: proc(t: ^testing.T) {
	rows := [2]w.Palette_Row{{kind = .Item, id = 7, title = "One"}, {kind = .Item, id = 8, title = "Two"}}
	hints := [1]w.Palette_Hint{{key = "esc", label = "Close"}}
	h: Pal_Harness
	pal_open(t, &h, rows[:], hints[:])
	defer pal_close(&h)

	two, _ := pal_text(&h, "Two")
	res := pal_click(&h, pal_center(two.rect))
	testing.expect(t, res.activated, "click activates the row")
	testing.expect_value(t, res.activated_id, u64(8))

	// A press on a hint neither closes the palette nor takes the keyboard from it.
	hint, _ := pal_text(&h, "Close")
	res = pal_click(&h, pal_center(hint.rect))
	testing.expect(t, !res.scrim_clicked && !res.activated, "a hint is not the scrim")
	gui.input_text(&h.ui, "x")
	testing.expect(t, pal_frame(&h).query_changed, "typing still reaches the query")

	testing.expect(t, pal_click(&h, {20, 700}).scrim_clicked, "click outside reports the scrim")
}

@(test)
palette_narrow_window_and_fade :: proc(t: ^testing.T) {
	long := "A command title that is far too long for a window this narrow to show"
	rows: [20]w.Palette_Row
	for &r in rows do r = {kind = .Item, title = long, subtitle = long, shortcut = "KEY"}
	hints := [1]w.Palette_Hint{{key = "esc", label = "Close"}}
	h: Pal_Harness
	pal_open(t, &h, rows[:], hints[:])
	defer pal_close(&h)

	h.size = {320, 240}
	h.props.opacity = 0.5
	for _ in 0 ..< 2 do _ = pal_frame(&h)
	card, _ := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.panel_bg)
	testing.expect_value(t, card.rect.x, 16)
	testing.expect_value(t, card.rect.w, 288)
	testing.expect_value(t, card.opacity, 0.5)
	shortcut, _ := pal_text(&h, "KEY")
	testing.expect_value(t, shortcut.rect.x + shortcut.rect.w, card.rect.x + card.rect.w - 15)
	pill, _ := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.hint_bg)
	testing.expect(t, pill.rect.y + pill.rect.h <= 240, "the hints stay in the window")
}

@(test)
palette_zero_alloc_steady_state :: proc(t: ^testing.T) {
	km: keymap.Keymap
	carets: gui.Text_Carets_Measure
	u: gui.Ui
	pal_init(t, &u, &km, &carets)
	defer {
		gui.destroy(&u)
		keymap.keymap_destroy(&km)
	}

	query: [dynamic]u8
	defer delete(query)
	rows: [20]w.Palette_Row
	for i in 0 ..< 20 {
		rows[i] = {kind = .Item, id = u64(i + 1), title = "Action", subtitle = "Detail"}
	}
	props := w.Palette_Props{query = &query, rows = rows[:], selected = 0, opacity = 1}
	for _ in 0 ..< 3 {
		gui.frame_begin(&u, 1000, 700, 0)
		_ = w.palette(&u, props)
		gui.frame_end(&u)
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		for _ in 0 ..< 10 {
			gui.frame_begin(&u, 1000, 700, 0)
			_ = w.palette(&u, props)
			gui.frame_end(&u)
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
palette_keeps_selection_visible_on_shrink_and_filter :: proc(t: ^testing.T) {
	rows: [20]w.Palette_Row
	for &r, i in rows do r = {kind = .Item, id = u64(i + 1), title = "Action"}
	rows[5].title = "Target"
	h: Pal_Harness
	pal_open(t, &h, rows[:])
	defer pal_close(&h)

	// Select row 5 in a tall window (visible without scrolling).
	h.props.selected = 5
	_ = pal_frame(&h)
	_, visible_tall := pal_text(&h, "Target")
	testing.expect(t, visible_tall, "target visible in tall window")

	// Shrink window height so only ~2 rows fit while selected stays 5.
	h.size = {800, 220}
	_ = pal_frame(&h)
	card, _ := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.panel_bg)
	sel, sels := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.row_selected_bg)
	testing.expect_value(t, sels, 1)
	testing.expect(t, sel.rect.y >= card.rect.y + 4 && sel.rect.y + sel.rect.h <= card.rect.y + card.rect.h - 4, "selected row stays inside shrunk card")

	// Filter/replace rows with fewer items while keeping selected index at 1 after scrolling down.
	h.size = {800, 700}
	h.props.selected = 18
	_ = pal_frame(&h)
	h.props.rows = rows[:10]
	h.props.selected = 1
	_ = pal_frame(&h)
	card2, _ := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.panel_bg)
	sel2, sels2 := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.row_selected_bg)
	testing.expect_value(t, sels2, 1)
	testing.expect(t, sel2.rect.y >= card2.rect.y + 4 && sel2.rect.y + sel2.rect.h <= card2.rect.y + card2.rect.h - 4, "selected row stays visible after filter")

	// Now shrink row list while selected stays at the SAME index (1) after manual wheel scroll down.
	h.props.rows = rows[:20]
	h.props.selected = 1
	_ = pal_frame(&h)
	p := pal_center(card2.rect)
	gui.input_mouse_move(&h.ui, p.x, p.y)
	_ = pal_frame(&h)
	gui.input_scroll(&h.ui, 0, 100000)
	_ = pal_frame(&h)
	_ = pal_frame(&h)
	// Row count changes (20 -> 12), selected stays 1: must pull row 1 back into view.
	h.props.rows = rows[:12]
	_ = pal_frame(&h)
	card3, _ := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.panel_bg)
	sel3, sels3 := pal_cmd(&h, .Rect, w.PALETTE_THEME_DEFAULT.row_selected_bg)
	testing.expect_value(t, sels3, 1)
	testing.expect(t, sel3.rect.y >= card3.rect.y + 4 && sel3.rect.y + sel3.rect.h <= card3.rect.y + card3.rect.h - 4, "selected row pulled back into view when row count changes")
}
