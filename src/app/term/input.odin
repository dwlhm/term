package term

// SDL keyboard events -> input_encode.Key_Event: the window's half of key
// encoding. The bytes come from core/terminal/input_encode, which the session
// core uses for automation keys too.

import "vendor:sdl3"
import ie "../../../packages/vt/input_encode"

@(private = "file")
_SDL_KEYS := [?]struct {
	sdl: sdl3.Keycode,
	key: ie.Key,
}{
	{sdl3.K_RETURN, .Enter}, {sdl3.K_TAB, .Tab},
	{sdl3.K_BACKSPACE, .Backspace}, {sdl3.K_ESCAPE, .Escape},
	{sdl3.K_INSERT, .Insert}, {sdl3.K_DELETE, .Delete}, {sdl3.K_HOME, .Home}, {sdl3.K_END, .End},
	{sdl3.K_PAGEUP, .Page_Up}, {sdl3.K_PAGEDOWN, .Page_Down},
	{sdl3.K_UP, .Up}, {sdl3.K_DOWN, .Down}, {sdl3.K_LEFT, .Left}, {sdl3.K_RIGHT, .Right},
	{sdl3.K_F1, .F1}, {sdl3.K_F2, .F2}, {sdl3.K_F3, .F3}, {sdl3.K_F4, .F4},
	{sdl3.K_F5, .F5}, {sdl3.K_F6, .F6}, {sdl3.K_F7, .F7}, {sdl3.K_F8, .F8},
	{sdl3.K_F9, .F9}, {sdl3.K_F10, .F10}, {sdl3.K_F11, .F11}, {sdl3.K_F12, .F12},
	{sdl3.K_CAPSLOCK, .Caps_Lock}, {sdl3.K_SCROLLLOCK, .Scroll_Lock},
	{sdl3.K_NUMLOCKCLEAR, .Num_Lock}, {sdl3.K_PRINTSCREEN, .Print_Screen},
	{sdl3.K_PAUSE, .Pause}, {sdl3.K_APPLICATION, .Context_Menu},
	// The keypad: its keys keep their identity, so DECKPAM and the Kitty
	// protocol can tell them from the main keys (numeric mode sends the same).
	{sdl3.K_KP_0, .KP_0}, {sdl3.K_KP_1, .KP_1}, {sdl3.K_KP_2, .KP_2}, {sdl3.K_KP_3, .KP_3}, {sdl3.K_KP_4, .KP_4},
	{sdl3.K_KP_5, .KP_5}, {sdl3.K_KP_6, .KP_6}, {sdl3.K_KP_7, .KP_7}, {sdl3.K_KP_8, .KP_8}, {sdl3.K_KP_9, .KP_9},
	{sdl3.K_KP_PERIOD, .KP_Decimal}, {sdl3.K_KP_DIVIDE, .KP_Divide}, {sdl3.K_KP_MULTIPLY, .KP_Multiply},
	{sdl3.K_KP_MINUS, .KP_Subtract}, {sdl3.K_KP_PLUS, .KP_Add}, {sdl3.K_KP_ENTER, .KP_Enter},
	{sdl3.K_KP_EQUALS, .KP_Equal}, {sdl3.K_KP_COMMA, .KP_Separator},
	// Keys only the Kitty protocol encodes. SDL has no F25–F35 nor a media
	// "reverse" key; macOS keeps the media keys of Apple keyboards to itself.
	{sdl3.K_F13, .F13}, {sdl3.K_F14, .F14}, {sdl3.K_F15, .F15}, {sdl3.K_F16, .F16},
	{sdl3.K_F17, .F17}, {sdl3.K_F18, .F18}, {sdl3.K_F19, .F19}, {sdl3.K_F20, .F20},
	{sdl3.K_F21, .F21}, {sdl3.K_F22, .F22}, {sdl3.K_F23, .F23}, {sdl3.K_F24, .F24},
	{sdl3.K_MEDIA_PLAY, .Media_Play}, {sdl3.K_MEDIA_PAUSE, .Media_Pause},
	{sdl3.K_MEDIA_PLAY_PAUSE, .Media_Play_Pause}, {sdl3.K_MEDIA_STOP, .Media_Stop},
	{sdl3.K_MEDIA_FAST_FORWARD, .Media_Fast_Forward}, {sdl3.K_MEDIA_REWIND, .Media_Rewind},
	{sdl3.K_MEDIA_NEXT_TRACK, .Media_Track_Next}, {sdl3.K_MEDIA_PREVIOUS_TRACK, .Media_Track_Previous},
	{sdl3.K_MEDIA_RECORD, .Media_Record}, {sdl3.K_VOLUMEDOWN, .Volume_Down},
	{sdl3.K_VOLUMEUP, .Volume_Up}, {sdl3.K_MUTE, .Volume_Mute},
	// Modifier keys (sent only when the program asked for all keys).
	{sdl3.K_LSHIFT, .Left_Shift}, {sdl3.K_LCTRL, .Left_Ctrl}, {sdl3.K_LALT, .Left_Alt},
	{sdl3.K_LGUI, .Left_Super}, {sdl3.K_LHYPER, .Left_Hyper}, {sdl3.K_LMETA, .Left_Meta},
	{sdl3.K_RSHIFT, .Right_Shift}, {sdl3.K_RCTRL, .Right_Ctrl}, {sdl3.K_RALT, .Right_Alt},
	{sdl3.K_RGUI, .Right_Super}, {sdl3.K_RHYPER, .Right_Hyper}, {sdl3.K_RMETA, .Right_Meta},
	{sdl3.K_MODE, .ISO_Level3_Shift}, {sdl3.K_LEVEL5_SHIFT, .ISO_Level5_Shift},
}

// sdl_key_event maps an SDL key; ok = false for keys term does not encode.
sdl_key_event :: proc(key: sdl3.Keycode, mod: sdl3.Keymod, kind: ie.Key_Event_Kind) -> (ev: ie.Key_Event, ok: bool) {
	ev.kind = kind
	ev.mods = sdl_mods(mod)
	// The lock state rides with keys only (Kitty modifier bits 64/128).
	if mod & sdl3.KMOD_CAPS != sdl3.KMOD_NONE do ev.mods += {.Caps_Lock}
	if mod & sdl3.KMOD_NUM != sdl3.KMOD_NONE do ev.mods += {.Num_Lock}
	// Character keycodes are their unshifted ASCII value (letters lowercase).
	if key >= 0x20 && key <= 0x7E {
		ev.key, ev.char = .Char, rune(key)
		return ev, true
	}
	for entry in _SDL_KEYS {
		if entry.sdl == key {
			ev.key = entry.key
			return ev, true
		}
	}
	return {}, false
}

// sdl_key_layout adds what the keyboard layout says, for the Kitty flags 4
// (shifted key, base layout key) and 16 (text): SDL's event keycode reads a
// non-Latin layout's letters as US ones (SDL_HINT_KEYCODE_OPTIONS
// latin_letters), so the shifted key is taken from the layout only when the
// layout's own key is that keycode; the base layout key is the scancode's
// key on a PC-101 US layout; the text is the layout's character for Shift,
// Caps Lock and AltGr (SDL_GetKeyFromScancode with key_event false), none
// with Ctrl, Alt or Super.
sdl_key_layout :: proc(ev: ^ie.Key_Event, scancode: sdl3.Scancode, mod: sdl3.Keymod) {
	is_text :: proc(k: sdl3.Keycode) -> bool { return k >= 0x20 && k != 0x7F && k < 0x110000 }
	if ev.key == .Char {
		ev.base = sdl_us_key(scancode)
		if sdl3.GetKeyFromScancode(scancode, sdl3.KMOD_NONE, false) == sdl3.Keycode(ev.char) {
			if s := sdl3.GetKeyFromScancode(scancode, sdl3.KMOD_LSHIFT, false); is_text(s) do ev.shifted = rune(s)
		}
	}
	if mod & (sdl3.KMOD_CTRL | sdl3.KMOD_ALT | sdl3.KMOD_GUI) == sdl3.KMOD_NONE {
		layout_mod := mod & (sdl3.KMOD_SHIFT | sdl3.KMOD_CAPS | sdl3.KMOD_MODE | sdl3.KMOD_LEVEL5)
		if t := sdl3.GetKeyFromScancode(scancode, layout_mod, false); is_text(t) do ev.text = rune(t)
	}
}

// sdl_us_key: the character of the key at scancode's place on a PC-101 US
// layout (USB HID usage table, as SDL's scancodes are); 0 for other keys.
sdl_us_key :: proc(scancode: sdl3.Scancode) -> rune {
	#partial switch scancode {
	case .A ..= .Z:  return 'a' + rune(int(scancode) - int(sdl3.Scancode.A))
	case ._1 ..= ._9: return '1' + rune(int(scancode) - int(sdl3.Scancode._1))
	case ._0:         return '0'
	case .SPACE:      return ' '
	case .MINUS:      return '-'
	case .EQUALS:     return '='
	case .LEFTBRACKET:  return '['
	case .RIGHTBRACKET: return ']'
	case .BACKSLASH, .NONUSHASH: return '\\'
	case .SEMICOLON:  return ';'
	case .APOSTROPHE: return '\''
	case .GRAVE:      return '`'
	case .COMMA:      return ','
	case .PERIOD:     return '.'
	case .SLASH:      return '/'
	}
	return 0
}

sdl_mods :: proc(mod: sdl3.Keymod) -> (mods: ie.Mods) {
	if mod & sdl3.KMOD_SHIFT != sdl3.KMOD_NONE do mods += {.Shift}
	if mod & sdl3.KMOD_ALT != sdl3.KMOD_NONE do mods += {.Alt}
	if mod & sdl3.KMOD_CTRL != sdl3.KMOD_NONE do mods += {.Ctrl}
	if mod & sdl3.KMOD_GUI != sdl3.KMOD_NONE do mods += {.Super}
	return mods
}
