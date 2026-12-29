package term

// Search Bar (Cmd+F) rendered on packages/gui + gui_widgets.text_field.
// Look and sizes follow the FocusFind artboard (9b).

import "core:fmt"
import "core:math"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"

Search_Bar_Result :: struct {
	changed:     bool,
	submit_next: bool,
	submit_prev: bool,
	close:       bool,
}

// Colors (Catppuccin Mocha)
@(private = "file")
SEARCH_BG :: gui.Color(0x313244FF) // surface0
@(private = "file")
SEARCH_BORDER :: gui.Color(0x45475AFF) // surface1
@(private = "file")
SEARCH_FOCUS_BORDER :: gui.Color(0x89B4FAFF) // blue
@(private = "file")
SEARCH_SHADOW :: gui.Shadow{offset = {0, 2}, blur = 8, spread = 0, color = 0x00000066}
@(private = "file")
SEARCH_TEXT :: gui.Color(0xCDD6F4FF) // text
@(private = "file")
SEARCH_PLACEHOLDER :: gui.Color(0x7F849CFF) // overlay1
@(private = "file")
SEARCH_SELECTION :: gui.Color(0x89B4FA59) // blue 35%
@(private = "file")
SEARCH_MUTED :: gui.Color(0xA6ADC8FF) // subtext0: lens and status
@(private = "file")
SEARCH_NO_RESULTS :: gui.Color(0xF38BA8FF) // red
@(private = "file")
SEARCH_BUTTON_BG :: gui.Color(0x45475AFF) // surface1
@(private = "file")
SEARCH_BUTTON_HOVER_BG :: gui.Color(0x585B70FF) // surface2
// A disabled button is the whole button at 40% over SEARCH_BG. The colors are
// blended here because node opacity would show where two strokes overlap.
@(private = "file")
SEARCH_BUTTON_OFF_BG :: gui.Color(0x393A4DFF)
@(private = "file")
SEARCH_BUTTON_OFF_ICON :: gui.Color(0x6F748AFF)
@(private = "file")
SEARCH_TRANSPARENT :: gui.Color(0xFFFFFF00)

// Capsule
SEARCH_BAR_H :: f32(28)
@(private = "file")
SEARCH_BAR_INSET :: f32(8) // from the edges of the pane area
SEARCH_POPUP_GAP :: f32(6) // gap between search bar and popup close/minimize pill
@(private = "file")
SEARCH_POPUP_MIN_W :: f32(180) // fall back to pane-area corner when less room left of pill
@(private = "file")
SEARCH_BAR_MIN_W :: f32(40)
@(private = "file")
SEARCH_BAR_PAD_LEFT :: f32(10)
@(private = "file")
SEARCH_BAR_PAD_RIGHT :: f32(3)
@(private = "file")
SEARCH_BORDER_W :: f32(1)
@(private = "file")
SEARCH_FOCUS_BORDER_W :: f32(1.5)
@(private = "file")
SEARCH_FONT :: f32(12)
@(private = "file")
SEARCH_CARET_W :: f32(1)
@(private = "file")
SEARCH_FIELD_W :: f32(166) // 150 of text; text_field pads 8 on both sides, which are the gaps beside it
@(private = "file")
SEARCH_STATUS_FONT :: f32(11)
@(private = "file")
SEARCH_STATUS_MIN_W :: f32(38)

// Icons. Layout snaps boxes to whole pixels, so sizes here are whole and the
// fractional positions go in Visual.offset, which is not snapped.
@(private = "file")
SEARCH_STROKE_W :: f32(1) // 1.3 to 1.5 on the artboard

// Lens: a 14-unit drawing shown at 13 px
@(private = "file")
LENS_SIZE :: f32(13)
@(private = "file")
LENS_SCALE :: LENS_SIZE / 14
@(private = "file")
LENS_RING_W :: 1.5 * LENS_SCALE
@(private = "file")
LENS_RING_SIZE :: f32(9) // 10 units
@(private = "file")
LENS_RING_CENTER :: 6 * LENS_SCALE
@(private = "file")
LENS_HANDLE_CENTER :: 10.7 * LENS_SCALE
@(private = "file")
LENS_HANDLE_REACH :: 3 * LENS_SCALE

// Buttons
@(private = "file")
SEARCH_BUTTON :: f32(22)
@(private = "file")
SEARCH_BUTTON_GAP :: f32(4)
@(private = "file")
SEARCH_BUTTONS_MARGIN :: f32(8)
@(private = "file")
SEARCH_CHEVRON_REACH :: f32(3) // each arm's extent on x and y
@(private = "file")
SEARCH_CROSS_REACH :: f32(6)

@(private = "file")
Search_Button :: enum u8 {
	Older,
	Newer,
	Close,
}

// search_bar_beside_placement returns the right inset, top y, and max width when
// placing the search capsule beside a popup's close/minimize pill. Returns ok = false
// when there is not enough room to the left of the pill.
search_bar_beside_placement :: proc "contextless" (
	ui_w: f32,
	beside_pill: gui.Layout_Rect,
) -> (right_inset, top_y, max_w: f32, ok: bool) {
	if beside_pill.w <= 0 || beside_pill.h <= 0 do return 0, 0, 0, false
	right_edge := beside_pill.x - SEARCH_POPUP_GAP
	max_w = right_edge - WINDOW_MARGIN
	if max_w < SEARCH_POPUP_MIN_W do return 0, 0, 0, false
	right_inset = max(WINDOW_MARGIN, ui_w - right_edge)
	top_y = beside_pill.y + (beside_pill.h - SEARCH_BAR_H) / 2
	return right_inset, top_y, max_w, true
}

// gui_search_bar_build puts the bar in a corner of the pane area, lift further away from its top
// or bottom edge. When beside_pill is non-empty and has room on its left, it sits level with and
// immediately left of the popup's close/minimize pill.
gui_search_bar_build :: proc(
	ui: ^gui.Ui,
	search: ^Search_State,
	top_y: f32,
	corner := gui_widgets.Corner.Top_Right,
	lift: f32 = 0,
	beside_pill: gui.Layout_Rect = {},
) -> (res: Search_Bar_Result, shown: bool) {
	if ui == nil || search == nil || !search.active do return {}, false
	margin := WINDOW_MARGIN + SEARCH_BAR_INSET
	max_w := ui.width - margin * 2

	inset: gui.Sides
	if r_ins, py, p_max_w, ok := search_bar_beside_placement(ui.width, beside_pill); ok {
		inset.right = gui.px(r_ins)
		inset.top = gui.px(py)
		max_w = p_max_w
	} else {
		switch corner {
		case .Top_Right, .Bottom_Right: inset.right = gui.px(margin)
		case .Top_Left, .Bottom_Left:   inset.left = gui.px(margin)
		}
		switch corner {
		// Full screen has no top bar; the panes then start at the window margin.
		case .Top_Right, .Top_Left:       inset.top = gui.px(max(top_y, WINDOW_MARGIN) + SEARCH_BAR_INSET + lift)
		case .Bottom_Right, .Bottom_Left: inset.bottom = gui.px(margin + lift)
		}
	}
	if max_w <= SEARCH_BAR_MIN_W do return {}, false

	// Read before the field takes this frame's typing: has_match is about the
	// query as it was searched last.
	has_query := len(search.query_buf) > 0
	has_match := has_query && search.has_match
	bar_style := gui.Style {
		position    = .Absolute,
		inset       = inset,
		max_width   = gui.px(max_w),
		height      = gui.px(SEARCH_BAR_H),
		padding     = {left = gui.px(SEARCH_BAR_PAD_LEFT), right = gui.px(SEARCH_BAR_PAD_RIGHT)},
		direction   = .Row,
		align_items = .Center,
	}
	p := term_palette()
	border_col := term_color(p.border_strong if p.scheme == .Light else p.surface_raised)
	bar_vis := gui.Visual {
		bg           = term_color(p.surface),
		border_color = border_col,
		border_width = SEARCH_BORDER_W,
		radius       = SEARCH_BAR_H / 2,
		shadow       = term_shadow(p.shadow_sm),
		flags        = {.Hit},
	}
	capsule := gui.node_open(ui, "search_bar", bar_style, bar_vis)
	defer gui.node_close(ui)

	opts := gui_widgets.Text_Field_Options {
		placeholder       = "Find",
		max_len           = 256,
		style             = {width = gui.px(SEARCH_FIELD_W), min_width = gui.px(0), margin = {left = gui.px(LENS_SIZE)}},
		bg                = SEARCH_TRANSPARENT,
		border_color      = SEARCH_TRANSPARENT,
		focus_ring        = SEARCH_TRANSPARENT,
		text_color        = term_color(p.text),
		placeholder_color = term_color(p.text_faint if p.scheme == .Light else 0x7F849CFF),
		selection_color   = term_color(p.accent_selection),
		caret_color       = term_color(p.text),
		caret_width       = SEARCH_CARET_W,
		font_size         = SEARCH_FONT,
	}
	r := gui_widgets.text_field(ui, &search.query_buf, opts)
	if .Changed in r do res.changed = true
	if .Focused in r {
		bar_vis.border_color = term_color(p.accent)
		bar_vis.border_width = SEARCH_FOCUS_BORDER_W
		gui.node_set_visual(ui, capsule, bar_vis)
	}

	// Nodes are numbered in the order they open, so the field follows the capsule.
	field := gui.NONE
	if capsule != gui.NONE && ui.frames[ui.cur].tree.count > int(capsule) + 1 {
		field = capsule + 1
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

	_search_lens(ui)

	status_buf: [32]u8
	status, status_color := "", term_color(p.text_muted)
	if has_match {
		if search.match_count > 0 && search.match_index > 0 {
			status = fmt.bprintf(status_buf[:], "%d/%d", search.match_index, search.match_count)
		} else {
			status = "Found"
		}
	} else if has_query {
		status, status_color = "No results", term_color(p.danger)
	}
	status_style := gui.Style {
		min_width   = gui.px(SEARCH_STATUS_MIN_W),
		align_items = .Center,
		justify     = .End,
		shrink      = 0,
	}
	gui.node_open(ui, "search_status", status_style, {})
	gui.node_open(ui, "search_status_text", {}, {text_color = status_color, font_size = SEARCH_STATUS_FONT}, status)
	gui.node_close(ui)
	gui.node_close(ui)

	buttons_style := gui.Style {
		direction  = .Row,
		column_gap = gui.px(SEARCH_BUTTON_GAP),
		margin     = {left = gui.px(SEARCH_BUTTONS_MARGIN)},
		shrink     = 0,
	}
	gui.node_open(ui, "search_buttons", buttons_style, {})
	defer gui.node_close(ui)
	// Older output is above, so the up arrow steps back and the down arrow forward.
	if _search_button(ui, .Older, has_match, field) do res.submit_prev = true
	if _search_button(ui, .Newer, has_match, field) do res.submit_next = true
	if _search_button(ui, .Close, true, field) do res.close = true
	return res, true
}

@(private = "file")
_search_lens :: proc(ui: ^gui.Ui) {
	muted := term_color(term_palette().text_muted)
	origin := [2]f32{SEARCH_BAR_PAD_LEFT, (SEARCH_BAR_H - LENS_SIZE) / 2}
	style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(LENS_RING_SIZE),
		height   = gui.px(LENS_RING_SIZE),
	}
	ring := gui.Visual {
		border_color = muted,
		border_width = LENS_RING_W,
		radius       = LENS_RING_SIZE / 2,
		offset       = origin + LENS_RING_CENTER - LENS_RING_SIZE / 2,
	}
	gui.node_open(ui, "search_lens", style, ring)
	gui.node_close(ui)
	_search_stroke(ui, origin + LENS_HANDLE_CENTER, LENS_HANDLE_REACH, false, muted, 0)
}

// _search_button draws one round button and reports a click on it. The press
// keeps focus in field, so typing and Enter go on after a click. A disabled
// button still takes the pointer, so the click does not reach the pane below.
@(private = "file")
_search_button :: proc(ui: ^gui.Ui, button: Search_Button, enabled: bool, field: u32) -> (clicked: bool) {
	p := term_palette()
	style := gui.Style {
		width  = gui.px(SEARCH_BUTTON),
		height = gui.px(SEARCH_BUTTON),
		shrink = 0,
	}
	n := gui.node_open(ui, "search_button", style, {}, key = u64(button))
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	if .Pressed in r || .Clicked in r do gui.focus_set(ui, field)

	visual := gui.Visual {
		bg     = term_color(p.disabled_btn_bg),
		radius = SEARCH_BUTTON / 2,
		flags  = {.Hit},
	}
	icon := term_color(p.disabled_icon)
	if enabled {
		visual.bg = term_color(p.surface_hover) if .Hovered in r else term_color(p.surface_raised)
		visual.cursor = .Pointer
		icon = term_color(p.text)
	}
	gui.node_set_visual(ui, n, visual)

	center := f32(SEARCH_BUTTON / 2)
	switch button {
	case .Older, .Newer:
		arm := SEARCH_CHEVRON_REACH / 2
		up := button == .Older
		_search_stroke(ui, {center - arm, center}, SEARCH_CHEVRON_REACH, up, icon, 0)
		_search_stroke(ui, {center + arm, center}, SEARCH_CHEVRON_REACH, !up, icon, 1)
	case .Close:
		_search_stroke(ui, center, SEARCH_CROSS_REACH, false, icon, 0)
		_search_stroke(ui, center, SEARCH_CROSS_REACH, true, icon, 1)
	}
	return enabled && .Clicked in r
}

// _search_stroke draws a 45 degree line with round caps around center (in the
// parent's box). reach is how far it runs on each axis, caps not counted.
@(private = "file")
_search_stroke :: proc(ui: ^gui.Ui, center: [2]f32, reach: f32, rising: bool, color: gui.Color, key: u64) {
	size := [2]f32{math.round(reach * math.SQRT_TWO + SEARCH_STROKE_W), SEARCH_STROKE_W}
	style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(0), top = gui.px(0)},
		width    = gui.px(size.x),
		height   = gui.px(size.y),
	}
	visual := gui.Visual {
		bg       = color,
		radius   = SEARCH_STROKE_W / 2,
		offset   = center - size / 2,
		rotation = f32(-math.PI / 4) if rising else f32(math.PI / 4),
	}
	gui.node_open(ui, "search_stroke", style, visual, key = key)
	gui.node_close(ui)
}
