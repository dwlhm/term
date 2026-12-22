package platform_window

import "core:testing"
import "core:unicode/utf8"
import keymap "../../../packages/keymap"

@(private = "file")
_rune_str :: proc(r: rune, buf: ^[4]u8) -> string {
	enc, sz := utf8.encode_rune(r)
	copy(buf[:sz], enc[:sz])
	return string(buf[:sz])
}

@test
test_darwin_menu_key_equivalent :: proc(t: ^testing.T) {
	Case :: struct {
		name:      string,
		spec:      string,
		want_rune: rune,
		want_mask: uint,
		want_ok:   bool,
	}

	cases := [?]Case{
		// Basic letters & modifiers
		{"cmd+t",                  "cmd+t",                  't',         DARWIN_MOD_COMMAND, true},
		{"shift+cmd+w lowercase",  "shift+cmd+w",            'w',         DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"opt+cmd+b",              "alt+cmd+b",              'b',         DARWIN_MOD_OPTION | DARWIN_MOD_COMMAND, true},
		{"ctrl+cmd+f",             "ctrl+cmd+f",             'f',         DARWIN_MOD_CONTROL | DARWIN_MOD_COMMAND, true},
		{"all four modifiers",     "ctrl+alt+shift+cmd+x",   'x',         DARWIN_MOD_CONTROL | DARWIN_MOD_OPTION | DARWIN_MOD_SHIFT | DARWIN_MOD_COMMAND, true},
		{"digit with cmd",         "cmd+1",                  '1',         DARWIN_MOD_COMMAND, true},
		{"punctuation shift+cmd",  "shift+cmd+period",       '.',         DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"bracket cmd",            "cmd+rightbracket",       ']',         DARWIN_MOD_COMMAND, true},

		// C0 control & DEL (NSText.h)
		{"cmd+backspace",          "cmd+backspace",          rune(0x0008), DARWIN_MOD_COMMAND, true},
		{"ctrl+tab",               "ctrl+tab",               rune(0x0009), DARWIN_MOD_CONTROL, true},
		{"shift+cmd+return",       "shift+cmd+return",       rune(0x000d), DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"shift+cmd+kp_enter",     "shift+cmd+kp_enter",     rune(0x0003), DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},
		{"cmd+delete",             "cmd+delete",             rune(0x007f), DARWIN_MOD_COMMAND, true},

		// Arrows (NSEvent.h NS*ArrowFunctionKey)
		{"shift+up",               "shift+up",               rune(0xF700), DARWIN_MOD_SHIFT, true},
		{"shift+down",             "shift+down",             rune(0xF701), DARWIN_MOD_SHIFT, true},
		{"opt+shift+left",         "alt+shift+left",         rune(0xF702), DARWIN_MOD_OPTION | DARWIN_MOD_SHIFT, true},
		{"cmd+shift+right",        "cmd+shift+right",        rune(0xF703), DARWIN_MOD_COMMAND | DARWIN_MOD_SHIFT, true},

		// Function keys (NSEvent.h NS*FunctionKey)
		{"f1 no mods",             "f1",                     rune(0xF704), 0, true},
		{"f11 no mods",            "f11",                    rune(0xF70E), 0, true},
		{"cmd+f12",                "cmd+f12",                rune(0xF70F), DARWIN_MOD_COMMAND, true},
		{"f13",                    "f13",                    rune(0xF710), 0, true},
		{"f24",                    "f24",                    rune(0xF71B), 0, true},

		// Navigation keys (NSEvent.h)
		{"shift+home",             "shift+home",             rune(0xF729), DARWIN_MOD_SHIFT, true},
		{"shift+end",              "shift+end",              rune(0xF72B), DARWIN_MOD_SHIFT, true},
		{"shift+pageup",           "shift+pageup",           rune(0xF72C), DARWIN_MOD_SHIFT, true},
		{"shift+pagedown",         "shift+pagedown",         rune(0xF72D), DARWIN_MOD_SHIFT, true},

		// Multi-chord cannot be represented in NSMenuItem -> none
		{"multi-chord two",        "cmd+k cmd+s",            0,            0, false},
		{"multi-chord three",      "ctrl+x ctrl+c ctrl+q",   0,            0, false},
	}

	for tc in cases {
		seq, perr := keymap.chord_parse(tc.spec, .Mac)
		testing.expectf(t, perr.kind == .None, "%s: chord_parse(%q) failed: %v", tc.name, tc.spec, perr.kind)

		buf: [8]u8
		key_eq, mask, ok := darwin_menu_key_equivalent(seq, &buf)
		testing.expectf(t, ok == tc.want_ok, "%s: ok=%v, want %v", tc.name, ok, tc.want_ok)
		if tc.want_ok {
			want_buf: [4]u8
			want_str := _rune_str(tc.want_rune, &want_buf)
			testing.expectf(t, key_eq == want_str, "%s: key_equiv=%q, want %q", tc.name, key_eq, want_str)
			testing.expectf(t, mask == tc.want_mask, "%s: mod_mask=0x%x, want 0x%x", tc.name, mask, tc.want_mask)
		} else {
			testing.expectf(t, key_eq == "" && mask == 0, "%s: failed case must return empty/zero", tc.name)
		}
	}

	// Empty sequence -> none.
	buf: [8]u8
	key_eq, mask, ok := darwin_menu_key_equivalent({}, &buf)
	testing.expect(t, !ok && key_eq == "" && mask == 0, "empty sequence produces no key equivalent")

	// Unknown / modifier key -> none.
	unk_seq := keymap.Sequence{chords = {0 = {key = keymap.K_UNKNOWN, mods = {.Super}}}, len = 1}
	key_eq, mask, ok = darwin_menu_key_equivalent(unk_seq, &buf)
	testing.expect(t, !ok && key_eq == "" && mask == 0, "unknown key produces no key equivalent")

	mod_seq := keymap.Sequence{chords = {0 = {key = keymap.K_LCTRL, mods = {.Super}}}, len = 1}
	key_eq, mask, ok = darwin_menu_key_equivalent(mod_seq, &buf)
	testing.expect(t, !ok && key_eq == "" && mask == 0, "modifier key produces no key equivalent")
}
