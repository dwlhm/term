package gui_tests

// Keyboard input, focus and Tab navigation. Behaviour follows WAI-ARIA APG
// (https://www.w3.org/WAI/ARIA/apg/practices/keyboard-interface/): "The
// default order of elements in the tab sequence is the order of elements in
// the DOM", and the button pattern: "Enter: Activates the button." / "Space:
// Activates the button."

import "core:strings"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

@(private = "file")
measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 10, 10}
}

@(private = "file")
nav_ui :: proc(ui: ^gui.Ui) {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 256
	cfg.measure_text = measure
	_ = gui.init(ui, cfg)
}

@(private = "file")
Nav :: struct {
	labels:  []string,
	clicked: [8]int,
	resp:    [8]gui.Response, // what each button returned last frame
	hidden:  bool, // add a hidden focusable node after the first button
	clipped: bool, // add a clip box whose second button is out of view
}

@(private = "file")
nav_frame :: proc(ui: ^gui.Ui, s: ^Nav) {
	gui.frame_begin(ui, 300, 100, 0)
	if w.row(ui, gap = 4) {
		for label, i in s.labels {
			s.resp[i] = w.button(ui, label, key = u64(i))
			if .Clicked in s.resp[i] do s.clicked[i] += 1
			if i == 0 && s.hidden {
				gui.node_open(ui, "ghost", {hidden = true}, {flags = {.Hit, .Focusable}})
				gui.node_close(ui)
			}
		}
		if s.clipped {
			if w.box(ui, {height = gui.px(20), overflow = {.Hidden, .Hidden}, direction = .Column}, {flags = {.Clip}}) {
				w.button(ui, "In")
				w.button(ui, "Out")
			}
		}
	}
	gui.frame_end(ui)
}

// run builds frames until the Ui is idle, as an app loop does.
@(private = "file")
run :: proc(ui: ^gui.Ui, s: ^Nav) {
	nav_frame(ui, s)
	for i := 0; gui.wants_frame(ui, 0) && i < 8; i += 1 do nav_frame(ui, s)
}

@(private = "file")
tap :: proc(ui: ^gui.Ui, key: keymap.Key, mods: keymap.Mods = {}) {
	gui.input_key(ui, key, true, mods)
	gui.input_key(ui, key, false, mods)
}

// focused returns the dump line of the focused node, trimmed.
@(private = "file")
focused :: proc(ui: ^gui.Ui) -> string {
	b := strings.builder_make(context.temp_allocator)
	gui.dump(ui, &b)
	s := strings.to_string(b)
	for line in strings.split_lines_iterator(&s) {
		if strings.contains(line, " focused") do return strings.trim_space(line)
	}
	return ""
}

@(private = "file")
name_of :: proc(line: string) -> string {
	q := strings.index_byte(line, '"')
	if q < 0 do return line
	rest := line[q + 1:]
	return rest[:strings.index_byte(rest, '"')]
}

@(test)
tab_moves_focus_in_tree_order_and_wraps :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A", "B", "C"}}
	run(&ui, &s)
	testing.expect_value(t, focused(&ui), "")

	for want in ([]string{"A", "B", "C", "A"}) {
		tap(&ui, keymap.K_TAB)
		run(&ui, &s)
		testing.expect_value(t, name_of(focused(&ui)), want)
	}
	for want in ([]string{"C", "B"}) {
		tap(&ui, keymap.K_TAB, {.Shift})
		run(&ui, &s)
		testing.expect_value(t, name_of(focused(&ui)), want)
	}
	// Ctrl+Tab is not navigation: it reaches the focused widget instead.
	tap(&ui, keymap.K_TAB, {.Ctrl})
	run(&ui, &s)
	testing.expect_value(t, name_of(focused(&ui)), "B")
}

@(test)
shift_tab_from_no_focus_goes_to_the_last :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A", "B", "C"}}
	run(&ui, &s)
	tap(&ui, keymap.K_TAB, {.Shift})
	run(&ui, &s)
	testing.expect_value(t, name_of(focused(&ui)), "C")
}

@(test)
tab_skips_hidden_and_clipped_out_nodes :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A", "B"}, hidden = true, clipped = true}
	run(&ui, &s)
	for want in ([]string{"A", "B", "In", "A"}) {
		tap(&ui, keymap.K_TAB)
		run(&ui, &s)
		testing.expect_value(t, name_of(focused(&ui)), want)
	}
}

@(test)
keys_in_one_batch_keep_their_order :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A", "B"}}
	run(&ui, &s)
	tap(&ui, keymap.K_TAB)
	run(&ui, &s)
	// Enter for A, Tab, Enter for B, all before the next frame.
	tap(&ui, keymap.K_ENTER)
	tap(&ui, keymap.K_TAB)
	tap(&ui, keymap.K_ENTER)
	run(&ui, &s)
	testing.expect_value(t, s.clicked[0], 1)
	testing.expect_value(t, s.clicked[1], 1)
	testing.expect_value(t, name_of(focused(&ui)), "B")
	testing.expect(t, !gui.wants_frame(&ui, 0), "idle after the queue drained")
}

@(test)
enter_and_space_activate_the_focused_button :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A", "B"}}
	run(&ui, &s)
	tap(&ui, keymap.K_TAB)
	run(&ui, &s)

	tap(&ui, keymap.K_ENTER)
	run(&ui, &s)
	testing.expect_value(t, s.clicked[0], 1)

	// Space activates on release and shows the button pressed while held.
	gui.input_key(&ui, keymap.K_SPACE, true, {})
	run(&ui, &s)
	testing.expect_value(t, s.clicked[0], 1)
	testing.expect(t, .Pressed in s.resp[0], "pressed while Space is held")
	gui.input_key(&ui, keymap.K_SPACE, false, {})
	run(&ui, &s)
	testing.expect_value(t, s.clicked[0], 2)
	testing.expect(t, .Pressed not_in s.resp[0], "released")

	// Enter on an unfocused button does nothing; keys need focus.
	testing.expect_value(t, s.clicked[1], 0)
}

@(test)
focus_clears_when_its_node_vanishes :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A", "B"}}
	run(&ui, &s)
	tap(&ui, keymap.K_TAB)
	tap(&ui, keymap.K_TAB)
	run(&ui, &s)
	testing.expect_value(t, name_of(focused(&ui)), "B")

	s.labels = {"A"}
	run(&ui, &s)
	testing.expect_value(t, focused(&ui), "")
	// Focus does not come back with the node: it was lost.
	s.labels = {"A", "B"}
	run(&ui, &s)
	testing.expect_value(t, focused(&ui), "")
	tap(&ui, keymap.K_TAB)
	run(&ui, &s)
	testing.expect_value(t, name_of(focused(&ui)), "A")
}

// Selectors 4 §9.4 (https://drafts.csswg.org/selectors-4/#the-focus-visible-pseudo):
// "If the user interacts with the page via keyboard ..., indicate focus." /
// "If the user interacts with the page via a pointing device ... and the
// focused element does not support keyboard input, don't indicate focus."
@(test)
pointer_focus_is_not_visible_keyboard_focus_is :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A", "B"}}
	run(&ui, &s)
	gui.input_mouse_move(&ui, 5, 5)
	gui.input_mouse_button(&ui, true)
	gui.input_mouse_button(&ui, false)
	run(&ui, &s)
	line := focused(&ui)
	testing.expect_value(t, name_of(line), "A")
	testing.expect(t, !strings.contains(line, "focus-visible"), line)

	tap(&ui, keymap.K_TAB)
	run(&ui, &s)
	line = focused(&ui)
	testing.expect_value(t, name_of(line), "B")
	testing.expect(t, strings.contains(line, "focus-visible"), line)

	// A click on nothing focusable clears focus.
	gui.input_mouse_move(&ui, 290, 90)
	gui.input_mouse_button(&ui, true)
	gui.input_mouse_button(&ui, false)
	run(&ui, &s)
	testing.expect_value(t, focused(&ui), "")
}

@(test)
focus_set_moves_focus_from_code :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	want_focus := true
	frame :: proc(ui: ^gui.Ui, want_focus: ^bool) {
		gui.frame_begin(ui, 300, 100, 0)
		if w.row(ui) {
			w.button(ui, "A")
			n := gui.node_open(ui, "field", {width = gui.px(20), height = gui.px(20)}, {flags = {.Hit, .Focusable}})
			if want_focus^ {
				gui.focus_set(ui, n)
				want_focus^ = false
			}
			gui.node_close(ui)
		}
		gui.frame_end(ui)
	}
	frame(&ui, &want_focus)
	testing.expect(t, gui.wants_frame(&ui, 0), "a focus change during the build asks for a frame")
	frame(&ui, &want_focus)
	testing.expect_value(t, focused(&ui), "field [34,0 20x20] focused")
}

@(test)
a_full_key_queue_reports :: proc(t: ^testing.T) {
	ui: gui.Ui
	nav_ui(&ui)
	defer gui.destroy(&ui)
	s := Nav{labels = {"A"}}
	run(&ui, &s)
	for _ in 0 ..< gui.KEY_QUEUE + 3 do gui.input_key(&ui, keymap.K_ENTER, true, {}, repeat = true)
	gui.frame_begin(&ui, 300, 100, 0)
	errs := gui.errors_take(&ui)
	gui.frame_end(&ui)
	testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "3 key events dropped"), "expected a dropped-keys report")
}
