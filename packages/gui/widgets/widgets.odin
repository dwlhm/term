package gui_widgets

// Widgets built only from gui's public node API, so anything here can be
// written outside the library just as well.

import "base:runtime"
import "core:unicode/utf8"
import gui ".."
import keymap "../../keymap"
import linebreak "../../text/linebreak"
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

// icon_radius is the corner radius of a program icon size wide: enough to soften a picture
// without transparency, too little to cut into one that has its own outline.
icon_radius :: proc "contextless" (size: f32) -> f32 {return size * 0.16}

// letter_tile_radius is the corner radius of the tile size wide that shows a letter in place of a
// program icon: a rounded square, so that the two look alike side by side.
letter_tile_radius :: proc "contextless" (size: f32) -> f32 {return size * 0.28}

// Letter_Tile stands in for the icon of a program that has none.
Letter_Tile :: struct {
	letter: rune, // 0 = no tile
	bg, fg: gui.Color,
}

// has_icon_or_letter reports whether icon_or_letter draws something.
has_icon_or_letter :: proc "contextless" (image: gui.Image_Ref, tile: Letter_Tile) -> bool {
	return image.key != 0 || tile.letter != 0
}

// icon_or_letter draws image, or tile without one, size wide and high; nothing without either.
icon_or_letter :: proc(ui: ^gui.Ui, image: gui.Image_Ref, tile: Letter_Tile, size: f32, opacity: f32 = 1, loc := #caller_location) {
	if !has_icon_or_letter(image, tile) do return
	style := gui.Style {
		width       = gui.px(size),
		height      = gui.px(size),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}
	if image.key != 0 {
		gui.node_open(ui, "icon", style, {image = image, radius = icon_radius(size), opacity = opacity}, loc = loc)
		gui.node_close(ui)
		return
	}
	gui.node_open(ui, "letter_tile", style, {bg = tile.bg, radius = letter_tile_radius(size), opacity = opacity}, loc = loc)
	buf, n := utf8.encode_rune(tile.letter) // node_open copies the text
	gui.node_open(ui, "letter", {shrink = 0}, {text_color = tile.fg, font_size = size * 0.6, font_weight = .Bold}, string(buf[:n]), loc = loc)
	gui.node_close(ui)
	gui.node_close(ui)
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

@(private = "file")
CHECK_RING_W :: f32(1.5)
@(private = "file")
CHECK_DOT_SCALE :: f32(0.4) // of the circle's size
@(private = "file")
CHECK_DOT_COLOR :: gui.Color(0xFFFFFFFF)
@(private = "file")
CHECK_TOP_HIGHLIGHT :: gui.Color(0xFFFFFF24) // 0.14
@(private = "file")
CHECK_BOTTOM_SHADE :: gui.Color(0x00000040) // 0.25

// check_circle draws a round check mark: a ring of border around bg, or when
// checked a disc of accent with a dot in its middle. It only shows a state: it
// takes no pointer input, so clicks go to the node around it.
check_circle :: proc(ui: ^gui.Ui, checked: bool, accent, border, bg: gui.Color, size: f32 = 20, key: u64 = 0, dot_color := CHECK_DOT_COLOR, loc := #caller_location) {
	style := gui.Style {
		width       = gui.px(size),
		height      = gui.px(size),
		shrink      = 0,
		justify     = .Center,
		align_items = .Center,
	}
	visual := gui.Visual {
		bg            = accent if checked else bg,
		top_highlight = CHECK_TOP_HIGHLIGHT,
		bottom_shade  = CHECK_BOTTOM_SHADE,
		border_color  = accent if checked else border,
		border_width  = 0 if checked else CHECK_RING_W, // the disc's edge is its bevel
		radius        = size / 2,
	}
	gui.node_open(ui, "check_circle", style, visual, key = key, loc = loc)
	defer gui.node_close(ui)
	if !checked do return
	dot := size * CHECK_DOT_SCALE
	if box(ui, {width = gui.px(dot), height = gui.px(dot), shrink = 0}, {bg = dot_color, radius = dot / 2}) {}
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
	offset:         f32,
	content_h:      f32,
	dragging:       bool,
	drag_start_y:   f32,
	drag_start_off: f32,
}

@(private = "file")
SCROLL_THUMB_W :: f32(6)
@(private = "file")
SCROLL_THUMB_MARGIN :: f32(2)
@(private = "file")
SCROLL_THUMB_MIN_H :: f32(16)
@(private = "file")
SCROLL_THUMB_COLOR :: gui.Color(0x6C7086AA)
@(private = "file")
SCROLL_THUMB_HOVER_COLOR :: gui.Color(0x9399B2CC)

@(private = "file")
_scroll_thumb_metrics :: proc "contextless" (view_h, content_h: f32) -> (track_h, thumb_h, travel: f32) {
	track_h = max(view_h - 2 * SCROLL_THUMB_MARGIN, 0)
	thumb_h = min(max(track_h * (view_h / max(content_h, 1)), SCROLL_THUMB_MIN_H), track_h)
	travel = max(track_h - thumb_h, 1)
	return
}

@(deferred_in_out = scroll_area_end)
scroll_area :: proc(
	ui: ^gui.Ui,
	style: gui.Style = {grow = 1},
	visual: gui.Visual = {},
	gap: f32 = 0,
	key: u64 = 0,
	thumb := SCROLL_THUMB_COLOR,
	thumb_hover := SCROLL_THUMB_HOVER_COLOR, // also while dragged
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
		if st.dragging {
			if !gui.mouse_down(ui) {
				st.dragging = false
			} else if sa.max_offset > 0 && sa.view_h > 8 {
				_, _, travel := _scroll_thumb_metrics(sa.view_h, sa.content_h)
				dy := gui.mouse_pos(ui).y - st.drag_start_y
				st.offset = st.drag_start_off + dy * (sa.max_offset / travel)
			}
		}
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
	thumb: gui.Color,
	thumb_hover: gui.Color,
	loc: runtime.Source_Code_Location,
	sa: Scroll_Area,
	ok: bool,
) {
	gui.node_close(ui) // scroll_content
	// Overlay scrollbar thumb when content exceeds viewport height.
	if sa.view_node != gui.NONE && sa.content_h > sa.view_h + 0.5 && sa.view_h > 8 {
		track_h, thumb_h, _ := _scroll_thumb_metrics(sa.view_h, sa.content_h)
		frac := sa.offset / sa.max_offset if sa.max_offset > 0 else 0
		thumb_y := SCROLL_THUMB_MARGIN + (track_h - thumb_h) * clamp(frac, 0, 1)
		thumb_style := gui.Style {
			position = .Absolute,
			width    = gui.px(SCROLL_THUMB_W),
			height   = gui.px(thumb_h),
			inset    = {right = gui.px(SCROLL_THUMB_MARGIN), top = gui.px(thumb_y)},
		}
		thumb_vis := gui.Visual {
			bg     = thumb,
			radius = SCROLL_THUMB_W * 0.5,
			cursor = .Pointer,
			flags  = {.Hit},
		}
		tn := gui.node_open(ui, "scroll_thumb", thumb_style, thumb_vis, key = 1, loc = loc)
		tr := gui.response(ui, tn)
		st := gui.state(ui, sa.view_node, Scroll_Area_State)
		if st != nil {
			if .Pressed in tr && gui.mouse_pressed(ui) {
				st.dragging = true
				st.drag_start_y = gui.mouse_pos(ui).y
				st.drag_start_off = st.offset
			}
			if st.dragging || .Hovered in tr {
				thumb_vis.bg = thumb_hover
				gui.node_set_visual(ui, tn, thumb_vis)
			}
		}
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

@(private = "file")
_trim_line_end :: proc "contextless" (s: string) -> string {
	end := len(s)
	for end > 0 {
		ch := s[end - 1]
		if ch == ' ' || ch == '\r' || ch == '\n' {
			end -= 1
		} else {
			break
		}
	}
	return s[:end]
}

// text_wrapped renders multi-line text wrapped to fit its container width
// (or opts.max_width) with zero heap allocations. Uses UAX #14 line break
// opportunities via packages/text/linebreak and falls back to UAX #29 grapheme
// boundaries for over-long unbreakable tokens.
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

	line_start := 0
	last_fit_end := 0

	it := linebreak.iterator_make(s)
	for pos, kind in linebreak.iterator_next(&it) {
		cand := _trim_line_end(s[line_start:pos])
		if max_w <= 0 || gui.measure_text(ui, cand, font_size).x <= max_w {
			last_fit_end = pos
			if kind == .Mandatory {
				gui.node_open(ui, "wrap_line", {}, vis, cand, key = line_idx, loc = loc)
				gui.node_close(ui)
				line_idx += 1
				line_start = pos
				last_fit_end = pos
			}
			continue
		}

		// Candidate exceeded max_w: flush up to the last fitting break if we have one.
		if last_fit_end > line_start {
			gui.node_open(ui, "wrap_line", {}, vis, _trim_line_end(s[line_start:last_fit_end]), key = line_idx, loc = loc)
			gui.node_close(ui)
			line_idx += 1
			line_start = last_fit_end
			last_fit_end = line_start
		}

		// If the remaining unbreakable segment s[line_start:pos] still exceeds
		// max_w, split at UAX #29 grapheme boundaries until the tail fits.
		for line_start < pos {
			rem := _trim_line_end(s[line_start:pos])
			if gui.measure_text(ui, rem, font_size).x <= max_w {
				break
			}
			g_end := min(segment.grapheme_next(s, line_start), pos)
			for g_end < pos {
				g_next := min(segment.grapheme_next(s, g_end), pos)
				if gui.measure_text(ui, _trim_line_end(s[line_start:g_next]), font_size).x > max_w {
					break
				}
				g_end = g_next
			}
			gui.node_open(ui, "wrap_line", {}, vis, _trim_line_end(s[line_start:g_end]), key = line_idx, loc = loc)
			gui.node_close(ui)
			line_idx += 1
			line_start = g_end
		}

		last_fit_end = pos
		if kind == .Mandatory && line_start < pos {
			rem := _trim_line_end(s[line_start:pos])
			if len(rem) > 0 {
				gui.node_open(ui, "wrap_line", {}, vis, rem, key = line_idx, loc = loc)
				gui.node_close(ui)
				line_idx += 1
			}
			line_start = pos
			last_fit_end = pos
		}
	}
}
