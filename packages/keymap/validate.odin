package keymap

// chord_is_printable enforces L5: graphic keys (no bit 30, outside C0 0x00..0x1F
// and DEL 0x7F; space included) with mods that type text on platform.
//   - All platforms: mods subset of {Shift}
//   - Mac:           also mods subset of {Shift, Alt} (Option types characters)
//   - Windows:       also {Ctrl, Alt} with optional Shift (AltGr)
//   - Linux:         no extra rule (AltGr is SDL_KMOD_MODE, outside Mods)
chord_is_printable :: proc "contextless" (c: Chord, platform: Platform) -> bool {
	if !key_is_graphic(c.key) do return false
	if c.mods <= {.Shift} do return true
	switch platform {
	case .Mac:
		if c.mods <= {.Shift, .Alt} do return true
	case .Windows:
		if c.mods >= {.Ctrl, .Alt} && c.mods <= {.Ctrl, .Alt, .Shift} do return true
	case .Linux:
	}
	return false
}

// chord_is_reserved reports whether c is an OS-reserved shortcut on platform
// (only warned on Default and App layers; User layers are never warned).
// Sources:
//   - Mac: Apple HIG Keyboards (system-managed shortcuts)
//   - Windows: Win32 "About Keyboard Accelerators" + Windows UX Guide (Win key)
//   - Linux: GNOME HIG Keyboard reference (Super + legacy reserved shortcuts)
chord_is_reserved :: proc "contextless" (c: Chord, platform: Platform) -> (bool, string) {
	switch platform {
	case .Mac:
		if c.mods == {.Super} {
			switch c.key {
			case K_SPACE, K_TAB, K_GRAVE, K_H, K_M, K_Q:
				return true, "macOS system shortcut"
			}
		}
		if c.mods == {.Shift, .Super} {
			switch c.key {
			case K_TAB, K_GRAVE, K_3, K_4, K_5:
				return true, "macOS system shortcut"
			}
		}
		if c.mods == {.Alt, .Super} {
			switch c.key {
			case K_H, K_ESCAPE:
				return true, "macOS system shortcut"
			}
		}
		if c.mods == {.Ctrl} {
			if c.key == K_SPACE || (u32(c.key) >= u32(K_F1) && u32(c.key) <= u32(K_F7)) {
				return true, "macOS system shortcut"
			}
		}
		if c.mods == {.Ctrl, .Super} && (c.key == K_Q || c.key == K_SPACE) {
			return true, "macOS system shortcut"
		}
		return false, ""

	case .Windows:
		if .Super in c.mods {
			return true, "Windows system accelerator (Windows key)"
		}
		if c.mods == {.Alt} {
			switch c.key {
			case K_ESCAPE, K_F4, K_MINUS, K_PRINTSCREEN, K_SPACE, K_TAB:
				return true, "Windows system accelerator"
			}
		}
		if c.mods == {.Shift, .Alt} && c.key == K_TAB {
			return true, "Windows system accelerator"
		}
		if c.mods == {.Ctrl} && (c.key == K_ESCAPE || c.key == K_F4) {
			return true, "Windows system accelerator"
		}
		if c.mods == {} && (c.key == K_F1 || c.key == K_PRINTSCREEN) {
			return true, "Windows system accelerator"
		}
		return false, ""

	case .Linux:
		if .Super in c.mods {
			return true, "GNOME system shortcut (Super)"
		}
		if c.mods == {.Alt} {
			if c.key == K_TAB || c.key == K_SPACE || (u32(c.key) >= u32(K_F4) && u32(c.key) <= u32(K_F8)) {
				return true, "GNOME system shortcut"
			}
		}
		if c.mods == {.Shift, .Alt} && c.key == K_TAB {
			return true, "GNOME system shortcut"
		}
		if c.mods == {.Ctrl, .Alt} && (c.key == K_TAB || c.key == K_DELETE) {
			return true, "GNOME system shortcut"
		}
		return false, ""
	}
	return false, ""
}

// chord_is_layout_sensitive warns on punctuation characters whose positions
// differ across keyboard layouts (Windows UX Guide: @ $ { } [ ] \ ~ | ^ ' < >).
chord_is_layout_sensitive :: proc "contextless" (c: Chord) -> bool {
	switch c.key {
	case K_AT, K_DOLLAR, K_LEFTBRACE, K_RIGHTBRACE,
	     K_LEFTBRACKET, K_RIGHTBRACKET, K_BACKSLASH,
	     K_TILDE, K_PIPE, K_CARET, K_APOSTROPHE, K_LESS, K_GREATER:
		return true
	}
	return false
}

// chord_is_alt_letter warns on Windows/Linux Alt+<letter> in Default/App layers
// because Alt+<letter> collides with menu access keys.
chord_is_alt_letter :: proc "contextless" (c: Chord, platform: Platform) -> bool {
	if platform == .Mac do return false
	if c.mods != {.Alt} do return false
	return c.key >= K_A && c.key <= K_Z
}
