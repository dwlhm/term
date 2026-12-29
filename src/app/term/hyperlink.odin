package term

// OSC 8 hyperlink activation (Cmd+Click).
//
// The parser stores the link id beside the cell; this module resolves the cell
// under the pointer and hands the URI to the platform. Only web/mail schemes are
// allowed so a hostile PTY stream cannot launch arbitrary handlers.

import "core:strings"
import "vendor:sdl3"
import cursor "../../../packages/vt/cursor"
import core_terminal "../../../packages/vt"
import inter_feat "../../features/interaction"

_hyperlink_scheme_allowed :: proc(uri: string) -> bool {
	for prefix in ([?]string{"http://", "https://", "mailto:"}) {
		if strings.has_prefix(uri, prefix) do return true
	}
	return false
}

// Hyperlink_Hover is the app-side hover state for the OSC 8 run under the
// pointer: the owning pane, the logical grid row, and the inclusive column span
// (expanded across spaces). `blocked` marks a link with a disallowed scheme.
Hyperlink_Hover :: struct {
	active:    bool,
	pane_id:   u32,
	row:       int,
	col_start: int,
	col_end:   int,
	blocked:   bool,
}

// _plain_url_span scans row around cell_col for a plain-text http://, https://,
// or mailto: URL when no OSC 8 hyperlink is present on the cell.
@(private)
_plain_url_span :: proc(
	term: ^core_terminal.Terminal,
	row_idx, col_idx: int,
	uri_buf: []u8,
) -> (col_start, col_end: int, uri: string, ok: bool) {
	if term == nil || col_idx < 0 || col_idx >= term.cols do return 0, 0, "", false
	row := core_terminal.terminal_get_row(term, row_idx)
	if row == nil || len(row.cells) == 0 do return 0, 0, "", false
	cols := min(term.cols, len(row.cells))
	if col_idx >= cols do return 0, 0, "", false

	is_url_char :: proc "contextless" (ch: rune) -> bool {
		if ch <= ' ' || ch >= 0x7F do return false
		switch ch {
		case '"', '\'', '<', '>', '`', '{', '}', '|', '\\', '^':
			return false
		}
		return true
	}

	c0 := row.cells[col_idx].char
	if !is_url_char(c0) do return 0, 0, "", false

	start := col_idx
	for start > 0 && is_url_char(row.cells[start - 1].char) {
		start -= 1
	}
	end := col_idx
	for end + 1 < cols && is_url_char(row.cells[end + 1].char) {
		end += 1
	}

	// Trim enclosing/trailing punctuation (e.g. "(https://example.com/a).")
	for start <= end {
		ch := row.cells[start].char
		if ch == '(' || ch == '[' {
			start += 1
			continue
		}
		break
	}
	for end >= start {
		ch := row.cells[end].char
		if ch == '.' || ch == ',' || ch == ';' || ch == ':' || ch == '!' || ch == '?' || ch == ')' || ch == ']' {
			end -= 1
			continue
		}
		break
	}
	if col_idx < start || col_idx > end do return 0, 0, "", false

	n := 0
	for c := start; c <= end && n < len(uri_buf); c += 1 {
		ch := row.cells[c].char
		if ch <= 0 || ch >= 0x80 do return 0, 0, "", false
		uri_buf[n] = u8(ch)
		n += 1
	}
	candidate := string(uri_buf[:n])
	if !_hyperlink_scheme_allowed(candidate) do return 0, 0, "", false
	// Require something after the scheme prefix.
	for prefix in ([?]string{"http://", "https://", "mailto:"}) {
		if strings.has_prefix(candidate, prefix) && len(candidate) <= len(prefix) {
			return 0, 0, "", false
		}
	}
	return start, end, candidate, true
}

// _app_hyperlink_cell resolves the hyperlink-bearing cell under the pointer,
// hitting the topmost pane (floating popups first, via app_pane_at) so popup
// links work and never leak through to panes behind them.
_app_hyperlink_cell :: proc(
	app: ^Term_App,
	mx, my: f32,
	plain_buf: []u8 = nil,
) -> (pane_id: u32, term: ^core_terminal.Terminal, cell_row, cell_col: int, link_id: u16, col_start, col_end: int, uri: string, ok: bool) {
	if app == nil do return 0, nil, 0, 0, 0, 0, 0, "", false
	pane := app_pane_at(app, mx, my)
	if pane == nil || pane.kind != .Terminal || pane.session == nil || app_pane_covered(app, pane) {
		return 0, nil, 0, 0, 0, 0, 0, "", false
	}

	eff_px, eff_py := pane_grid_pad(
		pane.rect,
		pane.session.term.rows,
		pane.session.term.cols,
		app.layout.metrics.cell_w,
		app.layout.metrics.cell_h,
		app.layout.metrics.pane_pad_x,
		app.layout.metrics.pane_pad_y,
	)
	screen_row: int
	screen_row, cell_col = inter_feat.pixel_to_cell(
		{mx, my},
		pane.rect,
		app.layout.metrics.cell_w,
		app.layout.metrics.cell_h,
		eff_px,
		eff_py,
	)
	cell_row = screen_row - pane.session.scroll_offset
	link_id, uri = core_terminal.terminal_cell_hyperlink(&pane.session.term, cell_row, cell_col)
	if link_id != 0 {
		s, e, span_ok := core_terminal.terminal_hyperlink_span(&pane.session.term, cell_row, cell_col)
		if span_ok do return pane.id, &pane.session.term, cell_row, cell_col, link_id, s, e, uri, true
		return pane.id, &pane.session.term, cell_row, cell_col, link_id, cell_col, cell_col, uri, true
	}

	if len(plain_buf) > 0 {
		if ps, pe, puri, pok := _plain_url_span(&pane.session.term, cell_row, cell_col, plain_buf); pok {
			return pane.id, &pane.session.term, cell_row, cell_col, 0, ps, pe, puri, true
		}
	}
	return pane.id, &pane.session.term, cell_row, cell_col, 0, 0, 0, "", true
}

// app_hyperlink_at returns the URI under the pointer, if any.
app_hyperlink_at :: proc(app: ^Term_App, mx, my: f32) -> string {
	buf: [512]u8
	_, _, _, _, _, _, _, uri, ok := _app_hyperlink_cell(app, mx, my, buf[:])
	if !ok || len(uri) == 0 do return ""
	return strings.clone(uri, context.temp_allocator)
}

// app_hyperlink_highlight computes the hover highlight for the OSC 8 or
// plain-text URL run under the pointer: the full contiguous span and its
// openable vs blocked classification.
app_hyperlink_highlight :: proc(app: ^Term_App, mx, my: f32) -> Hyperlink_Hover {
	result: Hyperlink_Hover
	buf: [512]u8
	pane_id, term, cell_row, _, _, col_start, col_end, uri, ok := _app_hyperlink_cell(app, mx, my, buf[:])
	if !ok || term == nil || len(uri) == 0 do return result

	result.active = true
	result.pane_id = pane_id
	result.row = cell_row
	result.col_start = col_start
	result.col_end = col_end
	result.blocked = !_hyperlink_scheme_allowed(uri)
	return result
}

// app_open_hyperlink_at opens the OSC 8 or plain-text link under the pointer (Cmd+Click).
app_open_hyperlink_at :: proc(app: ^Term_App, mx, my: f32) -> bool {
	uri := app_hyperlink_at(app, mx, my)
	if len(uri) == 0 do return false
	if !_hyperlink_scheme_allowed(uri) {
		app_show_tab_notice(app, "Link blocked", "Only http, https, and mailto links can be opened")
		return true
	}
	return sdl3.OpenURL(strings.clone_to_cstring(uri, context.temp_allocator))
}

// _hyperlink_cursor_for maps a resolved URI to the hover cursor that communicates
// the affordance: openable links get a hand pointer, links with a blocked scheme
// get "not allowed", and an empty URI means there is no link under the pointer.
_hyperlink_cursor_for :: proc(uri: string) -> (cursor.Mouse_Cursor, bool) {
	if len(uri) == 0 do return .Default, false
	return (.Pointer if _hyperlink_scheme_allowed(uri) else .Not_Allowed), true
}
