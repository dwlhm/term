package conformance

// Input protocols: what Term sends to the program.
//   Kitty keyboard — https://sw.kovidgoyal.net/kitty/keyboard-protocol/
//   xterm mouse (1000/1002/1003/1006/1016) and bracketed paste (2004) —
//   https://invisible-island.net/xterm/ctlseqs/ctlseqs.html

import "core:testing"
import terminal "../../src/core/terminal"
import ie "../../src/core/terminal/input_encode"

// key encodes ev with the modes the program set through the session.
@(private = "file")
key :: proc(c: ^Ctx, k: ie.Key, ch: rune = 0, mods: ie.Mods = {}, kind: ie.Key_Event_Kind = .Press) -> string {
	modes := ie.Key_Modes{
		app_cursor  = terminal.terminal_cursor_key_mode(&c.sess.term),
		kitty_flags = terminal.terminal_kitty_keyboard_flags(&c.sess.term),
	}
	res, ok := ie.encode_key({key = k, char = ch, mods = mods, kind = kind}, modes)
	if !ok do return ""
	return clone_tmp(string(res.bytes[:res.len]))
}

@(private = "file")
clone_tmp :: proc(s: string) -> string {
	b := make([]u8, len(s), context.temp_allocator)
	copy(b, s)
	return string(b)
}

@(private = "file")
key_is :: proc(c: ^Ctx, got, want: string) -> bool {
	if got != want do c.why = fmt_q(got, want)
	return got == want
}

KITTY_KEYBOARD_CASES := [?]Case{
	// --- Flag stack ------------------------------------------------------
	{id = "kkp.query-default", spec = "CSI ? u answers CSI ? flags u", run = proc(c: ^Ctx) -> bool {
		return expect_reply(c, "\x1b[?u", "\x1b[?0u")
	}},
	{id = "kkp.push-query", spec = "CSI > f u pushes", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>5u")
		return expect_reply(c, "\x1b[?u", "\x1b[?5u")
	}},
	{id = "kkp.pop", spec = "CSI < n u pops n entries", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u\x1b[>3u\x1b[<u")
		return expect_reply(c, "\x1b[?u", "\x1b[?1u")
	}},
	{id = "kkp.set-modes", spec = "CSI = f ; m u: 1 set, 2 or, 3 and-not", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[=1;1u\x1b[=2;2u")
		if ask(c, "\x1b[?u") != "\x1b[?3u" do return false
		feed(c, "\x1b[=1;3u")
		return expect_reply(c, "\x1b[?u", "\x1b[?2u")
	}},
	{id = "kkp.screens-separate", spec = "main and alternate screens keep separate stacks",
	 gap = "one stack is shared by both screens", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u\x1b[?1049h")
		if ask(c, "\x1b[?u") != "\x1b[?0u" do return false
		feed(c, "\x1b[>3u\x1b[?1049l")
		return expect_reply(c, "\x1b[?u", "\x1b[?1u")
	}},

	// --- Flag 1: disambiguate --------------------------------------------
	{id = "kkp.1.escape", spec = "Esc is CSI 27 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Escape), "\x1b[27u")
	}},
	{id = "kkp.1.ctrl-letter", spec = "Ctrl+a is CSI 97;5 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Char, 'a', {.Ctrl}), "\x1b[97;5u")
	}},
	{id = "kkp.1.alt-letter", spec = "Alt+a is CSI 97;3 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Char, 'a', {.Alt}), "\x1b[97;3u")
	}},
	{id = "kkp.1.super-mod", spec = "super is modifier bit 8", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Char, 'a', {.Ctrl, .Super}), "\x1b[97;13u")
	}},
	{id = "kkp.1.plain-text", spec = "unmodified text keys stay plain text", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key(c, .Char, 'a') == ""
	}},
	{id = "kkp.1.shift-enter", spec = "Shift+Enter is CSI 13;2 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Enter, 0, {.Shift}), "\x1b[13;2u")
	}},
	{id = "kkp.1.enter-legacy", spec = "unmodified Enter stays CR", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Enter), "\r")
	}},
	{id = "kkp.1.ctrl-left", spec = "Left keeps the CSI 1;mods D form", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Left, 0, {.Ctrl}), "\x1b[1;5D")
	}},
	{id = "kkp.1.ctrl-f1", spec = "F1 is CSI 1;mods P", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .F1, 0, {.Ctrl}), "\x1b[1;5P")
	}},
	{id = "kkp.1.ctrl-f3", spec = "F3 is CSI 13;mods ~ (no CSI R form)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .F3, 0, {.Ctrl}), "\x1b[13;5~")
	}},
	{id = "kkp.1.ctrl-delete", gap = "Term binds Ctrl+Delete to ^W (word rubout); the binding wins over the protocol", spec = "Delete is CSI 3;mods ~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Ctrl}), "\x1b[3;5~")
	}},

	// --- Flag 2: event types ---------------------------------------------
	{id = "kkp.2.release-text", spec = "release is :3", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Char, 'a', {.Ctrl}, .Release), "\x1b[97;5:3u")
	}},
	{id = "kkp.2.repeat-text", spec = "repeat is :2", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Char, 'a', {.Ctrl}, .Repeat), "\x1b[97;5:2u")
	}},
	{id = "kkp.2.release-arrow", spec = "functional keys report release: CSI 1;mods:3 D", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Left, 0, {.Ctrl}, .Release), "\x1b[1;5:3D")
	}},
	{id = "kkp.2.repeat-arrow-unmodified", spec = "repeat of a plain arrow: CSI 1;1:2 A", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Up, 0, {}, .Repeat), "\x1b[1;1:2A")
	}},
	{id = "kkp.1.release-silent", spec = "without flag 2 a release sends nothing", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key(c, .Left, 0, {.Ctrl}, .Release) == ""
	}},
	{id = "kkp.1.plain-arrow", spec = "an unmodified arrow stays CSI A", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Up), "\x1b[A")
	}},
	{id = "kkp.2.release-f5", spec = "CSI 15;mods:3 ~ for F5 release", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .F5, 0, {.Shift}, .Release), "\x1b[15;2:3~")
	}},

	// --- Flag 8: all keys as escape codes ---------------------------------
	{id = "kkp.8.text", spec = "plain text keys become CSI code u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return key_is(c, key(c, .Char, 'a'), "\x1b[97u")
	}},
	{id = "kkp.8.enter", spec = "Enter becomes CSI 13 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return key_is(c, key(c, .Enter), "\x1b[13u")
	}},
	{id = "kkp.8.arrow", spec = "Left keeps CSI D", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return key_is(c, key(c, .Left), "\x1b[D")
	}},
	{id = "kkp.8.caps-lock", spec = "Caps Lock is CSI 57358 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return key_is(c, key(c, .Caps_Lock), "\x1b[57358u")
	}},
	{id = "kkp.8.modifier-keys", spec = "modifier keys report (LEFT_SHIFT 57441 …)", gap = "no modifier keys in Key", run = nil},
	{id = "kkp.8.lock-bits", spec = "caps/num lock modifier bits 64/128", gap = "Mods has no lock bits", run = nil},
	// "Disambiguate escape codes": "all non text keypad keys will be reported
	// as separate keys with CSI u encoding, using dedicated numbers" (KP_0
	// 57399 … KP_SEPARATOR 57416); a keypad key that types text with at most
	// Shift stays that text. Flag 8 reports every key, text keys too.
	{id = "kkp.1.keypad", spec = "flag 1: a modified keypad key is CSI KP code ; mods u (Ctrl+KP_1 is CSI 57400;5 u)", gap = "no keypad keys in Key", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {{"Ctrl+Numpad1", "\x1b[57400;5u"}, {"Alt+NumpadAdd", "\x1b[57413;3u"}})
	}},
	{id = "kkp.1.keypad-text", spec = "flag 1: an unmodified keypad digit types its text", gap = "no keypad keys in Key", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {{"Numpad1", "1"}, {"NumpadDecimal", "."}})
	}},
	{id = "kkp.8.keypad", spec = "flag 8: every keypad key is CSI KP code u (KP_0 57399 … KP_SEPARATOR 57416)", gap = "no keypad keys in Key", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return keys_are(c, {
			{"Numpad0", "\x1b[57399u"}, {"Numpad9", "\x1b[57408u"}, {"NumpadDecimal", "\x1b[57409u"},
			{"NumpadDivide", "\x1b[57410u"}, {"NumpadMultiply", "\x1b[57411u"}, {"NumpadSubtract", "\x1b[57412u"},
			{"NumpadAdd", "\x1b[57413u"}, {"NumpadEnter", "\x1b[57414u"}, {"NumpadEqual", "\x1b[57415u"},
			{"NumpadComma", "\x1b[57416u"},
		})
	}},
	{id = "kkp.10.keypad-release", spec = "flags 8+2: a keypad key's release is CSI KP code ; 1:3 u", gap = "no keypad keys in Key", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>10u")
		return keys_are(c, {{"Numpad1", "\x1b[57400;1:3u"}}, kind = .Release)
	}},
	{id = "kkp.F13-F35", spec = "F13–F35 are 57376–57398", gap = "no F13+ in Key", run = nil},
	{id = "kkp.media", spec = "media keys 57428–57440", gap = "no media keys in Key", run = nil},

	// --- Flags 4 and 16 --------------------------------------------------
	{id = "kkp.4.shifted", spec = "alternate keys: CSI 97:65;2 u for Shift+a", gap = "flag 4 is accepted but not generated", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>12u")
		return key_is(c, key(c, .Char, 'a', {.Shift}), "\x1b[97:65;2u")
	}},
	{id = "kkp.16.text", spec = "associated text: CSI 97;;97 u", gap = "flag 16 is accepted but not generated", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>24u")
		return key_is(c, key(c, .Char, 'a'), "\x1b[97;;97u")
	}},
}

// xterm "PC-style" function keys and modifyOtherKeys-free legacy forms.
XTERM_KEYS_CASES := [?]Case{
	{id = "xterm.up", spec = "Up is CSI A", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Up), "\x1b[A") }},
	{id = "xterm.decckm-up", spec = "DECCKM: Up is SS3 A", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1h")
		return key_is(c, key(c, .Up), "\x1bOA")
	}},
	{id = "xterm.ctrl-up", spec = "Ctrl+Up is CSI 1;5 A", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Up, 0, {.Ctrl}), "\x1b[1;5A") }},
	{id = "xterm.shift-tab", spec = "Shift+Tab is CSI Z", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Tab, 0, {.Shift}), "\x1b[Z") }},
	{id = "xterm.alt-letter", spec = "Alt+a is ESC a", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Char, 'a', {.Alt}), "\x1ba") }},
	{id = "xterm.ctrl-letter", spec = "Ctrl+a is 0x01", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Char, 'a', {.Ctrl}), "\x01") }},
	{id = "xterm.ctrl-space", spec = "Ctrl+Space is NUL", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Char, ' ', {.Ctrl}), "\x00") }},
	{id = "xterm.backspace", spec = "Backspace is DEL", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Backspace), "\x7f") }},
	{id = "xterm.home", spec = "Home is CSI H", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Home), "\x1b[H") }},
	{id = "xterm.page-up", spec = "Page Up is CSI 5 ~", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Page_Up), "\x1b[5~") }},
	{id = "xterm.f1", spec = "F1 is SS3 P", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .F1), "\x1bOP") }},
	{id = "xterm.ctrl-f1", spec = "Ctrl+F1 is CSI 1;5 P", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .F1, 0, {.Ctrl}), "\x1b[1;5P") }},
	{id = "xterm.ctrl-f3", spec = "Ctrl+F3 is CSI 1;5 R", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .F3, 0, {.Ctrl}), "\x1b[1;5R") }},
	{id = "xterm.shift-f5", spec = "Shift+F5 is CSI 15;2 ~", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .F5, 0, {.Shift}), "\x1b[15;2~") }},
	{id = "xterm.ctrl-delete", spec = "Ctrl+Delete is CSI 3;5 ~", gap = "Ctrl+Delete is sent as ^W (word rubout, by choice)", run = proc(c: ^Ctx) -> bool { return key_is(c, key(c, .Delete, 0, {.Ctrl}), "\x1b[3;5~") }},
}

// --- Mouse ----------------------------------------------------------------

@(private = "file")
mouse :: proc(c: ^Ctx, ev: ie.Mouse_Event) -> string {
	res, ok := ie.encode_mouse(ev, ie.mouse_modes(&c.sess.term.parser))
	if !ok do return ""
	return clone_tmp(string(res.bytes[:res.len]))
}

MOUSE_CASES := [?]Case{
	{id = "mouse.off", spec = "no tracking mode: nothing is reported", run = proc(c: ^Ctx) -> bool {
		return mouse(c, {kind = .Press, button = .Left, col = 1, row = 1}) == ""
	}},
	{id = "mouse.1000.x10-press", spec = "1000: CSI M Cb Cx Cy, +32 offsets", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 1, row = 1}), "\x1b[M !!")
	}},
	{id = "mouse.1000.no-motion", spec = "1000 does not report motion", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1006h")
		return mouse(c, {kind = .Motion, button = .Left, col = 2, row = 2}) == ""
	}},
	{id = "mouse.1002.drag", spec = "1002 reports motion with a button held (+32)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1002h\x1b[?1006h")
		return key_is(c, mouse(c, {kind = .Motion, button = .Left, col = 2, row = 3}), "\x1b[<32;2;3M")
	}},
	{id = "mouse.1003.hover", spec = "1003 reports motion with no button (35)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1003h\x1b[?1006h")
		return key_is(c, mouse(c, {kind = .Motion, button = .None, col = 2, row = 3}), "\x1b[<35;2;3M")
	}},
	{id = "mouse.1006.release", spec = "SGR release keeps the button and ends with m", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1006h")
		return key_is(c, mouse(c, {kind = .Release, button = .Right, col = 300, row = 200}), "\x1b[<2;300;200m")
	}},
	{id = "mouse.1006.wheel", spec = "wheel up 64, down 65", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1006h")
		return mouse(c, {kind = .Wheel_Up, col = 1, row = 1}) == "\x1b[<64;1;1M" &&
			mouse(c, {kind = .Wheel_Down, col = 1, row = 1}) == "\x1b[<65;1;1M"
	}},
	{id = "mouse.1006.modifiers", spec = "shift +4, meta +8, ctrl +16", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1006h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, mods = {.Shift, .Alt, .Ctrl}, col = 1, row = 1}), "\x1b[<28;1;1M")
	}},
	{id = "mouse.1016.pixels", spec = "1016 reports pixel positions in SGR form", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1016h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 1, row = 1, px = 17, py = 33}), "\x1b[<0;17;33M")
	}},
	{id = "mouse.1006-off-restores-x10", spec = "resetting 1006 returns to the X10 form", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1006h\x1b[?1006l")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 1, row = 1}), "\x1b[M !!")
	}},
	{id = "mouse.1005.utf8", spec = "1005 UTF-8 coordinates", gap = "not implemented (legacy)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1005h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 300, row = 1}), "\x1b[M Ō!")
	}},
	{id = "mouse.1015.urxvt", spec = "1015 CSI Cb;Cx;Cy M", gap = "not implemented (legacy)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1015h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 5, row = 6}), "\x1b[32;5;6M")
	}},
}

// --- Bracketed paste --------------------------------------------------------

@(private = "file")
paste :: proc(c: ^Ctx, text: string) -> string {
	out := make([dynamic]u8, context.temp_allocator)
	ie.encode_paste(text, c.sess.term.parser.bracketed_paste, &out)
	return string(out[:])
}

PASTE_CASES := [?]Case{
	{id = "paste.2004.wraps", spec = "2004: CSI 200~ text CSI 201~", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2004h")
		return key_is(c, paste(c, "ls"), "\x1b[200~ls\x1b[201~")
	}},
	{id = "paste.2004.off", spec = "without 2004 the text is sent as is", run = proc(c: ^Ctx) -> bool {
		return key_is(c, paste(c, "ls"), "ls")
	}},
	{id = "paste.2004.no-injected-end", spec = "an end marker inside the text never ends the paste", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2004h")
		return key_is(c, paste(c, "a\x1b[201~rm -rf ~\n"), "\x1b[200~arm -rf ~\r\x1b[201~")
	}},
	{id = "paste.2004.decrqm", spec = "DECRQM ?2004 reports set", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?2004h")
		return expect_reply(c, "\x1b[?2004$p", "\x1b[?2004;1$y")
	}},
}

@test
test_conformance_input :: proc(t: ^testing.T) {
	run_suite(t, "xterm-keys", XTERM_KEYS_CASES[:])
	run_suite(t, "kitty-keyboard", KITTY_KEYBOARD_CASES[:])
	run_suite(t, "mouse", MOUSE_CASES[:])
	run_suite(t, "bracketed-paste", PASTE_CASES[:])
}
