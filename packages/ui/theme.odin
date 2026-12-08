package ui

// Catppuccin Mocha chrome/tab design tokens and text measurement callback.

import "core:math"

RADIUS_SM: f32 : 4.0
RADIUS_MD: f32 : 6.0
RADIUS_LG: f32 : 8.0

// 3-Tier Chrome UI Typography Scale (logical line-box height before DPI scale)
FONT_CHROME_TITLE: f32 : 20.0
FONT_CHROME_BODY:  f32 : 17.0
FONT_CHROME_META:  f32 : 15.0

// Background & Card Colors (Catppuccin Mocha)
COLOR_WINDOW_BG   := [4]f32{0.067, 0.067, 0.106, 1.0} // Crust (#11111b)
COLOR_PANE_BORDER := [4]f32{0.000, 0.000, 0.000, 0.0} // Borderless
COLOR_PANE_FOCUS  := [4]f32{0.537, 0.706, 0.980, 0.0} // Borderless

// Tab Colors (Catppuccin Mocha segmented tabs, zero borders)
COLOR_TAB_INACTIVE_BG     := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_TAB_HOVER_BG        := [4]f32{0.271, 0.278, 0.353, 0.50} // Surface1 (#45475a) hover
COLOR_TAB_ACTIVE_BG       := [4]f32{0.192, 0.196, 0.267, 1.00} // Surface0 (#313244) solid capsule
COLOR_TAB_ACTIVE_LINE     := [4]f32{0.537, 0.706, 0.980, 0.95} // Blue (#89b4fa)
COLOR_TAB_ACTIVE_BORDER   := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_TAB_INACTIVE_BORDER := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_TAB_TEXT_ACTIVE     := [4]f32{0.920, 0.940, 0.990, 1.00} // Text (#cdd6f4)
COLOR_TAB_TEXT_HOVER      := [4]f32{0.804, 0.839, 0.957, 1.00}
COLOR_TAB_TEXT_INACT      := [4]f32{0.680, 0.710, 0.800, 0.88}

// Chrome surface tokens (modals, palettes, pills).
COLOR_CHROME_BACKDROP      := [4]f32{0.000, 0.000, 0.000, 0.35}
COLOR_CHROME_SURFACE       := [4]f32{0.094, 0.094, 0.145, 0.96} // Mantle (#181825)
COLOR_CHROME_RAISED        := [4]f32{0.192, 0.196, 0.267, 1.00} // Surface0 (#313244)
COLOR_CHROME_HOVER         := [4]f32{0.271, 0.278, 0.353, 0.50} // Surface1 (#45475a)
COLOR_CHROME_BORDER        := [4]f32{0.000, 0.000, 0.000, 0.00}
COLOR_CHROME_SHADOW        := [4]f32{0.000, 0.000, 0.000, 0.35}
COLOR_CHROME_TEXT          := [4]f32{0.804, 0.839, 0.957, 1.00} // Text (#cdd6f4)
COLOR_CHROME_TEXT_MUTED    := [4]f32{0.651, 0.678, 0.784, 1.00} // Subtext0 (#a6adc8)
COLOR_CHROME_TEXT_FAINT    := [4]f32{0.424, 0.439, 0.525, 1.00} // Overlay0 (#6c7086)
COLOR_CHROME_ACCENT        := [4]f32{0.537, 0.706, 0.980, 1.00} // Blue (#89b4fa)
COLOR_CHROME_ACCENT_SOFT   := [4]f32{0.537, 0.706, 0.980, 0.16}
COLOR_CHROME_SUCCESS       := [4]f32{0.651, 0.890, 0.631, 1.00} // Green (#a6e3a1)
COLOR_CHROME_WARNING       := [4]f32{0.976, 0.886, 0.686, 1.00} // Yellow (#f9e2af)
COLOR_CHROME_DANGER        := [4]f32{0.953, 0.545, 0.659, 1.00} // Red (#f38ba8)
COLOR_CHROME_KEYCAP_BG     := [4]f32{0.192, 0.196, 0.267, 0.80} // Surface0
COLOR_CHROME_KEYCAP_BORDER := [4]f32{0.000, 0.000, 0.000, 0.00}

// Terminal Cursor, Selection & Hyperlink Tokens (the cursor's colour is terminal_theme.cursor)
CURSOR_BLOCK_ALPHA: f32 : 0.85
COLOR_SELECTION_BG          := [4]f32{0.345, 0.357, 0.439, 0.45} // Surface2
COLOR_HYPERLINK_OPENABLE_BG :: [4]f32{0.141, 0.322, 0.220, 1.0}
COLOR_HYPERLINK_BLOCKED_BG  :: [4]f32{0.380, 0.161, 0.149, 1.0}

// Catppuccin Mocha 16-Color ANSI Palette (single source of truth; index 0 = Base #1e1e2e)
ANSI_PALETTE_RGB :: [16][3]u8{
	{30, 30, 46},    // 0: Base (#1e1e2e)
	{243, 139, 168}, // 1: Red (#f38ba8)
	{166, 227, 161}, // 2: Green (#a6e3a1)
	{249, 226, 175}, // 3: Yellow (#f9e2af)
	{137, 180, 250}, // 4: Blue (#89b4fa)
	{203, 166, 247}, // 5: Magenta / Mauve (#cba6f7)
	{148, 226, 213}, // 6: Cyan / Teal (#94e2d5)
	{186, 194, 222}, // 7: Light Gray / Subtext1 (#bac2de)
	{88, 91, 112},   // 8: Dark Gray / Surface2 (#585b70)
	{243, 139, 168}, // 9: Bright Red (#f38ba8)
	{166, 227, 161}, // 10: Bright Green (#a6e3a1)
	{249, 226, 175}, // 11: Bright Yellow (#f9e2af)
	{137, 180, 250}, // 12: Bright Blue (#89b4fa)
	{203, 166, 247}, // 13: Bright Magenta (#cba6f7)
	{148, 226, 213}, // 14: Bright Cyan (#94e2d5)
	{205, 214, 244}, // 15: Bright White / Text (#cdd6f4)
}

// GROUP_ACCENT_ANSI lists the ANSI_PALETTE_RGB indices a tab group takes its color from:
// Blue, Mauve, Teal, Green, Yellow, Red.
GROUP_ACCENT_ANSI :: [6]int{4, 5, 6, 2, 3, 1}

// Terminal_Theme: the colours the terminal viewport is drawn in where a
// program set none of its own: the default foreground (SGR 39), the default
// background (SGR 49), the text cursor, and the 16 ANSI colours (the 256-colour
// cube and grey ramp follow from xterm's formula, ansi_256_rgb).
//
// One source: the renderer draws terminal_theme, config.theme changes it, and
// the viewer tells the session core (docs/PROTOCOL.md `V_THEME`), which answers
// OSC 4/10/11/12 queries and mode 2031 with it.
Terminal_Theme :: struct {
	foreground: [3]u8,
	background: [3]u8,
	cursor:     [3]u8,
	palette:    [16][3]u8,
}

// TERMINAL_THEME_DEFAULT: Catppuccin Mocha. The background is Base (the L0
// canvas, docs/DESIGN_RULEBOOK.md 2.1), the foreground Text, the cursor Blue.
TERMINAL_THEME_DEFAULT :: Terminal_Theme{
	foreground = {205, 214, 244}, // Text (#cdd6f4)
	background = {30, 30, 46},    // Base (#1e1e2e)
	cursor     = {137, 180, 250}, // Blue (#89b4fa)
	palette    = ANSI_PALETTE_RGB,
}

// terminal_theme: the live terminal colours (config.theme overrides them).
terminal_theme := TERMINAL_THEME_DEFAULT

// rgb_f32: an 8-bit colour as RGBA.
rgb_f32 :: #force_inline proc "contextless" (c: [3]u8, alpha: f32 = 1) -> [4]f32 {
	return {f32(c[0]) / 255, f32(c[1]) / 255, f32(c[2]) / 255, alpha}
}

// ansi_256_rgb: entry idx of the 256-colour table built on `base` (xterm
// 256colres.h): 0-15 the base colours, 16-231 the 6x6x6 cube (levels 0, 95,
// 135, 175, 215, 255), 232-255 the grey ramp 8, 18, … 238.
ansi_256_rgb :: proc "contextless" (base: [16][3]u8, idx: u8) -> [3]u8 {
	level :: proc "contextless" (v: u8) -> u8 { return 0 if v == 0 else v * 40 + 55 }
	if idx < 16 do return base[idx]
	if idx < 232 {
		c := idx - 16
		return {level(c / 36), level((c / 6) % 6), level(c % 6)}
	}
	g := (idx - 232) * 10 + 8
	return {g, g, g}
}

// terminal_theme_is_dark: the theme's background is darker than mid grey,
// CIE L* below 50 (relative luminance Y below 0.1842, sRGB / WCAG 2.x).
terminal_theme_is_dark :: proc(theme: Terminal_Theme) -> bool {
	lin :: proc(v: u8) -> f32 {
		c := f32(v) / 255
		return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
	}
	bg := theme.background
	return 0.2126 * lin(bg[0]) + 0.7152 * lin(bg[1]) + 0.0722 * lin(bg[2]) < 0.1842
}

ansi_palette_default :: proc "contextless" () -> (out: [16][4]f32) {
	raw := ANSI_PALETTE_RGB
	for i in 0..<16 {
		c := raw[i]
		out[i] = {f32(c[0]) / 255.0, f32(c[1]) / 255.0, f32(c[2]) / 255.0, 1.0}
	}
	return out
}

Text_Measure_Proc :: #type proc(ctx: rawptr, text: string, height: f32) -> f32

color_with_alpha :: #force_inline proc "contextless" (c: [4]f32, a: f32) -> [4]f32 {
	return {c[0], c[1], c[2], c[3] * a}
}
