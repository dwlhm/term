package terminal_parser

import "core:fmt"
import "core:strconv"
import cell "../cell"
import damage "../damage"
import grid "../grid"

// Sgr_Extended_Color is the resolved result of an ECMA-48 extended colour
// introducer (38/48/58) in either `;` or `:` (ITU T.416) syntax.
Sgr_Extended_Color :: struct {
	has_rgb:     bool,
	rgb:         [3]u8,
	has_palette: bool,
	palette:     u8,
}

// _csi_group_end returns the index one past the last sub-parameter of the
// parameter at i. ECMA-48 5.4.2 / ITU T.416 join a parameter and its
// sub-parameters with ':', so the group runs to the next ';' or the end.
_csi_group_end :: proc(p: ^Parser, i: int) -> int {
	if i >= p.csi_count do return p.csi_count
	j := i
	for j + 1 < p.csi_count && p.csi_sep[j] == ':' do j += 1
	return j + 1
}

// _sgr_read_extended consumes the parameters of an extended colour specifier
// (38/48/58); idx points just past the selector. Three forms:
//   38:5:n, 38:2:[cs:]r:g:b   the selector's own colon group (ITU T.416 8.1.3)
//   38;5:n, 38;2:[cs:]r:g:b   the next parameter's group (xterm accepts)
//   38;5;n, 38;2;r;g;b        plain parameters, no colour space
// A colon group is consumed whole, so the parameter after its ';' is always
// a new attribute, whatever the group holds.
_sgr_read_extended :: proc(p: ^Parser, idx: ^int) -> (color: Sgr_Extended_Color, ok: bool) {
	i := idx^
	if i >= 1 && p.csi_sep[i - 1] == ':' {
		end := _csi_group_end(p, i - 1)
		idx^ = end
		return _sgr_extended_from_group(p.csi_params[i:end])
	}
	if i >= p.csi_count do return {}, false
	if p.csi_sep[i] == ':' {
		end := _csi_group_end(p, i)
		idx^ = end
		return _sgr_extended_from_group(p.csi_params[i:end])
	}

	mode := p.csi_params[i]
	i += 1
	switch mode {
	case 5: // indexed palette entry
		if i >= p.csi_count do return {}, false
		value := p.csi_params[i]
		i += 1
		if value < 0 || value > 255 do return {}, false
		idx^ = i
		return Sgr_Extended_Color{has_palette = true, palette = u8(value)}, true
	case 2: // 24-bit RGB
		if p.csi_count - i < 3 do return {}, false
		idx^ = i + 3
		return _sgr_extended_rgb(p.csi_params[i:i + 3]), true
	}
	return {}, false
}

// _sgr_extended_from_group resolves a colon group `mode:values...`. Direct
// colour tells the optional colour-space id by count, as xterm
// (parse_extended_colors: "3 after 2 (no color space identifier), 4 or more
// after 2 (color space identifier)"), foot and kitty do; T.416 parameters 6
// and above (unused, tolerance) are ignored. Too few values set no colour.
_sgr_extended_from_group :: proc(group: []int) -> (color: Sgr_Extended_Color, ok: bool) {
	if len(group) < 2 do return {}, false
	values := group[1:]
	switch group[0] {
	case 5:
		if values[0] < 0 || values[0] > 255 do return {}, false
		return Sgr_Extended_Color{has_palette = true, palette = u8(values[0])}, true
	case 2:
		if len(values) < 3 do return {}, false
		if len(values) >= 4 do values = values[1:] // skip the colour-space id
		return _sgr_extended_rgb(values[:3]), true
	}
	return {}, false
}

_sgr_extended_rgb :: proc(v: []int) -> Sgr_Extended_Color {
	return Sgr_Extended_Color{has_rgb = true, rgb = [3]u8{u8(clamp(v[0], 0, 255)), u8(clamp(v[1], 0, 255)), u8(clamp(v[2], 0, 255))}}
}

// _sgr_underline_style maps an SGR 4:<n> sub-parameter to a shape. Values
// outside 0..5 (and the bare `4` form) mean a single underline.
_sgr_underline_style :: proc(code: int) -> cell.Underline_Style {
	switch code {
	case 0: return .None
	case 2: return .Double
	case 3: return .Curly
	case 4: return .Dotted
	case 5: return .Dashed
	}
	return .Single
}

// _sgr_sync_underline_flag mirrors the pen's underline shape/colour and
// overline into the cell side storage flag, so plain single/default
// underlines add no side cost.
_sgr_sync_underline_flag :: proc(p: ^Parser) {
	needed := cell.underline_decor_needed(p.cursor.underline_style, p.cursor.direct_color.underline, p.cursor.direct_color.overline)
	if needed {
		p.cursor.active_flags += {.Has_Underline_Decor}
		p.cursor.direct_color.underline_style = p.cursor.underline_style
	} else {
		p.cursor.active_flags -= {.Has_Underline_Decor}
		p.cursor.direct_color.underline_style = .None
	}
}

// _sgr_set_palette_fg sets the pen's palette foreground. SGR 30-37/90-97/38;5
// pick a palette entry (explicit); SGR 39 picks the default, which shares
// index 7 with White and differs only by the flag (cell.Fg_Explicit).
_sgr_set_palette_fg :: proc(p: ^Parser, index: u8, explicit := true) {
	p.cursor.active_fg = index
	p.cursor.active_flags -= {.Fg_Explicit}
	if explicit do p.cursor.active_flags += cell.cell_palette_flag(index, .Fg_Explicit)
}

// _sgr_set_palette_bg: as _sgr_set_palette_fg, for SGR 40-47/100-107/48;5 and 49.
_sgr_set_palette_bg :: proc(p: ^Parser, index: u8, explicit := true) {
	p.cursor.active_bg = index
	p.cursor.active_flags -= {.Bg_Explicit}
	if explicit do p.cursor.active_flags += cell.cell_palette_flag(index, .Bg_Explicit)
}

_sgr_set_underline :: proc(p: ^Parser, style: cell.Underline_Style) {
	p.cursor.underline_style = style
	if style == .None {
		p.cursor.active_style -= {.Underline}
	} else {
		p.cursor.active_style += {.Underline}
	}
	_sgr_sync_underline_flag(p)
}

// _parser_set_key_modifier_options handles XTMODKEYS (CSI > Pp ; Pv m).
// Term models resource Pp = 4, modifyOtherKeys: Pv 0, 1 or 2 sets it; an
// omitted Pv (CSI > 4 m), or no parameters at all (CSI > m), resets it to its
// initial value, off. Other resources (modifyCursorKeys …) and values are
// ignored.
_parser_set_key_modifier_options :: proc(p: ^Parser) {
	if p.csi_count == 0 {
		p.modify_other_keys = 0
		return
	}
	if p.csi_params[0] != 4 do return
	if p.csi_count < 2 {
		p.modify_other_keys = 0
		return
	}
	if v := p.csi_params[1]; v >= 0 && v <= 2 do p.modify_other_keys = u8(v)
}

_parser_emit_cpr :: proc(p: ^Parser, extended: bool) {
	buf: [32]u8
	r_buf: [16]u8
	c_buf: [16]u8

	r := p.cursor.row + 1
	c := p.cursor.col + 1
	if p.origin_mode {
		r = p.cursor.row - p.scroll_top + 1
		c = p.cursor.col - _parser_eff_left(p) + 1
	}

	r_str := strconv.write_int(r_buf[:], i64(r), 10)
	c_str := strconv.write_int(c_buf[:], i64(c), 10)

	idx := 0
	buf[idx] = 0x1b; idx += 1
	buf[idx] = '['; idx += 1
	if extended {
		buf[idx] = '?'; idx += 1
	}
	copy(buf[idx:], r_str); idx += len(r_str)
	buf[idx] = ';'; idx += 1
	copy(buf[idx:], c_str); idx += len(c_str)
	if extended {
		buf[idx] = ';'; idx += 1
		buf[idx] = '1'; idx += 1
	}
	buf[idx] = 'R'; idx += 1
	parser_emit_response(p, buf[:idx])
}

// What the sixel decoder (extension/sixel.odin) can do: a fixed palette of 256
// registers, and images up to KITTY_MAX_PIXELS (16 Mi pixels), so 4096×4096 is
// the largest geometry every limit allows.
SIXEL_COLOR_REGISTERS :: 256
SIXEL_MAX_GEOMETRY    :: 4096

// _parser_xtsmgraphics answers XTSMGRAPHICS, CSI ? Pi ; Pa ; Pv S, with
// CSI ? Pi ; Ps [; Pv] S (xterm ctlseqs; xterm 413 charproc.c
// CASE_GRAPHICS_ATTRIBUTES): Ps 0 success, 1 error in Pi, 2 error in Pa,
// 3 failure, Pv only on success. A request without exactly 3 parameters gets
// no reply, as in xterm. Neither the register count nor the geometry can be
// changed, so setting fails; reset answers the (unchanged) default.
_parser_xtsmgraphics :: proc(p: ^Parser, g: ^grid.Grid) {
	if p.csi_count != 3 do return
	item, action := p.csi_params[0], p.csi_params[1]
	status, v1, v2 := 3, 0, 0
	switch item {
	case 1: // colour registers
		switch action {
		case 1, 2, 4: status, v1 = 0, SIXEL_COLOR_REGISTERS
		case 3:
		case: status = 2
		}
	case 2: // sixel geometry in pixels, width;height
		switch action {
		case 1:
			cw := p.cell_w if p.cell_w > 0 else 10
			ch := p.cell_h if p.cell_h > 0 else 20
			status = 0
			v1 = min(g.col_count * cw, SIXEL_MAX_GEOMETRY)
			v2 = min(g.row_count * ch, SIXEL_MAX_GEOMETRY)
		case 4: status, v1, v2 = 0, SIXEL_MAX_GEOMETRY, SIXEL_MAX_GEOMETRY
		case 2, 3:
		case: status = 2
		}
	case: status = 1 // 3 is ReGIS, which Term does not have
	}
	buf: [48]u8
	resp: string
	switch {
	case status != 0: resp = fmt.bprintf(buf[:], "\x1b[?%d;%dS", item, status)
	case item == 1:   resp = fmt.bprintf(buf[:], "\x1b[?%d;0;%dS", item, v1)
	case:             resp = fmt.bprintf(buf[:], "\x1b[?%d;0;%d;%dS", item, v1, v2)
	}
	parser_emit_response(p, transmute([]u8)resp)
}

// parser_report_text_area sends the in-band resize report (?2048),
// CSI 48 ; height_chars ; width_chars ; height_pix ; width_pix t
// (https://gist.github.com/rockorager/e695fb2924d36b2bcf1fff4a3704bd83):
// pixels are 0 while the cell size is unknown ("If a terminal is not capable
// of reporting pixel sizes, it must report them as 0").
parser_report_text_area :: proc(p: ^Parser, rows, cols: int) {
	buf: [64]u8
	resp := fmt.bprintf(buf[:], "\x1b[48;%d;%d;%d;%dt", rows, cols, rows * max(p.cell_h, 0), cols * max(p.cell_w, 0))
	parser_emit_response(p, transmute([]u8)resp)
}

_parser_handle_dsr :: proc(p: ^Parser) {
	param0_val := p.csi_params[0] if p.csi_count > 0 else 0
	if p.csi_prefix == 0 {
		switch param0_val {
		case 5: // Status report -> \x1b[0n (OK)
			parser_emit_response(p, []u8{0x1b, '[', '0', 'n'})
		case 6: // Cursor position report (CPR) -> \x1b[<row>;<col>R (1-indexed)
			_parser_emit_cpr(p, false)
		}
	} else if p.csi_prefix == '?' {
		switch param0_val {
		case 6: // DECXCPR - Extended Cursor Position Report -> \x1b[?<row>;<col>;1R
			_parser_emit_cpr(p, true)
		case 996: // contour colour palette update notifications: the theme's dark/light
			parser_report_color_scheme(p)
		}
	}
}

// parser_report_color_scheme answers CSI ? 996 n, and is the unsolicited
// report ?2031 asks for: CSI ? 997 ; 1 n for a dark theme, 2 for a light one
// (https://contour-terminal.org/vt-extensions/color-palette-update-notifications/).
parser_report_color_scheme :: proc(p: ^Parser) {
	parser_emit_response(p, transmute([]u8)string("\x1b[?997;2n" if p.color_scheme_light else "\x1b[?997;1n"))
}

_parser_handle_csi :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, cmd: u8) {
	if g == nil do return

	param0 := p.csi_params[0] if p.csi_count > 0 && p.csi_params[0] > 0 else 1

	switch cmd {
	case 'A': // CUU - Cursor Up
		min_row := p.scroll_top if (p.origin_mode || p.cursor.row >= p.scroll_top) else 0
		p.cursor.row = max(min_row, p.cursor.row - param0)
		p.cursor.pending_wrap = false

	case 'B', 'e': // CUD / VPR - Cursor Down / Vertical Position Relative
		max_row := p.scroll_bottom if (p.origin_mode || p.cursor.row <= p.scroll_bottom) else g.row_count - 1
		p.cursor.row = min(max_row, p.cursor.row + param0)
		p.cursor.pending_wrap = false

	case 'C', 'a': // CUF / HPR - Cursor Forward / Horizontal Position Relative
		max_col := _parser_eff_right(p, g) if (p.declrmm && (p.origin_mode || p.cursor.col <= _parser_eff_right(p, g))) else g.col_count - 1
		p.cursor.col = min(max_col, p.cursor.col + param0)
		p.cursor.pending_wrap = false

	case 'D': // CUB - Cursor Back
		min_col := p.scroll_left if (p.declrmm && (p.origin_mode || p.cursor.col >= p.scroll_left)) else 0
		p.cursor.col = max(min_col, p.cursor.col - param0)
		p.cursor.pending_wrap = false

	case 'H', 'f': // CUP - Cursor Position
		r := 1
		c := 1
		if p.csi_count >= 1 && p.csi_params[0] > 0 do r = p.csi_params[0]
		if p.csi_count >= 2 && p.csi_params[1] > 0 do c = p.csi_params[1]
		if p.origin_mode {
			top := p.scroll_top
			bot := p.scroll_bottom
			left := _parser_eff_left(p)
			right := _parser_eff_right(p, g)
			p.cursor.row = clamp(top + r - 1, top, bot)
			p.cursor.col = clamp(left + c - 1, left, right)
		} else {
			p.cursor.row = clamp(r - 1, 0, g.row_count - 1)
			p.cursor.col = clamp(c - 1, 0, g.col_count - 1)
		}
		p.cursor.pending_wrap = false

	case 'I': // CHT - Cursor Forward Tabulation
		max_limit := _parser_eff_right(p, g) + 1
		for _ in 0..<param0 {
			p.cursor.col = _parser_next_tab_stop(p, max_limit, p.cursor.col)
		}
		p.cursor.pending_wrap = false

	case 'Z': // CBT - Cursor Backward Tabulation
		min_col := p.scroll_left if (p.declrmm && (p.origin_mode || p.cursor.col >= p.scroll_left)) else 0
		for _ in 0..<param0 {
			target := min_col
			c := p.cursor.col - 1
			for c >= min_col + 1 {
				if c < len(p.tab_stops) && p.tab_stops[c] {
					target = c
					break
				}
				c -= 1
			}
			p.cursor.col = target
		}
		p.cursor.pending_wrap = false

	case 'G', '`': // CHA / HPA - Cursor Horizontal Absolute (1-indexed)
		c := 1
		if p.csi_count >= 1 && p.csi_params[0] > 0 do c = p.csi_params[0]
		if p.origin_mode {
			left := _parser_eff_left(p)
			right := _parser_eff_right(p, g)
			p.cursor.col = clamp(left + c - 1, left, right)
		} else {
			p.cursor.col = clamp(c - 1, 0, g.col_count - 1)
		}
		p.cursor.pending_wrap = false

	case 'd': // VPA - Line Position Absolute (1-indexed)
		r := 1
		if p.csi_count >= 1 && p.csi_params[0] > 0 do r = p.csi_params[0]
		if p.origin_mode {
			top := p.scroll_top
			bot := p.scroll_bottom
			p.cursor.row = clamp(top + r - 1, top, bot)
		} else {
			p.cursor.row = clamp(r - 1, 0, g.row_count - 1)
		}
		p.cursor.pending_wrap = false

	case 'E': // CNL - Cursor Next Line
		max_row := p.scroll_bottom if (p.origin_mode || p.cursor.row <= p.scroll_bottom) else g.row_count - 1
		p.cursor.row = clamp(p.cursor.row + param0, 0, max_row)
		p.cursor.col = _parser_cr_col(p)
		p.cursor.pending_wrap = false

	case 'F': // CPL - Cursor Previous Line
		min_row := p.scroll_top if (p.origin_mode || p.cursor.row >= p.scroll_top) else 0
		p.cursor.row = clamp(p.cursor.row - param0, min_row, g.row_count - 1)
		p.cursor.col = _parser_cr_col(p)
		p.cursor.pending_wrap = false

	case 'J': // ED - Erase in Display (BCE aware)
		mode := p.csi_params[0] if p.csi_count > 0 else 0
		erase_c, erase_dc := _parser_erase_cell(p)
		switch mode {
		case 0: // Erase below
			grid.grid_clear_line(g, d, p.cursor.row, p.cursor.col, g.col_count, erase_c, erase_dc)
			for r in (p.cursor.row + 1)..<g.row_count {
				grid.grid_clear_line(g, d, r, 0, g.col_count, erase_c, erase_dc)
			}
		case 1: // Erase above
			for r in 0..<p.cursor.row {
				grid.grid_clear_line(g, d, r, 0, g.col_count, erase_c, erase_dc)
			}
			grid.grid_clear_line(g, d, p.cursor.row, 0, p.cursor.col + 1, erase_c, erase_dc)
		case 2: // Erase all
			grid.grid_clear_all(g, d, erase_c, erase_dc)
			if p.on_clear != nil do p.on_clear(p.user_data, CLEAR_SCREEN)
		case 3: // Erase saved lines (xterm): the scrollback only, the screen stays
			grid.grid_clear_history(g)
			if p.on_clear != nil do p.on_clear(p.user_data, CLEAR_HISTORY)
		}

	case 'K': // EL - Erase in Line (BCE aware)
		mode := p.csi_params[0] if p.csi_count > 0 else 0
		erase_c, erase_dc := _parser_erase_cell(p)
		switch mode {
		case 0: // Erase to right
			grid.grid_clear_line(g, d, p.cursor.row, p.cursor.col, g.col_count, erase_c, erase_dc)
		case 1: // Erase to left
			grid.grid_clear_line(g, d, p.cursor.row, 0, p.cursor.col + 1, erase_c, erase_dc)
		case 2: // Erase entire line
			grid.grid_clear_line(g, d, p.cursor.row, 0, g.col_count, erase_c, erase_dc)
		}

	case 'X': // ECH - Erase Character (BCE aware)
		count := min(param0, g.col_count - p.cursor.col)
		if count > 0 {
			_parser_sanitize_wide_boundary(g, d, p.cursor.row, p.cursor.col)
			_parser_sanitize_wide_boundary(g, d, p.cursor.row, p.cursor.col + count)
			erase_c, erase_dc := _parser_erase_cell(p)
			grid.grid_clear_line(g, d, p.cursor.row, p.cursor.col, p.cursor.col + count, erase_c, erase_dc)
		}

	case 'L': // IL - Insert Lines (BCE aware)
		if _parser_in_h_margins(p, g) && p.cursor.row >= p.scroll_top && p.cursor.row <= p.scroll_bottom {
			erase_c, erase_dc := _parser_erase_cell(p)
			_parser_scroll_down(p, g, d, p.cursor.row, p.scroll_bottom, param0, erase_c, erase_dc)
		}

	case 'M': // DL - Delete Lines (BCE aware)
		if _parser_in_h_margins(p, g) && p.cursor.row >= p.scroll_top && p.cursor.row <= p.scroll_bottom {
			erase_c, erase_dc := _parser_erase_cell(p)
			_parser_scroll_up(p, g, d, p.cursor.row, p.scroll_bottom, param0, erase_c, erase_dc)
		}

	case 'S': // SU - Scroll Up; CSI ? … S is XTSMGRAPHICS
		if p.csi_prefix == '?' {
			_parser_xtsmgraphics(p, g)
		} else {
			erase_c, erase_dc := _parser_erase_cell(p)
			_parser_scroll_up(p, g, d, p.scroll_top, p.scroll_bottom, param0, erase_c, erase_dc)
		}

	case 'T': // SD - Scroll Down
		erase_c, erase_dc := _parser_erase_cell(p)
		_parser_scroll_down(p, g, d, p.scroll_top, p.scroll_bottom, param0, erase_c, erase_dc)

	case 'P': // DCH - Delete Characters (BCE aware)
		_parser_dch(p, g, d, param0)

	case '@': // ICH - Insert Characters (BCE aware)
		_parser_ich(p, g, d, param0)

	case 'm': // SGR - Styling & Color Attributes
		// Private-prefixed forms are NOT SGR: `CSI > 4 ; 1 m` is xterm's
		// XTMODKEYS (keyboard options), which clients such as OpenCode emit on
		// startup. Treating its parameters as attributes would leave the whole
		// screen underlined/bold.
		if p.csi_prefix == '>' {
			_parser_set_key_modifier_options(p)
			return
		}
		if p.csi_prefix != 0 do return

		if p.csi_count == 0 {
			p.cursor.active_fg = 7
			p.cursor.active_bg = 0
			p.cursor.active_style = {}
			p.cursor.active_flags = {}
			p.cursor.underline_style = .None
			p.cursor.direct_color = {}
			return
		}

		idx := 0
		for idx < p.csi_count {
			code := p.csi_params[idx]
			idx += 1
			switch code {
			case 0: // Reset
				p.cursor.active_fg = 7
				p.cursor.active_bg = 0
				p.cursor.active_style = {}
				p.cursor.active_flags = {}
				p.cursor.underline_style = .None
				p.cursor.direct_color = {}
			case 1: p.cursor.active_style += {.Bold}
			case 2: p.cursor.active_style += {.Dim}
			case 3: p.cursor.active_style += {.Italic}
			case 7: p.cursor.active_style += {.Invert}
			case 9: p.cursor.active_style += {.Strike}
			case 22: p.cursor.active_style -= {.Bold, .Dim}
			case 23: p.cursor.active_style -= {.Italic}
			case 24: _sgr_set_underline(p, .None)
			case 27: p.cursor.active_style -= {.Invert}
			case 29: p.cursor.active_style -= {.Strike}
			case 30..=37: // Standard FG (0..7)
				_sgr_set_palette_fg(p, u8(code - 30))
				p.cursor.direct_color.has_fg = false
				if !p.cursor.direct_color.has_bg {
					p.cursor.active_flags -= {.Has_Direct_Color}
				}
			case 39: // Default FG
				_sgr_set_palette_fg(p, 7, explicit = false)
				p.cursor.direct_color.has_fg = false
				if !p.cursor.direct_color.has_bg {
					p.cursor.active_flags -= {.Has_Direct_Color}
				}
			case 40..=47: // Standard BG (0..7)
				_sgr_set_palette_bg(p, u8(code - 40))
				p.cursor.direct_color.has_bg = false
				if !p.cursor.direct_color.has_fg {
					p.cursor.active_flags -= {.Has_Direct_Color}
				}
			case 49: // Default BG
				_sgr_set_palette_bg(p, 0, explicit = false)
				p.cursor.direct_color.has_bg = false
				if !p.cursor.direct_color.has_fg {
					p.cursor.active_flags -= {.Has_Direct_Color}
				}
			case 90..=97: // Bright FG (8..15)
				_sgr_set_palette_fg(p, u8(code - 90 + 8))
				p.cursor.direct_color.has_fg = false
				if !p.cursor.direct_color.has_bg {
					p.cursor.active_flags -= {.Has_Direct_Color}
				}
			case 100..=107: // Bright BG (8..15)
				_sgr_set_palette_bg(p, u8(code - 100 + 8))
				p.cursor.direct_color.has_bg = false
				if !p.cursor.direct_color.has_fg {
					p.cursor.active_flags -= {.Has_Direct_Color}
				}
			case 38: // Extended FG (256 colour or TrueColor), ';' or ':' syntax
				if color, ok := _sgr_read_extended(p, &idx); ok {
					p.cursor.direct_color.has_fg = false
					p.cursor.active_flags -= {.Has_Direct_Color}
					if color.has_rgb {
						p.cursor.direct_color.fg = color.rgb
						p.cursor.direct_color.has_fg = true
						p.cursor.active_flags -= {.Fg_Explicit} // the index under a direct colour is stale
						p.cursor.active_flags += {.Has_Direct_Color}
					} else if color.has_palette {
						_sgr_set_palette_fg(p, color.palette)
					}
					if !p.cursor.direct_color.has_bg do p.cursor.active_flags -= {.Has_Direct_Color}
					if p.cursor.direct_color.has_fg || p.cursor.direct_color.has_bg {
						p.cursor.active_flags += {.Has_Direct_Color}
					}
				}
			case 48: // Extended BG
				if color, ok := _sgr_read_extended(p, &idx); ok {
					p.cursor.direct_color.has_bg = false
					if color.has_rgb {
						p.cursor.direct_color.bg = color.rgb
						p.cursor.direct_color.has_bg = true
						p.cursor.active_flags -= {.Bg_Explicit}
					} else if color.has_palette {
						_sgr_set_palette_bg(p, color.palette)
					}
					if !p.cursor.direct_color.has_fg do p.cursor.active_flags -= {.Has_Direct_Color}
					if p.cursor.direct_color.has_fg || p.cursor.direct_color.has_bg {
						p.cursor.active_flags += {.Has_Direct_Color}
					}
				}
			case 58: // Underline colour: RGB (`58:2::r:g:b`) or 256 colour (`58;5;n`)
				if color, ok := _sgr_read_extended(p, &idx); ok {
					if color.has_rgb {
						p.cursor.direct_color.underline = {mode = .Rgb, rgb = color.rgb}
					} else if color.has_palette {
						p.cursor.direct_color.underline = {mode = .Palette, index = color.palette}
					}
					_sgr_sync_underline_flag(p)
				}
			case 59: // Default underline colour
				p.cursor.direct_color.underline = {}
				_sgr_sync_underline_flag(p)
			case 4: // Underline, optionally with a colon sub-parameter (4:0..4:5)
				if idx >= 1 && p.csi_sep[idx - 1] == ':' {
					style := p.csi_params[idx] if idx < p.csi_count else 1
					idx += 1
					_sgr_set_underline(p, _sgr_underline_style(style))
				} else {
					_sgr_set_underline(p, .Single)
				}
			case 5: // Blink (slow)
				p.cursor.active_style += {.Blink}
			case 6: // Rapid blink, folded into the same flag
				p.cursor.active_style += {.Blink}
			case 8: // Conceal
				p.cursor.active_style += {.Hidden}
			case 21: // Double underline
				_sgr_set_underline(p, .Double)
			case 25: // No blink
				p.cursor.active_style -= {.Blink}
			case 28: // Reveal
				p.cursor.active_style -= {.Hidden}
			case 53, 55: // Overline set/reset (ECMA-48 8.3.117), kept beside the cell
				p.cursor.direct_color.overline = code == 53
				_sgr_sync_underline_flag(p)
			}
			// ECMA-48 5.4.2 b)/c): ':' joins the parts of ONE parameter
			// sub-string, ';' starts the next. Whatever of the current
			// sub-string the code did not read (`1:2`, `31:1`, the `:5` in
			// `38;2;r;g;b:5`, `4:3:7`) is a sub-parameter it does not define:
			// skip it, so the next code is the one after ';'.
			if idx < p.csi_count && p.csi_sep[idx - 1] == ':' {
				idx = _csi_group_end(p, idx - 1)
			}
		}

	case 'b': // REP - Repeat the preceding graphic character
		if p.last_print > 0 {
			for _ in 0..<param0 do _parser_put_char(p, g, d, p.last_print)
		}

	case 'g': // TBC - Tab Clear
		mode := p.csi_params[0] if p.csi_count > 0 else 0
		switch mode {
		case 0: // clear the stop at the cursor
			if p.cursor.col >= 0 && p.cursor.col < len(p.tab_stops) {
				p.tab_stops[p.cursor.col] = false
			}
		case 3: // clear every stop
			for i in 0..<len(p.tab_stops) do p.tab_stops[i] = false
		}

	case 'p': // DECRQM / DECSTR, distinguished by the prefix and intermediate
		if p.csi_intermediate == '!' {
			_parser_soft_reset(p, g)
		} else if p.csi_intermediate == '$' {
			_parser_report_mode(p, p.csi_params[0] if p.csi_count > 0 else 0)
		}

	case 'r': // DECSTBM - Set Top and Bottom Margins
		t := 1
		b := g.row_count
		if p.csi_count >= 1 && p.csi_params[0] > 0 do t = p.csi_params[0]
		if p.csi_count >= 2 && p.csi_params[1] > 0 do b = p.csi_params[1]
		if t < b && b <= g.row_count {
			p.scroll_top = t - 1
			p.scroll_bottom = b - 1
			p.cursor.row = p.scroll_top if p.origin_mode else 0
			p.cursor.col = _parser_eff_left(p) if p.origin_mode else 0
			p.cursor.pending_wrap = false
		}

	case 's': // DECSLRM (when DECLRMM ?69 is set) or SCOSC - Save Cursor Position
		if p.csi_prefix == 0 && p.csi_intermediate == 0 {
			if p.declrmm {
				_parser_handle_decslrm(p, g)
			} else if p.csi_count == 0 {
				_parser_save_cursor(p)
			}
		}

	case 'u': // KitKat keyboard protocol (prefixed) or SCORC - Restore Cursor
		switch p.csi_prefix {
		case '>': // push flags onto the stack
			flags := p.csi_params[0] if p.csi_count > 0 else 0
			parser_kitty_keyboard_push(p, u8(clamp(flags, 0, 255)))
		case '<': // pop n entries
			count := p.csi_params[0] if p.csi_count > 0 else 1
			parser_kitty_keyboard_pop(p, max(1, count))
		case '=': // set flags with mode 1=set, 2=or, 3=and-not
			flags := p.csi_params[0] if p.csi_count > 0 else 0
			mode := p.csi_params[1] if p.csi_count > 1 else 1
			parser_kitty_keyboard_set(p, u8(clamp(flags, 0, 255)), mode)
		case '?': // query the current flags
			buf: [16]u8
			resp := fmt.bprintf(buf[:], "\x1b[?%du", parser_kitty_keyboard_flags(p))
			parser_emit_response(p, transmute([]u8)resp)
		case:
			_parser_restore_cursor(p, g)
		}

	case 'h': // SM - Set Mode
		if p.csi_prefix == '?' {
			for idx in 0..<p.csi_count {
				mode := p.csi_params[idx]
				switch mode {
				case 1:
					p.cursor_key_mode = true
				case 5: // DECSCNM: the whole screen changes look, so redraw it all
					if !p.reverse_video do damage.damage_mark_all(d)
					p.reverse_video = true
				case 6:
					p.origin_mode = true
					p.cursor.row = p.scroll_top
					p.cursor.col = _parser_eff_left(p)
					p.cursor.pending_wrap = false
				case 7:
					p.autowrap = true
				case 9:
					p.mouse_mode = .X10
				case 25:
					p.cursor.visible = true
				case 69:
					p.declrmm = true
				case 80:
					p.sixel_display_mode = true
				case 1048: // xterm: save cursor as in DECSC
					_parser_save_cursor(p)
				case 47, 1047, 1049:
					if !p.in_alt_screen {
						if mode == 1049 do _parser_save_cursor(p)
						p.in_alt_screen = true
						parser_kitty_keyboard_screen(p, true)
						p.cursor.pending_wrap = false
						if p.on_alt_screen != nil do p.on_alt_screen(p.user_data, true, mode)
					}
				case 1000:
					p.mouse_mode = .Normal
				case 1002:
					p.mouse_mode = .Button_Event
				case 1003:
					p.mouse_mode = .Any_Event
				case 1004:
					p.report_focus = true
				case 1005:
					p.mouse_format = .Utf8
				case 1006:
					p.mouse_format = .Sgr
				case 1007:
					p.alternate_scroll_mode = true
				case 1015:
					p.mouse_format = .Urxvt
				case 1016:
					p.mouse_format = .Sgr_Pixel
				case 1070:
					p.sixel_shared_colors = false
				case 2004:
					p.bracketed_paste = true
				case 2026:
					p.sync_output = true
				case 2031:
					p.color_scheme_reports = true
				case 2048: // reports at once, also when already set
					p.in_band_resize = true
					parser_report_text_area(p, g.row_count, g.col_count)
				}
			}
		} else if p.csi_prefix == 0 {
			for idx in 0..<p.csi_count do if p.csi_params[idx] == 4 do p.insert_mode = true // IRM
		}

	case 'l': // RM - Reset Mode
		if p.csi_prefix == '?' {
			for idx in 0..<p.csi_count {
				mode := p.csi_params[idx]
				switch mode {
				case 1:
					p.cursor_key_mode = false
				case 5:
					if p.reverse_video do damage.damage_mark_all(d)
					p.reverse_video = false
				case 6:
					p.origin_mode = false
					p.cursor.row = 0
					p.cursor.col = 0
					p.cursor.pending_wrap = false
				case 7:
					p.autowrap = false
				case 9, 1000, 1002, 1003:
					p.mouse_mode = .None
				case 25:
					p.cursor.visible = false
				case 80:
					p.sixel_display_mode = false
				case 69:
					p.declrmm = false
					p.scroll_left = 0
					p.scroll_right = max(0, g.col_count - 1)
				case 47, 1047, 1049:
					if p.in_alt_screen {
						if p.on_alt_screen != nil do p.on_alt_screen(p.user_data, false, mode)
						target_g := p.active_grid if p.active_grid != nil else g
						p.in_alt_screen = false
						parser_kitty_keyboard_screen(p, false)
						p.cursor.pending_wrap = false
						if mode == 1049 do _parser_restore_cursor(p, target_g)
					} else if p.on_alt_screen != nil {
						p.on_alt_screen(p.user_data, false, mode)
					}
				case 1048: // xterm: restore cursor as in DECRC
					_parser_restore_cursor(p, g)
				case 1004:
					p.report_focus = false
				case 1007:
					p.alternate_scroll_mode = false
				// The coordinate modes are exclusive, and a reset only ends
				// its own (xterm charproc.c: "a reset is only effective
				// against the matching mode").
				case 1005, 1006, 1015, 1016:
					if p.mouse_format == mouse_format_of(mode) do p.mouse_format = .X10
				case 1070:
					p.sixel_shared_colors = true
				case 2004:
					p.bracketed_paste = false
				case 2026:
					p.sync_output = false
				case 2031:
					p.color_scheme_reports = false
				case 2048:
					p.in_band_resize = false
				}
			}
		} else if p.csi_prefix == 0 {
			for idx in 0..<p.csi_count do if p.csi_params[idx] == 4 do p.insert_mode = false // IRM
		}

	case 'q': // DECSCUSR or XTVERSION
		if p.csi_prefix == '>' {
			parser_emit_response(p, transmute([]u8)string("\x1bP>|term(" + TERM_VERSION + ")\x1b\\"))
		} else if p.csi_intermediate == ' ' {
			mode := p.csi_params[0] if p.csi_count > 0 else 0
			switch mode {
			case 0, 1:
				p.cursor.shape = .Block
				p.cursor.blinking = true
			case 2:
				p.cursor.shape = .Block
				p.cursor.blinking = false
			case 3:
				p.cursor.shape = .Underline
				p.cursor.blinking = true
			case 4:
				p.cursor.shape = .Underline
				p.cursor.blinking = false
			case 5:
				p.cursor.shape = .Beam
				p.cursor.blinking = true
			case 6:
				p.cursor.shape = .Beam
				p.cursor.blinking = false
			}
		}

	case 'n': // DSR - Device Status Report
		_parser_handle_dsr(p)

	case 'v': // DECCRA - Copy Rectangular Area (intermediate '$')
		if p.csi_prefix == 0 && p.csi_intermediate == '$' {
			_parser_handle_deccra(p, g, d)
		} else if p.on_csi != nil {
			p.on_csi(p.user_data, rune(cmd), p.csi_params[:p.csi_count])
		}

	case 'x': // DECFRA - Fill Rectangular Area (intermediate '$')
		if p.csi_prefix == 0 && p.csi_intermediate == '$' {
			_parser_handle_decfra(p, g, d)
		} else if p.on_csi != nil {
			p.on_csi(p.user_data, rune(cmd), p.csi_params[:p.csi_count])
		}

	case 'z': // DECERA - Erase Rectangular Area (intermediate '$')
		if p.csi_prefix == 0 && p.csi_intermediate == '$' {
			_parser_handle_decera(p, g, d)
		} else if p.on_csi != nil {
			p.on_csi(p.user_data, rune(cmd), p.csi_params[:p.csi_count])
		}

	case '{': // DECSERA - Selective Erase Rectangular Area (intermediate '$')
		if p.csi_prefix == 0 && p.csi_intermediate == '$' {
			_parser_handle_decsera(p, g, d)
		} else if p.on_csi != nil {
			p.on_csi(p.user_data, rune(cmd), p.csi_params[:p.csi_count])
		}

	case 'y': // DECRQCRA - Request Checksum of Rectangular Area (intermediate '*')
		if p.csi_intermediate == '*' {
			_parser_report_checksum(p, g)
		} else if p.on_csi != nil {
			p.on_csi(p.user_data, rune(cmd), p.csi_params[:p.csi_count])
		}

	case 'c': // DA - Device Attributes
		if p.csi_prefix == 0 {
			// Primary DA: VT220 (62) with sixel graphics (4) and ANSI colour (22),
			// so programs that detect sixel through DA1 use it.
			parser_emit_response(p, transmute([]u8)string("\x1b[?62;4;22c"))
		} else if p.csi_prefix == '>' {
			// Secondary DA
			parser_emit_response(p, []u8{0x1b, '[', '>', '0', ';', '1', '0', ';', '1', 'c'})
		}

	case 't': // XTWINOPS - Window and cell pixel manipulation & reports
		if p.csi_prefix == 0 && p.csi_count > 0 {
			buf: [32]u8
			switch p.csi_params[0] {
			case 14: // Query window size in pixels -> \e[4;<height>;<width>t
				cw := p.cell_w if p.cell_w > 0 else 10
				ch := p.cell_h if p.cell_h > 0 else 20
				resp := fmt.bprintf(buf[:], "\x1b[4;%d;%dt", g.row_count * ch, g.col_count * cw)
				parser_emit_response(p, transmute([]u8)resp)
			case 16: // Query cell size in pixels -> \e[6;<height>;<width>t
				cw := p.cell_w if p.cell_w > 0 else 10
				ch := p.cell_h if p.cell_h > 0 else 20
				resp := fmt.bprintf(buf[:], "\x1b[6;%d;%dt", ch, cw)
				parser_emit_response(p, transmute([]u8)resp)
			case 18: // Query window size in characters -> \e[8;<rows>;<cols>t
				resp := fmt.bprintf(buf[:], "\x1b[8;%d;%dt", g.row_count, g.col_count)
				parser_emit_response(p, transmute([]u8)resp)
			}
		}

	case:
		// Dispatch unhandled custom CSI to callback
		if p.on_csi != nil {
			p.on_csi(p.user_data, rune(cmd), p.csi_params[:p.csi_count])
		}
	}
}
