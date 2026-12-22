package ui_components

import ui ".."
import "../splits"

TAB_DRAG_THRESHOLD :: f32(4.0)
MAX_RESOLVED_TABS  :: 64
TAB_BAR_ITEM_H     :: f32(28.0)
TAB_BAR_ITEM_W     :: f32(164.0)
TAB_BAR_ITEM_GAP   :: f32(6.0)

Tab_Drag_Phase :: enum u8 {
	Idle,
	Pressed,
	Reorder,
	Dock_Split,
	Detach_Window,
	Fly_Back,
}

Tab_Presentation :: enum u8 {
	Hidden,
	In_Strip,
	Floating,
	Single_Title,
}

Tab_Progress_State :: enum u8 {
	None,
	Normal,
	Error,
	Indeterminate,
	Paused,
}

Tab_Progress :: struct {
	state: Tab_Progress_State,
	value: u8,
}

Tab_Item_Props :: struct {
	id:               u32,
	title:            string,
	cwd:              string, // shortened folder ("where") shown in single-tab title mode (`where` is an Odin keyword)
	icon:             string,
	keycap:           string,
	tooltip:          string,
	active:           bool,
	hovered:          bool,
	close_hovered:    bool,
	renaming:         bool,
	rename_text:      string,
	rename_cursor:    int,
	rename_sel_start: int,
	rename_sel_end:   int,
	rename_has_sel:   bool,
	slot_offset_x:    f32,
	status:           Group_Label_Status,
	progress:         Tab_Progress,
	unread:           u32,
	blocked:          bool,
}

Tab_Drag_Props :: struct {
	phase:          Tab_Drag_Phase,
	tab_idx:        int,
	drop_animating: bool,
	drop_tab_idx:   int,
	drop_offset_x:  f32,
	offset_x:       f32,
	card_x:         f32,
	card_y:         f32,
	lift:           f32,
	gap_scale:      f32,
	drop_zone:      splits.Split_Drop_Zone,
	preview_rect:   [4]f32,
	preview_alpha:  f32,
}

Tab_Bar_Props :: struct {
	screen_w:          f32,
	bar_h:             f32,
	offset_y:          f32,
	alpha:             f32,
	scale:             f32,
	interactive:       bool,
	is_fullscreen:     bool,
	traffic_clearance: f32,
	window_margin:     f32,
	scroll_offset:     f32,
	cmd_held:          bool,
	tabs:              []Tab_Item_Props,
	drag:              Tab_Drag_Props,
	new_tab_hovered:   bool,
	overview_open:     bool,
	overview_hovered:  bool,
	pill_label:        string,
	pill_attention:    int,
	pill_busy:         bool,
	pill_active:       bool,
	pill_hovered:      bool,
	close_shortcut:    string,
	groups:            []Group_Label_Props,
	measure:           Text_Measure,
}

Resolved_Tab_Item :: struct {
	index:            int,
	id:               u32,
	presentation:     Tab_Presentation,
	card_box:         ui.Ui_Box,
	keycap_box:       ui.Ui_Box,
	icon_box:         ui.Ui_Box,
	glyph_box:        ui.Ui_Box,
	title_box:        ui.Ui_Box,
	where_box:        ui.Ui_Box,
	close_box:        ui.Ui_Box,
	badge_box:        ui.Ui_Box,
	status_box:       ui.Ui_Box,
	progress_box:     ui.Ui_Box,
	progress_fill_w:  f32,
	status_glyph:     Tab_Status_Glyph,
	status_color:     [4]f32,
	status_word:      string,
	show_keycap:      bool,
	show_icon:        bool,
	show_glyph:       bool,
	show_where:       bool,
	show_close:       bool,
	show_badge:       bool,
	show_status_word: bool,
	is_hovered:       bool,
	is_close_hovered: bool,
	is_dragged:       bool,
	bg_color:         [4]f32,
}

Resolved_Tab_Bar :: struct {
	bar_box:           ui.Ui_Box,
	strip_box:         ui.Ui_Box,
	overview_box:      ui.Ui_Box,
	new_tab_box:       ui.Ui_Box,
	pill_box:          ui.Ui_Box,
	tab_y:             f32,
	tab_h:             f32,
	tab_w:             f32,
	tab_gap:           f32,
	items:             [MAX_RESOLVED_TABS]Resolved_Tab_Item,
	item_count:        int,
	leads:             [MAX_RESOLVED_TABS]f32,
	trays:             [MAX_RESOLVED_TABS]Resolved_Group_Tray,
	tray_count:        int,
	labels:            [MAX_RESOLVED_TABS]Resolved_Group_Label,
	label_count:       int,
	floating_idx:      int,
	close_tooltip_idx: int,
	hover_tooltip_idx: int,
	single_mode:       bool,
	visible:           bool,
}
