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
import "core:time"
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
PILL_PAD_RIGHT :: f32(3)
@(private = "file")
PILL_GRIP_PAD_LEFT :: f32(9)
@(private = "file")
PILL_GAP :: f32(6)
@(private = "file")
PILL_ACTION_GAP :: f32(4)
@(private = "file")
PILL_ACTION_BUTTON :: f32(22)
@(private = "file")
PILL_ACTION_FONT :: f32(13)
@(private = "file")
PILL_FONT :: f32(11)
@(private = "file")
PILL_ICON_FONT :: f32(12)
@(private = "file")
PILL_CROSS_FONT :: f32(14)
@(private = "file")
PILL_CROSS :: "×"
@(private = "file")
PILL_DOT :: f32(7)
// Physics constants for drag pendulum tilt, hyperbolic rubber-band, and snap-back spring.
@(private = "file")
PILL_MAX_TILT :: f32(0.09) // ~5.2 deg asymptotic cap for velocity-coupled tilt
@(private = "file")
PILL_TILT_VEL_REF :: f32(650) // px/s at which tilt reaches tanh(1) ≈ 0.76 of max
@(private = "file")
PILL_TILT_OMEGA :: f32(18) // rad/s torsional pendulum frequency
@(private = "file")
PILL_TILT_ZETA :: f32(0.72) // lightly underdamped swing
@(private = "file")
PILL_VEL_TAU :: f32(0.045) // s, frame-rate independent EMA time constant
@(private = "file")
PILL_SNAP_OMEGA :: f32(24) // rad/s corner snap-back frequency
@(private = "file")
PILL_SNAP_ZETA :: f32(0.85) // crisp slight settle
@(private = "file")
PILL_SNAP_THROW :: f32(0.18) // fraction of drag velocity carried into snap spring
@(private = "file")
PILL_SNAP_POS_EPS :: f32(0.25) // px
@(private = "file")
PILL_SNAP_VEL_EPS :: f32(1.0) // px/s
@(private = "file")
PILL_ANGLE_EPS :: f32(0.001) // rad
@(private = "file")
PILL_ANGLE_VEL_EPS :: f32(0.01) // rad/s
@(private = "file")
PILL_FOCUS_OMEGA :: f32(26) // rad/s critically-damped opacity transition on pill hover
@(private = "file")
PILL_FOCUS_EPS :: f32(0.004)
@(private = "file")
PILL_FOCUS_VEL_EPS :: f32(0.01)
@(private = "file")
PILL_RUBBER_LIMIT :: f32(56) // px asymptotic overshoot past bounds
@(private = "file")
PILL_RUBBER_TENSION :: f32(0.55) // initial slope past bounds
@(private = "file")
PILL_ANIM_FRAME :: 16 * time.Millisecond
@(private = "file")
PILL_HINT_H :: f32(20)
@(private = "file")
PILL_HINT_PAD_X :: f32(8)
@(private = "file")
PILL_HINT_FONT :: f32(10)
@(private = "file")
PILL_HINT_GAP :: f32(5)
@(private = "file")
PILL_HINT_MARGIN :: f32(4)
@(private = "file")
TARGET_SIZE :: [2]f32{104, 28}
@(private = "file")
TARGET_BORDER_W :: f32(1.5)
@(private = "file")
TARGET_BORDER_DASH :: [2]f32{5, 4}

Corner_Pill_Theme :: struct {
	bg:              gui.Color,
	border:          gui.Color,
	top_highlight:   gui.Color,
	shadow:          gui.Shadow,
	drag_border:     gui.Color,
	drag_shadow:     gui.Shadow,
	detail_text:     gui.Color,
	target_border:   gui.Color,
	active_border:   gui.Color, // of the target the pill would drop on
	active_bg:       gui.Color,
	grip:            gui.Color,
	button_bg:       gui.Color,
	button_hover_bg: gui.Color,
	button_icon:     gui.Color,
}

CORNER_PILL_THEME_DEFAULT :: Corner_Pill_Theme {
	bg              = 0x313244FF, // Catppuccin Mocha surface0
	border          = 0xFFFFFF0F, // 0.06
	top_highlight   = 0xFFFFFF14, // 0.08
	shadow          = {offset = {0, 2}, blur = 8, color = 0x00000066}, // 0.40
	drag_border     = 0xFFFFFF1A, // 0.10
	drag_shadow     = {offset = {0, 10}, blur = 24, color = 0x00000099}, // 0.60
	detail_text     = 0xA6ADC8FF, // subtext0
	target_border   = 0x585B70FF, // surface2
	active_border   = 0x89B4FAFF, // blue
	active_bg       = 0x89B4FA24, // blue, 0.14
	grip            = 0x7F849CFF, // overlay1
	button_bg       = 0x45475AFF, // surface1
	button_hover_bg = 0x585B70FF, // surface2
	button_icon     = 0xCDD6F4FF, // text
}

Corner_Pill_Mark :: enum u8 {
	None,
	Dot,
	Cross,
	Icon,
}

Corner_Pill_Action_Icon :: enum u8 {
	Text,        // draws Corner_Pill_Action.icon as text
	Plus,        // crisp geometric plus centered in the button
	Overlay_New, // layered floating window card (new overlay/popup)
	Pop_Out,     // box with diagonal arrow exiting top-right (detach/pop out)
	Close,       // crisp geometric X
}

Corner_Pill_Action :: struct {
	icon:       string, // used when kind == .Text
	kind:       Corner_Pill_Action_Icon,
	hint:       string, // short label shown while the button is hovered
	hover_bg:   gui.Color, // 0 = theme.button_hover_bg
	hover_icon: gui.Color, // 0 = theme.button_icon
}

Corner_Pill_Props :: struct {
	bounds:       gui.Layout_Rect,
	corner:       Corner,
	lift:         f32, // extra room between the pill and the top or bottom edge, for what is stacked there
	mark:         Corner_Pill_Mark,
	icon:         string, // Mark.Icon only
	label:        string,
	color:        gui.Color, // of mark and label
	detail:       string, // after the label, muted; may be empty
	actions:         []Corner_Pill_Action, // compact buttons on the inner end
	grip_hint:       string, // optional hover tooltip when hovering the pill grip (not an action button)
	opacity:         Maybe(f32), // nil = 1; outer multiplier (e.g. host enter/exit fade)
	resting_opacity: Maybe(f32), // nil = 1; translucent alpha while pointer is not on the pill
	enter_offset:    [2]f32, // added while idle/entering; ignored during drag/snap
	theme:           Maybe(Corner_Pill_Theme), // nil = CORNER_PILL_THEME_DEFAULT
}

Corner_Pill_Result :: struct {
	shown:          bool, // false without content/actions or room for the pill
	clicked:        bool, // body clicked without dragging
	dragging:       bool,
	dropped:        bool, // a drag ended in this frame
	target:         Corner, // while dragging and when dropped
	action_clicked: bool,
	action_index:   int, // valid when action_clicked
}

@(private = "file")
Pill_State :: struct {
	last_now:    time.Duration,
	last_pos:    [2]f32,
	snap_off:    [2]f32,
	snap_vel:    [2]f32,
	angle:       f32,
	angle_vel:   f32,
	vel_x:       f32,
	focus_t:     f32,
	focus_vel:   f32,
	held:        bool,
	moved:       bool, // past the slop: it stays a drag, even back at its start
	has_time:    bool,
	snapping:    bool,
	has_corner:  bool,
	prev_corner: Corner,
	has_focus:   bool,
}
#assert(size_of(Pill_State) <= gui.STATE_BYTES)

@(private = "file")
PILL_GRIP_COLS :: 2
@(private = "file")
PILL_GRIP_ROWS :: 3
@(private = "file")
PILL_GRIP_DOT :: f32(2)
@(private = "file")
PILL_GRIP_GAP :: f32(2)
@(private = "file")
PILL_GRIP_W :: f32(PILL_GRIP_COLS) * PILL_GRIP_DOT + f32(PILL_GRIP_COLS - 1) * PILL_GRIP_GAP
@(private = "file")
PILL_GRIP_H :: f32(PILL_GRIP_ROWS) * PILL_GRIP_DOT + f32(PILL_GRIP_ROWS - 1) * PILL_GRIP_GAP

// pill_width is the width of the whole pill. gui measures text as Regular, in
// layout too, so this is what layout makes of the same content.
@(private = "file")
pill_width :: proc(ui: ^gui.Ui, props: ^Corner_Pill_Props) -> f32 {
	has_label := len(props.label) > 0
	has_actions := len(props.actions) > 0
	actions_left := has_label && has_actions && (props.corner == .Top_Right || props.corner == .Bottom_Right)
	pad_l := PILL_PAD_RIGHT if actions_left else (PILL_PAD_X if has_label else PILL_GRIP_PAD_LEFT)
	pad_r := PILL_PAD_X if actions_left else (PILL_PAD_RIGHT if has_actions else PILL_PAD_X)
	w := pad_l + pad_r
	if has_label {
		w += gui.measure_text(ui, props.label, PILL_FONT).x
		switch props.mark {
		case .None:
		case .Dot:   w += PILL_DOT + PILL_GAP
		case .Cross: w += gui.measure_text(ui, PILL_CROSS, PILL_CROSS_FONT).x + PILL_GAP
		case .Icon:  if len(props.icon) > 0 do w += gui.measure_text(ui, props.icon, PILL_ICON_FONT).x + PILL_GAP
		}
		if len(props.detail) > 0 do w += PILL_GAP + gui.measure_text(ui, props.detail, PILL_FONT).x
	} else if has_actions {
		w += PILL_GRIP_W
	}
	if has_actions {
		w += PILL_GAP + f32(len(props.actions)) * PILL_ACTION_BUTTON + f32(len(props.actions) - 1) * PILL_ACTION_GAP
	}
	return math.ceil(w)
}

@(private = "file")
pill_grip :: proc(ui: ^gui.Ui, color: gui.Color) {
	style := gui.Style {
		width       = gui.px(PILL_GRIP_W),
		height      = gui.px(PILL_GRIP_H),
		direction   = .Column,
		row_gap     = gui.px(PILL_GRIP_GAP),
		shrink      = 0,
	}
	gui.node_open(ui, "corner_pill_grip", style, {})
	defer gui.node_close(ui)
	for r in 0 ..< PILL_GRIP_ROWS {
		gui.node_open(ui, "corner_pill_grip_row", {direction = .Row, column_gap = gui.px(PILL_GRIP_GAP), shrink = 0}, {}, key = u64(r))
		for c in 0 ..< PILL_GRIP_COLS {
			gui.node_open(ui, "corner_pill_grip_dot", {width = gui.px(PILL_GRIP_DOT), height = gui.px(PILL_GRIP_DOT), shrink = 0}, {bg = color, radius = PILL_GRIP_DOT / 2}, key = u64(c))
			gui.node_close(ui)
		}
		gui.node_close(ui)
	}
}

@(private = "file")
pill_icon_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(base * clamp(a, 0, 1) * 255 + 0.5))
}

// pill_draw_action_icon draws crisp geometric icons inside a 22x22 button
// circle (no font dependency, sub-pixel exact across DPIs). cutout_bg matches
// the button background so layered icons carve clean overlap gaps.
@(private = "file")
pill_draw_action_icon :: proc(ui: ^gui.Ui, act: Corner_Pill_Action, fg, cutout_bg: gui.Color) {
	switch act.kind {
	case .Text:
		label(ui, act.icon, fg, PILL_ACTION_FONT)
	case .Plus:
		// Two crossed rounded bars dead-centered at (11, 11).
		gui.node_open(ui, "pill_ic_ph", panel_at({6.4, 10.325, 9.2, 1.35}), {bg = fg, radius = 0.675})
		gui.node_close(ui)
		gui.node_open(ui, "pill_ic_pv", panel_at({10.325, 6.4, 1.35, 9.2}), {bg = fg, radius = 0.675})
		gui.node_close(ui)
	case .Overlay_New:
		// Back pane frame + overlapping foreground floating window with header bar.
		gui.node_open(ui, "pill_ic_back", panel_at({5, 8.5, 9, 8}), {border_color = pill_icon_alpha(fg, 0.58), border_width = 1.15, radius = 1.8})
		gui.node_close(ui)
		gui.node_open(ui, "pill_ic_front", panel_at({8, 5.5, 9, 8}), {bg = cutout_bg, border_color = fg, border_width = 1.25, radius = 1.8})
		gui.node_close(ui)
		gui.node_open(ui, "pill_ic_bar", panel_at({9.1, 6.6, 6.8, 1.9}), {bg = fg, radius = 0.6})
		gui.node_close(ui)
	case .Pop_Out:
		// Open-corner box + diagonal arrow exiting top-right toward (15.65, 6.45).
		gui.node_open(ui, "pill_ic_box", panel_at({5.5, 7.5, 8.5, 8.5}), {border_color = fg, border_width = 1.25, radius = 1.8})
		gui.node_close(ui)
		gui.node_open(ui, "pill_ic_cut", panel_at({10.3, 6.2, 5.5, 5.5}), {bg = cutout_bg})
		gui.node_close(ui)
		// Shaft centered at (13.25, 8.85), length 6.8, angle -pi/4 -> tip hits (15.65, 6.45).
		gui.node_open(ui, "pill_ic_shaft", panel_at({9.85, 8.2, 6.8, 1.3}), {bg = fg, radius = 0.65, rotation = -math.PI * 0.25})
		gui.node_close(ui)
		gui.node_open(ui, "pill_ic_head_h", panel_at({12.0, 5.8, 4.3, 1.3}), {bg = fg, radius = 0.65})
		gui.node_close(ui)
		gui.node_open(ui, "pill_ic_head_v", panel_at({15.0, 5.8, 1.3, 4.3}), {bg = fg, radius = 0.65})
		gui.node_close(ui)
	case .Close:
		// Two crossed rounded bars dead-centered at (11, 11).
		gui.node_open(ui, "pill_ic_x1", panel_at({6.4, 10.325, 9.2, 1.35}), {bg = fg, radius = 0.675, rotation = math.PI * 0.25})
		gui.node_close(ui)
		gui.node_open(ui, "pill_ic_x2", panel_at({6.4, 10.325, 9.2, 1.35}), {bg = fg, radius = 0.675, rotation = -math.PI * 0.25})
		gui.node_close(ui)
	}
}

@(private = "file")
pill_action_button :: proc(ui: ^gui.Ui, act: Corner_Pill_Action, theme: ^Corner_Pill_Theme, key: u64) -> (clicked, hovered: bool, btn_node: u32) {
	style := gui.Style {
		width       = gui.px(PILL_ACTION_BUTTON),
		height      = gui.px(PILL_ACTION_BUTTON),
		shrink      = 0,
	}
	n := gui.node_open(ui, "corner_pill_action", style, {}, key = key)
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	hovered = .Hovered in r
	bg := (act.hover_bg if act.hover_bg != 0 else theme.button_hover_bg) if hovered else theme.button_bg
	fg := (act.hover_icon if act.hover_icon != 0 else theme.button_icon) if hovered else theme.button_icon
	gui.node_set_visual(ui, n, {bg = bg, radius = PILL_ACTION_BUTTON / 2, cursor = .Pointer, flags = {.Hit}})
	pill_draw_action_icon(ui, act, fg, bg)
	return .Clicked in r, hovered, n
}

@(private = "file")
pill_clamp_axis :: proc "contextless" (desired, lo, hi: f32) -> f32 {
	if desired < lo do return lo - gui.rubber_band(lo - desired, PILL_RUBBER_LIMIT, PILL_RUBBER_TENSION)
	if desired > hi do return hi + gui.rubber_band(desired - hi, PILL_RUBBER_LIMIT, PILL_RUBBER_TENSION)
	return desired
}

// pill_motion drives drag tracking with hyperbolic rubber-band past bounds,
// velocity-coupled torsional pendulum tilt, and exact 2D damped-spring snap-back.
@(private = "file")
pill_motion :: proc(
	ui: ^gui.Ui,
	n: u32,
	props: ^Corner_Pill_Props,
	rest: gui.Layout_Rect,
	size: [2]f32,
	res: ^Corner_Pill_Result,
) -> (offset: [2]f32, rotation: f32, focus_t: f32) {
	st := gui.state(ui, n, Pill_State)
	if st == nil do return {}, 0, 1
	st.has_corner = true
	st.prev_corner = props.corner

	now := gui.frame_time(ui)
	dt: f32 = 0
	if st.has_time && now > st.last_now {
		dt = min(f32(time.duration_seconds(now - st.last_now)), f32(0.05))
	}
	st.last_now = now
	st.has_time = true

	pos := gui.mouse_pos(ui)
	cur_rect := gui.Layout_Rect{rest.x + st.snap_off.x, rest.y + st.snap_off.y, size.x, size.y}
	pointer_on_pill := pos.x >= cur_rect.x && pos.x < cur_rect.x + cur_rect.w && pos.y >= cur_rect.y && pos.y < cur_rect.y + cur_rect.h
	held := gui.node_active(ui, n)
	was_held := st.held

	// Smooth attention opacity: 1 when hovering the pill directly or holding it, 0 at rest.
	focus_target: f32 = 1 if (pointer_on_pill || held) else 0
	if !st.has_focus {
		st.focus_t = focus_target
		st.focus_vel = 0
		st.has_focus = true
	} else if dt > 0 {
		st.focus_t, st.focus_vel = gui.spring_step(st.focus_t, st.focus_vel, focus_target, PILL_FOCUS_OMEGA, 1.0, dt)
	}
	if abs(st.focus_t - focus_target) <= PILL_FOCUS_EPS && abs(st.focus_vel) <= PILL_FOCUS_VEL_EPS {
		st.focus_t = focus_target
		st.focus_vel = 0
	} else if _, has_rest_op := props.resting_opacity.?; has_rest_op {
		gui.request_wake(ui, now + PILL_ANIM_FRAME)
	}
	focus_t = clamp(st.focus_t, f32(0), f32(1))

	if held || (was_held && ui.mouse_released) {
		raw := pos - ui.press_pos
		if !was_held {
			st.moved = false
			st.vel_x = 0
			st.last_pos = pos
			st.snapping = false
			st.snap_off = {}
			st.snap_vel = {}
		} else if dt > 0 {
			inst_vx := (pos.x - st.last_pos.x) / dt
			st.vel_x = gui.exp_smooth(st.vel_x, inst_vx, PILL_VEL_TAU, dt)
			st.last_pos = pos
		}
		st.held = held
		st.moved ||= raw.x * raw.x + raw.y * raw.y > CORNER_PILL_DRAG_SLOP * CORNER_PILL_DRAG_SLOP

		if st.moved {
			res.dragging, res.dropped = held, !held
			res.target = corner_nearest(props.bounds, pos)

			lo_x := props.bounds.x + CORNER_PILL_MARGIN
			hi_x := max(lo_x, props.bounds.x + props.bounds.w - CORNER_PILL_MARGIN - size.x)
			lo_y := props.bounds.y + CORNER_PILL_MARGIN
			hi_y := max(lo_y, props.bounds.y + props.bounds.h - CORNER_PILL_MARGIN - size.y)
			display := [2]f32{
				pill_clamp_axis(rest.x + raw.x, lo_x, hi_x),
				pill_clamp_axis(rest.y + raw.y, lo_y, hi_y),
			}

			if held {
				target_angle := -PILL_MAX_TILT * math.tanh(st.vel_x / PILL_TILT_VEL_REF)
				if dt > 0 {
					st.angle, st.angle_vel = gui.spring_step(st.angle, st.angle_vel, target_angle, PILL_TILT_OMEGA, PILL_TILT_ZETA, dt)
				} else if abs(raw.x) > 0 {
					st.angle = target_angle
				}
				// Keep waking until pendulum tilt settles while pointer pauses.
				if abs(st.angle - target_angle) > PILL_ANGLE_EPS || abs(st.angle_vel) > PILL_ANGLE_VEL_EPS || abs(st.vel_x) > 1 {
					gui.request_wake(ui, now + PILL_ANIM_FRAME)
				}
				return {display.x - rest.x, display.y - rest.y}, st.angle, 1
			}

			// Dropped: initialize exact 2D spring residual toward the target corner.
			to := corner_rect(props.bounds, size, res.target, CORNER_PILL_MARGIN, props.lift if res.target == props.corner else 0)
			st.snap_off = display - [2]f32{to.x, to.y}
			st.snap_vel = {st.vel_x * PILL_SNAP_THROW, 0}
			st.snapping = true
			st.held = false
			st.moved = false
			st.vel_x = 0
			if abs(st.snap_off.x) > PILL_SNAP_POS_EPS || abs(st.snap_off.y) > PILL_SNAP_POS_EPS || abs(st.angle) > PILL_ANGLE_EPS {
				gui.request_wake(ui, now + PILL_ANIM_FRAME)
			} else {
				st.snap_off, st.snap_vel, st.angle, st.angle_vel, st.snapping = {}, {}, 0, 0, false
			}
			return {to.x - rest.x + st.snap_off.x, to.y - rest.y + st.snap_off.y}, st.angle, 1
		}
		return {}, 0, focus_t
	}

	st.held = false
	st.moved = false
	st.vel_x = 0

	if st.snapping {
		if dt > 0 {
			st.snap_off, st.snap_vel = gui.spring_step_2d(st.snap_off, st.snap_vel, {}, PILL_SNAP_OMEGA, PILL_SNAP_ZETA, dt)
			st.angle, st.angle_vel = gui.spring_step(st.angle, st.angle_vel, 0, PILL_TILT_OMEGA, PILL_TILT_ZETA, dt)
		}
		settled_pos := abs(st.snap_off.x) <= PILL_SNAP_POS_EPS && abs(st.snap_off.y) <= PILL_SNAP_POS_EPS &&
			abs(st.snap_vel.x) <= PILL_SNAP_VEL_EPS && abs(st.snap_vel.y) <= PILL_SNAP_VEL_EPS
		settled_ang := abs(st.angle) <= PILL_ANGLE_EPS && abs(st.angle_vel) <= PILL_ANGLE_VEL_EPS
		if settled_pos && settled_ang {
			st.snap_off, st.snap_vel, st.angle, st.angle_vel, st.snapping = {}, {}, 0, 0, false
			return {}, 0, focus_t
		}
		gui.request_wake(ui, now + PILL_ANIM_FRAME)
		return st.snap_off, st.angle, focus_t
	}
	return {}, 0, focus_t
}

corner_pill :: proc(ui: ^gui.Ui, props: Corner_Pill_Props, key: u64 = 0, loc := #caller_location) -> (res: Corner_Pill_Result) {
	props := props
	has_label := len(props.label) > 0
	has_actions := len(props.actions) > 0
	if ui == nil || (!has_label && !has_actions) do return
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

	// Place hover actions on the inner side of the pill (left on right-edge corners, right on
	// left-edge corners) so the status label stays anchored to its corner without shifting under
	// the cursor when actions appear on hover.
	actions_left := has_label && has_actions && (props.corner == .Top_Right || props.corner == .Bottom_Right)
	style := panel_at(rest)
	style.align_items = .Center
	style.column_gap = gui.px(PILL_GAP)
	style.padding = {
		left  = gui.px(PILL_PAD_RIGHT if actions_left else (PILL_PAD_X if has_label else PILL_GRIP_PAD_LEFT)),
		right = gui.px(PILL_PAD_X if actions_left else (PILL_PAD_RIGHT if has_actions else PILL_PAD_X)),
	}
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
		opacity       = props.opacity,
		flags         = {.Hit, .Clip} if whole > max_w else {.Hit},
	}
	offset, rotation, focus_t := pill_motion(ui, n, &props, rest, size, &res)
	if res.dragging {
		visual.offset = offset
		visual.rotation = rotation
		visual.opacity = nil // always fully opaque while dragging
		visual.border_color = theme.drag_border
		visual.shadow = theme.drag_shadow
		for target, corner in targets {
			active := corner == res.target
			gui.node_set_visual(ui, target, {
				bg           = theme.active_bg if active else 0,
				border_color = theme.active_border if active else theme.target_border,
				border_width = TARGET_BORDER_W,
				border_dash  = TARGET_BORDER_DASH,
				radius       = TARGET_SIZE.y / 2,
			})
		}
	} else if res.dropped {
		visual.offset = offset
		visual.rotation = rotation
		visual.opacity = nil
	} else {
		visual.offset = offset + props.enter_offset
		visual.rotation = rotation
		if base_op, has_rest := props.resting_opacity.?; has_rest {
			b := clamp(base_op, f32(0), f32(1))
			eff := (b + (1 - b) * focus_t) * clamp(props.opacity.? or_else 1, f32(0), f32(1))
			visual.opacity = eff
		}
		if .Clicked in gui.response(ui, n) do res.clicked = true
	}
	gui.node_set_visual(ui, n, visual)

	hint_text := ""
	hint_anchor: gui.Layout_Rect
	emit_actions := proc(ui: ^gui.Ui, actions: []Corner_Pill_Action, theme: ^Corner_Pill_Theme, res: ^Corner_Pill_Result, hint_text: ^string, hint_anchor: ^gui.Layout_Rect) {
		gui.node_open(ui, "corner_pill_actions", {direction = .Row, align_items = .Center, column_gap = gui.px(PILL_ACTION_GAP), shrink = 0}, {})
		for act, i in actions {
			clicked, hovered, bn := pill_action_button(ui, act, theme, u64(i))
			if clicked && !res.action_clicked {
				res.action_clicked = true
				res.action_index = i
			}
			if hovered && !res.dragging && len(act.hint) > 0 {
				if r, ok := gui.node_rect(ui, bn); ok {
					hint_text^ = act.hint
					hint_anchor^ = r
				}
			}
		}
		gui.node_close(ui)
	}

	if actions_left do emit_actions(ui, props.actions, &theme, &res, &hint_text, &hint_anchor)

	if has_label {
		switch props.mark {
		case .None:
		case .Dot:
			gui.node_open(ui, "corner_pill_dot", {width = gui.px(PILL_DOT), height = gui.px(PILL_DOT), shrink = 0}, {bg = props.color, radius = PILL_DOT / 2})
			gui.node_close(ui)
		case .Cross:
			label(ui, PILL_CROSS, props.color, PILL_CROSS_FONT)
		case .Icon:
			if len(props.icon) > 0 do label(ui, props.icon, props.color, PILL_ICON_FONT)
		}
		label(ui, props.label, props.color, PILL_FONT, .Semi_Bold)
		if len(props.detail) > 0 do label(ui, props.detail, theme.detail_text, PILL_FONT)
	} else if has_actions {
		pill_grip(ui, theme.grip)
	}

	if has_actions && !actions_left do emit_actions(ui, props.actions, &theme, &res, &hint_text, &hint_anchor)

	if len(hint_text) == 0 && !has_label && has_actions && len(props.grip_hint) > 0 && .Hovered in gui.response(ui, n) && !res.dragging && !res.dropped {
		hint_text = props.grip_hint
		hint_anchor = rest
	}

	// Render optional action hint outside the pill (non-interactive, clamped to bounds).
	if len(hint_text) > 0 && hint_anchor.w > 0 && !res.dragging && !res.dropped {
		hint_w := math.ceil(gui.measure_text(ui, hint_text, PILL_HINT_FONT).x + 2 * PILL_HINT_PAD_X)
		lo_x := props.bounds.x + PILL_HINT_MARGIN
		hi_x := max(lo_x, props.bounds.x + props.bounds.w - PILL_HINT_MARGIN - hint_w)
		hx := clamp(hint_anchor.x + hint_anchor.w * 0.5 - hint_w * 0.5, lo_x, hi_x)
		is_bottom := props.corner == .Bottom_Left || props.corner == .Bottom_Right
		hy := rest.y - PILL_HINT_GAP - PILL_HINT_H if is_bottom else rest.y + rest.h + PILL_HINT_GAP
		hint_style := panel_at({hx, hy, hint_w, PILL_HINT_H})
		hint_style.justify = .Center
		hint_style.align_items = .Center
		gui.node_open(ui, "corner_pill_hint", hint_style, {
			bg            = theme.bg,
			top_highlight = theme.top_highlight,
			border_color  = theme.border,
			border_width  = 1,
			radius        = PILL_HINT_H / 2,
			shadow        = theme.shadow,
			opacity       = props.opacity,
		})
		label(ui, hint_text, theme.button_icon, PILL_HINT_FONT, .Medium)
		gui.node_close(ui)
	}
	return res
}
