package keymap

// chord_is_printable enforces L5: graphic keys (no bit 30, outside C0 0x00..0x1F
// and DEL 0x7F; space included) with mods that type text on platform.
//   - All platforms: mods subset of {Shift}
//   - Mac:           also mods subset of {Shift, Alt} (Option types characters)
//   - Windows:       also {Ctrl, Alt} with optional Shift (AltGr)
//   - Linux:         no extra rule (AltGr is SDL_KMOD_MODE, outside Mods)
@(private)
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

// chord_is_reserved reports whether c is an OS-reserved system shortcut on
// platform (only warned on Default and App layers; User layers are never warned).
// Every entry below is verified against its original platform specification.
@(private)
chord_is_reserved :: proc "contextless" (c: Chord, platform: Platform) -> (bool, string) {
	switch platform {
	case .Mac:
		// Source: Apple Human Interface Guidelines — Keyboards (June 9, 2025),
		// https://developer.apple.com/tutorials/data/design/human-interface-guidelines/keyboards.json
		// Only system-managed shortcuts (not app menu items such as Hide/Minimize/Quit).
		if c.mods == {.Super} {
			switch c.key {
			case K_SPACE: return true, "macOS system shortcut" // "Command-Space | Show or hide the Spotlight search field."
			case K_TAB:   return true, "macOS system shortcut" // "Command-Tab | Move forward to the next most recently used app in a list of open apps."
			case K_F5:    return true, "macOS system shortcut" // "Command-F5 | Turn VoiceOver on or off."
			case K_GRAVE: return true, "macOS system shortcut" // "Command-Grave accent | Activate the next open window in the frontmost app."
			}
		}
		if c.mods == {.Shift, .Super} {
			switch c.key {
			case K_TAB:   return true, "macOS system shortcut" // "Shift-Command-Tab | Move backward through a list of open apps (sorted by recent use)."
			case K_GRAVE: return true, "macOS system shortcut" // "Shift-Command-Grave accent | Activate the previous open window in the frontmost app."
			case K_3:     return true, "macOS system shortcut" // "Shift-Command-3 | Capture the screen to a file."
			case K_4:     return true, "macOS system shortcut" // "Shift-Command-4 | Capture a selection to a file."
			case K_Q:     return true, "macOS system shortcut" // "Shift-Command-Q | Log out the person currently logged in."
			}
		}
		if c.mods == {.Alt, .Super} {
			switch c.key {
			case K_SPACE:  return true, "macOS system shortcut" // "Option-Command-Space | Show the Spotlight search results window."
			case K_ESCAPE: return true, "macOS system shortcut" // "Option-Command-Esc | Open the Force Quit dialog."
			}
		}
		if c.mods == {.Ctrl} {
			switch c.key {
			case K_SPACE: return true, "macOS system shortcut" // "Control-Space | Toggle between the current and last input source."
			case K_F1:    return true, "macOS system shortcut" // "Control-F1 | Toggle full keyboard access on or off."
			case K_F2:    return true, "macOS system shortcut" // "Control-F2 | Move focus to the menu bar."
			case K_F3:    return true, "macOS system shortcut" // "Control-F3 | Move focus to the Dock."
			case K_F4:    return true, "macOS system shortcut" // "Control-F4 | Move focus to the active (or next) window."
			case K_F5:    return true, "macOS system shortcut" // "Control-F5 | Move focus to the toolbar."
			case K_F6:    return true, "macOS system shortcut" // "Control-F6 | Move focus to the first (or next) panel."
			case K_F7:    return true, "macOS system shortcut" // "Control-F7 | Temporarily override the current keyboard access mode in windows and dialogs."
			}
		}
		if c.mods == {.Ctrl, .Shift} && (c.key == K_F4 || c.key == K_F6) {
			// "Control-Shift-F4 | Move focus to the previously active window."
			// "Control-Shift-F6 | Move focus to the previous panel."
			return true, "macOS system shortcut"
		}
		if c.mods == {.Ctrl, .Alt} && c.key == K_SPACE {
			// "Control-Option-Space | Switch to the next input source in the list."
			return true, "macOS system shortcut"
		}
		if c.mods == {.Ctrl, .Super} && c.key == K_SPACE {
			// "Control-Command-Space | Show the Special Characters window."
			return true, "macOS system shortcut"
		}
		if c.mods == {.Ctrl, .Shift, .Super} && (c.key == K_3 || c.key == K_4) {
			// "Control-Shift-Command-3 | Capture the screen to the Clipboard."
			// "Control-Shift-Command-4 | Capture a selection to the Clipboard."
			return true, "macOS system shortcut"
		}
		if c.mods == {.Alt, .Shift, .Super} && c.key == K_Q {
			// "Option-Shift-Command-Q | Log out the person currently logged in without confirmation."
			return true, "macOS system shortcut"
		}
		return false, ""

	case .Windows:
		// Sources:
		//   1) Win32 "About Keyboard Accelerators" (System-Wide Accelerator Table),
		//      https://learn.microsoft.com/en-us/windows/win32/menurc/about-keyboard-accelerators
		//   2) Windows UX Guide — Keyboard,
		//      https://learn.microsoft.com/en-us/windows/win32/uxguide/inter-keyboard
		if .Super in c.mods {
			// UX Guide: "Don't use the Windows logo modifier key for program shortcut keys. Windows logo key is reserved for Windows use."
			return true, "Windows system accelerator (Windows key)"
		}
		if c.mods == {.Alt} {
			switch c.key {
			case K_ESCAPE:      return true, "Windows system accelerator" // "ALT+ESC | Switches to the next application."
			case K_F4:          return true, "Windows system accelerator" // "ALT+F4 | Closes an application or a window."
			case K_MINUS:       return true, "Windows system accelerator" // "ALT+HYPHEN | Opens the Window menu for a document window."
			case K_PRINTSCREEN: return true, "Windows system accelerator" // "ALT+PRINT SCREEN | Copies an image in the active window onto the clipboard."
			case K_SPACE:       return true, "Windows system accelerator" // "ALT+SPACEBAR | Opens the Window menu for the application's main window."
			case K_TAB:         return true, "Windows system accelerator" // "ALT+TAB | Switches to the next application."
			}
		}
		if c.mods == {.Shift, .Alt} && c.key == K_TAB {
			// "SHIFT+ALT+TAB | Switches to the previous application."
			return true, "Windows system accelerator"
		}
		if c.mods == {.Ctrl} {
			switch c.key {
			case K_ESCAPE: return true, "Windows system accelerator" // "CTRL+ESC | Switches to the Start menu."
			case K_F4:     return true, "Windows system accelerator" // "CTRL+F4 | Closes the active group or document window."
			}
		}
		if c.mods == {} {
			switch c.key {
			case K_F1:          return true, "Windows system accelerator" // "F1 | Starts the application's help file, if one exists."
			case K_PRINTSCREEN: return true, "Windows system accelerator" // UX Guide: "System keys put the system into a mode or perform a system task, such as Print Screen..."
			}
		}
		return false, ""

	case .Linux:
		// Sources:
		//   1) GNOME HIG — Keyboard Guidelines, https://developer.gnome.org/hig/guidelines/keyboard.html
		//   2) GNOME HIG — Keyboard Reference ("Legacy System Reserved Shortcuts"),
		//      https://developer.gnome.org/hig/reference/keyboard.html
		if .Super in c.mods {
			// Guidelines: "GNOME reserves the use of the Super key for use in system shortcuts. Super should therefore not be used by apps."
			return true, "GNOME system shortcut (Super)"
		}
		if c.mods == {.Alt} {
			switch c.key {
			case K_TAB:   return true, "GNOME system shortcut" // "Alt+Tab, Shift+Alt+Tab | Switches to the next/previous window."
			case K_F4:    return true, "GNOME system shortcut" // "Alt+F4 | Close the focused window."
			case K_F5:    return true, "GNOME system shortcut" // "Alt+F5 | Unmaximizes the focused window."
			case K_F6:    return true, "GNOME system shortcut" // "Alt+F6, Shift+Alt+F6 | Switches to the next/previous window of the focused app."
			case K_F7:    return true, "GNOME system shortcut" // "Alt+F7 | Moves the focused window."
			case K_F8:    return true, "GNOME system shortcut" // "Alt+F8 | Resizes the focused window."
			case K_SPACE: return true, "GNOME system shortcut" // "Alt+Space | Opens window menu."
			}
		}
		if c.mods == {.Shift, .Alt} && (c.key == K_TAB || c.key == K_F6) {
			// "Alt+Tab, Shift+Alt+Tab | Switches to the next/previous window."
			// "Alt+F6, Shift+Alt+F6 | Switches to the next/previous window of the focused app."
			return true, "GNOME system shortcut"
		}
		if c.mods == {.Ctrl, .Alt} && (c.key == K_TAB || c.key == K_DELETE) {
			// "Ctrl+Alt+Tab, Shift+Ctrl+Alt+Tab | Switches between system areas"
			// "Ctrl+Alt+Delete | System power off."
			return true, "GNOME system shortcut"
		}
		if c.mods == {.Shift, .Ctrl, .Alt} && c.key == K_TAB {
			// "Ctrl+Alt+Tab, Shift+Ctrl+Alt+Tab | Switches between system areas"
			return true, "GNOME system shortcut"
		}
		return false, ""
	}
	return false, ""
}

// chord_is_layout_sensitive warns on punctuation characters whose positions
// differ across keyboard layouts (Windows UX Guide: @ $ { } [ ] \ ~ | ^ ' < >).
@(private)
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
@(private)
chord_is_alt_letter :: proc "contextless" (c: Chord, platform: Platform) -> bool {
	if platform == .Mac do return false
	if c.mods != {.Alt} do return false
	return c.key >= K_A && c.key <= K_Z
}
