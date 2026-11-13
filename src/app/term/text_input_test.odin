package term

import "core:testing"
import "vendor:sdl3"

@test
test_text_input_insert_and_delete :: proc(t: ^testing.T) {
	ti: Text_Input
	text_input_init(&ti)

	text_input_insert(&ti, "hello")
	testing.expect_value(t, text_input_as_string(&ti), "hello")
	testing.expect_value(t, ti.cursor, 5)

	text_input_insert(&ti, " world")
	testing.expect_value(t, text_input_as_string(&ti), "hello world")
	testing.expect_value(t, ti.cursor, 11)

	// Backspace 1 character
	ok := text_input_delete_back(&ti)
	testing.expect(t, ok)
	testing.expect_value(t, text_input_as_string(&ti), "hello worl")
	testing.expect_value(t, ti.cursor, 10)
}

@test
test_text_input_cmd_delete :: proc(t: ^testing.T) {
	ti: Text_Input
	text_input_init(&ti)
	text_input_insert(&ti, "git commit -m foo")

	// Cmd + Delete deletes from cursor to start of line
	changed, handled := text_input_handle_key(&ti, sdl3.K_BACKSPACE, sdl3.KMOD_GUI)
	testing.expect(t, handled)
	testing.expect(t, changed)
	testing.expect_value(t, text_input_as_string(&ti), "")
	testing.expect_value(t, ti.cursor, 0)
}

@test
test_text_input_word_delete :: proc(t: ^testing.T) {
	ti: Text_Input
	text_input_init(&ti)
	text_input_insert(&ti, "cargo build --release")

	// Option + Delete deletes "--release"
	changed1, handled1 := text_input_handle_key(&ti, sdl3.K_BACKSPACE, sdl3.KMOD_ALT)
	testing.expect(t, handled1)
	testing.expect(t, changed1)
	testing.expect_value(t, text_input_as_string(&ti), "cargo build ")

	// Ctrl + Delete deletes "build "
	changed2, handled2 := text_input_handle_key(&ti, sdl3.K_BACKSPACE, sdl3.KMOD_CTRL)
	testing.expect(t, handled2)
	testing.expect(t, changed2)
	testing.expect_value(t, text_input_as_string(&ti), "cargo ")
}

@test
test_text_input_selection_and_replace :: proc(t: ^testing.T) {
	ti: Text_Input
	text_input_init(&ti)
	text_input_insert(&ti, "replace me")

	// Select all via Cmd + A
	_, handled_a := text_input_handle_key(&ti, sdl3.K_A, sdl3.KMOD_GUI)
	testing.expect(t, handled_a)
	s, e, active := text_input_selection_range(&ti)
	testing.expect(t, active)
	testing.expect_value(t, s, 0)
	testing.expect_value(t, e, 10)

	// Typing while selection is active replaces entire selected text
	text_input_insert(&ti, "done")
	testing.expect_value(t, text_input_as_string(&ti), "done")
	testing.expect_value(t, ti.cursor, 4)
	testing.expect(t, !ti.sel_active)

	// Select with Shift + Left twice
	text_input_move_cursor(&ti, forward = false, word_jump = false, select = true)
	text_input_move_cursor(&ti, forward = false, word_jump = false, select = true)
	s2, e2, active2 := text_input_selection_range(&ti)
	testing.expect(t, active2)
	testing.expect_value(t, s2, 2)
	testing.expect_value(t, e2, 4)

	// Pressing Backspace deletes the selection
	changed_del, handled_del := text_input_handle_key(&ti, sdl3.K_BACKSPACE, sdl3.KMOD_NONE)
	testing.expect(t, handled_del)
	testing.expect(t, changed_del)
	testing.expect_value(t, text_input_as_string(&ti), "do")
	testing.expect_value(t, ti.cursor, 2)
	testing.expect(t, !ti.sel_active)
}

@test
test_text_input_delete_forward :: proc(t: ^testing.T) {
	ti: Text_Input
	text_input_init(&ti)
	text_input_insert(&ti, "hello")
	ti.cursor = 1

	// Delete forward removes 'e' at cursor
	ok := text_input_delete_forward(&ti)
	testing.expect(t, ok)
	testing.expect_value(t, text_input_as_string(&ti), "hllo")
	testing.expect_value(t, ti.cursor, 1)

	// Delete at end fails
	ti.cursor = ti.len
	testing.expect(t, !text_input_delete_forward(&ti))

	// Multi-byte UTF-8 forward delete
	text_input_clear(&ti)
	text_input_insert(&ti, "café")
	ti.cursor = 3 // before 'é' (2 bytes)
	ok_utf8 := text_input_delete_forward(&ti)
	testing.expect(t, ok_utf8)
	testing.expect_value(t, text_input_as_string(&ti), "caf")

	// Delete forward with active selection deletes selection
	text_input_insert(&ti, "eteria")
	ti.sel_anchor = 3
	ti.cursor = 7
	ti.sel_active = true
	changed, handled := text_input_handle_key(&ti, sdl3.K_DELETE, sdl3.KMOD_NONE)
	testing.expect(t, handled)
	testing.expect(t, changed)
	testing.expect_value(t, text_input_as_string(&ti), "cafia")
	testing.expect_value(t, ti.cursor, 3)
}

@test
test_text_input_selected_string :: proc(t: ^testing.T) {
	ti: Text_Input
	text_input_init(&ti)
	testing.expect_value(t, text_input_selected_string(&ti), "")

	text_input_insert(&ti, "antigravity editor")
	testing.expect_value(t, text_input_selected_string(&ti), "")

	text_input_select_all(&ti)
	testing.expect_value(t, text_input_selected_string(&ti), "antigravity editor")

	// Forward range
	ti.sel_anchor = 0
	ti.cursor = 11
	ti.sel_active = true
	testing.expect_value(t, text_input_selected_string(&ti), "antigravity")

	// Reverse range (cursor < anchor)
	ti.sel_anchor = 18
	ti.cursor = 12
	testing.expect_value(t, text_input_selected_string(&ti), "editor")

	text_input_clear_selection(&ti)
	testing.expect_value(t, text_input_selected_string(&ti), "")
}

@test
test_chrome_text_byte_index_at_x :: proc(t: ^testing.T) {
	m := visual_metrics_make(1.0)
	font_h: f32 = 20.0
	adv := chrome_text_advance(m, font_h)

	// Bounds
	testing.expect_value(t, chrome_text_byte_index_at_x(m, "hello", -10.0, font_h), 0)
	testing.expect_value(t, chrome_text_byte_index_at_x(m, "hello", 0.0, font_h), 0)
	testing.expect_value(t, chrome_text_byte_index_at_x(m, "hello", 1000.0, font_h), 5)

	// Midpoint snapping
	testing.expect_value(t, chrome_text_byte_index_at_x(m, "hello", adv * 0.4, font_h), 0)
	testing.expect_value(t, chrome_text_byte_index_at_x(m, "hello", adv * 0.6, font_h), 1)
	testing.expect_value(t, chrome_text_byte_index_at_x(m, "hello", adv * 2.8, font_h), 3)

	// UTF-8 multi-byte characters ('π' is 2 bytes: offsets 1..3)
	utf8_text := "aπb"
	testing.expect_value(t, chrome_text_byte_index_at_x(m, utf8_text, adv * 1.2, font_h), 1)
	testing.expect_value(t, chrome_text_byte_index_at_x(m, utf8_text, adv * 1.8, font_h), 3)
}

@test
test_chrome_text_slice_for_viewport :: proc(t: ^testing.T) {
	m := visual_metrics_make(1.0)
	font_h: f32 = 20.0
	adv := chrome_text_advance(m, font_h)

	// Empty and zero-width edge cases
	sub0, off0 := chrome_text_slice_for_viewport(m, "", 0, 100.0, font_h)
	testing.expect_value(t, sub0, "")
	testing.expect_value(t, off0, 0.0)

	sub_z, _ := chrome_text_slice_for_viewport(m, "hello", 0, 0.0, font_h)
	testing.expect_value(t, sub_z, "")

	// Fully visible text starting at 0
	sub1, off1 := chrome_text_slice_for_viewport(m, "ABCDEF", 0, adv * 3.0, font_h)
	testing.expect_value(t, sub1, "ABC")
	testing.expect_value(t, off1, 0.0)

	// Scrolled into mid-glyph: scroll_x = adv * 1.5
	sub2, off2 := chrome_text_slice_for_viewport(m, "ABCDEF", adv * 1.5, adv * 2.0, font_h)
	testing.expect_value(t, sub2, "BCD")
	testing.expect(t, abs(off2 - (-0.5 * adv)) < 0.001)

	// Scrolled beyond end
	sub_end, _ := chrome_text_slice_for_viewport(m, "ABC", adv * 10.0, adv * 2.0, font_h)
	testing.expect_value(t, sub_end, "")
}
