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
