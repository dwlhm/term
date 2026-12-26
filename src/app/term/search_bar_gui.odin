package term

// Search Bar (Cmd+F) rendered on packages/gui + gui_widgets.text_field.

import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"

Search_Bar_Result :: struct {
	changed:     bool,
	submit_next: bool,
	submit_prev: bool,
	close:       bool,
}

@(private = "file")
SEARCH_BG :: gui.Color(0x1E1E2EFF) // Catppuccin Mocha base
@(private = "file")
SEARCH_BORDER :: gui.Color(0x45475AFF) // surface1
@(private = "file")
SEARCH_FOCUS_BORDER :: gui.Color(0x89B4FAFF) // blue
@(private = "file")
SEARCH_TOP_HIGHLIGHT :: gui.Color(0xFFFFFF1A)
@(private = "file")
SEARCH_BOTTOM_SHADE :: gui.Color(0x00000059)
@(private = "file")
SEARCH_SHADOW :: gui.Shadow{offset = {0, 6}, blur = 18, spread = 0, color = 0x00000080}
@(private = "file")
SEARCH_TEXT :: gui.Color(0xCDD6F4FF) // text
@(private = "file")
SEARCH_PLACEHOLDER :: gui.Color(0x6C7086FF) // overlay0
@(private = "file")
SEARCH_SELECTION :: gui.Color(0x89B4FA59) // blue 35%
@(private = "file")
SEARCH_MATCH_OK :: gui.Color(0xA6E3A1FF) // green
@(private = "file")
SEARCH_MATCH_NONE :: gui.Color(0xA6ADC8FF) // subtext0
@(private = "file")
SEARCH_TRANSPARENT :: gui.Color(0xFFFFFF00)

@(private = "file")
SEARCH_BAR_MAX_W :: f32(360)
@(private = "file")
SEARCH_BAR_H :: f32(34)
@(private = "file")
SEARCH_BAR_MARGIN_X :: f32(20)
@(private = "file")
SEARCH_BAR_MARGIN_Y :: f32(10)
@(private = "file")
SEARCH_BAR_RADIUS :: f32(8)

gui_search_bar_build :: proc(ui: ^gui.Ui, search: ^Search_State, top_y: f32) -> (res: Search_Bar_Result, shown: bool) {
	if ui == nil || search == nil || !search.active do return {}, false
	bar_w := min(SEARCH_BAR_MAX_W, max(f32(0), ui.width - SEARCH_BAR_MARGIN_X * 2))
	if bar_w <= 40 do return {}, false

	x := max(f32(0), ui.width - bar_w - SEARCH_BAR_MARGIN_X)
	y := top_y + SEARCH_BAR_MARGIN_Y

	has_query := len(search.query_buf) > 0
	status := "1/1" if (has_query && search.has_match) else "0/0"
	status_col := SEARCH_MATCH_OK if (has_query && search.has_match) else SEARCH_MATCH_NONE
	status_w := max(f32(24), gui.measure_text(ui, status, 11).x + 4)

	bar_style := gui.Style {
		position    = .Absolute,
		inset       = {left = gui.px(x), top = gui.px(y)},
		width       = gui.px(bar_w),
		height      = gui.px(SEARCH_BAR_H),
		padding     = {left = gui.px(6), right = gui.px(12)},
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(6),
	}
	bar_vis := gui.Visual {
		bg            = SEARCH_BG,
		top_highlight = SEARCH_TOP_HIGHLIGHT,
		bottom_shade  = SEARCH_BOTTOM_SHADE,
		border_color  = SEARCH_BORDER,
		border_width  = 1,
		radius        = SEARCH_BAR_RADIUS,
		shadow        = SEARCH_SHADOW,
		flags         = {.Hit},
	}
	capsule := gui.node_open(ui, "search_bar", bar_style, bar_vis)
	defer gui.node_close(ui)

	opts := gui_widgets.Text_Field_Options {
		placeholder       = "Find in scrollback…",
		max_len           = 256,
		style             = {grow = 1, min_width = gui.px(0), height = gui.px(SEARCH_BAR_H - 4)},
		bg                = SEARCH_TRANSPARENT,
		border_color      = SEARCH_TRANSPARENT,
		focus_ring        = SEARCH_TRANSPARENT,
		text_color        = SEARCH_TEXT,
		placeholder_color = SEARCH_PLACEHOLDER,
		selection_color   = SEARCH_SELECTION,
		caret_color       = SEARCH_TEXT,
		caret_width       = 1.5,
		font_size         = 13,
	}
	r := gui_widgets.text_field(ui, &search.query_buf, opts)
	if .Changed in r do res.changed = true
	if .Focused in r {
		bar_vis.border_color = SEARCH_FOCUS_BORDER
		gui.node_set_visual(ui, capsule, bar_vis)
	}

	if capsule != gui.NONE && ui.frames[ui.cur].tree.count > int(capsule) + 1 {
		field := capsule + 1
		if search.focus_requested {
			gui.focus_set(ui, field)
			search.focus_requested = false
		}
		if composing, _ := gui.preedit(ui); len(composing) == 0 {
			for ev in gui.node_events(ui, field) {
				key_ev, is_key := ev.(keymap.Key_Event)
				if !is_key || !key_ev.down do continue
				if key_ev.key == keymap.K_ESCAPE {
					res.close = true
				} else if key_ev.key == keymap.K_ENTER {
					if .Shift in key_ev.mods do res.submit_prev = true
					else do res.submit_next = true
				}
			}
		}
	}

	status_style := gui.Style {
		min_width   = gui.px(status_w),
		align_items = .Center,
		justify     = .End,
		shrink      = 0,
	}
	gui.node_open(ui, "search_status", status_style, {})
	gui.node_open(ui, "search_status_text", {}, {text_color = status_col, font_size = 11}, status)
	gui.node_close(ui)
	gui.node_close(ui)
	return res, true
}
