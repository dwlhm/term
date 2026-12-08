package state_sync_tests

// SS9: the key matrix. For a representative sample of keys the core encoder
// must write exactly the bytes the terminal encoder writes, in every mode a
// program can ask for: DECCKM, the kitty keyboard flag levels and the
// alternate screen.

import "core:testing"
import ie "../../../src/core/terminal/input_encode"
import ss ".."
import terminal "../../../src/core/terminal"
import core "../../../src/features/session_core"

// SS9_KEYS: a representative sample of the key matrix.
@(private = "file")
SS9_KEYS := [6]ie.Key_Event{
	{key = .Up, kind = .Press},
	{key = .F5, kind = .Press},
	{key = .Enter, kind = .Press},
	{key = .Tab, kind = .Press},
	{key = .Char, char = 'a', mods = ie.Mods{.Ctrl}, kind = .Press},
	{key = .Char, char = 'z', mods = ie.Mods{.Alt}, kind = .Press},
}

// ss9_sample_keys: in every mode (DECCKM, kitty flag levels, alt screen) the
// core writes the bytes the encoder writes for the same event.
ss9_sample_keys :: proc(t: ^testing.T) -> bool {
	flag_levels := [4]u8{0, 1, 3, 31}
	app_modes := [2]bool{false, true}
	for flags in flag_levels {
		for app in app_modes {
			if !_ss9_mode(t, flags, app) do return false
		}
	}
	return true
}

@(private = "file")
_ss9_mode :: proc(t: ^testing.T, flags: u8, app: bool) -> bool {
	alt_modes := [2]bool{false, true}
	for alt in alt_modes {
		term: terminal.Terminal
		terminal.terminal_init(&term, 4, 20)
		// The program asks for its modes on the screen it runs on: the
		// alternate screen has its own kitty keyboard stack.
		if alt do terminal.terminal_feed_string(&term, "\x1b[?1049h")
		if !feed_key_modes(t, &term, flags, app) {
			terminal.terminal_destroy(&term)
			return false
		}
		ok := _ss9_keys(t, &term, flags, app)
		terminal.terminal_destroy(&term)
		if !ok do return false
	}
	return true
}

@(private = "file")
_ss9_keys :: proc(t: ^testing.T, term: ^terminal.Terminal, flags: u8, app: bool) -> bool {
	out: [dynamic]u8
	defer delete(out)
	for ev in SS9_KEYS {
		clear(&out)
		inp: ss.Input = ev
		err := core.core_encode_input(&term.parser, inp, &out)
		if !testing.expect_value(t, err, ss.Error.None) do return false
		res, ok := ie.encode_key(ev, ie.Key_Modes{app_cursor = app, kitty_flags = flags})
		if !testing.expect(t, ok, "the sample key has no byte form") do return false
		if !testing.expect_value(t, hex_of(out[:]), hex_of(res.bytes[:res.len])) do return false
	}
	return true
}
