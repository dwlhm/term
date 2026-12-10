package vt_palette

// Palette: the colours a terminal uses where a program set none of its own:
// the default foreground (SGR 39), the default background (SGR 49), the text
// cursor, and the 16 ANSI colours (the 256-colour cube and grey ramp follow
// from xterm's formula, palette_256_rgb). Plain data the engine owns; a
// viewer hands its own to the session core (docs/PROTOCOL.md `V_THEME`), which
// answers OSC 4/10/11/12 queries and mode 2031 with it.

import "core:math"

Palette :: struct {
	foreground: [3]u8,
	background: [3]u8,
	cursor:     [3]u8,
	palette:    [16][3]u8,
}

// ANSI_DEFAULT: Term's 16 ANSI colours, Catppuccin Mocha (index 0 = Base).
ANSI_DEFAULT :: [16][3]u8{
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

// PALETTE_DEFAULT: Term's default, Catppuccin Mocha. The background is Base,
// the foreground Text, the cursor Blue. The chrome's design tokens
// (packages/ui) take it from here.
PALETTE_DEFAULT :: Palette{
	foreground = {205, 214, 244}, // Text (#cdd6f4)
	background = {30, 30, 46},    // Base (#1e1e2e)
	cursor     = {137, 180, 250}, // Blue (#89b4fa)
	palette    = ANSI_DEFAULT,
}

// palette_256_rgb: entry idx of the 256-colour table built on `base` (xterm
// 256colres.h): 0-15 the base colours, 16-231 the 6x6x6 cube (levels 0, 95,
// 135, 175, 215, 255), 232-255 the grey ramp 8, 18, … 238.
palette_256_rgb :: proc "contextless" (base: [16][3]u8, idx: u8) -> [3]u8 {
	level :: proc "contextless" (v: u8) -> u8 { return 0 if v == 0 else v * 40 + 55 }
	if idx < 16 do return base[idx]
	if idx < 232 {
		c := idx - 16
		return {level(c / 36), level((c / 6) % 6), level(c % 6)}
	}
	g := (idx - 232) * 10 + 8
	return {g, g, g}
}

// palette_is_dark: the background is darker than mid grey, CIE L* below 50
// (relative luminance Y below 0.1842, sRGB / WCAG 2.x).
palette_is_dark :: proc(p: Palette) -> bool {
	lin :: proc(v: u8) -> f32 {
		c := f32(v) / 255
		return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)
	}
	bg := p.background
	return 0.2126 * lin(bg[0]) + 0.7152 * lin(bg[1]) + 0.0722 * lin(bg[2]) < 0.1842
}
