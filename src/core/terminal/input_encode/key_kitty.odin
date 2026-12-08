package input_encode

// Kitty Keyboard Protocol encoding (https://sw.kovidgoyal.net/kitty/keyboard-protocol/).
//
// Clients opt in progressively with `CSI > flags u`; the terminal must then stop
// emitting ambiguous legacy byte sequences for the affected keys. Flags supported
// here: all five, disambiguate (1), report event types (2), report alternate
// keys (4: shifted and base layout key, for character keys), report all keys
// as escape codes (8) and report associated text (16).

import "core:fmt"
import "core:strings"

KITTY_KBD_DISAMBIGUATE :: u8(1)
KITTY_KBD_EVENT_TYPES  :: u8(2)
KITTY_KBD_ALT_KEYS     :: u8(4)
KITTY_KBD_ALL_KEYS     :: u8(8)
KITTY_KBD_TEXT         :: u8(16)

// Functional key codes defined by the protocol (the private-use range).
@(rodata)
_KITTY_FUNCTIONAL_CODES := [Key]int {
	.None = 0, .Char = 0, .Enter = 0, .Tab = 0, .Backspace = 0, .Escape = 0,
	.Insert = 57348, .Delete = 57349,
	.Left = 57350, .Right = 57351, .Up = 57352, .Down = 57353,
	.Page_Up = 57354, .Page_Down = 57355, .Home = 57356, .End = 57357,
	.Caps_Lock = 57358, .Scroll_Lock = 57359, .Num_Lock = 57360,
	.Print_Screen = 57361, .Pause = 57362, .Context_Menu = 57363,
	.F1 = 57364, .F2 = 57365, .F3 = 57366, .F4 = 57367, .F5 = 57368, .F6 = 57369,
	.F7 = 57370, .F8 = 57371, .F9 = 57372, .F10 = 57373, .F11 = 57374, .F12 = 57375,
	.KP_0 = 57399, .KP_1 = 57400, .KP_2 = 57401, .KP_3 = 57402, .KP_4 = 57403,
	.KP_5 = 57404, .KP_6 = 57405, .KP_7 = 57406, .KP_8 = 57407, .KP_9 = 57408,
	.KP_Decimal = 57409, .KP_Divide = 57410, .KP_Multiply = 57411, .KP_Subtract = 57412,
	.KP_Add = 57413, .KP_Enter = 57414, .KP_Equal = 57415, .KP_Separator = 57416,
	.F13 = 57376, .F14 = 57377, .F15 = 57378, .F16 = 57379, .F17 = 57380, .F18 = 57381,
	.F19 = 57382, .F20 = 57383, .F21 = 57384, .F22 = 57385, .F23 = 57386, .F24 = 57387,
	.F25 = 57388, .F26 = 57389, .F27 = 57390, .F28 = 57391, .F29 = 57392, .F30 = 57393,
	.F31 = 57394, .F32 = 57395, .F33 = 57396, .F34 = 57397, .F35 = 57398,
	.Media_Play = 57428, .Media_Pause = 57429, .Media_Play_Pause = 57430, .Media_Reverse = 57431,
	.Media_Stop = 57432, .Media_Fast_Forward = 57433, .Media_Rewind = 57434,
	.Media_Track_Next = 57435, .Media_Track_Previous = 57436, .Media_Record = 57437,
	.Volume_Down = 57438, .Volume_Up = 57439, .Volume_Mute = 57440,
	.Left_Shift = 57441, .Left_Ctrl = 57442, .Left_Alt = 57443, .Left_Super = 57444,
	.Left_Hyper = 57445, .Left_Meta = 57446, .Right_Shift = 57447, .Right_Ctrl = 57448,
	.Right_Alt = 57449, .Right_Super = 57450, .Right_Hyper = 57451, .Right_Meta = 57452,
	.ISO_Level3_Shift = 57453, .ISO_Level5_Shift = 57454,
}

// _kitty_modifiers: the modifier field, 1 + the bits (Mods has the
// protocol's bit order: shift 1, alt 2, ctrl 4, super 8, hyper 16, meta 32,
// caps_lock 64, num_lock 128).
@(private = "file")
_kitty_modifiers :: proc(mods: Mods) -> int {
	return 1 + int(transmute(u8)mods)
}

// _kitty_key_code: an ASCII codepoint for character keys (lowercase,
// unshifted) or the protocol's functional code.
@(private = "file")
_kitty_key_code :: proc(ev: Key_Event) -> (code: int, ok: bool) {
	#partial switch ev.key {
	case .Enter:     return 13, true
	case .Tab:       return 9, true
	case .Backspace: return 127, true
	case .Escape:    return 27, true
	case .Char:      return int(ev.char), ev.char >= 0x20 && ev.char <= 0x7E
	}
	code = _KITTY_FUNCTIONAL_CODES[ev.key]
	return code, code != 0
}

// kitty_should_encode reports whether a key must be expressed as a CSI u
// sequence instead of its legacy bytes. It also decides whether a release is
// reported at all: legacy bytes have no event field. Lock modifiers never
// decide it (encode_key passes ev without them).
kitty_should_encode :: proc(ev: Key_Event, flags: u8) -> bool {
	// Functional keys with an unambiguous legacy encoding must always use it:
	// kitty's own encoder keeps them in the legacy form (CSI 1;mods A,
	// CSI 2;mods ~, SS3 P, …) and consumers such as yazi only parse that form.
	if _kitty_legacy_functional_key(ev.key) do return false
	if flags & KITTY_KBD_ALL_KEYS != 0 do return true
	if flags & KITTY_KBD_DISAMBIGUATE == 0 do return false
	if ev.key == .Escape || _kitty_no_text_key(ev.key) do return true
	if ev.mods == {} do return false

	// Only keys that would otherwise be ambiguous need the enhanced encoding.
	#partial switch ev.key {
	case .Enter, .Tab, .Backspace: return true
	}
	if ev.key == .Char && ev.char == ' ' do return true

	// Under disambiguate mode (flag 1), printable keys with Shift alone produce
	// plain text (e.g. Shift+; -> ':' or Shift+a -> 'A') and are not ambiguous.
	if ev.mods - {.Shift} == {} && key_is_printable(ev) do return false

	_, ok := _kitty_key_code(ev)
	return ok
}

// _kitty_no_text_key: a key that types no text and has no legacy form, so
// disambiguate (flag 1) reports it as CSI code u even unmodified ("all key
// events that do not generate text are represented" as escape codes). Lock
// keys are left to flag 8 with the other modifier keys, as kitty does.
@(private = "file")
_kitty_no_text_key :: proc(key: Key) -> bool {
	#partial switch key {
	case .Print_Screen, .Pause, .Context_Menu, .F13 ..= .Volume_Mute:
		return true
	}
	return false
}

// _kitty_legacy_functional_key reports keys that already have an unambiguous
// legacy escape sequence. They must never be upgraded to CSI u: the enhanced
// form is optional for them and breaks apps that only parse the legacy form.
_kitty_legacy_functional_key :: proc(key: Key) -> bool {
	#partial switch key {
	case .Up, .Down, .Left, .Right, .Home, .End, .Insert, .Delete, .Page_Up, .Page_Down,
	     .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12:
		return true
	}
	return false
}

// _kitty_legacy_form: the CSI number and final byte the protocol keeps for a
// functional key ("CSI 1 letter" or "CSI number ~"). F3 is CSI 13 ~: CSI R
// would read as a cursor position report.
@(private = "file")
_kitty_legacy_form :: proc(key: Key) -> (num: int, final: u8) {
	#partial switch key {
	case .Up:        return 1, 'A'
	case .Down:      return 1, 'B'
	case .Right:     return 1, 'C'
	case .Left:      return 1, 'D'
	case .Home:      return 1, 'H'
	case .End:       return 1, 'F'
	case .F1:        return 1, 'P'
	case .F2:        return 1, 'Q'
	case .F4:        return 1, 'S'
	case .Insert:    return 2, '~'
	case .Delete:    return 3, '~'
	case .Page_Up:   return 5, '~'
	case .Page_Down: return 6, '~'
	case .F3:        return 13, '~'
	case .F5:        return 15, '~'
	case .F6:        return 17, '~'
	case .F7:        return 18, '~'
	case .F8:        return 19, '~'
	case .F9:        return 20, '~'
	case .F10:       return 21, '~'
	case .F11:       return 23, '~'
	case .F12:       return 24, '~'
	}
	return 0, 0
}

// _encode_kitty_legacy: under Kitty flags a functional key keeps its legacy
// form, `CSI number ; mods [: event] final`, carrying the modifiers and, with
// event types (flag 2), repeat and release. ok = false for an unmodified
// press, which stays the plain legacy bytes (CSI A, SS3 P …).
_encode_kitty_legacy :: proc(ev: Key_Event, flags: u8) -> (res: Encoded, ok: bool) {
	num, final := _kitty_legacy_form(ev.key)
	if final == 0 do return {}, false
	mods := _kitty_modifiers(ev.mods)
	text: string
	switch {
	case flags & KITTY_KBD_EVENT_TYPES != 0 && ev.kind != .Press:
		text = fmt.bprintf(res.bytes[:], "\x1b[%d;%d:%d%c", num, mods, int(ev.kind), rune(final))
	case mods > 1:
		text = fmt.bprintf(res.bytes[:], "\x1b[%d;%d%c", num, mods, rune(final))
	case:
		return {}, false
	}
	res.len = len(text)
	return res, true
}

// _encode_kitty renders a keypress as `CSI code ; mods : event u`.
_encode_kitty :: proc(ev: Key_Event, flags: u8) -> (res: Encoded, ok: bool) {
	code, has_code := _kitty_key_code(ev)
	if !has_code do return {}, false

	mods := _kitty_modifiers(ev.mods)
	event := int(ev.kind)
	b := strings.builder_from_bytes(res.bytes[:])
	fmt.sbprintf(&b, "\x1b[%d", code)
	if flags & KITTY_KBD_ALT_KEYS != 0 && ev.key == .Char {
		// Key codes: "the shifted key must be present only if shift is also
		// present"; "If only one alternate key is present, it is the shifted
		// key"; a base layout key alone follows an empty shifted sub-field.
		shifted := key_shifted(ev) if .Shift in ev.mods else 0
		if int(shifted) == code do shifted = 0
		base := ev.base if int(ev.base) != code else 0
		if shifted != 0 do fmt.sbprintf(&b, ":%d", shifted)
		if base != 0 do fmt.sbprintf(&b, "%s:%d", "" if shifted != 0 else ":", base)
	}
	text := key_text(ev) if flags & KITTY_KBD_TEXT != 0 && ev.kind != .Release else 0
	switch {
	case flags & KITTY_KBD_EVENT_TYPES != 0: fmt.sbprintf(&b, ";%d:%d", mods, event)
	case mods > 1:                           fmt.sbprintf(&b, ";%d", mods)
	case text != 0:                          strings.write_byte(&b, ';')
	}
	// Text as code points: "CSI unicode-key-code:alternate-key-codes ;
	// modifiers:event-type ; text-as-codepoints u".
	if text != 0 do fmt.sbprintf(&b, ";%d", text)
	strings.write_byte(&b, 'u')
	res.len = strings.builder_len(b)
	return res, res.len < ENCODED_MAX // a full buffer cut the sequence
}

// key_shifted: the key's shifted character, as the platform gave it, else a
// lowercase letter's uppercase (the same on every Latin layout); 0 unknown.
key_shifted :: proc(ev: Key_Event) -> rune {
	if ev.key != .Char do return 0
	if ev.shifted != 0 do return ev.shifted
	if ev.char >= 'a' && ev.char <= 'z' do return ev.char - ('a' - 'A')
	return 0
}

// key_text: the one code point the key types, 0 for none. The platform's
// text when it gave one; else a character key's own character, a letter in
// uppercase under Shift or Caps Lock (not both), and with Shift any other
// key's shifted character when the platform gave it. A key with Ctrl, Alt,
// Super, Hyper or Meta types nothing (Term reads Option as Alt), and the
// text is never a control code ("The associated text must not contain
// control codes"). A keypad key types the character it stands for.
key_text :: proc(ev: Key_Event) -> rune {
	if ev.mods & {.Ctrl, .Alt, .Super, .Hyper, .Meta} != {} do return 0
	k := keypad_equivalent(ev)
	t := ev.text
	if t == 0 && k.key == .Char {
		c := k.char
		is_letter := c >= 'a' && c <= 'z'
		switch {
		case is_letter && (.Shift in ev.mods) != (.Caps_Lock in ev.mods): t = c - ('a' - 'A')
		case is_letter || .Shift not_in ev.mods:                          t = c
		case:                                                             t = key_shifted(k)
		}
	}
	if t < 0x20 || (t >= 0x7f && t <= 0x9f) || t > 0x10FFFF do return 0
	return t
}
