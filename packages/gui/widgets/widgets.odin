package gui_widgets

// Widgets built only from gui's public node API, so anything here can be
// written outside the library just as well.

import "base:runtime"
import gui ".."
import keymap "../../keymap"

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
