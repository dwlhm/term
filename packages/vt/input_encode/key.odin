package input_encode

// Key events -> the VT bytes a program expects, for the modes it asked for
// (DECCKM, Kitty keyboard flags). Pure and allocation-free: the window maps its
// platform keys onto Key_Event, the session core encodes automation keys with
// the same code.

import "core:fmt"
import parser "../parser"

ENCODED_MAX :: 64

Encoded :: struct {
	bytes: [ENCODED_MAX]u8,
	len:   int,
}

Key :: enum u8 {
	None,
	Char, // a character key: Key_Event.char holds its unshifted ASCII value
	Enter,
	Tab,
	Backspace,
	Escape,
	Insert,
	Delete,
	Home,
	End,
	Page_Up,
	Page_Down,
	Up,
	Down,
	Left,
	Right,
	F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
	Caps_Lock,
	Scroll_Lock,
	Num_Lock,
	Print_Screen,
	Pause,
	Context_Menu,
	// The numeric keypad (appended: Key values travel on the wire). ctlseqs
	// "VT220-Style Function Keys": numeric mode sends what the key types,
	// application mode (DECKPAM) SS3 codes.
	KP_0, KP_1, KP_2, KP_3, KP_4, KP_5, KP_6, KP_7, KP_8, KP_9,
	KP_Decimal,
	KP_Divide,
	KP_Multiply,
	KP_Subtract,
	KP_Add,
	KP_Enter,
	KP_Equal,
	KP_Separator, // the keypad comma
	// Keys with no legacy form, appended likewise: Kitty's functional keys
	// F13–F35 and the media keys (CSI u codes 57376–57398, 57428–57440).
	F13, F14, F15, F16, F17, F18, F19, F20, F21, F22, F23, F24,
	F25, F26, F27, F28, F29, F30, F31, F32, F33, F34, F35,
	Media_Play,
	Media_Pause,
	Media_Play_Pause,
	Media_Reverse,
	Media_Stop,
	Media_Fast_Forward,
	Media_Rewind,
	Media_Track_Next,
	Media_Track_Previous,
	Media_Record,
	Volume_Down,
	Volume_Up,
	Volume_Mute,
	// Modifier keys, appended likewise: Kitty reports them under flag 8
	// only (LEFT_SHIFT 57441 … RIGHT_META 57452, ISO_LEVEL3_SHIFT 57453,
	// ISO_LEVEL5_SHIFT 57454).
	Left_Shift, Left_Ctrl, Left_Alt, Left_Super, Left_Hyper, Left_Meta,
	Right_Shift, Right_Ctrl, Right_Alt, Right_Super, Right_Hyper, Right_Meta,
	ISO_Level3_Shift,
	ISO_Level5_Shift,
}

// Mod: the bits are the Kitty keyboard protocol's modifier bits (shift 1 …
// num_lock 128). Hyper and Meta are X11/Wayland modifiers; Caps_Lock and
// Num_Lock say the lock is on. Only the Kitty forms report the last four:
// legacy bytes have no field for them (LOCK_MODS are dropped there).
Mod :: enum u8 {
	Shift,
	Alt,
	Ctrl,
	Super,
	Hyper,
	Meta,
	Caps_Lock,
	Num_Lock,
}
Mods :: bit_set[Mod; u8]

LOCK_MODS :: Mods{.Caps_Lock, .Num_Lock}

Key_Event_Kind :: enum u8 {
	Press   = 1,
	Repeat  = 2,
	Release = 3,
}

Key_Event :: struct {
	key:  Key,
	char: rune, // Key.Char only: lowercase letter, digit, punctuation or ' '
	mods: Mods,
	kind: Key_Event_Kind,
	// What the platform's keyboard layout says, for Kitty flags 4 and 16; 0
	// when it did not say (automation, an older viewer): the encoder then
	// reads the key as a Latin layout would (key_shifted, key_text).
	shifted:          rune, // Char: the character with Shift on the active layout
	base:             rune, // Char: the key at this physical place on a PC-101 US layout
	text:             rune, // the character the key types with these modifiers; 0 none known
	kitty_super_keys: bool, // viewer preference: send Cmd/Super line-editing keys as Kitty protocol (wire key flags bit 0)
}

Key_Modes :: struct {
	app_cursor:        bool, // DECCKM: unmodified arrows as SS3
	kitty_flags:       u8,   // CSI > flags u
	modify_other_keys: u8,   // xterm modifyOtherKeys (CSI > 4 ; Pv m): 0, 1 or 2
	keypad_app:        bool, // DECKPAM (ESC =): unmodified keypad keys as SS3
	kitty_super_keys:  bool, // opt-in: send Cmd+Left/Right/Delete/Backspace as Kitty protocol instead of ^A/^E/^U
}

// key_modes: the modes the program reading parser p asked for.
key_modes :: proc(p: ^parser.Parser) -> Key_Modes {
	return {
		app_cursor = p.cursor_key_mode, kitty_flags = parser.parser_kitty_keyboard_flags(p),
		modify_other_keys = p.modify_other_keys, keypad_app = p.keypad_app,
	}
}

// encode_key renders ev for a program in modes. ok = false: the key has no
// byte form here (a plain character is text input, a release without Kitty
// event reporting is silent).
encode_key :: proc(key: Key_Event, modes: Key_Modes) -> (res: Encoded, ok: bool) {
	full := key
	flags := modes.kitty_flags
	// Lock modifiers decide nothing: they reach only the Kitty forms, which
	// encode `full` ("If a modifier is active ... the key event must have the
	// bit"); every decision and legacy form sees the key without them ("lock
	// keys ... are not encoded as the legacy mode has no encoding for them").
	// A modifier key exists only under "report all keys" ("with this mode,
	// events for pressing modifier keys are reported"); its own bit is set
	// while it is down ("when pressing the LEFT_CONTROL key, the ctrl bit
	// must be set and when releasing it, it must be reset"). A release keeps
	// the bits it came with: the other Shift may still be held.
	if mod, is_mod := modifier_key_mod(full.key); is_mod {
		if flags & KITTY_KBD_ALL_KEYS == 0 do return {}, false
		if full.kind != .Release do full.mods += mod
	}
	ev := full
	ev.mods -= LOCK_MODS
	// Unless kitty_super_keys is opted in, Term's macOS Cmd line-editing
	// shortcuts (Cmd+Left/Right/Delete/Backspace -> ^A/^E/^U) win even under
	// Kitty flags; their release sends nothing.
	if !modes.kitty_super_keys && .Super in ev.mods && .Ctrl not_in ev.mods && .Alt not_in ev.mods {
		if r, super_ok := _encode_super(ev, .Shift in ev.mods); super_ok {
			if ev.kind == .Release do return {}, false
			return r, true
		}
	}
	// A functional key keeps its legacy form under Kitty flags, now with its
	// modifiers and event type. Term's Alt/Ctrl line-editing bindings apply
	// only in legacy mode (no kitty flags).
	if flags != 0 && _kitty_legacy_functional_key(ev.key) {
		if ev.kind == .Release && flags & KITTY_KBD_EVENT_TYPES == 0 do return {}, false
		if r, legacy_ok := _encode_kitty_legacy(full, flags); legacy_ok do return r, true
	}
	if ev.kind == .Release && (flags & KITTY_KBD_EVENT_TYPES == 0 || !kitty_should_encode(ev, flags)) {
		return {}, false
	}
	if flags != 0 && kitty_should_encode(ev, flags) {
		if r, kitty_ok := _encode_kitty(full, flags); kitty_ok do return r, true
	}

	// A keypad key without a CSI u form: SS3 in application mode when
	// unmodified (ctlseqs VT220 keypad, Application column; the Kitty flags
	// replace it), else the key it stands for, as the Numeric column and
	// Kitty's legacy encoding have it.
	if final := _keypad_ss3_final(ev.key); final != 0 {
		if modes.keypad_app && flags == 0 && ev.mods == {} {
			res.bytes[0], res.bytes[1], res.bytes[2], res.len = 0x1b, 'O', final, 3
			return res, true
		}
		ev = keypad_equivalent(ev)
	}

	if flags == 0 && modes.modify_other_keys != 0 {
		if r, mok_ok := _encode_modify_other(ev, modes.modify_other_keys); mok_ok do return r, true
	}

	shift, alt, ctrl, super := .Shift in ev.mods, .Alt in ev.mods, .Ctrl in ev.mods, .Super in ev.mods
	if super && !ctrl && !alt {
		if r, super_ok := _encode_super(ev, shift); super_ok do return r, true
	}
	if super do return {}, false
	if alt && !ctrl {
		if r, alt_ok := _encode_alt(ev, shift); alt_ok do return r, true
	}
	if ctrl && !alt {
		if r, ctrl_ok := _encode_ctrl(ev); ctrl_ok do return r, true
	}

	xmod := 1 + (1 if shift else 0) + (2 if alt else 0) + (4 if ctrl else 0)
	if r, arrow_ok := _encode_arrow(ev.key, xmod, modes.app_cursor); arrow_ok do return r, true
	if r, edit_ok := _encode_edit(ev.key, xmod, shift); edit_ok do return r, true
	if r, nav_ok := _encode_nav(ev.key, xmod); nav_ok do return r, true
	return _encode_fn(ev.key, xmod)
}

// _encode_modify_other: xterm modifyOtherKeys with formatOtherKeys 0, CSI 27 ;
// mod ; code ~, for the keys and modifiers xterm's input.c ModifyOtherKeys
// modifies. Function, cursor and editing keys keep their own forms. Level 1
// leaves keys with a well-known form alone: Control or Shift alone on a
// letter-range key (Control+a is 0x01), Control alone on a key whose form is a
// control character (Control-Space is NUL), and Backspace. Level 2 modifies
// those too, except Backspace with Control alone. Shift alone on a character
// key stays text (xterm only modifies it on Space, level 2). A letter's code is
// its shifted keysym (Control+Shift+a is 65); other characters keep the
// unshifted one, the layout's shifted symbol being unknown here. Super has no
// bit in xterm's modifier parameter: such keys take Term's own forms.
@(private = "file")
_encode_modify_other :: proc(ev: Key_Event, level: u8) -> (res: Encoded, ok: bool) {
	mods := ev.mods
	if .Super in mods || mods == {} do return {}, false
	shift_only, ctrl_only := mods == {.Shift}, mods == {.Ctrl}
	modify: bool
	code: int
	#partial switch ev.key {
	case .Enter:
		code, modify = 13, true
	case .Tab: // Shift+Tab is ISO_Left_Tab, CSI Z, unless another modifier joins
		code, modify = 9, !shift_only
	case .Escape: // ESC is a control character: level 1 keeps Shift or Control alone
		code, modify = 27, level >= 2 || (!shift_only && mods - {.Ctrl} != {})
	case .Backspace:
		code, modify = 127, level >= 2 && mods - {.Ctrl} != {}
	case .Char:
		c := ev.char
		if .Shift in mods && c >= 'a' && c <= 'z' do c -= 'a' - 'A'
		code = int(c)
		switch {
		case shift_only:
			modify = level >= 2 && c == ' '
		case c >= 0x40 && c <= 0x7f: // IsControlInput: Control+letter has a control form
			modify = level >= 2 || !ctrl_only
		case c == ' ' && .Ctrl in mods: // IsControlAlias: Control-Space is NUL
			modify = level >= 2 || mods - {.Ctrl} != {}
		case:
			modify = true
		}
	}
	if !modify do return {}, false
	xmod := 1 + (1 if .Shift in mods else 0) + (2 if .Alt in mods else 0) + (4 if .Ctrl in mods else 0)
	return _fmt("\x1b[27;%d;%d~", xmod, code)
}

// modifier_key_mod: is_mod for a modifier key, with the bit it sets (none
// for the ISO level shifts, which have no modifier bit).
modifier_key_mod :: proc(key: Key) -> (mod: Mods, is_mod: bool) {
	#partial switch key {
	case .Left_Shift, .Right_Shift: return {.Shift}, true
	case .Left_Ctrl, .Right_Ctrl:   return {.Ctrl}, true
	case .Left_Alt, .Right_Alt:     return {.Alt}, true
	case .Left_Super, .Right_Super: return {.Super}, true
	case .Left_Hyper, .Right_Hyper: return {.Hyper}, true
	case .Left_Meta, .Right_Meta:   return {.Meta}, true
	case .ISO_Level3_Shift, .ISO_Level5_Shift: return {}, true
	}
	return {}, false
}

// key_is_printable: the platform also delivers this key as text input (a
// keypad key that types a character counts, Kitty's "text keypad keys").
key_is_printable :: proc(ev: Key_Event) -> bool {
	if ev.key != .Char && ev.key != .KP_Enter && _keypad_ss3_final(ev.key) != 0 do return true
	return ev.key == .Char && ev.char >= 0x20 && ev.char <= 0x7E
}

// keypad_equivalent: the key a keypad key stands for (Kitty legacy encoding:
// "keypad keys are reported as their equivalent non-keypad keys"; ctlseqs
// VT220 keypad, Numeric column): KP_1 is the 1 key, KP_Enter is Enter. Any
// other key is returned as it is.
keypad_equivalent :: proc(ev: Key_Event) -> Key_Event {
	out := ev
	#partial switch ev.key {
	case .KP_0 ..= .KP_9: out.key, out.char = .Char, '0' + rune(ev.key - .KP_0)
	case .KP_Decimal:     out.key, out.char = .Char, '.'
	case .KP_Divide:      out.key, out.char = .Char, '/'
	case .KP_Multiply:    out.key, out.char = .Char, '*'
	case .KP_Subtract:    out.key, out.char = .Char, '-'
	case .KP_Add:         out.key, out.char = .Char, '+'
	case .KP_Equal:       out.key, out.char = .Char, '='
	case .KP_Separator:   out.key, out.char = .Char, ','
	case .KP_Enter:       out.key, out.char = .Enter, 0
	}
	return out
}

// _keypad_ss3_final: the final byte of a keypad key's application-mode SS3
// code (ctlseqs VT220 keypad, Application column); 0 for any other key.
@(private = "file")
_keypad_ss3_final :: proc(key: Key) -> u8 {
	#partial switch key {
	case .KP_0 ..= .KP_9: return 'p' + u8(key - .KP_0)
	case .KP_Decimal:     return 'n'
	case .KP_Divide:      return 'o'
	case .KP_Multiply:    return 'j'
	case .KP_Subtract:    return 'm'
	case .KP_Add:         return 'k'
	case .KP_Enter:       return 'M'
	case .KP_Equal:       return 'X'
	case .KP_Separator:   return 'l'
	}
	return 0
}

@(private = "file")
_set :: proc(s: string) -> (res: Encoded, ok: bool) {
	copy(res.bytes[:], s)
	res.len = min(len(s), ENCODED_MAX)
	return res, true
}

@(private = "file")
_fmt :: proc(format: string, args: ..any) -> (res: Encoded, ok: bool) {
	res.len = len(fmt.bprintf(res.bytes[:], format, ..args))
	return res, true
}

// _encode_super: macOS line editing on Cmd (kill line, start/end of line).
@(private = "file")
_encode_super :: proc(ev: Key_Event, shift: bool) -> (res: Encoded, ok: bool) {
	#partial switch ev.key {
	case .Backspace, .Delete: return _set("\x15")
	case .Left:  if !shift do return _set("\x01")
	case .Right: if !shift do return _set("\x05")
	}
	return {}, false
}

@(private = "file")
_encode_alt :: proc(ev: Key_Event, shift: bool) -> (res: Encoded, ok: bool) {
	#partial switch ev.key {
	case .Backspace, .Delete: return _set("\x1b\x7f")
	case .Enter:              return _set("\x1b\r")
	case .Char:
		c := ev.char
		switch c {
		case 'a'..='z':
			if shift do c -= 'a' - 'A'
		case '0'..='9':
		case:
			return {}, false
		}
		res.bytes[0], res.bytes[1], res.len = 0x1b, u8(c), 2
		return res, true
	}
	return {}, false
}

@(private = "file")
_encode_ctrl :: proc(ev: Key_Event) -> (res: Encoded, ok: bool) {
	#partial switch ev.key {
	case .Backspace, .Delete: return _set("\x17") // ^W unix-word-rubout
	case .Char:
		switch ev.char {
		case 'a'..='z':
			res.bytes[0], res.len = u8(ev.char - 'a' + 1), 1
			return res, true
		case ' ':  return _set("\x00")
		case '[':  return _set("\x1b")
		case '\\': return _set("\x1c")
		case ']':  return _set("\x1d")
		}
	}
	return {}, false
}

@(private = "file")
_encode_arrow :: proc(key: Key, xmod: int, app_cursor: bool) -> (res: Encoded, ok: bool) {
	final: u8
	#partial switch key {
	case .Up:    final = 'A'
	case .Down:  final = 'B'
	case .Right: final = 'C'
	case .Left:  final = 'D'
	case:        return {}, false
	}
	if xmod > 1 do return _fmt("\x1b[1;%d%c", xmod, rune(final))
	res.bytes[0], res.bytes[1], res.bytes[2], res.len = 0x1b, 'O' if app_cursor else '[', final, 3
	return res, true
}

@(private = "file")
_encode_tilde :: proc(n, xmod: int) -> (res: Encoded, ok: bool) {
	if xmod > 1 do return _fmt("\x1b[%d;%d~", n, xmod)
	return _fmt("\x1b[%d~", n)
}

@(private = "file")
_encode_edit :: proc(key: Key, xmod: int, shift: bool) -> (res: Encoded, ok: bool) {
	#partial switch key {
	case .Enter:     return _set("\r")
	case .Backspace: return _set("\x7f")
	case .Tab:       return _set("\x1b[Z" if shift else "\t")
	case .Escape:    return _set("\x1b")
	case .Insert:    return _encode_tilde(2, xmod)
	case .Delete:    return _encode_tilde(3, xmod)
	}
	return {}, false
}

@(private = "file")
_encode_nav :: proc(key: Key, xmod: int) -> (res: Encoded, ok: bool) {
	#partial switch key {
	case .Home:
		if xmod > 1 do return _fmt("\x1b[1;%dH", xmod)
		return _set("\x1b[H")
	case .End:
		if xmod > 1 do return _fmt("\x1b[1;%dF", xmod)
		return _set("\x1b[F")
	case .Page_Up:   return _encode_tilde(5, xmod)
	case .Page_Down: return _encode_tilde(6, xmod)
	}
	return {}, false
}

@(private = "file")
_encode_fn :: proc(key: Key, xmod: int) -> (res: Encoded, ok: bool) {
	// xterm PC-style: a modified F1–F4 is CSI 1 ; mod P..S, F5+ CSI n ; mod ~.
	if xmod > 1 {
		#partial switch key {
		case .F1: return _fmt("\x1b[1;%dP", xmod)
		case .F2: return _fmt("\x1b[1;%dQ", xmod)
		case .F3: return _fmt("\x1b[1;%dR", xmod)
		case .F4: return _fmt("\x1b[1;%dS", xmod)
		case .F5: return _encode_tilde(15, xmod)
		case .F6: return _encode_tilde(17, xmod)
		case .F7: return _encode_tilde(18, xmod)
		case .F8: return _encode_tilde(19, xmod)
		case .F9: return _encode_tilde(20, xmod)
		case .F10: return _encode_tilde(21, xmod)
		case .F11: return _encode_tilde(23, xmod)
		case .F12: return _encode_tilde(24, xmod)
		}
	}
	#partial switch key {
	case .F1:  return _set("\x1bOP")
	case .F2:  return _set("\x1bOQ")
	case .F3:  return _set("\x1bOR")
	case .F4:  return _set("\x1bOS")
	case .F5:  return _set("\x1b[15~")
	case .F6:  return _set("\x1b[17~")
	case .F7:  return _set("\x1b[18~")
	case .F8:  return _set("\x1b[19~")
	case .F9:  return _set("\x1b[20~")
	case .F10: return _set("\x1b[21~")
	case .F11: return _set("\x1b[23~")
	case .F12: return _set("\x1b[24~")
	}
	return {}, false
}
