package term

// SDL keys must reach input_encode as the keys they are: the byte tables
// themselves are tested in core/terminal/tests/input_encode_key_test.odin.

import "core:strings"
import "core:testing"
import "vendor:sdl3"
import ie "../../../packages/vt/input_encode"

@(private = "file")
_sdl :: proc(key: sdl3.Keycode, mod: sdl3.Keymod, flags: u8 = 0) -> string {
	ev, mapped := sdl_key_event(key, mod, .Press)
	if !mapped do return "<unmapped>"
	res, ok := ie.encode_key(ev, {kitty_flags = flags})
	if !ok do return "<none>"
	return strings.clone(string(res.bytes[:res.len]), context.temp_allocator) // res lives on this stack frame
}

@test
test_sdl_key_mapping :: proc(t: ^testing.T) {
	ev, ok := sdl_key_event(sdl3.K_A, sdl3.KMOD_LSHIFT | sdl3.KMOD_RGUI, .Repeat)
	testing.expect(t, ok)
	testing.expect_value(t, ev.key, ie.Key.Char)
	testing.expect_value(t, ev.char, 'a')
	testing.expect_value(t, ev.mods, ie.Mods{.Shift, .Super})
	testing.expect_value(t, ev.kind, ie.Key_Event_Kind.Repeat)

	ev, ok = sdl_key_event(sdl3.K_SPACE, sdl3.KMOD_NONE, .Press)
	testing.expect(t, ok && ev.key == .Char && ev.char == ' ')
	ev, ok = sdl_key_event(sdl3.K_KP_ENTER, sdl3.KMOD_NONE, .Press)
	testing.expect(t, ok && ev.key == .KP_Enter)
	ev, ok = sdl_key_event(sdl3.K_APPLICATION, sdl3.KMOD_NONE, .Press)
	testing.expect(t, ok && ev.key == .Context_Menu)
	ev, ok = sdl_key_event(sdl3.K_KP_1, sdl3.KMOD_NONE, .Press)
	testing.expect(t, ok && ev.key == .KP_1, "keypad keys keep their identity")
	ev, ok = sdl_key_event(sdl3.K_F24, sdl3.KMOD_NONE, .Press)
	testing.expect(t, ok && ev.key == .F24)
	ev, ok = sdl_key_event(sdl3.K_MEDIA_PLAY_PAUSE, sdl3.KMOD_NONE, .Press)
	testing.expect(t, ok && ev.key == .Media_Play_Pause)
	testing.expect_value(t, _sdl(sdl3.K_F13, sdl3.KMOD_NONE, 1), "\x1b[57376u")
	testing.expect_value(t, _sdl(sdl3.K_MUTE, sdl3.KMOD_NONE, 1), "\x1b[57440u")
	testing.expect_value(t, _sdl(sdl3.K_F13, sdl3.KMOD_NONE), "<none>") // no legacy form: Term sends nothing

	// The lock state rides with keys: Kitty bits 64/128, nothing in legacy forms.
	ev, ok = sdl_key_event(sdl3.K_A, sdl3.KMOD_CAPS | sdl3.KMOD_NUM | sdl3.KMOD_LCTRL, .Press)
	testing.expect(t, ok && ev.mods == {.Ctrl, .Caps_Lock, .Num_Lock})
	testing.expect_value(t, _sdl(sdl3.K_A, sdl3.KMOD_CAPS, 8), "\x1b[97;65u")
	testing.expect_value(t, _sdl(sdl3.K_A, sdl3.KMOD_CAPS | sdl3.KMOD_LCTRL), "\x01")
	testing.expect_value(t, _sdl(sdl3.K_UP, sdl3.KMOD_NUM), "\x1b[A")

	// SDL sets a modifier key's own bit in the press event's mods already.
	testing.expect_value(t, _sdl(sdl3.K_RCTRL, sdl3.KMOD_RCTRL, 8), "\x1b[57448;5u")
	testing.expect_value(t, _sdl(sdl3.K_LSHIFT, sdl3.KMOD_LSHIFT, 1), "<none>")
	testing.expect_value(t, _sdl(sdl3.K_LGUI, sdl3.KMOD_LGUI), "<none>")
}

// The base layout key is the PC-101 US key at the scancode's place.
@test
test_sdl_us_key :: proc(t: ^testing.T) {
	testing.expect_value(t, sdl_us_key(.Q), 'q')
	testing.expect_value(t, sdl_us_key(.Z), 'z')
	testing.expect_value(t, sdl_us_key(._1), '1')
	testing.expect_value(t, sdl_us_key(._0), '0')
	testing.expect_value(t, sdl_us_key(.GRAVE), '`')
	testing.expect_value(t, sdl_us_key(.SLASH), '/')
	testing.expect_value(t, sdl_us_key(.F1), 0)
}

// The keypad in numeric mode types its characters through text input (the
// key itself sends nothing), Enter is CR; DECKPAM makes it send SS3.
@test
test_sdl_keypad_modes :: proc(t: ^testing.T) {
	enc :: proc(key: sdl3.Keycode, modes: ie.Key_Modes) -> string {
		ev, ok := sdl_key_event(key, sdl3.KMOD_NONE, .Press)
		if !ok do return "<unmapped>"
		res, enc_ok := ie.encode_key(ev, modes)
		if !enc_ok do return "<none>"
		return strings.clone(string(res.bytes[:res.len]), context.temp_allocator)
	}
	testing.expect_value(t, enc(sdl3.K_KP_1, {}), "<none>")
	testing.expect_value(t, enc(sdl3.K_KP_ENTER, {}), "\r")
	testing.expect_value(t, enc(sdl3.K_KP_1, {keypad_app = true}), "\x1bOq")
	testing.expect_value(t, enc(sdl3.K_KP_ENTER, {keypad_app = true}), "\x1bOM")
	ev, _ := sdl_key_event(sdl3.K_KP_1, sdl3.KMOD_NONE, .Press)
	testing.expect(t, ie.key_is_printable(ev), "a keypad digit also arrives as text: an encoded one must suppress it")
}

@test
test_sdl_keys_encode_end_to_end :: proc(t: ^testing.T) {
	testing.expect_value(t, _sdl(sdl3.K_BACKSPACE, sdl3.KMOD_GUI), "\x15")
	testing.expect_value(t, _sdl(sdl3.K_LEFT, sdl3.KMOD_GUI), "\x01")
	testing.expect_value(t, _sdl(sdl3.K_C, sdl3.KMOD_GUI), "<none>")
	testing.expect_value(t, _sdl(sdl3.K_BACKSPACE, sdl3.KMOD_ALT), "\x1b\x7f")
	testing.expect_value(t, _sdl(sdl3.K_DELETE, sdl3.KMOD_CTRL), "\x17")
	testing.expect_value(t, _sdl(sdl3.K_LEFTBRACKET, sdl3.KMOD_CTRL), "\x1b")
	testing.expect_value(t, _sdl(sdl3.K_SEMICOLON, sdl3.KMOD_CTRL, ie.KITTY_KBD_DISAMBIGUATE), "\x1b[59;5u")
	testing.expect_value(t, _sdl(sdl3.K_F5, sdl3.KMOD_NONE), "\x1b[15~")
	testing.expect_value(t, _sdl(sdl3.K_A, sdl3.KMOD_NONE), "<none>")
}
