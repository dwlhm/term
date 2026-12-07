package feature_session_proto

// Key name parsing for session act and CLI send (W3C KeyboardEvent.key with
// Ctrl+, Alt+, Shift+, Super+ modifiers): "Enter", "Ctrl+C", "Shift+Tab",
// "ArrowUp", "F5", "a", "Space"; keypad keys by KeyboardEvent.code: "Numpad1",
// "NumpadEnter", "NumpadAdd". Parsed into Act_Key.

import "core:strings"
import "core:unicode/utf8"
import ie "../../core/terminal/input_encode"

@(private = "file")
_KEY_NAMES := [?]struct {
	name: string,
	key:  ie.Key,
}{
	{"enter", .Enter}, {"return", .Enter}, {"tab", .Tab}, {"backspace", .Backspace},
	{"escape", .Escape}, {"esc", .Escape}, {"insert", .Insert}, {"delete", .Delete}, {"del", .Delete},
	{"home", .Home}, {"end", .End}, {"pageup", .Page_Up}, {"pagedown", .Page_Down},
	{"arrowup", .Up}, {"up", .Up}, {"arrowdown", .Down}, {"down", .Down},
	{"arrowleft", .Left}, {"left", .Left}, {"arrowright", .Right}, {"right", .Right},
	{"f1", .F1}, {"f2", .F2}, {"f3", .F3}, {"f4", .F4}, {"f5", .F5}, {"f6", .F6},
	{"f7", .F7}, {"f8", .F8}, {"f9", .F9}, {"f10", .F10}, {"f11", .F11}, {"f12", .F12},
	{"contextmenu", .Context_Menu},
	// The numeric keypad, by W3C KeyboardEvent.code.
	{"numpad0", .KP_0}, {"numpad1", .KP_1}, {"numpad2", .KP_2}, {"numpad3", .KP_3}, {"numpad4", .KP_4},
	{"numpad5", .KP_5}, {"numpad6", .KP_6}, {"numpad7", .KP_7}, {"numpad8", .KP_8}, {"numpad9", .KP_9},
	{"numpaddecimal", .KP_Decimal}, {"numpaddivide", .KP_Divide}, {"numpadmultiply", .KP_Multiply},
	{"numpadsubtract", .KP_Subtract}, {"numpadadd", .KP_Add}, {"numpadenter", .KP_Enter},
	{"numpadequal", .KP_Equal}, {"numpadcomma", .KP_Separator},
}

// parse_key reads one key name; ok = false names an unknown key.
parse_key :: proc(name: string) -> (k: Act_Key, ok: bool) {
	mods: ie.Mods
	rest := name
	for {
		plus := strings.index_byte(rest, '+')
		if plus <= 0 || plus == len(rest) - 1 do break // "+" alone, or "Ctrl++"
		switch strings.to_lower(rest[:plus], context.temp_allocator) {
		case "ctrl", "control":      mods += {.Ctrl}
		case "alt", "option":        mods += {.Alt}
		case "shift":                mods += {.Shift}
		case "super", "cmd", "meta": mods += {.Super}
		case: return {}, false
		}
		rest = rest[plus + 1:]
	}
	k.mods = transmute(u8)mods
	if utf8.rune_count_in_string(rest) == 1 {
		ch, _ := utf8.decode_rune_in_string(rest)
		if ch < 0x20 || ch > 0x7E do return {}, false
		k.key, k.char = u8(ie.Key.Char), u32(ch)
		return k, true
	}
	lower := strings.to_lower(rest, context.temp_allocator)
	if lower == "space" {
		k.key, k.char = u8(ie.Key.Char), ' '
		return k, true
	}
	for n in _KEY_NAMES do if n.name == lower {
		k.key = u8(n.key)
		return k, true
	}
	return {}, false
}
