package terminal_extension

import "core:fmt"
import "core:strings"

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

Osc_Color_Config :: struct {
	responder: Osc_Color_Responder,
	colors:    Dynamic_Colors,
}

// Default colors: foreground light grey/white, background dark slate #14161b.
// Reply bodies: osc_reply wraps them in ESC ] … and the query's terminator.
DEFAULT_OSC_FG_BODY :: "10;rgb:c6c6/d0d0/f0f0"
DEFAULT_OSC_BG_BODY :: "11;rgb:1414/1616/1b1b"
// The cursor the viewer draws: packages/ui theme COLOR_CURSOR_BLOCK (#89b4fa).
DEFAULT_OSC_CURSOR_BODY :: "12;rgb:8989/b4b4/fafa"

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

@(private = "file")
DEFAULT_BODIES := [Dynamic_Color]string{
	.Foreground = DEFAULT_OSC_FG_BODY,
	.Background = DEFAULT_OSC_BG_BODY,
	.Cursor     = DEFAULT_OSC_CURSOR_BODY,
}

// osc_color_handler handles the dynamic colours (ctlseqs "Operating System
// Commands", Ps = 10, 11, 12 and 110, 111, 112): Pt "?" answers the colour in
// the form that sets it, an XParseColor spec sets it, and Ps + 100 resets it
// to the default. A query is answered with the terminator it used. One colour
// per control: the multi-parameter form (OSC 10 ; fg ; bg) is not read.
osc_color_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term: rawptr, terminator: string) -> bool {
	cfg := (^Osc_Color_Config)(user_data)
	if cfg == nil do return false
	which, reset := osc_dynamic_color(osc_id) or_return
	c := &cfg.colors

	if reset {
		c.set -= {which}
		return true
	}

	if strings.has_prefix(payload, "?") {
		if cfg.responder == nil do return false
		body := DEFAULT_BODIES[which]
		body_buf: [32]u8
		if which in c.set {
			v := c.rgb[which]
			body = fmt.bprintf(body_buf[:], "%d;rgb:%02x%02x/%02x%02x/%02x%02x", osc_id, v[0], v[0], v[1], v[1], v[2], v[2])
		}
		buf: [64]u8
		resp := osc_reply(buf[:], body, terminator)
		if resp == nil do return false
		return cfg.responder(term, resp)
	}

	rgb := _parse_color_rgb8(payload) or_return
	c.rgb[which] = rgb
	c.set += {which}
	return true
}
