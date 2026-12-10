package terminal_parser

import "core:fmt"
import grid "../grid"

// ISO-2022 character set designation and the DEC Special Graphics (ACS) table.
//
// ncurses/dialog/tmux draw boxes by switching G0 to `ESC ( 0` and emitting ASCII
// letters (`lqqqk` -> "┌───┐"). Ignoring the designator rendered those boxes as
// literal text, so the mapping lives here and is applied only while a graphics
// set is actually mapped onto GL.

// DEC Special Graphics for 0x5F..0x7E (unmapped bytes pass through unchanged).
@(rodata)
DEC_SPECIAL_GRAPHICS := [32]rune{
	0x00A0, // _ blank
	0x25C6, // ` diamond
	0x2592, // a checker board
	0x2409, // b HT
	0x240C, // c FF
	0x240D, // d CR
	0x240A, // e LF
	0x00B0, // f degree
	0x00B1, // g plus/minus
	0x2424, // h NL
	0x240B, // i VT
	0x2518, // j lower right corner
	0x2510, // k upper right corner
	0x250C, // l upper left corner
	0x2514, // m lower left corner
	0x253C, // n crossing lines
	0x23BA, // o horizontal line scan 1
	0x23BB, // p horizontal line scan 3
	0x2500, // q horizontal line scan 5
	0x23BC, // r horizontal line scan 7
	0x23BD, // s horizontal line scan 9
	0x251C, // t left tee
	0x2524, // u right tee
	0x2534, // v bottom tee
	0x252C, // w top tee
	0x2502, // x vertical line
	0x2264, // y less than or equal
	0x2265, // z greater than or equal
	0x03C0, // { pi
	0x2260, // | not equal
	0x00A3, // } pound sterling
	0x00B7, // ~ middle dot
}

// ISO-2022 designator bytes we model. 'B' is US-ASCII, '0' DEC Special
// Graphics, 'A' UK, 'U' Null (swallowed).
CHARSET_ASCII    :: u8('B')
CHARSET_DEC_ACS  :: u8('0')
CHARSET_UK       :: u8('A')
CHARSET_NULL     :: u8('U')

// _charset_map_byte translates a GL byte through the given ISO-2022 designator.
_charset_map_byte :: proc(designator: u8, b: u8) -> (rune, bool) {
	switch designator {
	case CHARSET_DEC_ACS:
		if b >= 0x5F && b <= 0x7E do return DEC_SPECIAL_GRAPHICS[b - 0x5F], true
		return rune(b), false
	case CHARSET_UK:
		if b == 0x23 do return 0x00A3, true // '#' -> pound sterling
		return rune(b), false
	case CHARSET_NULL:
		return 0, true
	}
	return rune(b), false
}

// _parser_map_gl_byte applies the currently mapped G-set (and any one-shot
// SS2/SS3 override) to an ASCII printable byte.
_parser_map_gl_byte :: proc(p: ^Parser, b: u8) -> (rune, bool) {
	if p == nil do return rune(b), false
	slot := int(p.gl)
	one_shot := p.gl_single
	if one_shot > 0 {
		slot = int(one_shot)
		p.gl_single = 0
	}
	if slot < 0 || slot > 3 do return rune(b), false
	return _charset_map_byte(p.charsets[slot], b)
}

// _parser_graphics_active reports whether GL currently needs translation at all.
_parser_graphics_active :: proc(p: ^Parser) -> bool {
	if p == nil do return false
	if p.gl_single > 0 do return true
	return p.charsets[int(p.gl)] != CHARSET_ASCII
}

// _parser_next_tab_stop returns the next programmed tab stop after `from`,
// falling back to the last column when none is set.
_parser_next_tab_stop :: proc(p: ^Parser, cols: int, from: int) -> int {
	if p == nil || cols <= 0 do return 0
	limit := min(cols, len(p.tab_stops))
	for c in (from + 1)..<limit {
		if p.tab_stops[c] do return c
	}
	return cols - 1
}

// _parser_soft_reset implements DECSTR (CSI ! p): return to the power-on state
// without touching the screen buffers, the alternate screen or the cursor
// position (VT510 DECSTR resets only the states its table lists).
_parser_soft_reset :: proc(p: ^Parser, g: ^grid.Grid) {
	if p == nil do return
	if p.on_clear != nil do p.on_clear(p.user_data, CLEAR_SURFACES)
	target_g := p.active_grid if p.active_grid != nil else g
	p.cursor.pending_wrap = false
	p.cursor.visible = true
	p.cursor.shape = .Block
	p.cursor.blinking = true
	p.cursor.active_fg = 7
	p.cursor.active_bg = 0
	p.cursor.active_style = {}
	p.cursor.active_flags = {}
	p.cursor.underline_style = .None
	p.cursor.direct_color = {}
	p.scroll_top = 0
	p.scroll_left = 0
	p.declrmm = false
	if target_g != nil {
		p.scroll_bottom = max(0, target_g.row_count - 1)
		p.scroll_right = max(0, target_g.col_count - 1)
	}
	p.cursor_key_mode = false
	p.keypad_app = false
	p.insert_mode = false
	p.origin_mode = false
	p.autowrap = true
	p.bracketed_paste = false
	p.alternate_scroll_mode = ALTERNATE_SCROLL_DEFAULT
	p.mouse_mode = .None
	p.mouse_format = .X10
	p.report_focus = false
	// VT510 DECSTR: saved cursor state (DECSC) goes to home position.
	p.saved_cursors = {}
}

// parser_saved_cursor is the DECSC slot of the main (alt = false) or the
// alternate screen.
parser_saved_cursor :: proc(p: ^Parser, alt: bool) -> ^Saved_Cursor {
	return &p.saved_cursors[1 if alt else 0]
}

// _parser_save_cursor is DECSC into the active screen's slot (xterm
// CursorSave). ESC 7, SCOSC (CSI s), ?1048 h and ?1049 h all save through it.
_parser_save_cursor :: proc(p: ^Parser) {
	parser_saved_cursor(p, p.in_alt_screen)^ = Saved_Cursor{
		saved           = true,
		row             = p.cursor.row,
		col             = p.cursor.col,
		pending_wrap    = p.cursor.pending_wrap,
		origin_mode     = p.origin_mode,
		fg              = p.cursor.active_fg,
		bg              = p.cursor.active_bg,
		style           = p.cursor.active_style,
		flags           = p.cursor.active_flags,
		underline_style = p.cursor.underline_style,
		direct_color    = p.cursor.direct_color,
		charsets        = p.charsets,
		gl              = p.gl,
		gl_single       = p.gl_single,
	}
}

// _parser_restore_cursor is DECRC from the active screen's slot (xterm
// CursorRestore), or the VT510 power-on state when nothing was saved. The
// position is clamped to g; the last-column flag only survives at the very
// column it was saved in. DECAWM is left alone (xterm DECSC_FLAGS).
_parser_restore_cursor :: proc(p: ^Parser, g: ^grid.Grid) {
	slot := parser_saved_cursor(p, p.in_alt_screen)
	sc := slot^ if slot.saved else SAVED_CURSOR_POWER_ON
	p.cursor.row = clamp(sc.row, 0, g.row_count - 1)
	p.cursor.col = clamp(sc.col, 0, g.col_count - 1)
	p.cursor.pending_wrap = sc.pending_wrap && p.cursor.col == sc.col
	p.origin_mode = sc.origin_mode
	p.cursor.active_fg = sc.fg
	p.cursor.active_bg = sc.bg
	p.cursor.active_style = sc.style
	p.cursor.active_flags = sc.flags
	p.cursor.underline_style = sc.underline_style
	p.cursor.direct_color = sc.direct_color
	p.charsets = sc.charsets
	p.gl = sc.gl
	p.gl_single = sc.gl_single
}

// parser_restore_cursor is DECRC for the owner of the parser (a screen switch
// it finishes itself).
parser_restore_cursor :: proc(p: ^Parser, g: ^grid.Grid) {
	_parser_restore_cursor(p, g)
}

// _parser_report_mode answers DECRQM/DECRQM-ANSI with the current mode state:
// 1 = set, 2 = reset, 3 = permanently set, 4 = permanently reset,
// 0 = not recognised.
_parser_report_mode :: proc(p: ^Parser, mode: int) {
	if p == nil do return
	state := -1
	if p.csi_prefix == '?' {
		switch mode {
		case 1: state = p.cursor_key_mode ? 1 : 2
		case 5: state = p.reverse_video ? 1 : 2
		case 6: state = p.origin_mode ? 1 : 2
		case 7: state = p.autowrap ? 1 : 2
		case 25: state = p.cursor.visible ? 1 : 2
		case 47, 1047, 1049: state = p.in_alt_screen ? 1 : 2
		// 1048 is an action, not a state: like xterm (misc.c do_dec_rqm), it
		// reports set once a cursor has been saved on the active screen.
		case 1048: state = parser_saved_cursor(p, p.in_alt_screen).saved ? 1 : 2
		case 69: state = p.declrmm ? 1 : 2
		case 80: state = p.sixel_display_mode ? 1 : 2
		case 1070: state = p.sixel_shared_colors ? 2 : 1
		case 1000, 1002, 1003:
			enabled := p.mouse_mode != .None
			if mode == 1002 do enabled = p.mouse_mode == .Button_Event
			if mode == 1003 do enabled = p.mouse_mode == .Any_Event
			if mode == 1000 do enabled = p.mouse_mode == .Normal || p.mouse_mode == .X10
			state = enabled ? 1 : 2
		case 1004: state = p.report_focus ? 1 : 2
		case 1005, 1006, 1015, 1016: state = p.mouse_format == mouse_format_of(mode) ? 1 : 2
		case 1007: state = p.alternate_scroll_mode ? 1 : 2
		case 2004: state = p.bracketed_paste ? 1 : 2
		case 2026: state = p.sync_output ? 1 : 2
		case 2031: state = p.color_scheme_reports ? 1 : 2
		case 2048: state = p.in_band_resize ? 1 : 2
		// Grapheme cluster segmentation (terminal-unicode-core): Term always
		// segments by cluster and has no legacy mode, so DECSET/DECRST ?2027
		// change nothing and the mode reports 3, permanently set.
		case 2027: state = 3
		}
	} else {
		switch mode {
		case 4: state = p.insert_mode ? 1 : 2
		case 20: state = 2
		}
	}
	if state < 0 do state = 0

	prefix := p.csi_prefix
	buf: [32]u8
	resp := fmt.bprintf(
		buf[:],
		"\x1b[%s%d;%d$y",
		prefix == '?' ? "?" : "",
		mode,
		state,
	)
	parser_emit_response(p, transmute([]u8)resp)
}

// --- Kitty keyboard protocol flag stack -------------------------------------
//
// Clients progressively enable enhancements with CSI > flags u, then unwind with
// CSI < n u when an application exits, so a nested editor never leaves the shell
// with keyboard flags it never asked for.

// parser_kitty_keyboard_push pushes flags; on a full stack the oldest entry
// is evicted (spec: "If a push request is received and the stack is full, the
// oldest entry from the stack must be evicted").
parser_kitty_keyboard_push :: proc(p: ^Parser, flags: u8) {
	if p == nil do return
	if int(p.kbd_depth) == len(p.kbd_flags) {
		copy(p.kbd_flags[:], p.kbd_flags[1:])
		p.kbd_depth -= 1
	}
	p.kbd_flags[p.kbd_depth] = flags
	p.kbd_depth += 1
}

// parser_kitty_keyboard_screen switches the flag stack with the screen, as
// the spec asks ("Terminals must maintain separate stacks for the main and
// alternate screens"): an editor pushes and pops on the alternate screen
// without touching the shell's flags. The alternate screen's stack starts
// empty each time it is entered; the main screen's waits meanwhile. Call it
// only when the screen actually changes.
parser_kitty_keyboard_screen :: proc(p: ^Parser, alt: bool) {
	if p == nil do return
	if alt {
		p.kbd_main_flags, p.kbd_main_depth = p.kbd_flags, p.kbd_depth
		p.kbd_flags, p.kbd_depth = {}, 0
	} else {
		p.kbd_flags, p.kbd_depth = p.kbd_main_flags, p.kbd_main_depth
		p.kbd_main_flags, p.kbd_main_depth = {}, 0
	}
}

parser_kitty_keyboard_pop :: proc(p: ^Parser, count: int) {
	if p == nil do return
	for _ in 0..<count {
		if p.kbd_depth == 0 do break
		p.kbd_depth -= 1
	}
	if p.kbd_depth == 0 do p.kbd_flags[0] = 0
}

parser_kitty_keyboard_set :: proc(p: ^Parser, flags: u8, mode: int) {
	if p == nil do return
	current := parser_kitty_keyboard_flags(p)
	switch mode {
	case 2: current |= flags
	case 3: current &= ~flags
	case:   current = flags
	}
	if p.kbd_depth == 0 {
		p.kbd_flags[0] = current
		p.kbd_depth = 1
	} else {
		p.kbd_flags[p.kbd_depth - 1] = current
	}
}

parser_kitty_keyboard_flags :: proc(p: ^Parser) -> u8 {
	if p == nil || p.kbd_depth == 0 do return 0
	return p.kbd_flags[p.kbd_depth - 1]
}
