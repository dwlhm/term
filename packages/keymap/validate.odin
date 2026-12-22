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
		//   3) gsettings-desktop-schemas 51.0 (commit 1db238b6a349ea7fae6f1c0713afe04d1bb7ea5c):
		//      schemas/org.gnome.desktop.wm.keybindings.gschema.xml.in
		//   4) mutter 51.2 (commit 4613adac57f34b58e1c9b7637b81767d86940ad0):
		//      data/org.gnome.mutter.gschema.xml.in (all non-empty entries use <Super> or XF86*),
		//      data/org.gnome.mutter.wayland.gschema.xml.in
		//   5) gnome-shell 51.2 (commit c3d48039cc35374cd00f05bdb3b36a17809d59a8):
		//      data/org.gnome.shell.gschema.xml.in
		//
		// Translation rules from GTK / Mutter accelerator syntax:
		//   - <Super>: covered globally by `.Super in c.mods` below (every <Super>* schema default,
		//     including keypad entries <Super>KP_Prior / <Super>KP_Next, is matched here).
		//   - <Primary>: maps to .Ctrl on Linux (mutter 51.2 src/core/meta-accel-parse.c:199-205:
		//     "Primary is treated the same as Control", mods |= CLUTTER_CONTROL_MASK).
		//   - Above_Tab: fake mutter keysym resolved to KEY_GRAVE + 8 (mutter 51.2
		//     src/core/meta-accel-parse.c:295-299, src/core/keybindings.c:384-390); mapped to K_GRAVE.
		//   - XF86* hardware/media keys (XF86Keyboard, XF86Display, XF86RotateWindows,
		//     XF86MonBrightness*): skipped; no keymap.Key constant.
		//   - Empty [] / disabled schema defaults: skipped.
		if .Super in c.mods {
			// Guidelines: "GNOME reserves the use of the Super key for use in system shortcuts. Super should therefore not be used by apps."
			return true, "GNOME system shortcut (Super)"
		}
		for reserved in LINUX_GNOME_RESERVED {
			if c == reserved {
				return true, "GNOME system shortcut"
			}
		}
		return false, ""
	}
	return false, ""
}

// Non-Super GNOME desktop shortcuts intercepted before an app sees the key.
// One entry per line with schema key name and pinned source file:line.
@(private = "file")
LINUX_GNOME_RESERVED := [?]Chord{
	// gsettings-desktop-schemas 51.0 (1db238b6a349) schemas/org.gnome.desktop.wm.keybindings.gschema.xml.in
	{K_LEFT,        {.Ctrl, .Alt}},         // switch-to-workspace-left (<Control><Alt>Left, L55)
	{K_RIGHT,       {.Ctrl, .Alt}},         // switch-to-workspace-right (<Control><Alt>Right, L59)
	{K_UP,          {.Ctrl, .Alt}},         // switch-to-workspace-up (<Control><Alt>Up, L63)
	{K_DOWN,        {.Ctrl, .Alt}},         // switch-to-workspace-down (<Control><Alt>Down, L67)
	{K_GRAVE,       {.Alt}},                // switch-group (<Alt>Above_Tab, L75)
	{K_GRAVE,       {.Shift, .Alt}},        // switch-group-backward (<Shift><Alt>Above_Tab, L79)
	{K_TAB,         {.Alt}},                // switch-applications (<Alt>Tab, L83)
	{K_TAB,         {.Shift, .Alt}},        // switch-applications-backward (<Shift><Alt>Tab, L87)
	{K_TAB,         {.Ctrl, .Alt}},         // switch-panels (<Control><Alt>Tab, L99)
	{K_TAB,         {.Shift, .Ctrl, .Alt}}, // switch-panels-backward (<Shift><Control><Alt>Tab, L103)
	{K_F6,          {.Alt}},                // cycle-group (<Alt>F6, L107)
	{K_F6,          {.Shift, .Alt}},        // cycle-group-backward (<Shift><Alt>F6, L111)
	{K_ESCAPE,      {.Alt}},                // cycle-windows (<Alt>Escape, L115)
	{K_ESCAPE,      {.Shift, .Alt}},        // cycle-windows-backward (<Shift><Alt>Escape, L119)
	{K_ESCAPE,      {.Ctrl, .Alt}},         // cycle-panels (<Control><Alt>Escape, L123)
	{K_ESCAPE,      {.Shift, .Ctrl, .Alt}}, // cycle-panels-backward (<Shift><Control><Alt>Escape, L127)
	{K_F2,          {.Alt}},                // panel-run-dialog (<Alt>F2, L139)
	{K_SPACE,       {.Alt}},                // activate-window-menu (<Alt>space, L147)
	{K_F10,         {.Alt}},                // toggle-maximized (<Alt>F10, L155)
	{K_F5,          {.Alt}},                // unmaximize (<Alt>F5, L167)
	{K_F4,          {.Alt}},                // close (<Alt>F4, L175)
	{K_F7,          {.Alt}},                // begin-move (<Alt>F7, L179)
	{K_F8,          {.Alt}},                // begin-resize (<Alt>F8, L183)
	{K_LEFT,        {.Shift, .Ctrl, .Alt}}, // move-to-workspace-left (<Control><Shift><Alt>Left, L243)
	{K_RIGHT,       {.Shift, .Ctrl, .Alt}}, // move-to-workspace-right (<Control><Shift><Alt>Right, L247)
	{K_UP,          {.Shift, .Ctrl, .Alt}}, // move-to-workspace-up (<Control><Shift><Alt>Up, L251)
	{K_DOWN,        {.Shift, .Ctrl, .Alt}}, // move-to-workspace-down (<Control><Shift><Alt>Down, L255)

	// mutter 51.2 (4613adac57f3) data/org.gnome.mutter.wayland.gschema.xml.in
	{K_F1,          {.Ctrl, .Alt}},         // switch-to-session-1 (<Primary><Alt>F1, L11)
	{K_F2,          {.Ctrl, .Alt}},         // switch-to-session-2 (<Primary><Alt>F2, L15)
	{K_F3,          {.Ctrl, .Alt}},         // switch-to-session-3 (<Primary><Alt>F3, L19)
	{K_F4,          {.Ctrl, .Alt}},         // switch-to-session-4 (<Primary><Alt>F4, L23)
	{K_F5,          {.Ctrl, .Alt}},         // switch-to-session-5 (<Primary><Alt>F5, L27)
	{K_F6,          {.Ctrl, .Alt}},         // switch-to-session-6 (<Primary><Alt>F6, L31)
	{K_F7,          {.Ctrl, .Alt}},         // switch-to-session-7 (<Primary><Alt>F7, L35)
	{K_F8,          {.Ctrl, .Alt}},         // switch-to-session-8 (<Primary><Alt>F8, L39)
	{K_F9,          {.Ctrl, .Alt}},         // switch-to-session-9 (<Primary><Alt>F9, L43)
	{K_F10,         {.Ctrl, .Alt}},         // switch-to-session-10 (<Primary><Alt>F10, L47)
	{K_F11,         {.Ctrl, .Alt}},         // switch-to-session-11 (<Primary><Alt>F11, L51)
	{K_F12,         {.Ctrl, .Alt}},         // switch-to-session-12 (<Primary><Alt>F12, L55)

	// gnome-shell 51.2 (c3d48039cc35) data/org.gnome.shell.gschema.xml.in
	{K_PRINTSCREEN, {}},                    // show-screenshot-ui (Print, L266)
	{K_R,           {.Shift, .Ctrl, .Alt}}, // show-screen-recording-ui (<Ctrl><Shift><Alt>R, L270)
	{K_PRINTSCREEN, {.Alt}},                // screenshot-window (<Alt>Print, L274)
	{K_PRINTSCREEN, {.Shift}},              // screenshot (<Shift>Print, L278)

	// GNOME HIG — Keyboard Reference ("Legacy System Reserved Shortcuts")
	{K_DELETE,      {.Ctrl, .Alt}},         // logout / system power off (Ctrl+Alt+Delete)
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
