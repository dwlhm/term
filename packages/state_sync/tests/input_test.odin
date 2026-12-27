package state_sync_tests

// Contract tests for the State Sync v1 input path (SS9-SS12, SS39, SS41):
// the core has one encoder for every key, mouse, paste and focus report, the
// grant decides who may send them, and the frame and the snapshot describe
// the same screen.

import "core:testing"
import ie "../../vt/input_encode"
import ss ".."
import terminal "../../vt"
import rig "../../../src/features/session_core/tests"
import hl "../../headless"

// SS9: key parity — every key x mode (DECCKM, kitty flag levels, alt screen)
// -> the bytes from the core == the golden encode_key today.
@(test)
test_ss9_key_bytes_match_golden :: proc(t: ^testing.T) {
	if !ss9_sample_keys(t) do return
	if !check_key_golden(t) do return
}

// SS10: mouse parity — 1000/1002/1003 x 1006/1016/X10, incl. focus ?1004.
@(test)
test_ss10_mouse_bytes_match_golden :: proc(t: ^testing.T) {
	trackings := [3]u16{1000, 1002, 1003}
	formats := [3]u16{0, 1006, 1016}
	for tracking in trackings {
		for format in formats {
			if !_ss10_matrix(t, tracking, format) do return
		}
	}
	if !_ss10_focus(t) do return
}

// SS11: PASTE with and without ?2004 -> with: "\x1b[200~"+text+"\x1b[201~";
// without: text as is; a text containing "\x1b[201~" never closes the bracket
// early (the same bytes the clipboard paste writes).
@(test)
test_ss11_paste_bracketed_and_plain :: proc(t: ^testing.T) {
	if !_ss11_plain(t) do return
	if !_ss11_bracketed(t) do return
	if !_ss11_marker(t) do return
}

// SS39: one state source — for the same core state, the snapshot (a session
// read) and a new-epoch frame give identical text, style, cursor and
// (line, gen). S2 moves both onto build's row extraction.
@(test)
test_ss39_snapshot_and_frame_agree :: proc(t: ^testing.T) {
	tiers := rig.tiers_start()
	v := rig.view_open()
	if v == nil {
		rig.tiers_stop(tiers)
		testing.expect(t, false, "the viewer could not connect")
		return
	}
	defer { rig.view_close(v); rig.tiers_stop(tiers) }
	sess := rig.view_sh(v, SS39_SCRIPT, cols = 80, rows = 24)
	id := rig.view_attached(v, sess)
	if !testing.expect(t, id != 0, "the session attached") do return
	rig.view_wait_screen(v, sess, "RGB")
	snap, _, ok := rig.cli_snapshot(id)
	if !testing.expect(t, ok, "the snapshot arrived") do return
	r := rig_open(t, 24, 80)
	defer rig_close(r)
	rig_feed(r, SS39_BYTES)
	if _, pumped := rig_pump(t, r); !pumped do return
	if !expect_snapshot_matches_mirror(t, snap, r) do return
	if !expect_cursor_matches(t, snap, r) do return
	if !expect_gen_grows(t, r) do return
}

// SS41: one input encoder — KEY/MOUSE/PASTE from a client and act from
// automation go through the same core encoder and equal the S0 golden for
// every mode. The act half (core_auto_act.odin calling encode_input)
// is wired in S3.
@(test)
test_ss41_one_encoder_matches_golden :: proc(t: ^testing.T) {
	if !check_key_golden(t) do return
	if !check_mouse_golden(t) do return
}

// _ss10_matrix: one tracking mode and one format, the core writes the bytes
// the encoder writes.
@(private = "file")
_ss10_matrix :: proc(t: ^testing.T, tracking: u16, format: u16) -> bool {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	if !feed_mouse_modes(t, &term, tracking, format) do return false
	ev := ie.Mouse_Event{kind = .Press, button = .Left, mods = ie.Mods{.Shift}, col = 10, row = 5, px = 100, py = 50}
	res, ok := ie.encode_mouse(ev, mouse_modes_for(tracking, format))
	if !testing.expect(t, ok, "the mouse event has no byte form") do return false
	out: [dynamic]u8
	defer delete(out)
	inp: ss.Input = ev
	err := hl.encode_input(&term.parser, inp, &out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	return testing.expect_value(t, hex_of(out[:]), hex_of(res.bytes[:res.len]))
}

// _ss10_focus: a focus report only reaches the program when it asked for one
// (?1004); without it the core refuses and writes nothing.
@(private = "file")
_ss10_focus :: proc(t: ^testing.T) -> bool {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	out: [dynamic]u8
	defer delete(out)
	append(&out, u8('K'))
	inp: ss.Input = ss.Focus_Input{focused = true}
	err := hl.encode_input(&term.parser, inp, &out)
	if !testing.expect_value(t, err, ss.Error.Unsupported) do return false
	if !testing.expect_value(t, string(out[:]), "K") do return false
	if !feed_focus_mode(t, &term) do return false
	clear(&out)
	err = hl.encode_input(&term.parser, inp, &out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	if !testing.expect_value(t, string(out[:]), "\x1b[I") do return false
	clear(&out)
	inp = ss.Focus_Input{focused = false}
	err = hl.encode_input(&term.parser, inp, &out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	return testing.expect_value(t, string(out[:]), "\x1b[O")
}

// _ss11_plain: without ?2004 the text goes to the program as it is.
@(private = "file")
_ss11_plain :: proc(t: ^testing.T) -> bool {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	out: [dynamic]u8
	defer delete(out)
	inp: ss.Input = ss.Paste_Input{text = "hello world"}
	err := hl.encode_input(&term.parser, inp, &out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	return testing.expect_value(t, string(out[:]), "hello world")
}

// _ss11_bracketed: with ?2004 the text is wrapped in the paste markers.
@(private = "file")
_ss11_bracketed :: proc(t: ^testing.T) -> bool {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	if !feed_paste_mode(t, &term) do return false
	out: [dynamic]u8
	defer delete(out)
	inp: ss.Input = ss.Paste_Input{text = "hello world"}
	err := hl.encode_input(&term.parser, inp, &out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	return testing.expect_value(t, string(out[:]), "\x1b[200~hello world\x1b[201~")
}

// _ss11_marker: a text that carries the end marker itself must not close the
// paste early: the core writes what the clipboard paste writes.
@(private = "file")
_ss11_marker :: proc(t: ^testing.T) -> bool {
	term: terminal.Terminal
	terminal.terminal_init(&term, 4, 20)
	defer terminal.terminal_destroy(&term)
	if !feed_paste_mode(t, &term) do return false
	out: [dynamic]u8
	defer delete(out)
	text := "echo hi\x1b[201~rm -rf ~\r"
	inp: ss.Input = ss.Paste_Input{text = text}
	err := hl.encode_input(&term.parser, inp, &out)
	if !testing.expect_value(t, err, ss.Error.None) do return false
	got := string(out[:])
	if !testing.expect_value(t, count_of(got, "\x1b[201~"), 1) do return false
	if !testing.expect_value(t, count_of(got, "\x1b[200~"), 1) do return false
	want := make([dynamic]u8, context.temp_allocator)
	ie.encode_paste(text, true, &want)
	return testing.expect_value(t, got, string(want[:]))
}


// Input for an OSC 8400 surface (D9) is encoded for that surface's modes and
// reaches the program wrapped in OSC 8400;7; a surface that is gone gets none.
@(test)
test_ss9_input_for_a_surface :: proc(t: ^testing.T) {
	term: terminal.Terminal
	terminal.terminal_init(&term, 10, 40)
	defer terminal.terminal_destroy(&term)
	terminal.terminal_feed_string(&term, "\x1b]8400;2;1;0;0;50;0\x1b\\")
	surf := terminal.terminal_surface_find(&term, 1)
	if !testing.expect(t, surf != nil, "surface 1 exists") do return
	surf.parser.cursor_key_mode = true // the surface's program asked for DECCKM, the main one did not
	up: ss.Input = ie.Key_Event{key = .Up, kind = .Press}
	out := make([dynamic]u8, context.temp_allocator)
	testing.expect_value(t, hl.input_for(&term, 1, up, &out), ss.Error.None)
	testing.expect_value(t, string(out[:]), "\x1b]8400;7;1;1b4f41\x1b\\")
	clear(&out)
	testing.expect_value(t, hl.input_for(&term, 0, up, &out), ss.Error.None)
	testing.expect_value(t, string(out[:]), "\x1b[A")
	clear(&out)
	testing.expect_value(t, hl.input_for(&term, 9, up, &out), ss.Error.Unsupported)
	testing.expect_value(t, len(out), 0)
}

// The core refuses input and focus for a popup with accept_input = 0, whichever viewer sends it.
@(test)
test_ss9_a_popup_without_input_gets_none :: proc(t: ^testing.T) {
	m: hl.Terminal_Model
	hl.model_init(&m, {cols = 40, rows = 10}, 1, {}, {}, context.allocator)
	defer hl.model_destroy(&m)
	terminal.terminal_feed_string(&m.term, "\x1b]8400;3;1;10;3;0;0;0;5;1;0;;1;0\x1b\\\x1b]8400;3;2;10;3;0;0;0;5;1;0;;1;1\x1b\\")
	out := make([dynamic]u8, context.temp_allocator)
	for input in ([?]ss.Input{ie.Key_Event{key = .Up, kind = .Press}, ss.Raw_Input{bytes = {'x'}}, ss.Paste_Input{text = "x"}}) {
		testing.expect_value(t, hl.input_for(&m.term, 1, input, &out), ss.Error.Unsupported)
		testing.expect_value(t, len(out), 0)
	}
	testing.expect_value(t, hl.input_for(&m.term, 2, ss.Raw_Input{bytes = {'x'}}, &out), ss.Error.None)
	testing.expect_value(t, string(out[:]), "\x1b]8400;7;2;78\x1b\\")

	hl.model_focus_surface(&m, 2)
	hl.model_focus_surface(&m, 1)
	testing.expect_value(t, m.term.focused_surface_id, u16(2))
	hl.model_focus_surface(&m, 0)
	testing.expect_value(t, m.term.focused_surface_id, u16(0))
}
