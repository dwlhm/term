package term

// Behavioral tests for Term's keymap on packages/keymap:
// platform tables, warnings pin, alt-screen unbinds, SDL3 K_* parity, and catalog sync.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:os"
import "core:strings"
import "core:testing"
import "vendor:sdl3"
import gui_widgets "../../../packages/gui/widgets"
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

	act_list, kind_list := _resolve_sdl(&km, sdl3.K_A, sdl3.KMOD_GUI | sdl3.KMOD_SHIFT)
	testing.expect(t, kind_list == .Command, "⇧⌘A must be recognized")
	testing.expect_value(t, act_list, Action_Id.Tab_List_Toggle)

	act_overview, kind_overview := _resolve_sdl(&km, sdl3.K_O, sdl3.KMOD_GUI | sdl3.KMOD_SHIFT)
	testing.expect(t, kind_overview == .Command, "⇧⌘O must be recognized")
	testing.expect_value(t, act_overview, Action_Id.Tab_Overview_Toggle)

	act_select_all, kind_sel := _resolve_sdl(&km, sdl3.K_A, sdl3.KMOD_GUI)
	testing.expect(t, kind_sel == .Command, "⌘A must be recognized")
	testing.expect_value(t, act_select_all, Action_Id.Select_All)

	path_buf: [3]keymap.Scope
	path := term_focus_path(false, &path_buf)
	lbl_buf: [64]u8

	_, found_d := action_get_metadata(.Tab_Detach)
	testing.expect(t, found_d, "Tab_Detach metadata must exist")
	testing.expect_value(t, term_action_label(&km, .Tab_Detach, path, .Mac, lbl_buf[:]), "⌥⌘B")

	meta_attach, found_a := action_get_metadata(.Sessions_Toggle)
	testing.expect(t, found_a, "Sessions_Toggle metadata must exist")
	testing.expect_value(t, term_action_label(&km, .Sessions_Toggle, path, .Mac, lbl_buf[:]), "⌥⌘A")
	testing.expect_value(t, meta_attach.title, "Background Sessions")
}

@test
test_keymap_catalog_bidirectional_sync :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok := term_keymap_init(&km, .Mac)
	testing.expect(t, ok, "Mac keymap must build")
	defer keymap.keymap_destroy(&km)

	path_buf: [3]keymap.Scope
	path := term_focus_path(false, &path_buf)
	seen_actions: [Action_Id]bool

	// Direction 1: every catalog entry is registered; visible entries have a live Mac binding.
	for meta in ACTION_CATALOG {
		testing.expect(t, meta.id != .None, "catalog entry must have non-None Action_Id")
		testing.expectf(t, !seen_actions[meta.id], "duplicate Action_Id in ACTION_CATALOG: %v", meta.id)
		seen_actions[meta.id] = true
		testing.expectf(t, keymap.command_registered(&km, action_to_command(meta.id)), "action %v not registered", meta.id)
		if len(meta.title) == 0 do continue
		if meta.id == .Theme_Use_System {
			// Unbound by default on macOS because ⌥⌘M conflicts with macOS Minimize All.
			_, has_binding := term_action_first_binding(&km, meta.id, path)
			testing.expect(t, !has_binding, "Theme_Use_System must have no default Mac binding")
			continue
		}

		seq, has_binding := term_action_first_binding(&km, meta.id, path)
		testing.expectf(t, has_binding && seq.len > 0, "catalog action %v has no live Mac binding", meta.id)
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
		_, found := action_get_metadata(want)
		testing.expectf(t, found, "bound action %v missing from ACTION_CATALOG", want)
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

	path_buf: [3]keymap.Scope
	path := term_focus_path(false, &path_buf)
	lbl_buf: [64]u8

	want := [?]struct{ id: Action_Id, title, shortcut: string }{
		{.Command_Center_Toggle, "Search", "⇧⌘P"},
		{.Scroll_Clear, "Clear", "⌘K"},
		{.Tab_Detach, "Keep Running in Background", "⌥⌘B"},
		{.Automation_Takeover, "Take Back Control", "⇧⌘."},
		{.Pane_Toggle_Zoom, "Maximize or Restore Pane", "⇧⌘↩"},
		{.App_Quit, "Quit Term", "⌘Q"},
	}
	for w in want {
		m, found := action_get_metadata(w.id)
		if !testing.expectf(t, found, "%v has metadata", w.id) do continue
		testing.expect_value(t, m.title, w.title)
		testing.expect_value(t, term_action_label(&km, w.id, path, .Mac, lbl_buf[:]), w.shortcut)
	}
}

// Every action with a binding on each platform gets the label sequence_format
// produces for its first binding from bindings_of; Linux/Windows labels never
// use Mac modifier glyphs; actions without a live binding show no label.
@test
test_keymap_labels_per_platform_from_bindings_of :: proc(t: ^testing.T) {
	platforms := [3]keymap.Platform{.Mac, .Linux, .Windows}
	mac_glyphs := [4]string{"⌘", "⇧", "⌃", "⌥"}
	path_buf: [3]keymap.Scope
	normal_path := term_focus_path(false, &path_buf)

	for plat in platforms {
		km: keymap.Keymap
		_, ok := term_keymap_init(&km, plat)
		testing.expectf(t, ok, "platform %v keymap must build", plat)
		defer keymap.keymap_destroy(&km)

		for m in ACTION_CATALOG {
			seqs: [8]keymap.Sequence
			n := keymap.bindings_of(&km, action_to_command(m.id), normal_path, seqs[:])
			lbl_buf: [64]u8
			got := term_action_label(&km, m.id, normal_path, plat, lbl_buf[:])

			if n == 0 {
				testing.expectf(t, got == "", "platform %v unbound action %v must have empty label, got %q", plat, m.id, got)
				continue
			}

			want_buf: [64]u8
			want := keymap.sequence_format(seqs[0], plat, want_buf[:])
			testing.expectf(t, got == want, "platform %v action %v: label %q != sequence_format(first) %q", plat, m.id, got, want)
			testing.expectf(t, len(got) > 0, "platform %v bound action %v must have non-empty label", plat, m.id)

			if plat != .Mac {
				for g in mac_glyphs {
					testing.expectf(t, !strings.contains(got, g), "platform %v action %v label %q must not contain Mac glyph %s", plat, m.id, got, g)
				}
			}
		}

		// Action_Id.None always returns empty label (not a dash or placeholder).
		none_buf: [64]u8
		testing.expect_value(t, term_action_label(&km, .None, normal_path, plat, none_buf[:]), "")
	}
}

// Under the alt-screen scope path, selection actions are Unbound and show no
// label in both term_action_label and Command Center rows, while non-selection
// actions keep their live labels.
@test
test_keymap_alt_screen_labels_empty_for_selection :: proc(t: ^testing.T) {
	selection_actions := [8]Action_Id{
		.Select_Left, .Select_Right, .Select_Up, .Select_Down,
		.Select_Word_Left, .Select_Word_Right, .Select_Line_Start, .Select_Line_End,
	}
	platforms := [3]keymap.Platform{.Mac, .Linux, .Windows}

	for plat in platforms {
		km: keymap.Keymap
		_, ok := term_keymap_init(&km, plat)
		testing.expectf(t, ok, "platform %v keymap must build", plat)
		defer keymap.keymap_destroy(&km)

		norm_buf: [3]keymap.Scope
		alt_buf: [3]keymap.Scope
		norm_path := term_focus_path(false, &norm_buf)
		alt_path := term_focus_path(true, &alt_buf)

		for act in selection_actions {
			nb, ab: [64]u8
			norm_lbl := term_action_label(&km, act, norm_path, plat, nb[:])
			alt_lbl := term_action_label(&km, act, alt_path, plat, ab[:])
			testing.expectf(t, len(norm_lbl) > 0, "platform %v %v must have label in normal screen", plat, act)
			testing.expectf(t, alt_lbl == "", "platform %v %v must have empty label in alt screen, got %q", plat, act, alt_lbl)
		}

		// Non-selection action keeps its label in alt screen.
		sb: [64]u8
		testing.expectf(t, len(term_action_label(&km, .Scroll_Page_Up, alt_path, plat, sb[:])) > 0, "platform %v Scroll_Page_Up keeps label in alt screen", plat)

		// Command Center reflects alt-screen path for selection actions.
		layout: Layout_State
		layout_init(&layout, 1.0, 8, 8, 1.0)
		layout.screen_w, layout.screen_h = 1280, 800

		cc: Command_Center_State
		command_center_init(&cc)
		defer command_center_destroy(&cc)
		command_center_open(&cc)
		command_center_handle_text(&cc, "Select Character Left")
		_ = command_center_update(&cc, 1.0)

		rows_buf: [COMMAND_CENTER_MAX_ROWS]gui_widgets.Palette_Row
		hints_buf: [2]gui_widgets.Palette_Hint
		props, props_ok := command_center_props(&cc, &rows_buf, &hints_buf, &km, alt_path, plat)
		testing.expect(t, props_ok, "command_center_props ok")
		found_sel := false
		for row in props.rows {
			if row.kind == .Item && row.title == "Select Character Left" {
				found_sel = true
				testing.expectf(t, row.shortcut == "", "platform %v Command Center must show no shortcut for Select_Left in alt screen, got %q", plat, row.shortcut)
			}
		}
		testing.expectf(t, found_sel, "platform %v Select Character Left row must appear in Command Center", plat)
	}
}

// Guard against hand-written Mac shortcut glyphs sneaking back into non-test
// source files in src/app/term (comments excluded).
@test
test_no_hardcoded_shortcut_labels_in_term :: proc(t: ^testing.T) {
	dir := "src/app/term"
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, "failed to read src/app/term directory")
	}
	forbidden := [4]string{"⌘", "⇧", "⌃", "⌥"}

	for entry in entries {
		if entry.type != .Regular do continue
		if !strings.has_suffix(entry.name, ".odin") do continue
		if strings.has_suffix(entry.name, "_test.odin") do continue

		data, read_err := os.read_entire_file(entry.fullpath, context.temp_allocator)
		if read_err != nil do continue

		line_no := 0
		rest := string(data)
		for len(rest) > 0 {
			line_no += 1
			line := rest
			if nl := strings.index_byte(rest, '\n'); nl >= 0 {
				line = rest[:nl]
				rest = rest[nl + 1:]
			} else {
				rest = ""
			}
			// Strip // line comments (not inside strings).
			code := line
			in_str := false
			for i := 0; i < len(line); i += 1 {
				ch := line[i]
				if ch == '"' && (i == 0 || line[i - 1] != '\\') {
					in_str = !in_str
				} else if !in_str && ch == '/' && i + 1 < len(line) && line[i + 1] == '/' {
					code = line[:i]
					break
				}
			}
			for g in forbidden {
				testing.expectf(
					t,
					!strings.contains(code, g),
					"%s:%d contains hand-written shortcut glyph %s; derive labels from keymap.bindings_of + sequence_format",
					entry.name, line_no, g,
				)
			}
		}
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
			if plat == .Mac && m.id == .Theme_Use_System do continue // unbound on macOS (conflicts with ⌥⌘M Minimize All)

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

@test
test_windows_split_right_and_zoom_labels :: proc(t: ^testing.T) {
	km: keymap.Keymap
	_, ok := term_keymap_init(&km, .Windows)
	testing.expect(t, ok, "Windows keymap must initialize")
	defer keymap.keymap_destroy(&km)

	path := [?]keymap.Scope{keymap.ROOT}
	buf: [64]u8
	// alt+shift+equals wins the Split Pane Right label on Windows (no "Shift+Alt++").
	split_lbl := term_action_label(&km, .Pane_Split_Right, path[:], .Windows, buf[:])
	testing.expect_value(t, split_lbl, "Shift+Alt+=")

	// ctrl+plus formats '+' as "Plus" on Windows (no "Ctrl++").
	zoom_lbl := term_action_label(&km, .Font_Zoom_In, path[:], .Windows, buf[:])
	testing.expect_value(t, zoom_lbl, "Ctrl+Plus")
}
