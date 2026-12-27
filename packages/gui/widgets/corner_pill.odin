package gui_widgets

// Generic status pill that sits in a corner of a caller-supplied rect, and that
// the user moves to another corner by dragging it.
//
//	res := w.corner_pill(ui, {bounds = rect, corner = at, mark = .Cross, label = "failed", color = red}, key = id)
//	if res.dropped do at = res.target
//
// Contract notes:
//   - While it is dragged, the four corners show as drop targets and the pill
//     follows the pointer. Neither costs a layout: the nodes of the targets are
//     always there, without a look, and the pill moves by Visual.offset.
//   - A press that goes no further than CORNER_PILL_DRAG_SLOP is not a drag.
//   - The host owns the corner. In the frame of the drop the pill is already
//     drawn at the target, so it does not jump back until the host has moved it.
//   - The targets are at the corners themselves, whatever Corner_Pill_Props.lift.
//
// Zero Term concepts; no steady-state heap allocations.

import "core:math"
import gui ".."

// Corner is where in its bounds something floats.
Corner :: enum u8 {
	Top_Right,
	Top_Left,
	Bottom_Left,
	Bottom_Right,
}

// corner_rect puts a box of size in a corner of bounds, margin away from both
// edges, and lift further away from the top or bottom one.
corner_rect :: proc "contextless" (bounds: gui.Layout_Rect, size: [2]f32, corner: Corner, margin: f32, lift: f32 = 0) -> gui.Layout_Rect {
	r := gui.Layout_Rect{bounds.x + margin, bounds.y + margin + lift, size.x, size.y}
	if corner == .Top_Right || corner == .Bottom_Right do r.x = bounds.x + bounds.w - size.x - margin
	if corner == .Bottom_Left || corner == .Bottom_Right do r.y = bounds.y + bounds.h - size.y - margin - lift
	return r
}

// corner_nearest is the corner of the quarter of bounds that pos is in.
corner_nearest :: proc "contextless" (bounds: gui.Layout_Rect, pos: [2]f32) -> Corner {
	left := pos.x < bounds.x + bounds.w / 2
	if pos.y < bounds.y + bounds.h / 2 do return .Top_Left if left else .Top_Right
	return .Bottom_Left if left else .Bottom_Right
}

CORNER_PILL_HEIGHT :: f32(28)
CORNER_PILL_MARGIN :: f32(8) // from the edges of bounds
CORNER_PILL_DRAG_SLOP :: f32(3)

@(private = "file")
PILL_PAD_X :: f32(11)
@(private = "file")
PILL_GAP :: f32(6)
@(private = "file")
PILL_FONT :: f32(11)
@(private = "file")
PILL_CROSS_FONT :: f32(14)
@(private = "file")
PILL_CROSS :: "×"
@(private = "file")
PILL_DOT :: f32(7)
@(private = "file")
PILL_DRAG_TILT :: f32(-0.035) // -2 degrees
@(private = "file")
TARGET_SIZE :: [2]f32{104, 28}
@(private = "file")
TARGET_BORDER_W :: f32(1.5)

Corner_Pill_Theme :: struct {
	bg:            gui.Color,
	border:        gui.Color,
	top_highlight: gui.Color,
	shadow:        gui.Shadow,
	drag_border:   gui.Color,
	drag_shadow:   gui.Shadow,
	detail_text:   gui.Color,
	target_border: gui.Color,
	active_border: gui.Color, // of the target the pill would drop on
	active_bg:     gui.Color,
}

CORNER_PILL_THEME_DEFAULT :: Corner_Pill_Theme {
	bg            = 0x313244FF, // Catppuccin Mocha surface0
	border        = 0xFFFFFF0F, // 0.06
	top_highlight = 0xFFFFFF14, // 0.08
	shadow        = {offset = {0, 2}, blur = 8, color = 0x00000066}, // 0.40
	drag_border   = 0xFFFFFF1A, // 0.10
	drag_shadow   = {offset = {0, 10}, blur = 24, color = 0x00000099}, // 0.60
	detail_text   = 0xA6ADC8FF, // subtext0
	target_border = 0x585B70FF, // surface2
	active_border = 0x89B4FAFF, // blue
	active_bg     = 0x89B4FA24, // blue, 0.14
}

Corner_Pill_Mark :: enum u8 {
	None,
	Dot,
	Cross,
}

Corner_Pill_Props :: struct {
	bounds: gui.Layout_Rect,
	corner: Corner,
	lift:   f32, // extra room between the pill and the top or bottom edge, for what is stacked there
	mark:   Corner_Pill_Mark,
	label:  string,
	color:  gui.Color, // of mark and label
	detail: string, // after the label, muted; may be empty
	theme:  Maybe(Corner_Pill_Theme), // nil = CORNER_PILL_THEME_DEFAULT
}

Corner_Pill_Result :: struct {
	shown:    bool, // false without a label or room for the pill
	dragging: bool,
	dropped:  bool, // a drag ended in this frame
	target:   Corner, // while dragging and when dropped
}

@(private = "file")
Pill_Drag :: struct {
	held:  bool,
	moved: bool, // past the slop: it stays a drag, even back at its start
}

// pill_width is the width of the whole pill. gui measures text as Regular, in
// layout too, so this is what layout makes of the same content.
@(private = "file")
pill_width :: proc(ui: ^gui.Ui, props: ^Corner_Pill_Props) -> f32 {
	w := 2 * PILL_PAD_X + gui.measure_text(ui, props.label, PILL_FONT).x
	switch props.mark {
	case .None:
	case .Dot:   w += PILL_DOT + PILL_GAP
	case .Cross: w += gui.measure_text(ui, PILL_CROSS, PILL_CROSS_FONT).x + PILL_GAP
	}
	if len(props.detail) > 0 do w += PILL_GAP + gui.measure_text(ui, props.detail, PILL_FONT).x
	return math.ceil(w)
}

// pill_drag follows the press on n, the pill.
@(private = "file")
pill_drag :: proc(ui: ^gui.Ui, n: u32, bounds: gui.Layout_Rect, res: ^Corner_Pill_Result) -> (offset: [2]f32) {
	st := gui.state(ui, n, Pill_Drag)
	if st == nil do return
	held := gui.node_active(ui, n)
	if !held && !(st.held && ui.mouse_released) {
		st^ = {}
		return
	}
	pos := gui.mouse_pos(ui)
	offset = pos - ui.press_pos
	if !st.held do st.moved = false
	st.held = held
	st.moved ||= offset.x * offset.x + offset.y * offset.y > CORNER_PILL_DRAG_SLOP * CORNER_PILL_DRAG_SLOP
	if !st.moved do return {}
	res.dragging, res.dropped = held, !held
	res.target = corner_nearest(bounds, pos)
	return offset
}

corner_pill :: proc(ui: ^gui.Ui, props: Corner_Pill_Props, key: u64 = 0, loc := #caller_location) -> (res: Corner_Pill_Result) {
	props := props
	if ui == nil || len(props.label) == 0 do return
	max_w := props.bounds.w - 2 * CORNER_PILL_MARGIN
	if max_w <= CORNER_PILL_HEIGHT || props.bounds.h < CORNER_PILL_HEIGHT + 2 * CORNER_PILL_MARGIN + props.lift do return
	theme := props.theme.? or_else CORNER_PILL_THEME_DEFAULT
	res.shown = true

	whole := pill_width(ui, &props)
	size := [2]f32{min(whole, max_w), CORNER_PILL_HEIGHT}
	rest := corner_rect(props.bounds, size, props.corner, CORNER_PILL_MARGIN, props.lift)

	// Without a size: it only gives the parts below ids of their own.
	gui.node_open(ui, "corner_pill_root", panel_at({}), {}, key = key, loc = loc)
	defer gui.node_close(ui)

	// Below the pill, so before it; whether they show is known only after it.
	targets: [Corner]u32
	target_size := [2]f32{min(TARGET_SIZE.x, max_w), TARGET_SIZE.y}
	for &target, corner in targets {
		at := corner_rect(props.bounds, target_size, corner, CORNER_PILL_MARGIN)
		target = gui.node_open(ui, "corner_pill_target", panel_at(at), {}, key = u64(corner))
		gui.node_close(ui)
	}

	style := panel_at(rest)
	style.align_items = .Center
	style.column_gap = gui.px(PILL_GAP)
	style.padding = {left = gui.px(PILL_PAD_X), right = gui.px(PILL_PAD_X)}
	n := gui.node_open(ui, "corner_pill", style, {})
	defer gui.node_close(ui)

	visual := gui.Visual {
		bg            = theme.bg,
		top_highlight = theme.top_highlight,
		border_color  = theme.border,
		border_width  = 1,
		radius        = CORNER_PILL_HEIGHT / 2,
		shadow        = theme.shadow,
		cursor        = .Pointer,
		flags         = {.Hit, .Clip} if whole > max_w else {.Hit},
	}
	offset := pill_drag(ui, n, props.bounds, &res)
	if res.dragging {
		visual.offset = offset
		visual.rotation = PILL_DRAG_TILT
		visual.border_color = theme.drag_border
		visual.shadow = theme.drag_shadow
		for target, corner in targets {
			active := corner == res.target
			gui.node_set_visual(ui, target, {
				bg           = theme.active_bg if active else 0,
				border_color = theme.active_border if active else theme.target_border,
				border_width = TARGET_BORDER_W,
				radius       = TARGET_SIZE.y / 2,
			})
		}
	} else if res.dropped {
		// The host may lift it differently there; that shows in the next frame.
		to := corner_rect(props.bounds, size, res.target, CORNER_PILL_MARGIN, props.lift if res.target == props.corner else 0)
		visual.offset = {to.x - rest.x, to.y - rest.y}
	}
	gui.node_set_visual(ui, n, visual)

	switch props.mark {
	case .None:
	case .Dot:
		gui.node_open(ui, "corner_pill_dot", {width = gui.px(PILL_DOT), height = gui.px(PILL_DOT), shrink = 0}, {bg = props.color, radius = PILL_DOT / 2})
		gui.node_close(ui)
	case .Cross:
		label(ui, PILL_CROSS, props.color, PILL_CROSS_FONT)
	}
	label(ui, props.label, props.color, PILL_FONT, .Semi_Bold)
	if len(props.detail) > 0 do label(ui, props.detail, theme.detail_text, PILL_FONT)
	return res
}
