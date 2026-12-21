package snippet_sdl3_map

import "vendor:sdl3"
import keymap "../../.."

// Map an SDL3 KeyboardEvent to keymap.Key_Event.
// KMOD_MODE (AltGr on Linux), CapsLock, NumLock, and ScrollLock are dropped.
key_event_from_sdl :: proc(e: sdl3.KeyboardEvent) -> keymap.Key_Event {
	m: keymap.Mods
	if e.mod & sdl3.KMOD_SHIFT != sdl3.KMOD_NONE do m += {.Shift}
	if e.mod & sdl3.KMOD_CTRL != sdl3.KMOD_NONE do m += {.Ctrl}
	if e.mod & sdl3.KMOD_ALT != sdl3.KMOD_NONE do m += {.Alt}
	if e.mod & sdl3.KMOD_GUI != sdl3.KMOD_NONE do m += {.Super}
	return {key = keymap.Key(e.key), mods = m, down = e.down, repeat = e.repeat}
}

main :: proc() {
	ev := sdl3.KeyboardEvent{key = sdl3.K_S, mod = sdl3.KMOD_LCTRL, down = true}
	_ = key_event_from_sdl(ev)
}
