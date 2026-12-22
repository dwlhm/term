package keymap_tests

import km ".."
import "core:testing"

@(test)
parse_valid_chords_and_primary :: proc(t: ^testing.T) {
	// Single named keys and modifiers.
	seq, err := km.chord_parse("tab", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq.len, u8(1))
	testing.expect_value(t, seq.chords[0], km.Chord{key = km.K_TAB, mods = {}})

	seq, err = km.chord_parse("Shift+Ctrl+Z", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq.chords[0], km.Chord{key = km.K_Z, mods = {.Shift, .Ctrl}})

	// "primary" resolves to Super on Mac, Ctrl on Windows and Linux.
	seq_mac, err_mac := km.chord_parse("primary+s", .Mac)
	testing.expect_value(t, err_mac.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq_mac.chords[0], km.Chord{key = km.K_S, mods = {.Super}})

	seq_win, err_win := km.chord_parse("primary+s", .Windows)
	testing.expect_value(t, err_win.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq_win.chords[0], km.Chord{key = km.K_S, mods = {.Ctrl}})

	seq_lin, err_lin := km.chord_parse("primary+s", .Linux)
	testing.expect_value(t, err_lin.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq_lin.chords[0], km.Chord{key = km.K_S, mods = {.Ctrl}})

	// Multi-chord up to MAX_SEQ (4).
	seq4, err4 := km.chord_parse("ctrl+k ctrl+s ctrl+a ctrl+b", .Linux)
	testing.expect_value(t, err4.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq4.len, u8(4))
	testing.expect_value(t, seq4.chords[0].key, km.K_K)
	testing.expect_value(t, seq4.chords[1].key, km.K_S)
	testing.expect_value(t, seq4.chords[2].key, km.K_A)
	testing.expect_value(t, seq4.chords[3].key, km.K_B)

	// Literal '+' key and function keys.
	seq_plus, err_plus := km.chord_parse("ctrl++", .Linux)
	testing.expect_value(t, err_plus.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq_plus.chords[0], km.Chord{key = km.K_PLUS, mods = {.Ctrl}})

	seq_f12, err_f12 := km.chord_parse("alt+f12", .Linux)
	testing.expect_value(t, err_f12.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq_f12.chords[0], km.Chord{key = km.K_F12, mods = {.Alt}})

	seq_f24, err_f24 := km.chord_parse("f24", .Linux)
	testing.expect_value(t, err_f24.kind, km.Parse_Error_Kind.None)
	testing.expect_value(t, seq_f24.chords[0], km.Chord{key = km.K_F24, mods = {}})
}

@(test)
parse_error_cases :: proc(t: ^testing.T) {
	_, err := km.chord_parse("", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Empty)

	_, err = km.chord_parse("   \t ", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Empty)

	_, err = km.chord_parse("ctrl+a ctrl+b ctrl+c ctrl+d ctrl+e", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Too_Long)
	testing.expect_value(t, err.chord_count, 5)

	_, err = km.chord_parse("ctrl+shft+p", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Unknown_Modifier)
	testing.expect_value(t, err.token, "shft")

	_, err = km.chord_parse("ctrl+ctrl+p", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Duplicate_Modifier)

	_, err = km.chord_parse("primary+ctrl+p", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Duplicate_Modifier)

	_, err = km.chord_parse("primary+cmd+p", .Mac)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Duplicate_Modifier)

	_, err = km.chord_parse("ctrl+", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Missing_Key)

	_, err = km.chord_parse("ctrl", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Modifier_As_Key)

	_, err = km.chord_parse("ctrl+boguskey", .Linux)
	testing.expect_value(t, err.kind, km.Parse_Error_Kind.Unknown_Key)
}

@(test)
format_platform_modifier_order :: proc(t: ^testing.T) {
	buf: [64]u8

	// Mac: ⌃⌥⇧⌘ (HIG: Control, Option, Shift, Command)
	seq_all, _ := km.chord_parse("super+shift+alt+ctrl+p", .Linux)
	testing.expect_value(t, km.sequence_format(seq_all, .Mac, buf[:]), "⌃⌥⇧⌘P")
	testing.expect_value(t, km.sequence_format(seq_all, .Windows, buf[:]), "Ctrl+Shift+Alt+Win+P")
	testing.expect_value(t, km.sequence_format(seq_all, .Linux, buf[:]), "Shift+Ctrl+Alt+Super+P")

	// Spec §6 labels.
	seq_mac_redo, _ := km.chord_parse("shift+cmd+z", .Mac)
	testing.expect_value(t, km.sequence_format(seq_mac_redo, .Mac, buf[:]), "⇧⌘Z")

	seq_win_redo, _ := km.chord_parse("ctrl+y", .Windows)
	testing.expect_value(t, km.sequence_format(seq_win_redo, .Windows, buf[:]), "Ctrl+Y")

	seq_lin_redo, _ := km.chord_parse("ctrl+shift+z", .Linux)
	testing.expect_value(t, km.sequence_format(seq_lin_redo, .Linux, buf[:]), "Shift+Ctrl+Z")

	// Multi-chord formatting.
	seq_multi, _ := km.chord_parse("primary+k primary+s", .Mac)
	testing.expect_value(t, km.sequence_format(seq_multi, .Mac, buf[:]), "⌘K ⌘S")
	seq_multi_win, _ := km.chord_parse("primary+k primary+s", .Windows)
	testing.expect_value(t, km.sequence_format(seq_multi_win, .Windows, buf[:]), "Ctrl+K Ctrl+S")

	// Plus key formatting: Mac uses "+" (no '+' modifier separator), Windows/Linux spell "Plus".
	seq_plus_mod, _ := km.chord_parse("ctrl+plus", .Windows)
	testing.expect_value(t, km.sequence_format(seq_plus_mod, .Mac, buf[:]), "⌃+")
	testing.expect_value(t, km.sequence_format(seq_plus_mod, .Windows, buf[:]), "Ctrl+Plus")
	testing.expect_value(t, km.sequence_format(seq_plus_mod, .Linux, buf[:]), "Ctrl+Plus")

	// Small buffer truncation must not panic or go out of bounds.
	small: [4]u8
	s := km.sequence_format(seq_win_redo, .Windows, small[:])
	testing.expect_value(t, s, "Ctrl")
}

@(test)
bindings_of_matches_spec_section_6 :: proc(t: ^testing.T) {
	SCOPE_TEXT :: km.Scope(0x0201)
	CMD_REDO :: km.Command(0x020E)
	path := [?]km.Scope{km.ROOT, SCOPE_TEXT}

	// Linux default: ctrl+y (order 0) and ctrl+shift+z (order 1).
	// Highest precedence first -> ctrl+shift+z, then ctrl+y; OR if ctrl+y is
	// declared later, ctrl+y first. Let's test both and User overrides!
	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_REDO, {name = "text.redo", repeat = true})
	km.scope_register(&k, SCOPE_TEXT, "text_field")

	default_linux := []km.Binding_Spec {
		{seq = "ctrl+shift+z", command = CMD_REDO, scope = SCOPE_TEXT},
		{seq = "ctrl+y", command = CMD_REDO, scope = SCOPE_TEXT},
	}

	probs := km.keymap_build(&k, .Linux, {{source = .Default, name = "text", bindings = default_linux}})
	testing.expect_value(t, len(probs), 0)

	out: [4]km.Sequence
	buf: [64]u8
	n := km.bindings_of(&k, CMD_REDO, path[:], out[:])
	testing.expect_value(t, n, 2)
	testing.expect_value(t, km.sequence_format(out[0], .Linux, buf[:]), "Ctrl+Y")
	testing.expect_value(t, km.sequence_format(out[1], .Linux, buf[:]), "Shift+Ctrl+Z")

	// User unbinds ctrl+shift+z -> only ctrl+y remains live.
	user_unbind := []km.Binding_Spec {
		{seq = "ctrl+shift+z", command = CMD_REDO, kind = .Unbind, scope = SCOPE_TEXT},
	}
	probs = km.keymap_build(&k, .Linux, {
		{source = .Default, name = "text", bindings = default_linux},
		{source = .User, name = "user", bindings = user_unbind},
	})
	testing.expect_value(t, len(probs), 0)
	n = km.bindings_of(&k, CMD_REDO, path[:], out[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, km.sequence_format(out[0], .Linux, buf[:]), "Ctrl+Y")

	// User disables ctrl+y -> only Shift+Ctrl+Z remains live.
	user_disable := []km.Binding_Spec {
		{seq = "ctrl+y", kind = .Disable, scope = SCOPE_TEXT},
	}
	probs = km.keymap_build(&k, .Linux, {
		{source = .Default, name = "text", bindings = default_linux},
		{source = .User, name = "user", bindings = user_disable},
	})
	testing.expect_value(t, len(probs), 0)
	n = km.bindings_of(&k, CMD_REDO, path[:], out[:])
	testing.expect_value(t, n, 1)
	testing.expect_value(t, km.sequence_format(out[0], .Linux, buf[:]), "Shift+Ctrl+Z")
}
