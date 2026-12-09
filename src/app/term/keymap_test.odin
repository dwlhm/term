package term

// Behavioral tests for keymap shortcut resolution and bidirectional catalog sync.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:strings"
import "core:testing"
import "vendor:sdl3"

@(private = "file")
_key_mod_to_sdl :: proc(km: Key_Mod) -> sdl3.Keymod {
	mod := sdl3.KMOD_NONE
	if .Cmd   in km do mod |= sdl3.KMOD_GUI
	if .Ctrl  in km do mod |= sdl3.KMOD_CTRL
	if .Shift in km do mod |= sdl3.KMOD_SHIFT
	if .Alt   in km do mod |= sdl3.KMOD_ALT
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
	km: Key_Mod
	for len(s) > 0 {
		if strings.has_prefix(s, "⌘") { km += {.Cmd}; s = s[len("⌘"):] }
		else if strings.has_prefix(s, "⇧") { km += {.Shift}; s = s[len("⇧"):] }
		else if strings.has_prefix(s, "⌥") { km += {.Alt}; s = s[len("⌥"):] }
		else if strings.has_prefix(s, "^") { km += {.Ctrl}; s = s[1:] }
		else { break }
	}
	k, kok := _parse_key_token(s)
	if !kok do return 0, sdl3.KMOD_NONE, false
	return k, _key_mod_to_sdl(km), true
}

@test
test_keymap_detach_attach_shortcuts :: proc(t: ^testing.T) {
	mod_opt_cmd := sdl3.KMOD_GUI | sdl3.KMOD_ALT

	act_b, ok_b := keymap_evaluate(sdl3.K_B, mod_opt_cmd)
	testing.expect(t, ok_b, "⌥⌘B must be recognized")
	testing.expect_value(t, act_b, Action_Id.Tab_Detach)

	act_a, ok_a := keymap_evaluate(sdl3.K_A, mod_opt_cmd)
	testing.expect(t, ok_a, "⌥⌘A must be recognized")
	testing.expect_value(t, act_a, Action_Id.Sessions_Toggle)

	act_select_all, ok_sel := keymap_evaluate(sdl3.K_A, sdl3.KMOD_GUI)
	testing.expect(t, ok_sel, "⌘A must be recognized")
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
	seen_actions: [Action_Id]bool
	seen_shortcuts := make(map[string]Action_Id, context.temp_allocator)

	// Direction 1: every catalog entry has valid, unique, working shortcut(s) in keymap.
	for meta in ACTION_CATALOG {
		testing.expect(t, meta.id != .None, "catalog entry must have non-None Action_Id")
		testing.expectf(t, !seen_actions[meta.id], "duplicate Action_Id in ACTION_CATALOG: %v", meta.id)
		seen_actions[meta.id] = true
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
				act, ok := keymap_evaluate(key, mod)
				testing.expectf(t, ok && act == meta.id, "shortcut %q evaluated to (%v, %v), want %v", seg, act, ok, meta.id)
			}
		}
	}

	// Direction 2: every key binding resolves unambiguously and exists in ACTION_CATALOG.
	for b in KEY_BINDINGS {
		act, ok := keymap_evaluate(b.key, _key_mod_to_sdl(b.mod))
		testing.expectf(t, ok && act == b.action, "binding (%v, %v) shadowed or missing: got (%v, %v)", b.key, b.mod, act, ok)
		meta, found := action_get_metadata(b.action)
		testing.expectf(t, found && len(meta.shortcut) > 0, "bound action %v missing from ACTION_CATALOG", b.action)
	}
}

// UI redesign, phase 1 (canvas "Term UI Redesign", plan page): one action,
// one name, one shortcut. ⌘K clears as in Terminal.app; the palette is
// Search on ⇧⌘P only; labels name what the user sees, not the architecture.
@test
test_keymap_redesign_vocabulary :: proc(t: ^testing.T) {
	act, ok := keymap_evaluate(sdl3.K_K, sdl3.KMOD_GUI)
	testing.expect(t, ok && act == .Scroll_Clear, "⌘K clears")
	_, shift_k := keymap_evaluate(sdl3.K_K, sdl3.KMOD_GUI | sdl3.KMOD_SHIFT)
	testing.expect(t, !shift_k, "⇧⌘K is no longer bound")
	act, ok = keymap_evaluate(sdl3.K_P, sdl3.KMOD_GUI | sdl3.KMOD_SHIFT)
	testing.expect(t, ok && act == .Command_Center_Toggle, "⇧⌘P opens Search")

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
