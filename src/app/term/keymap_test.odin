package term

// Behavioral tests for Term's keymap on packages/keymap:
// platform tables, warnings pin, alt-screen unbinds, SDL3 K_* parity, and catalog sync.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:strings"
import "core:testing"
import "vendor:sdl3"
import keymap "../../../packages/keymap"

@(private = "file")
_resolve_sdl :: proc(km: ^keymap.Keymap, key: sdl3.Keycode, mod: sdl3.Keymod, in_alt_screen := false, repeat := false) -> (Action_Id, keymap.Result_Kind) {
	r: keymap.Resolver
	path_buf: [3]keymap.Scope
	path := term_focus_path(in_alt_screen, &path_buf)
	res := keymap.resolve(km, &r, path, key_event_from_sdl({key = key, mod = mod, down = true, repeat = repeat}))
	if res.kind == .Command {
		act, _ := command_to_action(res.command)
		return act, res.kind
	}
	return .None, res.kind
}

@(private = "file")
_mods_to_sdl :: proc(m: keymap.Mods) -> sdl3.Keymod {
	mod := sdl3.KMOD_NONE
	if .Super in m do mod |= sdl3.KMOD_GUI
	if .Ctrl  in m do mod |= sdl3.KMOD_CTRL
	if .Shift in m do mod |= sdl3.KMOD_SHIFT
	if .Alt   in m do mod |= sdl3.KMOD_ALT
	return mod
}

@(private = "file")
_parse_key_token :: proc(tok: string) -> (sdl3.Keycode, bool) {
	switch tok {
	case "Tab":   return sdl3.K_TAB, true
	case "Enter": return sdl3.K_RETURN, true
	case "PgUp":  return sdl3.K_PAGEUP, true
	case "PgDn":  return sdl3.K_PAGEDOWN, true
	case "Home":  return sdl3.K_HOME, true
	case "End":   return sdl3.K_END, true
	case "←":     return sdl3.K_LEFT, true
	case "→":     return sdl3.K_RIGHT, true
	case "↑":     return sdl3.K_UP, true
	case "↓":     return sdl3.K_DOWN, true
	case "]":     return sdl3.K_RIGHTBRACKET, true
	case "[":     return sdl3.K_LEFTBRACKET, true
	case ".":     return sdl3.K_PERIOD, true
	case "+":     return sdl3.K_PLUS, true
	case "-":     return sdl3.K_MINUS, true
	}
	if len(tok) == 1 {
		ch := tok[0]
		if ch >= 'A' && ch <= 'Z' do return sdl3.Keycode(ch - 'A' + 'a'), true
		if ch >= '0' && ch <= '9' do return sdl3.Keycode(ch), true
	}
	return 0, false
}

@(private = "file")
_parse_shortcut_label :: proc(seg: string) -> (key: sdl3.Keycode, mod: sdl3.Keymod, ok: bool) {
	s := strings.trim_space(seg)
	m: keymap.Mods
	for len(s) > 0 {
		if strings.has_prefix(s, "⌘") { m += {.Super}; s = s[len("⌘"):] }
		else if strings.has_prefix(s, "⇧") { m += {.Shift}; s = s[len("⇧"):] }
		else if strings.has_prefix(s, "⌥") { m += {.Alt}; s = s[len("⌥"):] }
		else if strings.has_prefix(s, "^") { m += {.Ctrl}; s = s[1:] }
		else { break }
	}
	k, kok := _parse_key_token(s)
	if !kok do return 0, sdl3.KMOD_NONE, false
	return k, _mods_to_sdl(m), true
}

@test
test_keymap_detach_attach_shortcuts :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok := term_keymap_init(&km, .Mac)
	testing.expect(t, ok, "Mac keymap must build")
	defer keymap.keymap_destroy(&km)

	mod_opt_cmd := sdl3.KMOD_GUI | sdl3.KMOD_ALT

	act_b, kind_b := _resolve_sdl(&km, sdl3.K_B, mod_opt_cmd)
	testing.expect(t, kind_b == .Command, "⌥⌘B must be recognized")
	testing.expect_value(t, act_b, Action_Id.Tab_Detach)

	act_a, kind_a := _resolve_sdl(&km, sdl3.K_A, mod_opt_cmd)
	testing.expect(t, kind_a == .Command, "⌥⌘A must be recognized")
	testing.expect_value(t, act_a, Action_Id.Sessions_Toggle)

	act_select_all, kind_sel := _resolve_sdl(&km, sdl3.K_A, sdl3.KMOD_GUI)
	testing.expect(t, kind_sel == .Command, "⌘A must be recognized")
	testing.expect_value(t, act_select_all, Action_Id.Select_All)

	meta_detach, found_d := action_get_metadata(.Tab_Detach)
	testing.expect(t, found_d, "Tab_Detach metadata must exist")
	testing.expect_value(t, meta_detach.shortcut, "⌥⌘B")

	meta_attach, found_a := action_get_metadata(.Sessions_Toggle)
	testing.expect(t, found_a, "Sessions_Toggle metadata must exist")
	testing.expect_value(t, meta_attach.shortcut, "⌥⌘A")
	testing.expect_value(t, meta_attach.title, "Background Sessions")
}

@test
test_keymap_catalog_bidirectional_sync :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok := term_keymap_init(&km, .Mac)
	testing.expect(t, ok, "Mac keymap must build")
	defer keymap.keymap_destroy(&km)

	seen_actions: [Action_Id]bool
	seen_shortcuts := make(map[string]Action_Id, context.temp_allocator)

	// Direction 1: every catalog entry is registered; visible entries have valid, unique, working Mac shortcut(s).
	for meta in ACTION_CATALOG {
		testing.expect(t, meta.id != .None, "catalog entry must have non-None Action_Id")
		testing.expectf(t, !seen_actions[meta.id], "duplicate Action_Id in ACTION_CATALOG: %v", meta.id)
		seen_actions[meta.id] = true
		testing.expectf(t, keymap.command_registered(&km, action_to_command(meta.id)), "action %v not registered", meta.id)
		if len(meta.title) == 0 do continue
		testing.expectf(t, len(meta.shortcut) > 0, "catalog action %v has empty shortcut", meta.id)

		rest := meta.shortcut
		for len(rest) > 0 {
			seg := rest
			if idx := strings.index(rest, " / "); idx >= 0 {
				seg = rest[:idx]
				rest = rest[idx + 3:]
			} else {
				rest = ""
			}
			if prev, dup := seen_shortcuts[seg]; dup {
				testing.expectf(t, false, "duplicate shortcut %q for %v and %v", seg, prev, meta.id)
			}
			seen_shortcuts[seg] = meta.id

			key, mod, parsed := _parse_shortcut_label(seg)
			testing.expectf(t, parsed, "unparseable shortcut %q for %v", seg, meta.id)
			if parsed {
				act, kind := _resolve_sdl(&km, key, mod)
				testing.expectf(t, kind == .Command && act == meta.id, "shortcut %q evaluated to (%v, %v), want %v", seg, act, kind, meta.id)
			}
		}
	}

	// Every non-None Action_Id must appear in ACTION_CATALOG (single source of truth).
	for id in Action_Id {
		if id == .None do continue
		testing.expectf(t, seen_actions[id], "Action_Id.%v missing from ACTION_CATALOG", id)
	}

	// Direction 2: every Mac binding resolves unambiguously and exists in ACTION_CATALOG.
	for b in TERM_KEYS_MAC {
		seq, perr := keymap.chord_parse(b.seq, .Mac)
		testing.expectf(t, perr.kind == .None && seq.len == 1, "Mac binding %q failed to parse: %v", b.seq, perr.kind)
		c := seq.chords[0]
		act, kind := _resolve_sdl(&km, sdl3.Keycode(c.key), _mods_to_sdl(c.mods))
		want, want_ok := command_to_action(b.command)
		testing.expectf(t, want_ok && kind == .Command && act == want, "binding %q shadowed or missing: got (%v, %v), want %v", b.seq, act, kind, want)
		meta, found := action_get_metadata(want)
		testing.expectf(t, found && len(meta.shortcut) > 0, "bound action %v missing from ACTION_CATALOG", want)
	}
}

// UI redesign, phase 1 (canvas "Term UI Redesign", plan page): one action,
// one name, one shortcut. ⌘K clears as in Terminal.app; the palette is
// Search on ⇧⌘P only; labels name what the user sees, not the architecture.
@test
test_keymap_redesign_vocabulary :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok := term_keymap_init(&km, .Mac)
	testing.expect(t, ok, "Mac keymap must build")
	defer keymap.keymap_destroy(&km)

	act, kind := _resolve_sdl(&km, sdl3.K_K, sdl3.KMOD_GUI)
	testing.expect(t, kind == .Command && act == .Scroll_Clear, "⌘K clears")
	_, shift_k := _resolve_sdl(&km, sdl3.K_K, sdl3.KMOD_GUI | sdl3.KMOD_SHIFT)
	testing.expect(t, shift_k == .Unhandled, "⇧⌘K is no longer bound")
	act, kind = _resolve_sdl(&km, sdl3.K_P, sdl3.KMOD_GUI | sdl3.KMOD_SHIFT)
	testing.expect(t, kind == .Command && act == .Command_Center_Toggle, "⇧⌘P opens Search")

	want := [?]struct{ id: Action_Id, title, shortcut: string }{
		{.Command_Center_Toggle, "Search", "⇧⌘P"},
		{.Scroll_Clear, "Clear", "⌘K"},
		{.Tab_Detach, "Keep Running in Background", "⌥⌘B"},
		{.Automation_Takeover, "Take Back Control", "⇧⌘."},
		{.Pane_Toggle_Zoom, "Maximize or Restore Pane", "⇧⌘Enter"},
		{.App_Quit, "Quit Term", "⌘Q"},
	}
	for w in want {
		m, found := action_get_metadata(w.id)
		if !testing.expectf(t, found, "%v has metadata", w.id) do continue
		testing.expect_value(t, m.title, w.title)
		testing.expect_value(t, m.shortcut, w.shortcut)
	}
}

// Every platform table must build on every host with 0 Errors and only the
// pinned expected warnings (Layout_Sensitive on ⌘[ ⌘] ⇧⌘[ ⇧⌘] on Mac;
// Layout_Sensitive on Shift+Ctrl+] Shift+Ctrl+[ on Linux; 0 on Windows).
// Any new warning fails this test.
@test
test_keymap_all_platforms_build_and_pinned_warnings :: proc(t: ^testing.T) {
	platforms := [3]keymap.Platform{.Mac, .Linux, .Windows}
	for plat in platforms {
		km: keymap.Keymap
		problems, ok := term_keymap_init(&km, plat)
		defer keymap.keymap_destroy(&km)
		testing.expectf(t, ok, "platform %v keymap failed to build", plat)

		for p in problems {
			testing.expectf(t, p.severity != .Error, "platform %v build error: %s", plat, p.message)
		}

		switch plat {
		case .Mac:
			// Exact 4 expected Layout_Sensitive warnings: ⇧⌘], ⇧⌘[, ⌘], ⌘[.
			testing.expectf(t, len(problems) == 4, "Mac expected exactly 4 warnings, got %d", len(problems))
			want_chords := [4]string{"⇧⌘]", "⇧⌘[", "⌘]", "⌘["}
			seen: [4]bool
			for p in problems {
				testing.expectf(t, p.severity == .Warning && p.code == .Layout_Sensitive, "unexpected Mac problem: %v %v %s", p.severity, p.code, p.message)
				matched := false
				for w, i in want_chords {
					if strings.contains(p.message, w) && !seen[i] {
						seen[i] = true
						matched = true
						break
					}
				}
				testing.expectf(t, matched, "unexpected Mac warning message: %s", p.message)
			}
			for w, i in want_chords {
				testing.expectf(t, seen[i], "expected Mac Layout_Sensitive warning for %s not emitted", w)
			}
		case .Linux:
			// Exact 2 expected Layout_Sensitive warnings: Shift+Ctrl+], Shift+Ctrl+[.
			testing.expectf(t, len(problems) == 2, "Linux expected exactly 2 warnings, got %d", len(problems))
			want_chords := [2]string{"Shift+Ctrl+]", "Shift+Ctrl+["}
			seen: [2]bool
			for p in problems {
				testing.expectf(t, p.severity == .Warning && p.code == .Layout_Sensitive, "unexpected Linux problem: %v %v %s", p.severity, p.code, p.message)
				matched := false
				for w, i in want_chords {
					if strings.contains(p.message, w) && !seen[i] {
						seen[i] = true
						matched = true
						break
					}
				}
				testing.expectf(t, matched, "unexpected Linux warning message: %s", p.message)
			}
			for w, i in want_chords {
				testing.expectf(t, seen[i], "expected Linux Layout_Sensitive warning for %s not emitted", w)
			}
		case .Windows:
			testing.expectf(t, len(problems) == 0, "Windows expected 0 warnings, got %d", len(problems))
		}
	}
}

// Every action with a Mac binding resolves to its command on all three platform
// tables; every binding in each platform table resolves to its target command;
// Linux and Windows tables contain no Super/Win bindings.
@test
test_keymap_every_action_resolves_on_all_platforms :: proc(t: ^testing.T) {
	platforms := [3]keymap.Platform{.Mac, .Linux, .Windows}
	path_buf: [3]keymap.Scope
	normal_path := term_focus_path(false, &path_buf)

	for plat in platforms {
		km: keymap.Keymap
		_, ok := term_keymap_init(&km, plat)
		testing.expectf(t, ok, "platform %v keymap must build", plat)
		defer keymap.keymap_destroy(&km)

		// Every Action_Id in ACTION_CATALOG with a Mac binding (len(title) > 0) must be bound & resolve.
		for m in ACTION_CATALOG {
			cmd := action_to_command(m.id)
			testing.expectf(t, keymap.command_registered(&km, cmd), "platform %v missing command %v", plat, m.id)
			if len(m.title) == 0 do continue

			seqs: [8]keymap.Sequence
			n := keymap.bindings_of(&km, cmd, normal_path, seqs[:])
			testing.expectf(t, n > 0, "platform %v has no binding for %v (%s)", plat, m.id, m.name)
			if n > 0 {
				c := seqs[0].chords[0]
				r: keymap.Resolver
				res := keymap.resolve(&km, &r, normal_path, {key = c.key, mods = c.mods, down = true})
				testing.expectf(t, res.kind == .Command && res.command == cmd, "platform %v failed to resolve %v", plat, m.id)
			}
		}

		// Every binding in the platform table must resolve to its command, and Linux/Windows must not bind Super.
		for b in term_platform_keys(plat) {
			seq, perr := keymap.chord_parse(b.seq, plat)
			testing.expectf(t, perr.kind == .None && seq.len == 1, "platform %v parse failed for %q", plat, b.seq)
			c := seq.chords[0]
			if plat != .Mac {
				testing.expectf(t, .Super not_in c.mods, "platform %v binding %q must not use Super/Win", plat, b.seq)
			}
			r: keymap.Resolver
			res := keymap.resolve(&km, &r, normal_path, {key = c.key, mods = c.mods, down = true})
			testing.expectf(t, res.kind == .Command && res.command == b.command, "platform %v binding %q got (%v, %v), want %v", plat, b.seq, res.kind, res.command, b.command)
		}
	}
}

// In alternate screen (e.g. vim), terminal_alt_screen unbinds selection commands
// so Shift+arrows (and word/line selection) resolve Unhandled and stream to PTY.
// In normal screen they resolve to Select_* commands.
@test
test_keymap_alt_screen_unbinds_selection :: proc(t: ^testing.T) {
	platforms := [3]keymap.Platform{.Mac, .Linux, .Windows}
	for plat in platforms {
		km: keymap.Keymap
		_, ok := term_keymap_init(&km, plat)
		testing.expectf(t, ok, "platform %v keymap must build", plat)
		defer keymap.keymap_destroy(&km)

		// All selection unbinds: normal screen -> Command(Select_*), alt screen -> Unhandled.
		for u in term_alt_screen_unbinds(plat) {
			seq, perr := keymap.chord_parse(u.seq, plat)
			testing.expectf(t, perr.kind == .None && seq.len == 1, "platform %v unbind %q parse failed", plat, u.seq)
			c := seq.chords[0]
			want_act, _ := command_to_action(u.command)

			act_norm, kind_norm := _resolve_sdl(&km, sdl3.Keycode(c.key), _mods_to_sdl(c.mods), in_alt_screen = false)
			testing.expectf(t, kind_norm == .Command && act_norm == want_act, "platform %v normal %q: got (%v, %v), want %v", plat, u.seq, kind_norm, act_norm, want_act)

			_, kind_alt := _resolve_sdl(&km, sdl3.Keycode(c.key), _mods_to_sdl(c.mods), in_alt_screen = true)
			testing.expectf(t, kind_alt == .Unhandled, "platform %v alt-screen %q: got %v, want Unhandled", plat, u.seq, kind_alt)
		}

		// Non-selection commands still resolve in alt screen.
		act_scroll, kind_scroll := _resolve_sdl(&km, sdl3.K_PAGEUP, sdl3.KMOD_SHIFT, in_alt_screen = true)
		testing.expectf(t, kind_scroll == .Command && act_scroll == .Scroll_Page_Up, "platform %v Shift+PgUp stays bound in alt-screen", plat)
	}
}

// Repeat policy (L8) and SDL3 modifier filtering (KMOD_MODE / lock keys dropped).
@test
test_keymap_repeat_and_sdl_mod_mapping :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok := term_keymap_init(&km, .Mac)
	testing.expect(t, ok, "Mac keymap must build")
	defer keymap.keymap_destroy(&km)

	// Non-repeatable command returns Ignored_Repeat on key repeat (never falls through to PTY).
	_, kind_rep_new := _resolve_sdl(&km, sdl3.K_T, sdl3.KMOD_GUI, repeat = true)
	testing.expect_value(t, kind_rep_new, keymap.Result_Kind.Ignored_Repeat)

	// Repeatable command runs on key repeat.
	act_rep_scroll, kind_rep_scroll := _resolve_sdl(&km, sdl3.K_PAGEUP, sdl3.KMOD_SHIFT, repeat = true)
	testing.expect(t, kind_rep_scroll == .Command && act_rep_scroll == .Scroll_Page_Up, "Scroll_Page_Up repeats")

	// KMOD_MODE (AltGr) and lock keys are dropped; GUI maps to Super.
	ev := key_event_from_sdl({
		key    = sdl3.K_Q,
		mod    = sdl3.KMOD_MODE | sdl3.KMOD_CAPS | sdl3.KMOD_NUM | sdl3.KMOD_SCROLL,
		down   = true,
		repeat = false,
	})
	testing.expect_value(t, ev.key, keymap.K_Q)
	testing.expect_value(t, ev.mods, keymap.Mods{})
	testing.expect(t, ev.down && !ev.repeat, "down/repeat preserved")

	ev_gui := key_event_from_sdl({key = sdl3.K_T, mod = sdl3.KMOD_RGUI | sdl3.KMOD_CAPS, down = true})
	testing.expect_value(t, ev_gui.mods, keymap.Mods{.Super})
}

// Contract promised since K1: every keymap.K_* constant equals its sdl3.K_* counterpart.
@test
test_keymap_keys_equal_sdl3_keycodes :: proc(t: ^testing.T) {
	Pair :: struct {
		name: string,
		km:   keymap.Key,
		sdl:  sdl3.Keycode,
	}
	pairs := [?]Pair{
		// Control & whitespace
		{"K_UNKNOWN", keymap.K_UNKNOWN, sdl3.K_UNKNOWN},
		{"K_BACKSPACE", keymap.K_BACKSPACE, sdl3.K_BACKSPACE},
		{"K_TAB", keymap.K_TAB, sdl3.K_TAB},
		{"K_RETURN", keymap.K_RETURN, sdl3.K_RETURN},
		{"K_ENTER", keymap.K_ENTER, sdl3.K_RETURN},
		{"K_ESCAPE", keymap.K_ESCAPE, sdl3.K_ESCAPE},
		{"K_SPACE", keymap.K_SPACE, sdl3.K_SPACE},
		{"K_DELETE", keymap.K_DELETE, sdl3.K_DELETE},
		// Punctuation & symbols
		{"K_EXCLAIM", keymap.K_EXCLAIM, sdl3.K_EXCLAIM},
		{"K_DBLAPOSTROPHE", keymap.K_DBLAPOSTROPHE, sdl3.K_DBLAPOSTROPHE},
		{"K_HASH", keymap.K_HASH, sdl3.K_HASH},
		{"K_DOLLAR", keymap.K_DOLLAR, sdl3.K_DOLLAR},
		{"K_PERCENT", keymap.K_PERCENT, sdl3.K_PERCENT},
		{"K_AMPERSAND", keymap.K_AMPERSAND, sdl3.K_AMPERSAND},
		{"K_APOSTROPHE", keymap.K_APOSTROPHE, sdl3.K_APOSTROPHE},
		{"K_LEFTPAREN", keymap.K_LEFTPAREN, sdl3.K_LEFTPAREN},
		{"K_RIGHTPAREN", keymap.K_RIGHTPAREN, sdl3.K_RIGHTPAREN},
		{"K_ASTERISK", keymap.K_ASTERISK, sdl3.K_ASTERISK},
		{"K_PLUS", keymap.K_PLUS, sdl3.K_PLUS},
		{"K_COMMA", keymap.K_COMMA, sdl3.K_COMMA},
		{"K_MINUS", keymap.K_MINUS, sdl3.K_MINUS},
		{"K_PERIOD", keymap.K_PERIOD, sdl3.K_PERIOD},
		{"K_SLASH", keymap.K_SLASH, sdl3.K_SLASH},
		{"K_COLON", keymap.K_COLON, sdl3.K_COLON},
		{"K_SEMICOLON", keymap.K_SEMICOLON, sdl3.K_SEMICOLON},
		{"K_LESS", keymap.K_LESS, sdl3.K_LESS},
		{"K_EQUALS", keymap.K_EQUALS, sdl3.K_EQUALS},
		{"K_GREATER", keymap.K_GREATER, sdl3.K_GREATER},
		{"K_QUESTION", keymap.K_QUESTION, sdl3.K_QUESTION},
		{"K_AT", keymap.K_AT, sdl3.K_AT},
		{"K_LEFTBRACKET", keymap.K_LEFTBRACKET, sdl3.K_LEFTBRACKET},
		{"K_BACKSLASH", keymap.K_BACKSLASH, sdl3.K_BACKSLASH},
		{"K_RIGHTBRACKET", keymap.K_RIGHTBRACKET, sdl3.K_RIGHTBRACKET},
		{"K_CARET", keymap.K_CARET, sdl3.K_CARET},
		{"K_UNDERSCORE", keymap.K_UNDERSCORE, sdl3.K_UNDERSCORE},
		{"K_GRAVE", keymap.K_GRAVE, sdl3.K_GRAVE},
		{"K_LEFTBRACE", keymap.K_LEFTBRACE, sdl3.K_LEFTBRACE},
		{"K_PIPE", keymap.K_PIPE, sdl3.K_PIPE},
		{"K_RIGHTBRACE", keymap.K_RIGHTBRACE, sdl3.K_RIGHTBRACE},
		{"K_TILDE", keymap.K_TILDE, sdl3.K_TILDE},
		// Digits
		{"K_0", keymap.K_0, sdl3.K_0},
		{"K_1", keymap.K_1, sdl3.K_1},
		{"K_2", keymap.K_2, sdl3.K_2},
		{"K_3", keymap.K_3, sdl3.K_3},
		{"K_4", keymap.K_4, sdl3.K_4},
		{"K_5", keymap.K_5, sdl3.K_5},
		{"K_6", keymap.K_6, sdl3.K_6},
		{"K_7", keymap.K_7, sdl3.K_7},
		{"K_8", keymap.K_8, sdl3.K_8},
		{"K_9", keymap.K_9, sdl3.K_9},
		// Letters
		{"K_A", keymap.K_A, sdl3.K_A},
		{"K_B", keymap.K_B, sdl3.K_B},
		{"K_C", keymap.K_C, sdl3.K_C},
		{"K_D", keymap.K_D, sdl3.K_D},
		{"K_E", keymap.K_E, sdl3.K_E},
		{"K_F", keymap.K_F, sdl3.K_F},
		{"K_G", keymap.K_G, sdl3.K_G},
		{"K_H", keymap.K_H, sdl3.K_H},
		{"K_I", keymap.K_I, sdl3.K_I},
		{"K_J", keymap.K_J, sdl3.K_J},
		{"K_K", keymap.K_K, sdl3.K_K},
		{"K_L", keymap.K_L, sdl3.K_L},
		{"K_M", keymap.K_M, sdl3.K_M},
		{"K_N", keymap.K_N, sdl3.K_N},
		{"K_O", keymap.K_O, sdl3.K_O},
		{"K_P", keymap.K_P, sdl3.K_P},
		{"K_Q", keymap.K_Q, sdl3.K_Q},
		{"K_R", keymap.K_R, sdl3.K_R},
		{"K_S", keymap.K_S, sdl3.K_S},
		{"K_T", keymap.K_T, sdl3.K_T},
		{"K_U", keymap.K_U, sdl3.K_U},
		{"K_V", keymap.K_V, sdl3.K_V},
		{"K_W", keymap.K_W, sdl3.K_W},
		{"K_X", keymap.K_X, sdl3.K_X},
		{"K_Y", keymap.K_Y, sdl3.K_Y},
		{"K_Z", keymap.K_Z, sdl3.K_Z},
		// Function keys
		{"K_F1", keymap.K_F1, sdl3.K_F1},
		{"K_F2", keymap.K_F2, sdl3.K_F2},
		{"K_F3", keymap.K_F3, sdl3.K_F3},
		{"K_F4", keymap.K_F4, sdl3.K_F4},
		{"K_F5", keymap.K_F5, sdl3.K_F5},
		{"K_F6", keymap.K_F6, sdl3.K_F6},
		{"K_F7", keymap.K_F7, sdl3.K_F7},
		{"K_F8", keymap.K_F8, sdl3.K_F8},
		{"K_F9", keymap.K_F9, sdl3.K_F9},
		{"K_F10", keymap.K_F10, sdl3.K_F10},
		{"K_F11", keymap.K_F11, sdl3.K_F11},
		{"K_F12", keymap.K_F12, sdl3.K_F12},
		{"K_F13", keymap.K_F13, sdl3.K_F13},
		{"K_F14", keymap.K_F14, sdl3.K_F14},
		{"K_F15", keymap.K_F15, sdl3.K_F15},
		{"K_F16", keymap.K_F16, sdl3.K_F16},
		{"K_F17", keymap.K_F17, sdl3.K_F17},
		{"K_F18", keymap.K_F18, sdl3.K_F18},
		{"K_F19", keymap.K_F19, sdl3.K_F19},
		{"K_F20", keymap.K_F20, sdl3.K_F20},
		{"K_F21", keymap.K_F21, sdl3.K_F21},
		{"K_F22", keymap.K_F22, sdl3.K_F22},
		{"K_F23", keymap.K_F23, sdl3.K_F23},
		{"K_F24", keymap.K_F24, sdl3.K_F24},
		// Navigation, system & editing
		{"K_PRINTSCREEN", keymap.K_PRINTSCREEN, sdl3.K_PRINTSCREEN},
		{"K_PAUSE", keymap.K_PAUSE, sdl3.K_PAUSE},
		{"K_INSERT", keymap.K_INSERT, sdl3.K_INSERT},
		{"K_HOME", keymap.K_HOME, sdl3.K_HOME},
		{"K_PAGEUP", keymap.K_PAGEUP, sdl3.K_PAGEUP},
		{"K_END", keymap.K_END, sdl3.K_END},
		{"K_PAGEDOWN", keymap.K_PAGEDOWN, sdl3.K_PAGEDOWN},
		{"K_RIGHT", keymap.K_RIGHT, sdl3.K_RIGHT},
		{"K_LEFT", keymap.K_LEFT, sdl3.K_LEFT},
		{"K_DOWN", keymap.K_DOWN, sdl3.K_DOWN},
		{"K_UP", keymap.K_UP, sdl3.K_UP},
		{"K_APPLICATION", keymap.K_APPLICATION, sdl3.K_APPLICATION},
		{"K_MENU", keymap.K_MENU, sdl3.K_MENU},
		// Keypad
		{"K_KP_DIVIDE", keymap.K_KP_DIVIDE, sdl3.K_KP_DIVIDE},
		{"K_KP_MULTIPLY", keymap.K_KP_MULTIPLY, sdl3.K_KP_MULTIPLY},
		{"K_KP_MINUS", keymap.K_KP_MINUS, sdl3.K_KP_MINUS},
		{"K_KP_PLUS", keymap.K_KP_PLUS, sdl3.K_KP_PLUS},
		{"K_KP_ENTER", keymap.K_KP_ENTER, sdl3.K_KP_ENTER},
		{"K_KP_1", keymap.K_KP_1, sdl3.K_KP_1},
		{"K_KP_2", keymap.K_KP_2, sdl3.K_KP_2},
		{"K_KP_3", keymap.K_KP_3, sdl3.K_KP_3},
		{"K_KP_4", keymap.K_KP_4, sdl3.K_KP_4},
		{"K_KP_5", keymap.K_KP_5, sdl3.K_KP_5},
		{"K_KP_6", keymap.K_KP_6, sdl3.K_KP_6},
		{"K_KP_7", keymap.K_KP_7, sdl3.K_KP_7},
		{"K_KP_8", keymap.K_KP_8, sdl3.K_KP_8},
		{"K_KP_9", keymap.K_KP_9, sdl3.K_KP_9},
		{"K_KP_0", keymap.K_KP_0, sdl3.K_KP_0},
		{"K_KP_PERIOD", keymap.K_KP_PERIOD, sdl3.K_KP_PERIOD},
		{"K_KP_EQUALS", keymap.K_KP_EQUALS, sdl3.K_KP_EQUALS},
		// Modifiers & lock keys
		{"K_CAPSLOCK", keymap.K_CAPSLOCK, sdl3.K_CAPSLOCK},
		{"K_SCROLLLOCK", keymap.K_SCROLLLOCK, sdl3.K_SCROLLLOCK},
		{"K_NUMLOCKCLEAR", keymap.K_NUMLOCKCLEAR, sdl3.K_NUMLOCKCLEAR},
		{"K_LCTRL", keymap.K_LCTRL, sdl3.K_LCTRL},
		{"K_LSHIFT", keymap.K_LSHIFT, sdl3.K_LSHIFT},
		{"K_LALT", keymap.K_LALT, sdl3.K_LALT},
		{"K_LGUI", keymap.K_LGUI, sdl3.K_LGUI},
		{"K_RCTRL", keymap.K_RCTRL, sdl3.K_RCTRL},
		{"K_RSHIFT", keymap.K_RSHIFT, sdl3.K_RSHIFT},
		{"K_RALT", keymap.K_RALT, sdl3.K_RALT},
		{"K_RGUI", keymap.K_RGUI, sdl3.K_RGUI},
		{"K_MODE", keymap.K_MODE, sdl3.K_MODE},
		// Extended keys
		{"K_LEFT_TAB", keymap.K_LEFT_TAB, sdl3.K_LEFT_TAB},
		{"K_LEVEL5_SHIFT", keymap.K_LEVEL5_SHIFT, sdl3.K_LEVEL5_SHIFT},
		{"K_MULTI_KEY_COMPOSE", keymap.K_MULTI_KEY_COMPOSE, sdl3.K_MULTI_KEY_COMPOSE},
		{"K_LMETA", keymap.K_LMETA, sdl3.K_LMETA},
		{"K_RMETA", keymap.K_RMETA, sdl3.K_RMETA},
		{"K_LHYPER", keymap.K_LHYPER, sdl3.K_LHYPER},
		{"K_RHYPER", keymap.K_RHYPER, sdl3.K_RHYPER},
	}
	for p in pairs {
		testing.expectf(t, u32(p.km) == u32(p.sdl), "%s mismatch: keymap=0x%x sdl3=0x%x", p.name, u32(p.km), u32(p.sdl))
	}
}
