package ui_components

import ui ".."

MAX_PALETTE_CHIPS :: 8
MAX_PALETTE_ROWS :: 16

Command_Palette_Chip :: struct {
	label:  string,
	active: bool,
	index:  int,
}

Command_Palette_Row_Kind :: enum u8 {
	Header,
	Action,
	Tab,
	Session,
}

Command_Palette_Row :: struct {
	kind:        Command_Palette_Row_Kind,
	index:       int,
	title:       string,
	subtitle:    string,
	shortcut:    string,
	badge_left:  string,
	right_text:  string,
	right_color: [4]f32,
	dot_color:   [4]f32,
	selected:    bool,
	hovered:     bool,
}

Command_Palette_Props :: struct {
	screen_w:      f32,
	screen_h:      f32,
	scale:         f32,
	anim:          Modal_Anim,
	chips:         []Command_Palette_Chip,
	query:         string,
	cursor:        int,
	sel_start:     int,
	sel_end:       int,
	has_sel:       bool,
	placeholder:   string,
	rows:          []Command_Palette_Row,
	total_rows:    int,
	visible_cap:   int,
	scroll_offset: int,
	empty_text:    string,
	hints:         [][2]string,
	measure:       Text_Measure,
}

Resolved_Palette_Row :: struct {
	index:     int,
	row_box:   ui.Ui_Box,
	right_box: ui.Ui_Box,
	title_box: ui.Ui_Box,
	badge_box: ui.Ui_Box,
	has_right: bool,
	has_badge: bool,
}

Resolved_Command_Palette :: struct {
	visible:       bool,
	ease:          f32,
	modal_box:     ui.Ui_Box,
	chip_boxes:    [MAX_PALETTE_CHIPS]ui.Ui_Box,
	chip_count:    int,
	search_box:    ui.Ui_Box,
	search_in_box: ui.Ui_Box,
	list_box:      ui.Ui_Box,
	rows:          [MAX_PALETTE_ROWS]Resolved_Palette_Row,
	row_count:     int,
	scrollbar_box: ui.Ui_Box,
	has_scrollbar: bool,
	footer_box:    ui.Ui_Box,
}
