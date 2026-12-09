package conformance

// Input protocols: what Term sends to the program.
//   Kitty keyboard — https://sw.kovidgoyal.net/kitty/keyboard-protocol/
//   xterm mouse (1000/1002/1003/1006/1016) and bracketed paste (2004) —
//   https://invisible-island.net/xterm/ctlseqs/ctlseqs.html

import "core:fmt"
import "core:testing"
import terminal "../../src/core/terminal"
import ie "../../src/core/terminal/input_encode"

// key encodes ev with the modes the program set through the session.
@(private = "file")
key :: proc(c: ^Ctx, k: ie.Key, ch: rune = 0, mods: ie.Mods = {}, kind: ie.Key_Event_Kind = .Press, layout: ie.Key_Event = {}, kitty_super_keys := false) -> string {
	modes := ie.Key_Modes{
		app_cursor       = terminal.terminal_cursor_key_mode(&c.sess.term),
		kitty_flags      = terminal.terminal_kitty_keyboard_flags(&c.sess.term),
		kitty_super_keys = kitty_super_keys,
	}
	res, ok := ie.encode_key({key = k, char = ch, mods = mods, kind = kind, shifted = layout.shifted, base = layout.base, text = layout.text}, modes)
	if !ok do return ""
	return clone_tmp(string(res.bytes[:res.len]))
}

// key_ev encodes a whole event, with what a platform layout adds (shifted,
// base, text); a press unless ev says otherwise.
@(private = "file")
key_ev :: proc(c: ^Ctx, ev: ie.Key_Event) -> string {
	e := ev
	if e.kind == {} do e.kind = .Press
	return key(c, e.key, e.char, e.mods, e.kind, e)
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
	{id = "kkp.screens-separate", spec = "main and alternate screens keep separate stacks (Progressive enhancement: \"Terminals must maintain separate stacks for the main and alternate screens\")",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u\x1b[?1049h")
		if ask(c, "\x1b[?u") != "\x1b[?0u" do return false
		feed(c, "\x1b[>3u\x1b[?1049l")
		return expect_reply(c, "\x1b[?u", "\x1b[?1u")
	}},
	{id = "kkp.push-full-evicts-oldest", spec = "a push onto a full stack evicts the oldest entry (Progressive enhancement: \"If a push request is received and the stack is full, the oldest entry from the stack must be evicted\")",
	 run = proc(c: ^Ctx) -> bool {
		// 20 pushes (flags 1..20) outgrow any stack shorter than 20; with
		// eviction one pop leaves the 19th push, however long the stack is.
		for f in 1 ..= 20 do feed(c, fmt.tprintf("\x1b[>%du", f))
		feed(c, "\x1b[<u")
		return expect_reply(c, "\x1b[?u", "\x1b[?19u")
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
	// Disambiguate: "all key events that do not generate text are represented
	// in one of the following two forms: CSI number; modifier u, CSI 1;
	// modifier [~ABCDEFHPQS]" (functional key table: PRINT_SCREEN 57361,
	// PAUSE 57362, MENU 57363). Lock keys count as modifier keys (flag 8).
	{id = "kkp.1.no-text-keys", spec = "flag 1: an unmodified key without text is CSI code u (Pause 57362, PrintScreen 57361, Menu 57363)",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {{"Pause", "\x1b[57362u"}, {"PrintScreen", "\x1b[57361u"}, {"ContextMenu", "\x1b[57363u"}})
	}},
	{id = "kkp.1.ctrl-delete", spec = "Legacy functional keys: \"CSI number ; modifier ~\", DELETE is \"CSI 3 ~\", Modifiers: ctrl is 4 (1+4=5) -> CSI 3;5~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#legacy-functional-keys)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Ctrl}), "\x1b[3;5~")
	}},
	{id = "kkp.0.ctrl-delete-legacy", spec = "legacy mode (no kitty flags): Term keeps its Ctrl+Delete -> ^W (0x17) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Delete, 0, {.Ctrl}), "\x17")
	}},
	{id = "kkp.1.super-delete-default", spec = "default (kitty_super_keys=false): Cmd+Delete keeps ^U (0x15) under flag 1 so fish/macOS line editing works (Ghostty Config.zig default natural text editing)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Super}), "\x15")
	}},
	{id = "kkp.1.super-shift-delete-default", spec = "default (kitty_super_keys=false): Cmd+Shift+Delete keeps ^U (0x15) under flag 1", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Super, .Shift}), "\x15")
	}},
	{id = "kkp.1.super-backspace-default", spec = "default (kitty_super_keys=false): Cmd+Backspace keeps ^U (0x15) under flag 1", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Backspace, 0, {.Super}), "\x15")
	}},
	{id = "kkp.1.super-left-default", spec = "default (kitty_super_keys=false): Cmd+Left keeps ^A (0x01) under flag 1", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Left, 0, {.Super}), "\x01")
	}},
	{id = "kkp.1.super-right-default", spec = "default (kitty_super_keys=false): Cmd+Right keeps ^E (0x05) under flag 1", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Right, 0, {.Super}), "\x05")
	}},
	{id = "kkp.1.super-delete", spec = "opt-in (kitty_super_keys=true) Legacy functional keys: \"CSI number ; modifier ~\", DELETE is \"CSI 3 ~\", Modifiers: super is 0b1000 (8), 1+8=9 -> CSI 3;9~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#legacy-functional-keys)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Super}, kitty_super_keys = true), "\x1b[3;9~")
	}},
	{id = "kkp.1.super-shift-delete", spec = "opt-in (kitty_super_keys=true) Legacy functional keys: \"CSI number ; modifier ~\", DELETE is \"CSI 3 ~\", Modifiers: shift 1 + super 8 (1+9=10) -> CSI 3;10~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#legacy-functional-keys)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Super, .Shift}, kitty_super_keys = true), "\x1b[3;10~")
	}},
	{id = "kkp.1.super-backspace", spec = "opt-in (kitty_super_keys=true) Functional key definitions: BACKSPACE is \"127 u\", Modifiers: super is 0b1000 (8), 1+8=9 -> CSI 127;9u (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#functional-key-definitions)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Backspace, 0, {.Super}, kitty_super_keys = true), "\x1b[127;9u")
	}},
	{id = "kkp.1.super-left", spec = "opt-in (kitty_super_keys=true) Legacy functional keys: \"CSI 1 ; modifier {ABCDEFHPQS}\", LEFT is \"CSI D\", Modifiers: super is 0b1000 (8), 1+8=9 -> CSI 1;9D (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#legacy-functional-keys)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Left, 0, {.Super}, kitty_super_keys = true), "\x1b[1;9D")
	}},
	{id = "kkp.1.super-right", spec = "opt-in (kitty_super_keys=true) Legacy functional keys: \"CSI 1 ; modifier {ABCDEFHPQS}\", RIGHT is \"CSI C\", Modifiers: super is 0b1000 (8), 1+8=9 -> CSI 1;9C (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#legacy-functional-keys)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Right, 0, {.Super}, kitty_super_keys = true), "\x1b[1;9C")
	}},
	{id = "kkp.1.alt-delete", spec = "Legacy functional keys: \"CSI number ; modifier ~\", DELETE is \"CSI 3 ~\", Modifiers: alt is 0b10 (2), 1+2=3 -> CSI 3;3~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#legacy-functional-keys)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Alt}), "\x1b[3;3~")
	}},
	{id = "kkp.1.alt-shift-delete", spec = "Legacy functional keys: \"CSI number ; modifier ~\", DELETE is \"CSI 3 ~\", Modifiers: shift 1 + alt 2 (1+3=4) -> CSI 3;4~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#legacy-functional-keys)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return key_is(c, key(c, .Delete, 0, {.Alt, .Shift}), "\x1b[3;4~")
	}},
	{id = "kkp.0.super-delete-legacy", spec = "legacy mode (no kitty flags): Term keeps its Super+Delete -> ^U (0x15) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Delete, 0, {.Super}), "\x15")
	}},
	{id = "kkp.0.super-shift-delete-legacy", spec = "legacy mode (no kitty flags): Term keeps its Super+Shift+Delete -> ^U (0x15) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Delete, 0, {.Super, .Shift}), "\x15")
	}},
	{id = "kkp.0.super-backspace-legacy", spec = "legacy mode (no kitty flags): Term keeps its Super+Backspace -> ^U (0x15) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Backspace, 0, {.Super}), "\x15")
	}},
	{id = "kkp.0.super-left-legacy", spec = "legacy mode (no kitty flags): Term keeps its Super+Left -> ^A (0x01) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Left, 0, {.Super}), "\x01")
	}},
	{id = "kkp.0.super-right-legacy", spec = "legacy mode (no kitty flags): Term keeps its Super+Right -> ^E (0x05) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Right, 0, {.Super}), "\x05")
	}},
	{id = "kkp.0.alt-delete-legacy", spec = "legacy mode (no kitty flags): Term keeps its Alt+Delete -> ESC DEL (0x1b 0x7f) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Delete, 0, {.Alt}), "\x1b\x7f")
	}},
	{id = "kkp.0.alt-shift-delete-legacy", spec = "legacy mode (no kitty flags): Term keeps its Alt+Shift+Delete -> ESC DEL (0x1b 0x7f) binding", run = proc(c: ^Ctx) -> bool {
		return key_is(c, key(c, .Delete, 0, {.Alt, .Shift}), "\x1b\x7f")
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
	{id = "kkp.2.release-ctrl-delete", spec = "Event types: \"reported (if requested 0b10) as a sub-field of the modifiers field (separated by a colon)... release type is 3\" -> CSI 3;5:3~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Delete, 0, {.Ctrl}, .Release), "\x1b[3;5:3~")
	}},
	{id = "kkp.2.release-super-delete-default", spec = "default (kitty_super_keys=false): Cmd+Delete release sends nothing under flag 2", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Delete, 0, {.Super}, .Release), "")
	}},
	{id = "kkp.2.release-super-shift-delete-default", spec = "default (kitty_super_keys=false): Cmd+Shift+Delete release sends nothing under flag 2", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Delete, 0, {.Super, .Shift}, .Release), "")
	}},
	{id = "kkp.2.release-super-backspace-default", spec = "default (kitty_super_keys=false): Cmd+Backspace release sends nothing under flag 2", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Backspace, 0, {.Super}, .Release), "")
	}},
	{id = "kkp.2.release-super-left-default", spec = "default (kitty_super_keys=false): Cmd+Left release sends nothing under flag 2", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Left, 0, {.Super}, .Release), "")
	}},
	{id = "kkp.2.release-super-right-default", spec = "default (kitty_super_keys=false): Cmd+Right release sends nothing under flag 2", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Right, 0, {.Super}, .Release), "")
	}},
	{id = "kkp.2.release-super-delete", spec = "opt-in (kitty_super_keys=true) Event types: release is :3, Modifiers: super is 8 (1+8=9) -> CSI 3;9:3~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Delete, 0, {.Super}, .Release, kitty_super_keys = true), "\x1b[3;9:3~")
	}},
	{id = "kkp.2.release-super-shift-delete", spec = "opt-in (kitty_super_keys=true) Event types: release is :3, Modifiers: shift 1 + super 8 (1+9=10) -> CSI 3;10:3~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Delete, 0, {.Super, .Shift}, .Release, kitty_super_keys = true), "\x1b[3;10:3~")
	}},
	{id = "kkp.2.release-super-backspace", spec = "opt-in (kitty_super_keys=true) Event types: release is :3, BACKSPACE is 127 u, super is 8 (1+8=9) -> CSI 127;9:3u (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Backspace, 0, {.Super}, .Release, kitty_super_keys = true), "\x1b[127;9:3u")
	}},
	{id = "kkp.2.release-super-left", spec = "opt-in (kitty_super_keys=true) Event types: release is :3, Modifiers: super is 8 (1+8=9) -> CSI 1;9:3D (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Left, 0, {.Super}, .Release, kitty_super_keys = true), "\x1b[1;9:3D")
	}},
	{id = "kkp.2.release-super-right", spec = "opt-in (kitty_super_keys=true) Event types: release is :3, Modifiers: super is 8 (1+8=9) -> CSI 1;9:3C (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Right, 0, {.Super}, .Release, kitty_super_keys = true), "\x1b[1;9:3C")
	}},
	{id = "kkp.2.release-alt-delete", spec = "Event types: \"reported (if requested 0b10) as a sub-field of the modifiers field (separated by a colon)... release type is 3\", Modifiers: alt is 2 (1+2=3) -> CSI 3;3:3~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Delete, 0, {.Alt}, .Release), "\x1b[3;3:3~")
	}},
	{id = "kkp.2.release-alt-shift-delete", spec = "Event types: \"reported (if requested 0b10) as a sub-field of the modifiers field (separated by a colon)... release type is 3\", Modifiers: shift 1 + alt 2 (1+3=4) -> CSI 3;4:3~ (https://sw.kovidgoyal.net/kitty/keyboard-protocol/#event-types)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return key_is(c, key(c, .Delete, 0, {.Alt, .Shift}, .Release), "\x1b[3;4:3~")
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
	// Report all keys: "with this mode, events for pressing modifier keys are
	// reported" (LEFT_SHIFT 57441 … RIGHT_META 57452, ISO_LEVEL3_SHIFT 57453,
	// ISO_LEVEL5_SHIFT 57454). Modifiers: "when pressing the LEFT_CONTROL key,
	// the ctrl bit must be set and when releasing it, it must be reset";
	// hyper is bit 16.
	{id = "kkp.8.modifier-keys", spec = "flag 8: a modifier key's press is CSI code ; mods u with its own bit set (LEFT_SHIFT 57441 …)",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return keys_are(c, {
			{"ShiftLeft", "\x1b[57441;2u"}, {"ControlLeft", "\x1b[57442;5u"}, {"AltLeft", "\x1b[57443;3u"},
			{"SuperLeft", "\x1b[57444;9u"}, {"HyperLeft", "\x1b[57445;17u"},
			{"ShiftRight", "\x1b[57447;2u"}, {"ControlRight", "\x1b[57448;5u"}, {"AltRight", "\x1b[57449;3u"},
			{"SuperRight", "\x1b[57450;9u"}, {"HyperRight", "\x1b[57451;17u"},
			{"AltGraph", "\x1b[57453u"}, {"Level5Shift", "\x1b[57454u"},
		})
	}},
	{id = "kkp.10.modifier-release", spec = "flags 8+2: releasing the only Shift resets its bit: CSI 57441;1:3 u",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>10u")
		return keys_are(c, {{"ShiftLeft", "\x1b[57441;1:3u"}}, kind = .Release)
	}},
	{id = "kkp.3.modifier-keys-silent", spec = "without flag 8 a modifier key sends nothing, held modifiers or not",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>3u")
		return keys_are(c, {{"ShiftLeft", ""}, {"Ctrl+ShiftLeft", ""}, {"Alt+ControlRight", ""}})
	}},
	// Modifiers: caps_lock 64, num_lock 128; "If a modifier is active when
	// the key event occurs, i.e. ... the lock (for caps lock/num lock) is
	// enabled, the key event must have the bit for that modifier set."
	{id = "kkp.8.lock-bits", spec = "flag 8: Caps Lock adds 64, Num Lock 128 to the modifiers (CSI 97;65 u, CSI 57400;129 u)",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return keys_are(c, {{"CapsLock+a", "\x1b[97;65u"}, {"NumLock+Numpad1", "\x1b[57400;129u"}, {"CapsLock+Shift+Enter", "\x1b[13;66u"}})
	}},
	{id = "kkp.1.lock-bits-no-text", spec = "flag 1: keys without text carry the lock bits (CSI 27;65 u, CSI 97;69 u, CSI 1;65 A)",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {{"CapsLock+Escape", "\x1b[27;65u"}, {"CapsLock+Ctrl+a", "\x1b[97;69u"}, {"CapsLock+ArrowUp", "\x1b[1;65A"}})
	}},
	// Disambiguate: "the Lock modifiers are not reported for text producing
	// keys"; Enter, Tab and Backspace "still generate the same bytes as in
	// legacy mode".
	{id = "kkp.1.lock-text-stays-text", spec = "flag 1: lock modifiers alone leave text keys, Enter, Tab and Backspace as they are",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {{"NumLock+a", "a"}, {"CapsLock+a", "A"}, {"CapsLock+Enter", "\r"}, {"NumLock+Tab", "\t"}, {"CapsLock+Backspace", "\x7f"}})
	}},
	// Legacy functional keys: "lock keys (such as Num lock and Caps lock) are
	// not encoded as the legacy mode has no encoding for them".
	{id = "kkp.0.lock-bits-ignored", spec = "legacy mode: lock modifiers change no bytes (CSI A, CSI 1;5 A, 0x01)",
	 run = proc(c: ^Ctx) -> bool {
		return keys_are(c, {{"CapsLock+ArrowUp", "\x1b[A"}, {"NumLock+Ctrl+ArrowUp", "\x1b[1;5A"}, {"CapsLock+Ctrl+a", "\x01"}})
	}},
	// "Disambiguate escape codes": "all non text keypad keys will be reported
	// as separate keys with CSI u encoding, using dedicated numbers" (KP_0
	// 57399 … KP_SEPARATOR 57416); a keypad key that types text with at most
	// Shift stays that text. Flag 8 reports every key, text keys too.
	{id = "kkp.1.keypad", spec = "flag 1: a modified keypad key is CSI KP code ; mods u (Ctrl+KP_1 is CSI 57400;5 u)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {{"Ctrl+Numpad1", "\x1b[57400;5u"}, {"Alt+NumpadAdd", "\x1b[57413;3u"}})
	}},
	{id = "kkp.1.keypad-text", spec = "flag 1: an unmodified keypad digit types its text", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {{"Numpad1", "1"}, {"NumpadDecimal", "."}})
	}},
	{id = "kkp.8.keypad", spec = "flag 8: every keypad key is CSI KP code u (KP_0 57399 … KP_SEPARATOR 57416)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>8u")
		return keys_are(c, {
			{"Numpad0", "\x1b[57399u"}, {"Numpad9", "\x1b[57408u"}, {"NumpadDecimal", "\x1b[57409u"},
			{"NumpadDivide", "\x1b[57410u"}, {"NumpadMultiply", "\x1b[57411u"}, {"NumpadSubtract", "\x1b[57412u"},
			{"NumpadAdd", "\x1b[57413u"}, {"NumpadEnter", "\x1b[57414u"}, {"NumpadEqual", "\x1b[57415u"},
			{"NumpadComma", "\x1b[57416u"},
		})
	}},
	{id = "kkp.10.keypad-release", spec = "flags 8+2: a keypad key's release is CSI KP code ; 1:3 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>10u")
		return keys_are(c, {{"Numpad1", "\x1b[57400;1:3u"}}, kind = .Release)
	}},
	// Functional key definitions: F13 57376 … F35 57398, MEDIA_PLAY 57428 …
	// MUTE_VOLUME 57440; no legacy form, so CSI u under flag 1.
	{id = "kkp.F13-F35", spec = "F13–F35 are CSI 57376 u … CSI 57398 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		want := make([dynamic]Named_Key, context.temp_allocator)
		for n in 13 ..= 35 do append(&want, Named_Key{fmt.tprintf("F%d", n), fmt.tprintf("\x1b[%du", 57376 + n - 13)})
		append(&want, Named_Key{"Ctrl+F20", "\x1b[57383;5u"})
		return keys_are(c, want[:])
	}},
	{id = "kkp.media", spec = "media keys are CSI 57428 u … CSI 57440 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>1u")
		return keys_are(c, {
			{"MediaPlay", "\x1b[57428u"}, {"MediaPause", "\x1b[57429u"}, {"MediaPlayPause", "\x1b[57430u"},
			{"MediaReverse", "\x1b[57431u"}, {"MediaStop", "\x1b[57432u"}, {"MediaFastForward", "\x1b[57433u"},
			{"MediaRewind", "\x1b[57434u"}, {"MediaTrackNext", "\x1b[57435u"}, {"MediaTrackPrevious", "\x1b[57436u"},
			{"MediaRecord", "\x1b[57437u"}, {"AudioVolumeDown", "\x1b[57438u"}, {"AudioVolumeUp", "\x1b[57439u"},
			{"AudioVolumeMute", "\x1b[57440u"}, {"Shift+MediaPlayPause", "\x1b[57430;2u"},
		})
	}},

	// --- Flags 4 and 16 --------------------------------------------------
	{id = "kkp.4.shifted", spec = "alternate keys: CSI 97:65;2 u for Shift+a", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>12u")
		return key_is(c, key(c, .Char, 'a', {.Shift}), "\x1b[97:65;2u")
	}},
	// Key codes: "the shifted key must be present only if shift is also
	// present in the modifiers"; the base layout key is "the key
	// corresponding to the physical key in the standard PC-101 key layout",
	// sent with an empty shifted sub-field when there is no shifted key.
	{id = "kkp.4.no-shift", spec = "flag 4: without Shift no shifted key: CSI 97;5 u for Ctrl+a", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>5u")
		return key_is(c, key(c, .Char, 'a', {.Ctrl}), "\x1b[97;5u")
	}},
	{id = "kkp.4.layout-shifted", spec = "flag 4: the shifted key is the active layout's (German Shift+7 is /: CSI 55:47;2 u)",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>12u")
		return key_is(c, key_ev(c, {key = .Char, char = '7', shifted = '/', mods = {.Shift}}), "\x1b[55:47;2u")
	}},
	{id = "kkp.4.base-layout", spec = "flag 4: the base layout key follows an empty shifted sub-field (AZERTY Ctrl+a on the PC-101 q key: CSI 97::113;5 u)",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>5u")
		return key_is(c, key_ev(c, {key = .Char, char = 'a', base = 'q', mods = {.Ctrl}}), "\x1b[97::113;5u") &&
			key_is(c, key_ev(c, {key = .Char, char = 'a', shifted = 'A', base = 'q', mods = {.Ctrl, .Shift}}), "\x1b[97:65:113;6u")
	}},
	// Report alternate keys: "only key events represented as escape codes due
	// to the other enhancements in effect will be affected".
	{id = "kkp.4.text-stays-text", spec = "flag 4 alone: Shift+a stays the text A", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>4u")
		return keys_are(c, {{"Shift+a", "A"}})
	}},
	// Text as code points: "shift+a -> CSI 97 ; 2 ; 65 u"; "The associated
	// text must not contain control codes".
	{id = "kkp.16.text", spec = "associated text: CSI 97;;97 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>24u")
		return key_is(c, key(c, .Char, 'a'), "\x1b[97;;97u")
	}},
	{id = "kkp.16.shifted-text", spec = "associated text: shift+a -> CSI 97;2;65 u", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>24u")
		return keys_are(c, {{"Shift+a", "\x1b[97;2;65u"}})
	}},
	{id = "kkp.16.keypad-text", spec = "associated text: a keypad digit carries its text (CSI 57400;;49 u)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>24u")
		return keys_are(c, {{"Numpad1", "\x1b[57400;;49u"}})
	}},
	{id = "kkp.16.no-control-text", spec = "associated text: keys that type no text or a control code carry none (Ctrl+a, Enter, Escape)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>24u")
		return keys_are(c, {{"Ctrl+a", "\x1b[97;5u"}, {"Enter", "\x1b[13u"}, {"Escape", "\x1b[27u"}})
	}},
	{id = "kkp.16.layout-text", spec = "associated text is what the layout types (German Shift+7 types /: CSI 55;2;47 u)",
	 run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>24u")
		return key_is(c, key_ev(c, {key = .Char, char = '7', shifted = '/', text = '/', mods = {.Shift}}), "\x1b[55;2;47u")
	}},
	{id = "kkp.28.all", spec = "flags 4+8+16 together: CSI 97:65;2;65 u for Shift+a", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[>28u")
		return keys_are(c, {{"Shift+a", "\x1b[97:65;2;65u"}})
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
	// Extended coordinates, ctlseqs (xterm patch #413) "Mouse Tracking":
	// 1005 "enables UTF-8 encoding for Cx and Cy ... expanding the maximum
	// encodable position from 223 to 2015. For positions less than 95, the
	// resulting output is identical"; 1015 "CSI followed by semicolon-separated
	// encoded button value, the Px and Py ordinates and final character M ...
	// the same button encoding as X10, but printing it as a decimal integer".
	// Byte-level rules from xterm 413 button.c: EmitMousePosition (a position
	// clamped to the limit is sent as NUL, "a past-end marker"; MOUSE_LIMIT
	// 223, EXT_MOUSE_LIMIT 2015, EXT_MOUSE_START 95), EmitButtonCode,
	// EditorButton (releases are button 3 except in SGR). charproc.c: the
	// coordinate modes "are mutually exclusive ... a reset is only effective
	// against the matching mode".
	{id = "mouse.1000.past-limit", spec = "X10 form: a position past 223 is clamped and sent as NUL (xterm EmitMousePosition)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 300, row = 223}), "\x1b[M \x00\xff")
	}},
	{id = "mouse.1005.utf8", spec = "1005: a position of 95 or more is two-byte UTF-8 (300 → U+014C)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1005h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 300, row = 1}), "\x1b[M Ō!")
	}},
	{id = "mouse.1005.below-95", spec = "1005: positions below 95 are the X10 bytes (94 → 0x7f)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1005h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 95, row = 1}), "\x1b[M \x7f!")
	}},
	{id = "mouse.1005.first-utf8", spec = "1005: position 96 (value 95) is U+0080, C2 80", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1005h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 96, row = 1}), "\x1b[M \xc2\x80!")
	}},
	{id = "mouse.1005.past-limit", spec = "1005: a position past 2015 is clamped and sent as NUL", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1005h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 3000, row = 2016}), "\x1b[M \x00\x00")
	}},
	{id = "mouse.1005.release", spec = "1005: a release is button 3, as in X10", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1005h")
		return key_is(c, mouse(c, {kind = .Release, button = .Right, col = 1, row = 1}), "\x1b[M#!!")
	}},
	{id = "mouse.1015.urxvt", spec = "1015: CSI Cb;Cx;Cy M with Cb decimal (+32)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1015h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 5, row = 6}), "\x1b[32;5;6M")
	}},
	{id = "mouse.1015.release", spec = "1015: a release is button 3 (35) and still ends with M", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1015h")
		return key_is(c, mouse(c, {kind = .Release, button = .Right, col = 5, row = 6}), "\x1b[35;5;6M")
	}},
	{id = "mouse.1015.no-limit", spec = "1015: positions are not limited", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1015h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 3000, row = 2500}), "\x1b[32;3000;2500M")
	}},
	{id = "mouse.1015.wheel-mods", spec = "1015: wheel and modifiers as in X10 (64+32, shift/meta/ctrl)", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1015h")
		return key_is(c, mouse(c, {kind = .Wheel_Up, mods = {.Shift, .Alt, .Ctrl}, col = 1, row = 1}), "\x1b[124;1;1M")
	}},
	{id = "mouse.formats-exclusive", spec = "the coordinate modes are exclusive: the last one set wins", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1006h\x1b[?1015h")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 5, row = 6}), "\x1b[32;5;6M")
	}},
	{id = "mouse.formats-reset-matching", spec = "a reset only ends its own coordinate mode", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1000h\x1b[?1015h\x1b[?1006l")
		return key_is(c, mouse(c, {kind = .Press, button = .Left, col = 5, row = 6}), "\x1b[32;5;6M")
	}},
	{id = "mouse.1005-1015.decrqm", spec = "DECRQM reports ?1005 and ?1015", run = proc(c: ^Ctx) -> bool {
		feed(c, "\x1b[?1005h")
		if !expect_reply(c, "\x1b[?1005$p\x1b[?1015$p", "\x1b[?1005;1$y\x1b[?1015;2$y") do return false
		feed(c, "\x1b[?1015h")
		return expect_reply(c, "\x1b[?1005$p\x1b[?1015$p", "\x1b[?1005;2$y\x1b[?1015;1$y")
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
