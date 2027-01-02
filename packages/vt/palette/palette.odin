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

// ANSI_DEFAULT: Term's 16 ANSI colours, Flexoki Dark
// (https://github.com/kepano/flexoki).
ANSI_DEFAULT :: [16][3]u8{
	{0x10, 0x0F, 0x0F}, // 0: black
	{0xD1, 0x4D, 0x41}, // 1: red-400
	{0x87, 0x9A, 0x39}, // 2: green-400
	{0xD0, 0xA2, 0x15}, // 3: yellow-400
	{0x43, 0x85, 0xBE}, // 4: blue-400
	{0xCE, 0x5D, 0x97}, // 5: magenta-400
	{0x3A, 0xA9, 0x9F}, // 6: cyan-400
	{0x87, 0x85, 0x80}, // 7: base-500
	{0x6F, 0x6E, 0x69}, // 8: base-600
	{0xD1, 0x4D, 0x41}, // 9: red-400
	{0x87, 0x9A, 0x39}, // 10: green-400
	{0xD0, 0xA2, 0x15}, // 11: yellow-400
	{0x43, 0x85, 0xBE}, // 12: blue-400
	{0xCE, 0x5D, 0x97}, // 13: magenta-400
	{0x3A, 0xA9, 0x9F}, // 14: cyan-400
	{0xCE, 0xCD, 0xC3}, // 15: base-200
}

// PALETTE_DEFAULT: Term's default, Flexoki Dark. src/core/theme
// TERMINAL_THEME_DEFAULT holds the same colours (test_theme_default_matches_engine_palette).
PALETTE_DEFAULT :: Palette{
	foreground = {0xCE, 0xCD, 0xC3}, // base-200
	background = {0x10, 0x0F, 0x0F}, // black
	cursor     = {0xCE, 0xCD, 0xC3}, // base-200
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
