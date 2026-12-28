package state_sync_build

// One row of a core grid as style runs: the single extraction both frames and
// MSG_SNAPSHOT use (SS39). It writes into the caller's buffers, so the core's
// steady-state loop does not allocate.

import "core:mem"
import "core:strings"
import ss ".."
import terminal "../../vt"
import cell "../../vt/cell"
import extension "../../vt/extension"
import grid "../../vt/grid"

// Cell_Run: one run of a row; its text is text[start:end] of the buffer
// row_runs filled.
Cell_Run :: struct {
	style:      ss.Style,
	link:       u16,
	cells:      u16,
	start, end: int,
}

// row_end: one past the last cell that is not a default blank (trailing blanks
// are not sent).
row_end :: proc(gr: ^grid.Row) -> int {
	for i := min(int(gr.occ), len(gr.cells)) - 1; i >= 0; i -= 1 {
		ch := gr.cells[i]
		if (ch.char != ' ' && ch.char != 0) || ch.fg != 7 || ch.bg != 0 || ch.style != {} || ch.flags != {} {
			return i + 1
		}
	}
	return 0
}

// row_runs replaces runs and text with gr's runs. A wide character counts its
// two cells in one run; a grapheme cluster is appended as its UTF-8 text.
row_runs :: proc(t: ^terminal.Terminal, gr: ^grid.Row, runs: ^[dynamic]Cell_Run, text: ^[dynamic]u8) {
	clear(runs)
	clear(text)
	b := strings.Builder{buf = text^}
	for col in 0 ..< row_end(gr) {
		ch := gr.cells[col]
		style, link := cell_style(ch, gr.direct_colors[col] if col < len(gr.direct_colors) else {})
		n := len(runs)
		if n == 0 || runs[n - 1].style != style || runs[n - 1].link != link {
			append(runs, Cell_Run{style = style, link = link, start = len(b.buf), end = len(b.buf)})
			n += 1
		}
		runs[n - 1].cells += 1
		terminal.terminal_cell_append_utf8(&b, &t.egc_pool, ch)
		runs[n - 1].end = len(b.buf)
	}
	text^ = b.buf
}

// cell_style: a cell's look in the model. Index 7 (fg) and 0 (bg) are the
// default colours unless the cell marks them explicit (SGR 37, SGR 40), so
// .Default and .Palette 7/0 map back to the cell without loss.
cell_style :: proc(ch: cell.Semantic_Cell, dc: cell.Direct_Color) -> (style: ss.Style, link: u16) {
	style.fg = _color(ch.fg, dc.fg, dc.has_fg, cell.cell_fg_is_default(ch))
	style.bg = _color(ch.bg, dc.bg, dc.has_bg, cell.cell_bg_is_default(ch))
	style.flags = ch.style
	style.underline = cell.cell_underline_style(ch, dc)
	style.overline = cell.cell_overline(ch, dc)
	if .Has_Underline_Decor in ch.flags {
		switch dc.underline.mode {
		case .Default: style.underline_color = {}
		case .Palette: style.underline_color = {kind = .Palette, index = dc.underline.index}
		case .Rgb:     style.underline_color = {kind = .Rgb, rgb = dc.underline.rgb}
		}
	}
	link = dc.link_id if .Has_Hyperlink in ch.flags else 0
	return
}

@(private = "file")
_color :: proc(index: u8, rgb: [3]u8, has_rgb: bool, is_default: bool) -> ss.Color {
	if has_rgb do return {kind = .Rgb, rgb = rgb}
	if is_default do return {}
	return {kind = .Palette, index = index}
}

// palette_index: a model colour back as the cell palette index the snapshot
// wire uses (the default colour is that index).
palette_index :: proc(c: ss.Color, default_index: u8) -> u8 {
	return c.index if c.kind == .Palette else default_index
}

// event_of: a Terminal outbox event as the model's event, its strings copied
// into allocator.
event_of :: proc(ev: terminal.Terminal_Event, allocator: mem.Allocator) -> ss.Event {
	ev := ev
	#partial switch &e in ev {
	case extension.Terminal_Notification:
		title, body := string(e.title_buf[:e.title_len]), string(e.body_buf[:e.body_len])
		return ss.Notify_Event{title = strings.clone(title, allocator), body = strings.clone(body, allocator)}
	case terminal.Clipboard_Write:
		return ss.Clipboard_Event{target = 'c', data = transmute([]u8)strings.clone(e.text, allocator)}
	case terminal.Effects_Dropped:
		return ss.Dropped_Event{count = u32(min(e.count, int(max(u32))))}
	}
	return nil
}
