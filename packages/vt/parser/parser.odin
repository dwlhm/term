package terminal_parser

import "base:runtime"
import decimal "../../decimal"
import "core:strings"
import cell "../cell"
import damage "../damage"
import grid "../grid"

// parser_emit_response queues one whole reply after the ones before it; one
// that would take the queue past RESPONSE_MAX_BYTES is dropped whole and
// counted (false).
parser_emit_response :: proc(p: ^Parser, data: []u8) -> bool {
	if p == nil || len(data) == 0 do return false
	if !parser_response_fits(p, len(data)) {
		p.responses_dropped += 1
		return false
	}
	if p.response_buf == nil do p.response_buf = make([dynamic]u8, 0, RESPONSE_INIT_CAP)
	append(&p.response_buf, ..data)
	return true
}

// parser_response_fits: n more bytes of replies stay within RESPONSE_MAX_BYTES.
parser_response_fits :: proc(p: ^Parser, n: int) -> bool {
	return len(p.response_buf) - p.response_off + n <= RESPONSE_MAX_BYTES
}

// parser_reserve_async_reply inserts an ordered placeholder at the current end
// of response_buf for an asynchronous query (V6). Replies emitted after this
// point are held behind it until parser_resolve_async_reply resolves id.
parser_reserve_async_reply :: proc(p: ^Parser, id: u64) -> bool {
	if p == nil || id == 0 || p.async_reply_count >= ASYNC_REPLY_MAX do return false
	p.async_replies[p.async_reply_count] = {
		used = true,
		id   = id,
		pos  = len(p.response_buf),
	}
	p.async_reply_count += 1
	return true
}

// parser_resolve_async_reply fills (or cancels when reply is empty) the
// placeholder for id, unblocking replies queued after it once it reaches the
// head of the drain queue (V6).
parser_resolve_async_reply :: proc(p: ^Parser, id: u64, reply: []u8, allocator: runtime.Allocator) -> bool {
	if p == nil || id == 0 do return false
	for i in 0 ..< p.async_reply_count {
		s := &p.async_replies[i]
		if !s.used || s.id != id || s.ready do continue
		if len(reply) > 0 {
			if !parser_response_fits(p, len(reply)) {
				p.responses_dropped += 1
			} else {
				buf := make([]u8, len(reply), allocator)
				copy(buf, reply)
				s.reply_buf = buf
				s.allocator = allocator
			}
		}
		s.ready = true
		return true
	}
	return false
}

@(private = "file")
_parser_clear_async_replies :: proc(p: ^Parser) {
	if p == nil do return
	for i in 0 ..< p.async_reply_count {
		s := &p.async_replies[i]
		if len(s.reply_buf) > 0 do delete(s.reply_buf, s.allocator)
		s^ = {}
	}
	p.async_reply_count = 0
}

// parser_drain_response moves queued replies, oldest first, into out.
// Stops before any unresolved asynchronous reply so replies always leave in
// exact stream query order (V6).
parser_drain_response :: proc(p: ^Parser, out: []u8) -> int {
	if p == nil || len(out) == 0 do return 0
	if p.async_reply_count == 0 {
		if p.response_off >= len(p.response_buf) do return 0
		n := copy(out, p.response_buf[p.response_off:])
		p.response_off += n
		if p.response_off == len(p.response_buf) {
			clear(&p.response_buf) // keeps its capacity: a warm parser does not allocate
			p.response_off = 0
		}
		return n
	}

	written := 0
	for written < len(out) {
		if p.async_reply_count == 0 {
			if p.response_off < len(p.response_buf) {
				n := copy(out[written:], p.response_buf[p.response_off:])
				p.response_off += n
				written += n
			}
			if p.response_off == len(p.response_buf) {
				clear(&p.response_buf)
				p.response_off = 0
			}
			break
		}
		head := &p.async_replies[0]
		if p.response_off < head.pos {
			n := copy(out[written:], p.response_buf[p.response_off:head.pos])
			p.response_off += n
			written += n
			if p.response_off < head.pos do break
		}
		if !head.ready do break
		if head.reply_off < len(head.reply_buf) {
			n := copy(out[written:], head.reply_buf[head.reply_off:])
			head.reply_off += n
			written += n
			if head.reply_off < len(head.reply_buf) do break
		}
		if len(head.reply_buf) > 0 do delete(head.reply_buf, head.allocator)
		for i := 1; i < p.async_reply_count; i += 1 {
			p.async_replies[i - 1] = p.async_replies[i]
		}
		p.async_reply_count -= 1
		p.async_replies[p.async_reply_count] = {}
	}
	return written
}

parser_init :: proc(p: ^Parser, rows, cols: int) {
	if p == nil do return
	p.state = .Ground
	p.scroll_top = 0
	p.scroll_bottom = max(0, rows - 1)
	p.scroll_left = 0
	p.scroll_right = max(0, cols - 1)
	p.declrmm = false
	p.cursor = Cursor{
		row          = 0,
		col          = 0,
		active_fg         = 7,
		active_bg    = 0,
		active_style = {},
		active_flags = {},
		underline_style = .None,
		direct_color = {},
		visible      = true,
		pending_wrap = false,
		shape        = .Block,
		blinking     = true,
	}
	p.csi_count = 0
	p.csi_prefix = 0
	p.csi_intermediate = 0
	p.in_alt_screen = false
	p.saved_cursors = {}
	p.sync_output = false
	p.active_link = 0
	p.kbd_depth = 0
	p.modify_other_keys = 0
	for i in 0..<len(p.kbd_flags) do p.kbd_flags[i] = 0
	p.kbd_main_flags, p.kbd_main_depth = {}, 0
	p.last_print = 0
	for i in 0..<len(p.tab_stops) do p.tab_stops[i] = (i % 8 == 0)
	p.charsets = [4]u8{CHARSET_ASCII, CHARSET_ASCII, CHARSET_ASCII, CHARSET_ASCII}
	p.gl = 0
	p.gl_single = 0
	p.esc_charset_slot = 0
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
	p.reverse_video = false
	p.color_scheme_reports = false
	p.sixel_display_mode = false
	p.sixel_shared_colors = false
	p.in_band_resize = false
	p.osc_overflow = false
	if p.osc_buf == nil {
		p.osc_buf = make([dynamic]u8, 0, 1024)
	} else {
		clear(&p.osc_buf)
	}
	p.apc_overflow = false
	if p.apc_buf == nil {
		p.apc_buf = make([dynamic]u8, 0, 131072)
	} else {
		clear(&p.apc_buf)
	}
	p.dcs_overflow = false
	if p.dcs_buf == nil {
		p.dcs_buf = make([dynamic]u8, 0, 131072)
	} else {
		clear(&p.dcs_buf)
	}
	clear(&p.response_buf)
	p.response_off = 0
	_parser_clear_async_replies(p)
	p.utf8_state = 0
	p.utf8_len = 0
	p.prompt_state = .None
	p.prompt = {}
	p.egc_pool = nil
	p.on_osc = nil
	p.on_csi = nil
	p.on_apc = nil
	p.on_dcs = nil
	p.on_bell = nil
	p.user_data = nil
}

parser_destroy :: proc(p: ^Parser) {
	if p == nil do return
	_parser_clear_async_replies(p)
	delete(p.osc_buf)
	p.osc_buf = nil
	delete(p.apc_buf)
	p.apc_buf = nil
	delete(p.dcs_buf)
	p.dcs_buf = nil
	delete(p.response_buf)
	p.response_buf = nil
	p.response_off = 0
}

parser_reset :: proc(p: ^Parser, rows, cols: int) {
	if p == nil do return
	egc_pool := p.egc_pool
	active_grid, active_damage := p.active_grid, p.active_damage
	on_osc, on_csi, on_apc, on_dcs := p.on_osc, p.on_csi, p.on_apc, p.on_dcs
	on_clear, on_scroll, on_alt_screen, on_bell := p.on_clear, p.on_scroll, p.on_alt_screen, p.on_bell
	cell_w, cell_h, user_data := p.cell_w, p.cell_h, p.user_data
	light := p.color_scheme_light // the theme's, not program state
	parser_init(p, rows, cols)
	p.color_scheme_light = light
	p.egc_pool = egc_pool
	p.active_grid, p.active_damage = active_grid, active_damage
	p.on_osc, p.on_csi, p.on_apc, p.on_dcs = on_osc, on_csi, on_apc, on_dcs
	p.on_clear, p.on_scroll, p.on_alt_screen, p.on_bell = on_clear, on_scroll, on_alt_screen, on_bell
	p.cell_w, p.cell_h, p.user_data = cell_w, cell_h, user_data
}

_parser_dispatch_apc :: proc(p: ^Parser) {
	if p == nil do return
	defer {
		clear(&p.apc_buf)
		p.apc_overflow = false
	}
	// A truncated APC payload is never a valid protocol frame: drop it whole
	// instead of handing a half-decoded image or query to the extension.
	if p.apc_overflow || len(p.apc_buf) == 0 do return

	if p.on_apc != nil {
		p.on_apc(p.user_data, p.apc_buf[:])
	}
}

_parser_dispatch_dcs :: proc(p: ^Parser) {
	if p == nil do return
	defer {
		clear(&p.dcs_buf)
		p.dcs_overflow = false
	}
	if p.dcs_discard || p.dcs_overflow || len(p.dcs_buf) == 0 do return
	if _parser_dcs_query(p, p.dcs_buf[:]) do return // XTGETTCAP, DECRQSS (dcs_query.odin)

	if p.on_dcs != nil {
		p.on_dcs(p.user_data, p.dcs_buf[:])
	}
}

_parser_mark_prompt_row :: #force_inline proc(p: ^Parser, g: ^grid.Grid) {
	if p == nil || g == nil || p.in_alt_screen || p.prompt_state != .Prompt do return
	if phys := grid.grid_physical_row(g, p.cursor.row); phys >= 0 && phys < len(g.rows) {
		g.rows[phys].is_prompt = true
	}
}

_parser_clear_prompt_rows :: proc(g: ^grid.Grid, from_row, to_row: int) {
	if g == nil do return
	for r in max(0, from_row) ..< min(g.row_count, to_row) {
		if phys := grid.grid_physical_row(g, r); phys >= 0 && phys < len(g.rows) {
			g.rows[phys].is_prompt = false
		}
	}
}

// _parser_fresh_line: [SP] L "If the cursor is the initial column (left ...),
// do nothing. Otherwise, do the equivalent of \"\r\n\"."
_parser_fresh_line :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker) {
	if p.cursor.col == 0 && !p.cursor.pending_wrap do return
	parser_parse_byte(p, g, d, '\r')
	parser_parse_byte(p, g, d, '\n')
}

// _parser_secondary_prompt: a continuation or secondary (PS2) prompt starts
// on this line inside the current command; the prompt above stays.
@(private = "file")
_parser_secondary_prompt :: proc(p: ^Parser, g: ^grid.Grid) {
	p.prompt_state = .Prompt
	_parser_mark_prompt_row(p, g)
	p.prompt.has_sec, p.prompt.sec_line = true, g.scrolled + i64(p.cursor.row)
}

// _parser_handle_osc_133 applies a semantic-prompt mark (OSC 133, or OSC 633
// A-D read as one; see osc133.odin).
_parser_handle_osc_133 :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, m: Osc133) {
	if p == nil || g == nil || p.in_alt_screen || m.cmd == 0 do return
	p.saw_osc133 = true
	switch m.cmd {
	case 'L':
		_parser_fresh_line(p, g, d)
	case 'A', 'N':
		// [KI] A;k=s: "the secondary (PS2) prompt is starting at the current line".
		if m.kind == .Secondary || m.kind == .Continuation {
			_parser_secondary_prompt(p, g)
			return
		}
		// [SP] A: "First do a fresh-line. Then start a new command". An A while
		// the prompt is still open is the shell redrawing it (below), not a
		// new command, and starts where the shell put the cursor.
		redrawing := p.prompt_state == .Prompt || p.prompt_state == .Input
		if !redrawing do _parser_fresh_line(p, g, d)
		// A prompt starts a logical line. At column 0 the row above may only
		// have wrapped into it as padding (zsh's PROMPT_SP fills the "%" row
		// with spaces): it ends there, so no reflow pulls the prompt up onto it.
		if p.cursor.col == 0 && p.cursor.row > 0 {
			above := grid.grid_physical_row(g, p.cursor.row - 1)
			if above >= 0 && above < len(g.rows) do g.rows[above].wrap = false
		}
		// A shell that redraws its prompt (on resize) erases the old one first;
		// [KI] redraw=0: "the shell will not redraw the prompt on resize so it
		// should not erase it".
		if p.prompt_state != .None && m.redraw {
			erase_c, erase_dc := _parser_erase_cell(p)
			for p.cursor.row > 0 {
				above := grid.grid_physical_row(g, p.cursor.row - 1)
				if above < 0 || above >= len(g.rows) || !g.rows[above].is_prompt do break
				p.cursor.row -= 1
				grid.grid_clear_line(g, d, p.cursor.row, 0, g.col_count, erase_c, erase_dc)
			}
		}
		_parser_clear_prompt_rows(g, 0, g.row_count)
		p.prompt_state = .Prompt
		_parser_mark_prompt_row(p, g)
		p.prompt = {click = m.click, has_line = true, line = g.scrolled + i64(p.cursor.row)}
	case 'P':
		if m.kind == .Secondary || m.kind == .Continuation {
			_parser_secondary_prompt(p, g)
			return
		}
		p.prompt_state = .Prompt
		_parser_mark_prompt_row(p, g)
	case 'B', 'I':
		// [SP] B / I: "End of prompt and start of user input".
		p.prompt_state = .Input
		if phys := grid.grid_physical_row(g, p.cursor.row); phys >= 0 && phys < len(g.rows) {
			g.rows[phys].is_prompt = true
		}
		_parser_clear_prompt_rows(g, p.cursor.row + 1, g.row_count)
	case 'C':
		p.prompt_state = .Executing
		_parser_clear_prompt_rows(g, 0, g.row_count)
		p.cmd_out = {started = true, start = g.scrolled + i64(p.cursor.row)}
	case 'D':
		p.prompt_state = .None
		p.cmd_seq += 1
		if p.cmd_out.started && !p.cmd_out.ended {
			p.cmd_out.ended, p.cmd_out.end, p.cmd_out.end_col = true, g.scrolled + i64(p.cursor.row), p.cursor.col
		}
		_parser_clear_prompt_rows(g, 0, g.row_count)
		// [SP] "The exit-code need not be specified": then there is none, not
		// the previous command's.
		p.has_cmd_exit, p.last_cmd_exit = m.has_code, m.code
	}
}

_parser_dispatch_osc :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, terminator: Osc_Terminator) {
	if p == nil do return
	// Oversized/truncated OSC sequences are dropped whole so a clipboard or
	// hyperlink payload can never be silently cut in half.
	if p.osc_overflow || len(p.osc_buf) == 0 {
		clear(&p.osc_buf)
		p.osc_overflow = false
		return
	}

	s := string(p.osc_buf[:])
	clear(&p.osc_buf)
	p.osc_overflow = false
	_parser_dispatch_osc_slice(p, g, d, s, terminator)
}

@(private = "file")
_parser_dispatch_osc_slice :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, s: string, terminator: Osc_Terminator) {
	semi_idx := strings.index_byte(s, ';')

	osc_id := 0
	payload := ""

	num_str := s[:semi_idx] if semi_idx >= 0 else s
	if semi_idx >= 0 && semi_idx + 1 < len(s) {
		payload = s[semi_idx + 1 :]
	}
	// Ps is a decimal number (xterm). A malformed one ("0x2", "+2", one that
	// overflows) names no OSC: the sequence is dropped, never read as OSC 0.
	if len(num_str) > 0 {
		parsed_id, ok := decimal.parse_u32(num_str)
		if !ok do return
		osc_id = int(parsed_id)
	}

	switch osc_id {
	case 133:
		_parser_handle_osc_133(p, g, d, osc133_parse(payload))
	case 633:
		if m, ok := osc633_as_133(payload); ok do _parser_handle_osc_133(p, g, d, m)
	}
	if p.on_osc != nil {
		p.on_osc(p.user_data, osc_id, payload, osc_terminator_bytes(terminator))
	}
}

parser_parse_byte :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, b: u8) {
	if p == nil do return
	// CAN/SUB cancel any escape sequence or control string in progress (DEC
	// STD 070), so a stream that ends mid-sequence can be resynchronised.
	if b == 0x18 || b == 0x1A {
		if p.state == .Ground do _parser_utf8_interrupted(p, g, d)
		_parser_abort_sequence(p)
		return
	}

	switch p.state {
	case .Ground:
		if b >= 0x80 {
			_parser_feed_utf8(p, g, d, b)
			return
		}

		_parser_utf8_interrupted(p, g, d)

		switch b {
		case 0x1B: // ESC
			p.state = .Escape
		case '\r': // Carriage Return
			p.cursor.col = _parser_cr_col(p)
			p.cursor.pending_wrap = false
		case '\n', 0x0B, 0x0C: // Line Feed, VT, FF
			phys := grid.grid_physical_row(g, p.cursor.row)
			if phys >= 0 && phys < len(g.rows) {
				g.rows[phys].wrap = false
			}
			if p.cursor.row == p.scroll_bottom {
				if _parser_in_h_margins(p, g) {
					erase_c, erase_dc := _parser_erase_cell(p)
					_parser_scroll_up(p, g, d, p.scroll_top, p.scroll_bottom, 1, erase_c, erase_dc)
				}
			} else if p.cursor.row < g.row_count - 1 {
				p.cursor.row += 1
			}
			p.cursor.pending_wrap = false
			_parser_mark_prompt_row(p, g)
		case '\t': // Tab - advance to the next programmed stop
			p.cursor.col = _parser_next_tab_stop(p, _parser_eff_right(p, g) + 1, p.cursor.col)
			p.cursor.pending_wrap = false
		case 0x08: // Backspace
			min_col := p.scroll_left if (p.declrmm && (p.origin_mode || p.cursor.col >= p.scroll_left)) else 0
			p.cursor.col = max(min_col, p.cursor.col - 1)
			p.cursor.pending_wrap = false
		case 0x07: // BEL
			if p.on_bell != nil do p.on_bell(p.user_data)
		case 0x0E: // SO - lock shift G1 into GL
			p.gl = 1
		case 0x0F: // SI - lock shift G0 into GL
			p.gl = 0
		case 0x20..=0x7E: // Printable ASCII Fast Path
			if _parser_graphics_active(p) {
				ch, _ := _parser_map_gl_byte(p, b)
				if ch != 0 do _parser_put_char(p, g, d, ch)
			} else {
				_parser_put_char(p, g, d, rune(b))
			}
		}

	case .Escape:
		p.utf8_state = 0
		p.utf8_len = 0
		switch b {
		case '[':
			p.state = .Csi_Entry
			p.csi_count = 0
			p.csi_prefix = 0
			p.csi_intermediate = 0
			for i in 0..<MAX_CSI_PARAMS {
				p.csi_params[i] = 0
				p.csi_sep[i] = 0
			}
		case ']':
			p.state = .Osc_String
			clear(&p.osc_buf)
			p.osc_overflow = false
		case '(':
			p.esc_charset_slot = 0
			p.state = .Esc_Charset
		case ')':
			p.esc_charset_slot = 1
			p.state = .Esc_Charset
		case '*':
			p.esc_charset_slot = 2
			p.state = .Esc_Charset
		case '+':
			p.esc_charset_slot = 3
			p.state = .Esc_Charset
		case '-':
			p.esc_charset_slot = 1
			p.state = .Esc_Charset
		case '.':
			p.esc_charset_slot = 2
			p.state = .Esc_Charset
		case '/':
			p.esc_charset_slot = 3
			p.state = .Esc_Charset
		case 'N': // SS2 - single shift G2 for the next character
			p.gl_single = 2
			p.state = .Ground
		case 'O': // SS3 - single shift G3 for the next character
			p.gl_single = 3
			p.state = .Ground
		case 'n': // LS2 - lock shift G2 into GL
			p.gl = 2
			p.state = .Ground
		case 'o': // LS3 - lock shift G3 into GL
			p.gl = 3
			p.state = .Ground
		case 'H': // HTS - horizontal tab set at the cursor column
			if p.cursor.col >= 0 && p.cursor.col < len(p.tab_stops) {
				p.tab_stops[p.cursor.col] = true
			}
			p.state = .Ground
		case 'D': // IND - index (down one line, keep column)
			if p.cursor.row == p.scroll_bottom {
				if _parser_in_h_margins(p, g) {
					erase_c, erase_dc := _parser_erase_cell(p)
					_parser_scroll_up(p, g, d, p.scroll_top, p.scroll_bottom, 1, erase_c, erase_dc)
				}
			} else if p.cursor.row < g.row_count - 1 {
				p.cursor.row += 1
			}
			p.cursor.pending_wrap = false
			_parser_mark_prompt_row(p, g)
			p.state = .Ground
		case 'E': // NEL - next line (CR + IND)
			p.cursor.col = _parser_cr_col(p)
			if p.cursor.row == p.scroll_bottom {
				if _parser_in_h_margins(p, g) {
					erase_c, erase_dc := _parser_erase_cell(p)
					_parser_scroll_up(p, g, d, p.scroll_top, p.scroll_bottom, 1, erase_c, erase_dc)
				}
			} else if p.cursor.row < g.row_count - 1 {
				p.cursor.row += 1
			}
			p.cursor.pending_wrap = false
			_parser_mark_prompt_row(p, g)
			p.state = .Ground
		case 'P': // DCS - Device Control String
			p.state = .Dcs_String
			clear(&p.dcs_buf)
			p.dcs_overflow = false
			p.dcs_discard = false
		case '_': // APC - Application Program Command
			p.state = .Apc_String
			clear(&p.apc_buf)
		case '^', 'X': // PM / SOS: read to ST like a DCS, but never kept or dispatched
			// (ECMA-48 8.3.94, 8.3.128: their content is not interpreted).
			p.state = .Dcs_String
			clear(&p.dcs_buf)
			p.dcs_overflow = false
			p.dcs_discard = true
		case 'M': // Reverse Index (scroll down if at top margin)
			if p.cursor.row == p.scroll_top {
				if _parser_in_h_margins(p, g) {
					erase_c, erase_dc := _parser_erase_cell(p)
					_parser_scroll_down(p, g, d, p.scroll_top, p.scroll_bottom, 1, erase_c, erase_dc)
				}
			} else {
				p.cursor.row = max(0, p.cursor.row - 1)
			}
			p.state = .Ground
		case 'c': // RIS - Reset to Initial State
			if p.on_clear != nil do p.on_clear(p.user_data, CLEAR_SURFACES)
			// The initial state is the main screen (xterm ReallyReset): leave
			// the alternate one as ?1047 l does, which erases it on the way.
			if p.in_alt_screen && p.on_alt_screen != nil do p.on_alt_screen(p.user_data, false, 1047)
			target_g := p.active_grid if p.active_grid != nil else g
			target_d := p.active_damage if p.active_damage != nil else d
			parser_reset(p, target_g.row_count, target_g.col_count)
			grid.grid_clear_all(target_g, target_d)
			grid.grid_clear_history(target_g)
			if p.on_clear != nil do p.on_clear(p.user_data, CLEAR_ALL)
			p.state = .Ground
		case '7': // DECSC - Save Cursor
			_parser_save_cursor(p)
			p.state = .Ground
		case '8': // DECRC - Restore Cursor
			_parser_restore_cursor(p, g)
			p.state = .Ground
		case '=', '>': // DECKPAM / DECKPNM
			p.keypad_app = b == '='
			p.state = .Ground
		case 0x1B: // Restart ESC sequence on consecutive ESC (DEC STD 070)
			p.state = .Escape
		case 0x20..=0x27, ',': // an intermediate other than a G0-G3 designator (ECMA-35 13.2)
			p.esc_intermediate = b
			p.state = .Esc_Intermediate
		case:
			p.state = .Ground
		}

	case .Esc_Intermediate:
		switch b {
		case 0x1B:
			p.state = .Escape
		case 0x20..=0x2F: // more intermediates: no sequence Term knows has two
			p.esc_intermediate = 0xFF
		case 0x30..=0x7E: // the final byte ends the sequence; it is never printed
			if p.esc_intermediate == '#' && b == '8' do _parser_decaln(p, g, d)
			// ESC # 3/4/5/6 (DECDHL, DECSWL, DECDWL): Term has no double-size
			// lines; ESC SP F/G, ESC % … and the rest are consumed as well.
			p.state = .Ground
		case 0x00..=0x1F: // C0 controls inside the sequence are executed (DEC STD 070)
			p.state = .Ground
			parser_parse_byte(p, g, d, b)
			p.state = .Esc_Intermediate
		case 0x7F: // DEL is ignored
		case: // not part of an escape sequence: end it and read the byte afresh
			p.state = .Ground
			parser_parse_byte(p, g, d, b)
		}

	case .Esc_Charset:
		if b == 0x1B {
			p.state = .Escape
			return
		}
		// ISO 2022 designator: 'B' US-ASCII, '0' DEC Special Graphics, 'A' UK,
		// 'U' Null. Anything else keeps the slot unchanged.
		if p.esc_charset_slot < 4 {
			switch b {
			case CHARSET_ASCII, CHARSET_DEC_ACS, CHARSET_UK, CHARSET_NULL:
				p.charsets[p.esc_charset_slot] = b
			}
		}
		p.state = .Ground

	case .Dcs_String:
		if b == 0x07 { // BEL terminates DCS
			_parser_dispatch_dcs(p)
			p.state = .Ground
		} else if b == 0x1B {
			p.state = .Esc_In_Dcs
		} else if p.dcs_discard {
			// PM / SOS content: dropped as it arrives.
		} else if len(p.dcs_buf) < MAX_DCS_BUFFER {
			append(&p.dcs_buf, b)
		} else {
			p.dcs_overflow = true
		}

	case .Esc_In_Dcs:
		if b == '\\' { // String Terminator (ST)
			_parser_dispatch_dcs(p)
			p.state = .Ground
		} else if b == 0x1B {
			// Stay in Esc_In_Dcs
		} else {
			p.state = .Escape
			clear(&p.dcs_buf)
			p.dcs_overflow = false
			parser_parse_byte(p, g, d, b)
		}

	case .Apc_String:
		if b == 0x07 { // BEL terminates APC
			_parser_dispatch_apc(p)
			p.state = .Ground
		} else if b == 0x1B {
			p.state = .Esc_In_Apc
		} else if len(p.apc_buf) < MAX_APC_BUFFER {
			append(&p.apc_buf, b)
		} else {
			p.apc_overflow = true
		}

	case .Esc_In_Apc:
		if b == '\\' { // ST
			_parser_dispatch_apc(p)
			p.state = .Ground
		} else if b == 0x1B {
			// Stay in Esc_In_Apc
		} else {
			p.state = .Escape
			clear(&p.apc_buf)
			p.apc_overflow = false
			parser_parse_byte(p, g, d, b)
		}

	case .Csi_Entry:
		if b == 0x1B {
			p.state = .Escape
		} else if b == '?' || b == '>' || b == '<' || b == '=' {
			p.csi_prefix = b
			p.state = .Csi_Param
		} else if b >= '0' && b <= '9' {
			p.csi_params[0] = int(b - '0')
			p.csi_count = 1
			p.state = .Csi_Param
		} else if b == ';' || b == ':' {
			p.csi_sep[0] = b
			p.csi_count = 2
			p.state = .Csi_Param
		} else if b >= 0x20 && b <= 0x2F {
			p.csi_intermediate = b
			p.state = .Csi_Param
		} else if b >= 0x40 && b <= 0x7E {
			// Instant CSI command with 0 parameters
			p.state = .Ground
			_parser_handle_csi(p, g, d, b)
		} else {
			p.state = .Ground
		}

	case .Csi_Param:
		if b == 0x1B {
			p.state = .Escape
		} else if b >= '0' && b <= '9' {
			idx := max(0, p.csi_count - 1)
			if p.csi_count == 0 {
				idx = 0
				p.csi_count = 1
			}
			p.csi_params[idx] = p.csi_params[idx] * 10 + int(b - '0')
		} else if b == ';' || b == ':' {
			if p.csi_count < MAX_CSI_PARAMS {
				p.csi_sep[p.csi_count - 1] = b
				p.csi_count += 1
				p.csi_params[p.csi_count - 1] = 0
			}
		} else if b >= 0x20 && b <= 0x2F {
			p.csi_intermediate = b
		} else if b >= 0x40 && b <= 0x7E {
			// End of CSI command
			p.state = .Ground
			_parser_handle_csi(p, g, d, b)
		} else {
			p.state = .Ground
		}

	case .Osc_String:
		if b == 0x07 { // BEL terminates OSC
			p.state = .Ground
			_parser_dispatch_osc(p, g, d, .BEL)
		} else if b == 0x1B { // ESC inside OSC might be ST (ESC \)
			p.state = .Esc_In_Osc
		} else if len(p.osc_buf) < MAX_OSC_BUFFER {
			append(&p.osc_buf, b)
		} else {
			p.osc_overflow = true
		}

	case .Esc_In_Osc:
		if b == '\\' { // String Terminator (ST)
			p.state = .Ground
			_parser_dispatch_osc(p, g, d, .ST)
		} else if b == 0x1B {
			// Stay in Esc_In_Osc
		} else {
			// Aborted OSC sequence — treat previous ESC + current byte b as new Escape sequence
			p.state = .Escape
			clear(&p.osc_buf)
			p.osc_overflow = false
			parser_parse_byte(p, g, d, b)
		}
	}
}

_parser_abort_sequence :: proc(p: ^Parser) {
	clear(&p.osc_buf)
	clear(&p.apc_buf)
	clear(&p.dcs_buf)
	p.osc_overflow, p.apc_overflow, p.dcs_overflow = false, false, false
	p.utf8_state, p.utf8_len = 0, 0
	p.state = .Ground
}

// _parser_decaln implements DECALN (ESC # 8, VT510 "Screen Alignment
// Pattern"): the margins go to the extremes, the cursor home, and every cell
// of the screen becomes an E in the default rendition, no line wrapped.
_parser_decaln :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker) {
	if g == nil do return
	p.scroll_top, p.scroll_bottom = 0, max(0, g.row_count - 1)
	p.scroll_left, p.scroll_right = 0, max(0, g.col_count - 1)
	p.cursor.row, p.cursor.col = 0, 0
	p.cursor.pending_wrap = false
	grid.grid_fill_rect(g, d, 0, 0, g.row_count - 1, g.col_count - 1, cell.cell_make('E'))
	for row in 0 ..< g.row_count {
		if r := grid.grid_get_row(g, row); r != nil do r.wrap = false
	}
}

// parser_parse_bytes feeds data and returns how many bytes it consumed: all of
// them, unless a callback raised p.stop, which ends the call right after the
// byte that raised it.
parser_parse_bytes :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, data: []u8) -> int {
	if p == nil do return len(data)
	stop := p.stop // p may be gone once stop is raised
	if stop != nil do stop^ = false
	cur_g := g
	cur_d := d
	p.active_grid = cur_g
	p.active_damage = cur_d

	i := 0
	for i < len(data) {
		// Printable ASCII runs in Ground state go to the grid as whole runs.
		if p.state == .Ground && p.utf8_state == 0 && !_parser_graphics_active(p) {
			start := i
			for i < len(data) && data[i] >= 0x20 && data[i] <= 0x7E do i += 1
			if i > start {
				_parser_print_ascii(p, cur_g, cur_d, data[start:i])
				continue
			}
		} else if p.state == .Osc_String {
			// Scan contiguous OSC payload bytes up to a terminator (BEL, ESC) or abort (CAN, SUB).
			start := i
			for i < len(data) {
				b := data[i]
				if b == 0x07 || b == 0x1B || b == 0x18 || b == 0x1A do break
				i += 1
			}
			chunk := data[start:i]
			// Zero-copy fast path: whole OSC fits in this buffer and ends here.
			if len(p.osc_buf) == 0 && !p.osc_overflow && i < len(data) {
				if data[i] == 0x07 {
					i += 1
					p.state = .Ground
					if len(chunk) > 0 && len(chunk) <= MAX_OSC_BUFFER {
						_parser_dispatch_osc_slice(p, cur_g, cur_d, string(chunk), .BEL)
					}
					if stop != nil && stop^ do return i
					cur_g = p.active_grid
					cur_d = p.active_damage
					continue
				}
				if data[i] == 0x1B && i + 1 < len(data) && data[i + 1] == '\\' {
					i += 2
					p.state = .Ground
					if len(chunk) > 0 && len(chunk) <= MAX_OSC_BUFFER {
						_parser_dispatch_osc_slice(p, cur_g, cur_d, string(chunk), .ST)
					}
					if stop != nil && stop^ do return i
					cur_g = p.active_grid
					cur_d = p.active_damage
					continue
				}
			}
			if len(chunk) > 0 && !p.osc_overflow {
				if len(p.osc_buf) + len(chunk) <= MAX_OSC_BUFFER {
					append(&p.osc_buf, ..chunk)
				} else {
					p.osc_overflow = true
				}
			}
			if i >= len(data) do break
		}

		parser_parse_byte(p, cur_g, cur_d, data[i])
		i += 1
		if stop != nil && stop^ do return i
		cur_g = p.active_grid
		cur_d = p.active_damage
	}
	return len(data)
}

_parser_scroll_up :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, top, bottom, n: int, fill: cell.Semantic_Cell, dc: cell.Direct_Color) -> int {
	left := _parser_eff_left(p)
	right := _parser_eff_right(p, g)
	scrolled := grid.grid_scroll_rect_up(g, d, top, bottom, left, right, n, fill, dc)
	if scrolled > 0 && left == 0 && right == g.col_count - 1 && p.on_scroll != nil {
		p.on_scroll(p.user_data, scrolled, top, bottom)
	}
	return scrolled
}

_parser_scroll_down :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, top, bottom, n: int, fill: cell.Semantic_Cell, dc: cell.Direct_Color) -> int {
	left := _parser_eff_left(p)
	right := _parser_eff_right(p, g)
	scrolled := grid.grid_scroll_rect_down(g, d, top, bottom, left, right, n, fill, dc)
	if scrolled > 0 && left == 0 && right == g.col_count - 1 && p.on_scroll != nil {
		p.on_scroll(p.user_data, -scrolled, top, bottom)
	}
	return scrolled
}

parser_scroll_up :: proc(p: ^Parser, g: ^grid.Grid, d: ^damage.Damage_Tracker, n: int) -> int {
	if p == nil || g == nil || n <= 0 do return 0
	erase_c, erase_dc := _parser_erase_cell(p)
	return _parser_scroll_up(p, g, d, p.scroll_top, p.scroll_bottom, n, erase_c, erase_dc)
}
