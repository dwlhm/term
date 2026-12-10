package gui_widgets

// Widgets built only from gui's public node API, so anything here can be
// written outside the library just as well.

import "base:runtime"
import gui ".."

Theme :: struct {
	text:         gui.Color,
	button_bg:    gui.Color,
	button_hover: gui.Color,
	button_press: gui.Color,
	font_size:    f32,
	radius:       f32,
}

THEME :: Theme {
	text         = 0xCDD6F4FF,
	button_bg    = 0x313244FF,
	button_hover = 0x45475AFF,
	button_press = 0x585B70FF,
	font_size    = 14,
	radius       = 6,
}

// box opens a container for the body that follows: `if box(ui, style) {...}`.
@(deferred_in_out = box_end)
box :: proc(ui: ^gui.Ui, style: gui.Style = {}, visual: gui.Visual = {}, key: u64 = 0, loc := #caller_location) -> bool {
	return gui.node_open(ui, "box", style, visual, key = key, loc = loc) != gui.NONE
}

@(private)
box_end :: proc(ui: ^gui.Ui, style: gui.Style, visual: gui.Visual, key: u64, loc: runtime.Source_Code_Location, ok: bool) {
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
	gui.node_open(ui, "text", {}, {text_color = THEME.text, font_size = THEME.font_size}, s, key, loc)
	gui.node_close(ui)
}

button :: proc(ui: ^gui.Ui, label: string, key: u64 = 0, loc := #caller_location) -> gui.Response {
	style := gui.Style {
		padding = {left = gui.px(12), right = gui.px(12), top = gui.px(6), bottom = gui.px(6)},
	}
	n := gui.node_open(ui, "button", style, {}, label, key, loc)
	r := gui.response(ui, n)
	bg := THEME.button_bg
	if .Hovered in r do bg = THEME.button_hover
	if .Pressed in r do bg = THEME.button_press
	gui.node_set_visual(
		ui,
		n,
		{
			bg = bg,
			radius = THEME.radius,
			text_color = THEME.text,
			font_size = THEME.font_size,
			cursor = .Pointer,
			flags = {.Hit, .Focusable},
		},
	)
	gui.node_close(ui)
	return r
}
