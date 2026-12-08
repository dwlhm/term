package terminal_extension

import "core:fmt"
import "core:strings"
import ui "../../../../packages/ui"

Osc_Color_Responder :: #type proc(term: rawptr, response: []u8) -> bool

// Dynamic_Color: the xterm dynamic colours Term takes (ctlseqs OSC Ps = 10
// text foreground, 11 text background, 12 text cursor; Ps + 100 resets one).
Dynamic_Color     :: enum u8 { Foreground, Background, Cursor }
Dynamic_Color_Set :: bit_set[Dynamic_Color; u8]

// Dynamic_Colors: what programs set. A colour outside `set` is the viewer's
// own (its theme); rgb is meaningful only inside it.
Dynamic_Colors :: struct {
	rgb: [Dynamic_Color][3]u8,
	set: Dynamic_Color_Set,
}

// Palette_Colors: the 256-colour palette entries programs set (OSC 4, reset
// by OSC 104 and RIS). An entry outside `set` is the theme's; rgb is
// meaningful only inside it.
Palette_Colors :: struct {
	rgb: [256][3]u8,
	set: [4]u64, // bit i: entry i is set
}

palette_is_set :: #force_inline proc "contextless" (p: ^Palette_Colors, i: u8) -> bool {
	return p.set[i >> 6] & (u64(1) << (i & 63)) != 0
}

palette_mark :: #force_inline proc "contextless" (p: ^Palette_Colors, i: u8, set: bool) {
	bit := u64(1) << (i & 63)
	if set do p.set[i >> 6] |= bit
	else do p.set[i >> 6] &~= bit
}

Osc_Color_Config :: struct {
	responder: Osc_Color_Responder,
	colors:    Dynamic_Colors,
	palette:   Palette_Colors,
	// theme: the colours the viewer draws where a program set none, which a
	// query of an unset colour answers. terminal_init starts it at
	// ui.TERMINAL_THEME_DEFAULT; the session core gives it the theme of the
	// attach leading the session (terminal_set_theme).
	theme:     ui.Terminal_Theme,
}

// theme_dynamic_color: the theme's colour for one dynamic colour.
theme_dynamic_color :: proc "contextless" (theme: ui.Terminal_Theme, which: Dynamic_Color) -> [3]u8 {
	switch which {
	case .Foreground: return theme.foreground
	case .Background: return theme.background
	case .Cursor:     return theme.cursor
	}
	return {}
}

// osc_color_palette_rgb: palette entry i as drawn, the program's or the theme's.
osc_color_palette_rgb :: proc "contextless" (cfg: ^Osc_Color_Config, i: u8) -> [3]u8 {
	if palette_is_set(&cfg.palette, i) do return cfg.palette.rgb[i]
	return ui.ansi_256_rgb(cfg.theme.palette, i)
}

// osc_color_indexed_rgb maps a kitty graphics indexed-color palette byte (f=8/f=16)
// per https://sw.kovidgoyal.net/kitty/graphics-protocol/ "Indexed color data":
// 0-247: SGR 256-color table; 248: default bg; 249: default fg;
// 250/252: selection bg / cursor (default fg fallback); 251/253: selection fg /
// cursor text (default bg fallback); 254: URL hover; 255: reserved (default fg).
osc_color_indexed_rgb :: proc "contextless" (cfg: ^Osc_Color_Config, idx: u8) -> [3]u8 {
	theme := cfg.theme if cfg != nil else ui.TERMINAL_THEME_DEFAULT
	if idx <= 247 {
		if cfg != nil do return osc_color_palette_rgb(cfg, idx)
		return ui.ansi_256_rgb(theme.palette, idx)
	}
	fg := cfg.colors.rgb[.Foreground] if (cfg != nil && .Foreground in cfg.colors.set) else theme.foreground
	bg := cfg.colors.rgb[.Background] if (cfg != nil && .Background in cfg.colors.set) else theme.background
	cur := cfg.colors.rgb[.Cursor] if (cfg != nil && .Cursor in cfg.colors.set) else theme.cursor
	switch idx {
	case 248: return bg
	case 249: return fg
	case 250: return fg
	case 251: return bg
	case 252: return cur
	case 253: return bg
	case 254: return fg
	case 255: return fg
	}
	return fg
}

_parse_hex_digit :: proc(c: u8) -> (int, bool) {
	switch c {
	case '0'..='9': return int(c - '0'), true
	case 'a'..='f': return int(c - 'a' + 10), true
	case 'A'..='F': return int(c - 'A' + 10), true
	}
	return 0, false
}

// _parse_hex_u16 reads 1–4 hex digits (case insignificant) as one value.
_parse_hex_u16 :: proc(s: string) -> (v: u16, ok: bool) {
	if len(s) < 1 || len(s) > 4 do return 0, false
	for c in transmute([]u8)s {
		d := _parse_hex_digit(c) or_return
		v = v << 4 | u16(d)
	}
	return v, true
}

// _parse_color_spec reads an XParseColor RGB Device spec (Xlib "Color
// Strings") as 16-bit components:
//   rgb:<r>/<g>/<b>  each 1–4 hex digits, counts may differ, the value scaled
//                    to 16 bits (f → ffff, 8 → 8888, ccc → cccc);
//   #RGB #RRGGBB #RRRGGGBBB #RRRRGGGGBBBB  the most significant bits
//                    ("#3a7" is "#3000a0007000"), no other length.
// Colour names and the device-independent spaces (rgbi:, CIEXYZ:, …) are not read.
_parse_color_spec :: proc(spec: string) -> (rgb: [3]u16, ok: bool) {
	if strings.has_prefix(spec, "#") {
		digits := spec[1:]
		if len(digits) != 3 && len(digits) != 6 && len(digits) != 9 && len(digits) != 12 do return {}, false
		n := len(digits) / 3
		for i in 0..<3 {
			v := _parse_hex_u16(digits[i * n:(i + 1) * n]) or_return
			rgb[i] = v << uint(16 - 4 * n)
		}
		return rgb, true
	}
	if strings.has_prefix(spec, "rgb:") {
		rest := spec[4:]
		for i in 0..<3 {
			comp := rest
			if slash := strings.index_byte(rest, '/'); slash >= 0 {
				comp, rest = rest[:slash], rest[slash + 1:]
			} else if i < 2 {
				return {}, false
			}
			v := _parse_hex_u16(comp) or_return
			full := u32(1) << uint(4 * len(comp)) - 1
			rgb[i] = u16(u32(v) * 0xffff / full)
		}
		return rgb, true
	}
	return {}, false
}

// _parse_color_rgb8: Term keeps 8 bits per component, the high byte of the
// 16-bit value; a query answers that byte repeated (0xf0 → f0f0).
_parse_color_rgb8 :: proc(payload: string) -> (rgb: [3]u8, ok: bool) {
	wide := _parse_color_spec(strings.trim_space(payload)) or_return
	return {u8(wide[0] >> 8), u8(wide[1] >> 8), u8(wide[2] >> 8)}, true
}

// osc_dynamic_color maps an OSC id to the colour it sets or queries (10, 11,
// 12) or resets (110, 111, 112).
osc_dynamic_color :: proc(osc_id: int) -> (which: Dynamic_Color, reset: bool, ok: bool) {
	switch osc_id {
	case 10:  return .Foreground, false, true
	case 11:  return .Background, false, true
	case 12:  return .Cursor, false, true
	case 110: return .Foreground, true, true
	case 111: return .Background, true, true
	case 112: return .Cursor, true, true
	}
	return {}, false, false
}

// osc_color_handler handles the colour controls (ctlseqs "Operating System
// Commands"): the dynamic colours Ps = 10, 11, 12 and their resets 110, 111,
// 112, and the palette, Ps = 4 and its reset 104. Pt "?" answers the colour
// in the form that sets it, with the query's terminator; an XParseColor spec
// sets it; a reset returns it to the theme's. One dynamic colour per control:
// the multi-parameter form (OSC 10 ; fg ; bg) is not read.
osc_color_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term: rawptr, terminator: string) -> bool {
	cfg := (^Osc_Color_Config)(user_data)
	if cfg == nil do return false
	if osc_id == 4 do return _osc_palette_set(cfg, payload, term, terminator)
	if osc_id == 104 do return _osc_palette_reset(cfg, payload)
	which, reset := osc_dynamic_color(osc_id) or_return
	c := &cfg.colors

	if reset {
		c.set -= {which}
		return true
	}

	if strings.has_prefix(payload, "?") {
		v := c.rgb[which] if which in c.set else theme_dynamic_color(cfg.theme, which)
		body_buf: [32]u8
		body := fmt.bprintf(body_buf[:], "%d;rgb:%02x%02x/%02x%02x/%02x%02x", osc_id, v[0], v[0], v[1], v[1], v[2], v[2])
		return _osc_color_reply(cfg, term, body, terminator)
	}

	rgb := _parse_color_rgb8(payload) or_return
	c.rgb[which] = rgb
	c.set += {which}
	return true
}

// osc_color_is_palette: the OSC ids of the palette (4 sets or queries, 104 resets).
osc_color_is_palette :: proc "contextless" (osc_id: int) -> bool {
	return osc_id == 4 || osc_id == 104
}

// osc_color_palette_reset_all forgets every palette entry programs set (OSC
// 104 without parameters; RIS, as xterm's ReallyReset resets the ANSI colours).
osc_color_palette_reset_all :: proc(cfg: ^Osc_Color_Config) {
	if cfg != nil do cfg.palette.set = {}
}

@(private = "file")
_osc_color_reply :: proc(cfg: ^Osc_Color_Config, term: rawptr, body, terminator: string) -> bool {
	if cfg.responder == nil do return false
	buf: [64]u8
	resp := osc_reply(buf[:], body, terminator)
	return resp != nil && cfg.responder(term, resp)
}

// _osc_palette_index reads a palette index: decimal digits only, 0-255.
@(private = "file")
_osc_palette_index :: proc(s: string) -> (index: u8, ok: bool) {
	if len(s) == 0 || len(s) > 3 do return 0, false
	v := 0
	for ch in transmute([]u8)s {
		if ch < '0' || ch > '9' do return 0, false
		v = v * 10 + int(ch - '0')
	}
	if v > 255 do return 0, false
	return u8(v), true
}

// _osc_palette_set: OSC 4 ; c1 ; spec1 ; c2 ; spec2 … (ctlseqs "Ps = 4 ; c ;
// spec ⇒ Change Color Number c to the color specified by spec"): each pair
// sets entry c, or with spec "?" answers OSC 4 ; c ; rgb:… with the query's
// terminator, one reply per entry (xterm ReportAnsiColorRequest). As xterm's
// ChangeAnsiColorRequest, the first pair without a spec, with an index outside
// 0-255 or with a spec that does not parse ends the control.
@(private = "file")
_osc_palette_set :: proc(cfg: ^Osc_Color_Config, payload: string, term: rawptr, terminator: string) -> bool {
	rest := payload
	handled := false
	for len(rest) > 0 {
		semi := strings.index_byte(rest, ';')
		if semi < 0 do break
		index := _osc_palette_index(rest[:semi]) or_break
		spec := rest[semi + 1:]
		rest = ""
		if next := strings.index_byte(spec, ';'); next >= 0 {
			spec, rest = spec[:next], spec[next + 1:]
		}
		if spec == "?" {
			v := osc_color_palette_rgb(cfg, index)
			body_buf: [40]u8
			body := fmt.bprintf(body_buf[:], "4;%d;rgb:%02x%02x/%02x%02x/%02x%02x", index, v[0], v[0], v[1], v[1], v[2], v[2])
			if !_osc_color_reply(cfg, term, body, terminator) do break
		} else {
			rgb := _parse_color_rgb8(spec) or_break
			cfg.palette.rgb[index] = rgb
			palette_mark(&cfg.palette, index, true)
		}
		handled = true
	}
	return handled
}

// _osc_palette_reset: OSC 104 ; c1 ; c2 … resets those entries, OSC 104 alone
// all of them (ctlseqs "Ps = 104 ; c ⇒ Reset Color Number c"). As xterm's
// ResetAnsiColorRequest, an index past 255 is skipped and anything that is
// not a number ends the list.
@(private = "file")
_osc_palette_reset :: proc(cfg: ^Osc_Color_Config, payload: string) -> bool {
	if len(payload) == 0 {
		osc_color_palette_reset_all(cfg)
		return true
	}
	rest := payload
	for len(rest) > 0 {
		item := rest
		rest = ""
		if semi := strings.index_byte(item, ';'); semi >= 0 do item, rest = item[:semi], item[semi + 1:]
		if len(item) == 0 do break
		v := 0
		for ch in transmute([]u8)item {
			if ch < '0' || ch > '9' do return true
			v = min(v * 10 + int(ch - '0'), 1 << 16)
		}
		if v <= 255 do palette_mark(&cfg.palette, u8(v), false)
	}
	return true
}
