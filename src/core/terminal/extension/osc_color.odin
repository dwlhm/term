package terminal_extension

import "core:fmt"
import "core:strings"

Osc_Color_Responder :: #type proc(term: rawptr, response: []u8) -> bool
Osc_Color_Callback  :: #type proc(user_data: rawptr, r, g, b: f32)
Osc_Reset_Callback  :: #type proc(user_data: rawptr)

Osc_Color_Config :: struct {
	responder:    Osc_Color_Responder,
	on_bg_change: Osc_Color_Callback,
	on_bg_reset:  Osc_Reset_Callback,
	user_data:    rawptr,
	// bg: the background a program set with OSC 11 (and the session applied),
	// so a query answers what is shown; cleared by OSC 111.
	bg:           [3]u8,
	has_bg:       bool,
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

// _parse_color_payload: Term keeps 8 bits per component, the high byte of
// the 16-bit value; a query answers that byte repeated (0xf0 → f0f0).
_parse_color_payload :: proc(payload: string) -> (r, g, b: f32, ok: bool) {
	rgb := _parse_color_spec(strings.trim_space(payload)) or_return
	return f32(rgb[0] >> 8) / 255.0, f32(rgb[1] >> 8) / 255.0, f32(rgb[2] >> 8) / 255.0, true
}

// osc_color_handler handles OSC 10 (foreground color query), OSC 11 (background color query/set),
// OSC 12 (cursor color query) and the resets OSC 110, 111 and 112.
// The viewer draws no foreground or cursor colour a program sets, so OSC 10/12
// set nothing and answer the default, and OSC 110/112 have nothing to undo.
// A query is answered with the terminator it used (xterm ctlseqs).
osc_color_handler :: proc(user_data: rawptr, osc_id: int, payload: string, term: rawptr, terminator: string) -> bool {
	cfg := (^Osc_Color_Config)(user_data)
	if cfg == nil do return false

	if osc_id == 110 || osc_id == 112 do return true

	if osc_id == 111 {
		cfg.has_bg = false
		if cfg.on_bg_reset != nil {
			cfg.on_bg_reset(cfg.user_data)
			return true
		}
		return false
	}

	// Applications query color using payload "?"
	if strings.has_prefix(payload, "?") {
		if cfg.responder == nil do return false
		body: string
		body_buf: [32]u8
		switch {
		case osc_id == 10:
			body = DEFAULT_OSC_FG_BODY
		case osc_id == 12:
			body = DEFAULT_OSC_CURSOR_BODY
		case osc_id == 11 && cfg.has_bg:
			body = fmt.bprintf(body_buf[:], "11;rgb:%02x%02x/%02x%02x/%02x%02x",
				cfg.bg[0], cfg.bg[0], cfg.bg[1], cfg.bg[1], cfg.bg[2], cfg.bg[2])
		case osc_id == 11:
			body = DEFAULT_OSC_BG_BODY
		case:
			return false
		}
		buf: [64]u8
		resp := osc_reply(buf[:], body, terminator)
		if resp == nil do return false
		return cfg.responder(term, resp)
	}

	// Applications set background color via OSC 11
	if osc_id == 11 && cfg.on_bg_change != nil {
		if r, g, b, ok := _parse_color_payload(payload); ok {
			cfg.bg, cfg.has_bg = {u8(r * 255 + 0.5), u8(g * 255 + 0.5), u8(b * 255 + 0.5)}, true
			cfg.on_bg_change(cfg.user_data, r, g, b)
			return true
		}
	}

	return false
}
