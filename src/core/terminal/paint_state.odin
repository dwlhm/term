package core_terminal

import extension "extension"
import parser "parser"

// _paint_state restores everything but the cells, after the cells are written
// (painting needs autowrap on, no margins and ASCII charsets). Order matters:
// DECSTBM and DECOM home the cursor, so the cursor goes last but one; charsets
// come after the last printed glyph.
_paint_state :: proc(t: ^Terminal, out: ^[dynamic]u8, pen: ^Paint_Pen) {
	p := &t.parser
	_paint_tab_stops(t, out)
	_paint_surface_vt(t, &t.grid, p, out, pen)
	if !p.in_alt_screen && p.prompt_state == .Prompt {
		_paint_str(out, "\x1b]133;P\x07")
	}
	_paint_set_pen(t, out, pen, _paint_vt_pen(t, p))
	_paint_input_modes(p, out)
	_paint_cursor_style(p, out)
	_paint_charsets(p, out)
	_paint_dynamic_colors(t, out)
	if p.reverse_video do _paint_dec_mode(out, 5, true)
	if t.title_len > 0 {
		_paint_str(out, "\x1b]2;")
		append(out, ..t.title_buf[:t.title_len])
		_paint_str(out, "\x1b\\")
	}
	if t.icon_len > 0 {
		_paint_str(out, "\x1b]1;")
		append(out, ..t.icon_buf[:t.icon_len])
		_paint_str(out, "\x1b\\")
	}
}

// _paint_dynamic_colors restores the colours a program set with OSC 10/11/12
// and the palette entries it set with OSC 4 (a fresh Terminal has none set,
// so unset ones need nothing).
_paint_dynamic_colors :: proc(t: ^Terminal, out: ^[dynamic]u8) {
	ids := [extension.Dynamic_Color]string{.Foreground = "10", .Background = "11", .Cursor = "12"}
	for which in t.colors.colors.set {
		_paint_str(out, "\x1b]")
		_paint_str(out, ids[which])
		_paint_str(out, ";")
		_paint_rgb(out, t.colors.colors.rgb[which])
		_paint_str(out, "\x1b\\")
	}
	for i in 0 ..< 256 {
		if !extension.palette_is_set(&t.colors.palette, u8(i)) do continue
		_paint_str(out, "\x1b]4;")
		_paint_uint(out, i)
		_paint_str(out, ";")
		_paint_rgb(out, t.colors.palette.rgb[i])
		_paint_str(out, "\x1b\\")
	}
}

@(private = "file")
_paint_rgb :: proc(out: ^[dynamic]u8, rgb: [3]u8) {
	hex := "0123456789abcdef"
	_paint_str(out, "rgb:")
	for v, i in rgb {
		if i > 0 do append(out, '/')
		append(out, hex[v >> 4], hex[v & 15])
	}
}

@(private = "file")
_paint_uint :: proc(out: ^[dynamic]u8, v: int) {
	buf: [8]u8
	n := len(buf)
	for x := v; ; x /= 10 {
		n -= 1
		buf[n] = u8('0' + x % 10)
		if x < 10 do break
	}
	append(out, ..buf[n:])
}

_paint_tab_stops :: proc(t: ^Terminal, out: ^[dynamic]u8) {
	p := &t.parser
	is_default := true
	for stop, i in p.tab_stops {
		if stop != (i % 8 == 0) {
			is_default = false
			break
		}
	}
	if is_default do return
	_paint_str(out, "\x1b[3g")
	for stop, i in p.tab_stops {
		if !stop || i >= t.cols do continue
		_paint_cup(out, 1, i + 1)
		_paint_str(out, "\x1bH")
	}
}

@(rodata)
MOUSE_MODE_NUMBERS := [parser.Mouse_Tracking_Mode]int {
	.None         = 0,
	.X10          = 9,
	.Normal       = 1000,
	.Button_Event = 1002,
	.Any_Event    = 1003,
}

@(rodata)
MOUSE_FORMAT_NUMBERS := [parser.Mouse_Format]int {
	.X10       = 0,
	.Sgr       = 1006,
	.Sgr_Pixel = 1016,
	.Utf8      = 1005,
	.Urxvt     = 1015,
}

// _paint_input_modes restores the modes that change what the viewer sends back.
// The preamble switched all of them off, so only the active ones are written.
_paint_input_modes :: proc(p: ^parser.Parser, out: ^[dynamic]u8) {
	if p.cursor_key_mode do _paint_dec_mode(out, 1, true)
	if p.keypad_app do _paint_str(out, "\x1b=")
	if p.bracketed_paste do _paint_dec_mode(out, 2004, true)
	if p.report_focus do _paint_dec_mode(out, 1004, true)
	if p.alternate_scroll_mode do _paint_dec_mode(out, 1007, true)
	if p.mouse_mode != .None do _paint_dec_mode(out, MOUSE_MODE_NUMBERS[p.mouse_mode], true)
	if p.mouse_format != .X10 do _paint_dec_mode(out, MOUSE_FORMAT_NUMBERS[p.mouse_format], true)
	for i in 0 ..< int(p.kbd_depth) do _paint_csi_int(out, ">", int(p.kbd_flags[i]), "u")
	if p.modify_other_keys != 0 do _paint_csi_int(out, ">4;", int(p.modify_other_keys), "m")
	if p.color_scheme_reports do _paint_dec_mode(out, 2031, true)
}

_paint_cursor_style :: proc(p: ^parser.Parser, out: ^[dynamic]u8) {
	code: int
	switch p.cursor.shape {
	case .Block:     code = 1
	case .Underline: code = 3
	case .Beam:      code = 5
	}
	if !p.cursor.blinking do code += 1
	_paint_csi_int(out, "", code, " q")
	if !p.cursor.visible do _paint_dec_mode(out, 25, false)
}

@(rodata)
CHARSET_SLOT_INTRODUCERS := [4]u8{'(', ')', '*', '+'}

_paint_charsets :: proc(p: ^parser.Parser, out: ^[dynamic]u8) {
	_paint_charset_state(out, p.charsets, p.gl, p.gl_single)
}

// _paint_charset_state designates the non-ASCII sets and shifts GL, assuming
// the receiver holds ASCII everywhere with G0 in GL.
_paint_charset_state :: proc(out: ^[dynamic]u8, charsets: [4]u8, gl, gl_single: u8) {
	for set, slot in charsets {
		if set == parser.CHARSET_ASCII do continue
		append(out, u8(0x1b), CHARSET_SLOT_INTRODUCERS[slot], set)
	}
	switch gl {
	case 1: _paint_str(out, "\x0e")
	case 2: _paint_str(out, "\x1bn")
	case 3: _paint_str(out, "\x1bo")
	}
	switch gl_single {
	case 2: _paint_str(out, "\x1bN")
	case 3: _paint_str(out, "\x1bO")
	}
}
