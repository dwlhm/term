package feature_session_proto

// Key name parsing for session act and CLI send (W3C KeyboardEvent.key with
// Ctrl+, Alt+, Shift+, Super+, Hyper+ modifiers; CapsLock+ and NumLock+ say
// the lock is on): "Enter", "Ctrl+C", "Shift+Tab",
// "ArrowUp", "F5", "F13", "a", "Space", "MediaPlayPause", "AudioVolumeUp";
// keypad keys by KeyboardEvent.code: "Numpad1", "NumpadEnter", "NumpadAdd".
// Parsed into Act_Key.

import "core:strings"
import "core:unicode/utf8"
import ie "../../../packages/vt/input_encode"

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
	{"f13", .F13}, {"f14", .F14}, {"f15", .F15}, {"f16", .F16}, {"f17", .F17}, {"f18", .F18},
	{"f19", .F19}, {"f20", .F20}, {"f21", .F21}, {"f22", .F22}, {"f23", .F23}, {"f24", .F24},
	{"f25", .F25}, {"f26", .F26}, {"f27", .F27}, {"f28", .F28}, {"f29", .F29}, {"f30", .F30},
	{"f31", .F31}, {"f32", .F32}, {"f33", .F33}, {"f34", .F34}, {"f35", .F35},
	{"contextmenu", .Context_Menu}, {"pause", .Pause}, {"printscreen", .Print_Screen},
	{"capslock", .Caps_Lock}, {"numlock", .Num_Lock}, {"scrolllock", .Scroll_Lock},
	// Media keys, by W3C KeyboardEvent.key ("MediaReverse" has none: Kitty's MEDIA_REVERSE).
	{"mediaplay", .Media_Play}, {"mediapause", .Media_Pause}, {"mediaplaypause", .Media_Play_Pause},
	{"mediareverse", .Media_Reverse}, {"mediastop", .Media_Stop}, {"mediafastforward", .Media_Fast_Forward},
	{"mediarewind", .Media_Rewind}, {"mediatracknext", .Media_Track_Next},
	{"mediatrackprevious", .Media_Track_Previous}, {"mediarecord", .Media_Record},
	// Modifier keys, by W3C KeyboardEvent.code ("MetaLeft" is the Super key,
	// as "meta+" is Super; Kitty's own Meta keys have no W3C name).
	{"shiftleft", .Left_Shift}, {"shiftright", .Right_Shift}, {"controlleft", .Left_Ctrl},
	{"controlright", .Right_Ctrl}, {"altleft", .Left_Alt}, {"altright", .Right_Alt},
	{"metaleft", .Left_Super}, {"metaright", .Right_Super}, {"superleft", .Left_Super},
	{"superright", .Right_Super}, {"hyperleft", .Left_Hyper}, {"hyperright", .Right_Hyper},
	{"altgraph", .ISO_Level3_Shift}, {"level5shift", .ISO_Level5_Shift},
	{"audiovolumedown", .Volume_Down}, {"audiovolumeup", .Volume_Up}, {"audiovolumemute", .Volume_Mute},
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
		case "hyper":                mods += {.Hyper}
		case "capslock":             mods += {.Caps_Lock} // the lock is on
		case "numlock":              mods += {.Num_Lock}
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
