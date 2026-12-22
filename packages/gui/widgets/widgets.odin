package gui_widgets

// Widgets built only from gui's public node API, so anything here can be
// written outside the library just as well.

import "base:runtime"
import gui ".."
import keymap "../../keymap"
import segment "../../text/segment"

Theme :: struct {
	text:         gui.Color,
	button_bg:    gui.Color,
	button_hover: gui.Color,
	button_press: gui.Color,
	focus_ring:   gui.Color,
	font_size:    f32,
	radius:       f32,
}

THEME :: Theme {
	text         = 0xCDD6F4FF,
	button_bg    = 0x313244FF,
	button_hover = 0x45475AFF,
	button_press = 0x585B70FF,
	focus_ring   = 0x89B4FAFF,
	font_size    = 14,
	radius       = 6,
}

// box opens a container for the body that follows: `if box(ui, style) {...}`.
@(deferred_in_out = box_end)
box :: proc(ui: ^gui.Ui, style: gui.Style = {}, visual: gui.Visual = {}, key: u64 = 0, scope: keymap.Scope = keymap.ROOT, loc := #caller_location) -> bool {
	return gui.node_open(ui, "box", style, visual, key = key, scope = scope, loc = loc) != gui.NONE
}

@(private)
box_end :: proc(ui: ^gui.Ui, style: gui.Style, visual: gui.Visual, key: u64, scope: keymap.Scope, loc: runtime.Source_Code_Location, ok: bool) {
	gui.node_close(ui)
}

// row lays its body out left to right, gap pixels apart.
@(deferred_in_out = flow_end)
row :: proc(ui: ^gui.Ui, gap: f32 = 0, key: u64 = 0, loc := #caller_location) -> bool {
	return gui.node_open(ui, "row", {direction = .Row, column_gap = gui.px(gap)}, {}, key = key, loc = loc) != gui.NONE
}

// column lays its body out top to bottom, gap pixels apart.
@(deferred_in_out = flow_end)
column :: proc(ui: ^gui.Ui, gap: f32 = 0, key: u64 = 0, loc := #caller_location) -> bool {
	return gui.node_open(ui, "column", {direction = .Column, row_gap = gui.px(gap)}, {}, key = key, loc = loc) != gui.NONE
}

@(private)
flow_end :: proc(ui: ^gui.Ui, gap: f32, key: u64, loc: runtime.Source_Code_Location, ok: bool) {
	gui.node_close(ui)
}

text :: proc(ui: ^gui.Ui, s: string, key: u64 = 0, loc := #caller_location) {
	gui.node_open(ui, "text", {}, {text_color = THEME.text, font_size = THEME.font_size}, s, key, loc = loc)
	gui.node_close(ui)
}

@(private)
Button_State :: struct {
	space: bool, // Space went down while the button had focus
}

// button is clicked by the pointer, or with focus by Enter (on press) and
// Space (on release; pressed while held), as the WAI-ARIA APG button pattern
// asks: "Space: Activates the button." / "Enter: Activates the button."
button :: proc(ui: ^gui.Ui, label: string, key: u64 = 0, loc := #caller_location) -> gui.Response {
	style := gui.Style {
		padding = {left = gui.px(12), right = gui.px(12), top = gui.px(6), bottom = gui.px(6)},
	}
	n := gui.node_open(ui, "button", style, {}, label, key, loc = loc)
	r := gui.response(ui, n)
	if .Focused in r {
		if gui.key_pressed(ui, n, keymap.K_ENTER) do r += {.Clicked}
		if st := gui.state(ui, n, Button_State); st != nil {
			if gui.key_pressed(ui, n, keymap.K_SPACE) do st.space = true
			if st.space && gui.key_released(ui, n, keymap.K_SPACE) {
				r += {.Clicked}
				st.space = false
			}
			st.space &&= gui.key_down(ui, keymap.K_SPACE)
			if st.space do r += {.Pressed}
		}
	}
	bg := THEME.button_bg
	if .Hovered in r do bg = THEME.button_hover
	if .Pressed in r do bg = THEME.button_press
	visual := gui.Visual {
		bg         = bg,
		radius     = THEME.radius,
		text_color = THEME.text,
		font_size  = THEME.font_size,
		cursor     = .Pointer,
		flags      = {.Hit, .Focusable},
	}
	if .Focus_Visible in r {
		visual.border_color = THEME.focus_ring
		visual.border_width = 2
	}
	gui.node_set_visual(ui, n, visual)
	gui.node_close(ui)
	return r
}

// List is one frame of a virtual list: build items first ..< last, each in a
// box with style item, keyed by the item's own identity:
//
//	if l, ok := w.list(ui, len(rows), 24); ok {
//		for i in l.first ..< l.last {
//			if gui.memo(ui, row_hash(rows[i]), l.item, key = rows[i].id) do row_body(ui, &rows[i])
//		}
//	}
//
// Only the items in view (and overscan more on each side) become nodes, so
// a frame costs the same for 100 rows or 10 million. Items share one height.
// The list takes its size from its parent (grow 1 by default), never from
// its items: give it room through style.
List :: struct {
	first, last: int,
	item:        gui.Style, // the style of each item's box
	offset:      f32, // pixels scrolled from the top
	total:       f32, // height of all items
	view:        f32, // height of the viewport
}

@(private)
List_State :: struct {
	offset: f32,
}

@(deferred_in_out = list_end)
list :: proc(
	ui: ^gui.Ui,
	count: int,
	item_height: f32,
	style: gui.Style = {grow = 1},
	overscan := 1,
	key: u64 = 0,
	loc := #caller_location,
) -> (
	l: List,
	ok: bool,
) {
	view_style := style
	view_style.direction = .Column
	view_style.overflow = {.Hidden, .Hidden}
	n := gui.node_open(ui, "list", view_style, {flags = {.Clip, .Reads_Size}}, key = key, loc = loc)

	h := max(item_height, 1)
	l.total = f32(max(count, 0)) * h
	// The viewport on screen sets the range; the first frame assumes the window.
	r, seen := gui.node_rect(ui, n)
	l.view = r.h if seen else ui.height
	if st := gui.state(ui, n, List_State); st != nil {
		st.offset += gui.scroll_delta(ui, n).y
		st.offset = clamp(st.offset, 0, max(l.total - l.view, 0))
		l.offset = st.offset
	}
	l.first = max(int(l.offset / h) - overscan, 0)
	l.last = min(int((l.offset + l.view) / h) + 1 + overscan, max(count, 0))
	l.last = max(l.last, l.first)
	l.item = {height = gui.px(h), min_height = gui.px(h), shrink = 0}

	// The content box is 0 tall so items never size the list; they overflow
	// it, shifted up by the part of the first item scrolled out of view.
	content := gui.Style {
		direction = .Column,
		height    = gui.px(0),
		shrink    = 0,
		inset     = {top = gui.px(f32(l.first) * h - l.offset)},
	}
	gui.node_open(ui, "list_content", content, {}, loc = loc)
	return l, n != gui.NONE
}

@(private)
list_end :: proc(
	ui: ^gui.Ui,
	count: int,
	item_height: f32,
	style: gui.Style,
	overscan: int,
	key: u64,
	loc: runtime.Source_Code_Location,
	l: List,
	ok: bool,
) {
	gui.node_close(ui) // list_content
	gui.node_close(ui) // list
}

// Scroll_Area is one frame of a vertical scroll container for variable-height
// children:
//
//	if sa, ok := w.scroll_area(ui, {height = gui.px(200)}); ok {
//		... // children of arbitrary height
//	}
//
// Wheel events routed to the viewport adjust offset, clamped to
// [0, max(content_h - view_h, 0)]. When content_h > view_h an overlay scrollbar
// thumb is drawn along the right edge.
Scroll_Area :: struct {
	offset:     f32, // pixels scrolled from top
	content_h:  f32, // measured content height (from previous frame)
	view_h:     f32, // measured viewport height
	max_offset: f32, // max(content_h - view_h, 0)
	view_node:  u32,
}

@(private)
Scroll_Area_State :: struct {
	offset:    f32,
	content_h: f32,
}

@(deferred_in_out = scroll_area_end)
scroll_area :: proc(
	ui: ^gui.Ui,
	style: gui.Style = {grow = 1},
	visual: gui.Visual = {},
	gap: f32 = 0,
	key: u64 = 0,
	loc := #caller_location,
) -> (
	sa: Scroll_Area,
	ok: bool,
) {
	view_style := style
	view_style.direction = .Column
	view_style.overflow = {.Hidden, .Hidden}
	view_vis := visual
	view_vis.flags += {.Clip, .Reads_Size}
	n := gui.node_open(ui, "scroll_area", view_style, view_vis, key = key, loc = loc)
	sa.view_node = n

	r, seen := gui.node_rect(ui, n)
	sa.view_h = r.h if seen else ui.height

	// Open the content column first so we can read its previous-frame height.
	content_style := gui.Style {
		direction = .Column,
		width     = gui.pct(100),
		shrink    = 0,
		row_gap   = gui.px(gap) if gap > 0 else {},
	}
	if st := gui.state(ui, n, Scroll_Area_State); st != nil {
		sa.content_h = st.content_h
		sa.max_offset = max(sa.content_h - sa.view_h, 0)
		st.offset += gui.scroll_delta(ui, n).y
		st.offset = clamp(st.offset, 0, sa.max_offset)
		sa.offset = st.offset
		content_style.inset = {top = gui.px(-sa.offset)}
	}
	cn := gui.node_open(ui, "scroll_content", content_style, {flags = {.Reads_Size}}, loc = loc)
	if cr, cseen := gui.node_rect(ui, cn); cseen {
		if st := gui.state(ui, n, Scroll_Area_State); st != nil {
			st.content_h = cr.h
			sa.content_h = cr.h
			sa.max_offset = max(sa.content_h - sa.view_h, 0)
		}
	}
	return sa, n != gui.NONE
}

@(private)
scroll_area_end :: proc(
	ui: ^gui.Ui,
	style: gui.Style,
	visual: gui.Visual,
	gap: f32,
	key: u64,
	loc: runtime.Source_Code_Location,
	sa: Scroll_Area,
	ok: bool,
) {
	gui.node_close(ui) // scroll_content
	// Overlay scrollbar thumb when content exceeds viewport height.
	if sa.view_node != gui.NONE && sa.content_h > sa.view_h + 0.5 && sa.view_h > 8 {
		thumb_w :: f32(6)
		margin :: f32(2)
		track_h := sa.view_h - 2 * margin
		thumb_h := max(track_h * (sa.view_h / sa.content_h), 16)
		thumb_h = min(thumb_h, track_h)
		frac := sa.offset / sa.max_offset if sa.max_offset > 0 else 0
		thumb_y := margin + (track_h - thumb_h) * clamp(frac, 0, 1)
		thumb_style := gui.Style {
			position = .Absolute,
			width    = gui.px(thumb_w),
			height   = gui.px(thumb_h),
			inset    = {right = gui.px(margin), top = gui.px(thumb_y)},
		}
		thumb_vis := gui.Visual {
			bg     = 0x6C7086AA,
			radius = thumb_w * 0.5,
		}
		gui.node_open(ui, "scroll_thumb", thumb_style, thumb_vis, loc = loc)
		gui.node_close(ui)
	}
	gui.node_close(ui) // scroll_area
}

Text_Wrapped_Options :: struct {
	color:     gui.Color, // 0 uses THEME.text
	font_size: f32,       // 0 uses THEME.font_size
	line_gap:  f32,       // extra vertical gap between wrapped lines
	max_width: f32,       // 0 uses the container's previous-frame width
}

// text_wrapped renders multi-line text wrapped to fit its container width
// (or opts.max_width) with zero heap allocations. Splits on '\n', ASCII
// spaces, and falls back to UAX #29 grapheme boundaries for over-long tokens.
text_wrapped :: proc(
	ui: ^gui.Ui,
	s: string,
	opts: Text_Wrapped_Options = {},
	key: u64 = 0,
	loc := #caller_location,
) {
	color := opts.color if opts.color != 0 else THEME.text
	font_size := opts.font_size if opts.font_size > 0 else THEME.font_size

	box_style := gui.Style {
		direction = .Column,
		width     = gui.px(opts.max_width) if opts.max_width > 0 else gui.pct(100),
		row_gap   = gui.px(opts.line_gap) if opts.line_gap > 0 else {},
	}
	n := gui.node_open(ui, "text_wrapped", box_style, {flags = {.Reads_Size}}, key = key, loc = loc)
	defer gui.node_close(ui)
	if n == gui.NONE do return

	max_w := opts.max_width
	if max_w <= 0 {
		if r, seen := gui.node_rect(ui, n); seen && r.w > 0 {
			max_w = r.w
		} else {
			max_w = ui.width
		}
	}

	vis := gui.Visual{text_color = color, font_size = font_size}
	line_idx := u64(0)

	if len(s) == 0 {
		gui.node_open(ui, "wrap_line", {}, vis, "", key = line_idx, loc = loc)
		gui.node_close(ui)
		return
	}

	// Process each hard line separated by '\n'.
	pos := 0
	for pos <= len(s) {
		nl := pos
		for nl < len(s) && s[nl] != '\n' {
			nl += 1
		}
		hard_end := nl
		if hard_end > pos && s[hard_end - 1] == '\r' {
			hard_end -= 1
		}

		if pos == hard_end {
			gui.node_open(ui, "wrap_line", {}, vis, "", key = line_idx, loc = loc)
			gui.node_close(ui)
			line_idx += 1
		} else {
			_emit_wrapped_hard_line(ui, s[pos:hard_end], max_w, vis, &line_idx, loc)
		}

		if nl >= len(s) do break
		pos = nl + 1
	}
}

@(private = "file")
_emit_wrapped_hard_line :: proc(
	ui: ^gui.Ui,
	line: string,
	max_w: f32,
	vis: gui.Visual,
	line_idx: ^u64,
	loc: runtime.Source_Code_Location,
) {
	start := 0
	for start < len(line) {
		// Fast path: whole remaining slice fits.
		if max_w <= 0 || gui.measure_text(ui, line[start:], vis.font_size).x <= max_w {
			gui.node_open(ui, "wrap_line", {}, vis, line[start:], key = line_idx^, loc = loc)
			gui.node_close(ui)
			line_idx^ += 1
			return
		}

		// Scan word/space boundaries to find the longest prefix that fits.
		last_fit := start
		scan := start
		for scan < len(line) {
			// Advance past one non-space token, then any trailing spaces.
			tok_end := scan
			for tok_end < len(line) && line[tok_end] != ' ' {
				tok_end = segment.grapheme_next(line, tok_end)
			}
			// Trim trailing spaces when measuring fit.
			cand := line[start:tok_end]
			if gui.measure_text(ui, cand, vis.font_size).x <= max_w {
				last_fit = tok_end
				scan = tok_end
				for scan < len(line) && line[scan] == ' ' {
					scan += 1
				}
			} else {
				break
			}
		}

		if last_fit > start {
			gui.node_open(ui, "wrap_line", {}, vis, line[start:last_fit], key = line_idx^, loc = loc)
			gui.node_close(ui)
			line_idx^ += 1
			start = last_fit
			for start < len(line) && line[start] == ' ' {
				start += 1
			}
			continue
		}

		// Single unbreakable token exceeds max_w: split at UAX #29 grapheme boundaries.
		g_end := segment.grapheme_next(line, start)
		for g_end < len(line) {
			next_g := segment.grapheme_next(line, g_end)
			if gui.measure_text(ui, line[start:next_g], vis.font_size).x > max_w do break
			g_end = next_g
		}
		gui.node_open(ui, "wrap_line", {}, vis, line[start:g_end], key = line_idx^, loc = loc)
		gui.node_close(ui)
		line_idx^ += 1
		start = g_end
	}
}
