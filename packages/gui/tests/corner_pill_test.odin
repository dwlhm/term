package gui_tests

// Corner pill: the look of the default theme, its place in each corner, the drag with its drop
// targets, and rejected input. Also the banner's corners, which use the same geometry.

import "core:mem"
import "core:testing"
import "core:time"
import gui ".."
import w "../widgets"

@(private = "file")
BOUNDS :: gui.Layout_Rect{100, 50, 400, 300}
@(private = "file")
RED :: gui.Color(0xF38BA8FF)
@(private = "file")
BLUE :: gui.Color(0x89B4FAFF)
@(private = "file")
TARGET :: gui.Color(0x585B70FF)
@(private = "file")
SURFACE :: gui.Color(0x313244FF)
@(private = "file")
FAILED :: w.Corner_Pill_Props{bounds = BOUNDS, mark = .Cross, label = "failed", color = RED, detail = "exit 2"}
// 11 + 14 for the two bytes of the cross + 6 + 42 + 6 + 42 + 11
@(private = "file")
FAILED_W :: f32(132)

@(private = "file")
init :: proc(t: ^testing.T, u: ^gui.Ui) {
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, text: string, size: f32) -> [2]f32 {return {f32(len(text)) * 7, size * 1.2}}
	testing.expect_value(t, gui.init(u, cfg), nil)
}

@(private = "file")
draw :: proc(u: ^gui.Ui, props: w.Corner_Pill_Props, now: time.Duration = 0) -> w.Corner_Pill_Result {
	gui.frame_begin(u, 800, 600, now)
	res := w.corner_pill(u, props)
	gui.frame_end(u)
	return res
}

@(private = "file")
pill :: proc(u: ^gui.Ui) -> gui.Cmd {
	for c in gui.commands(u) do if c.kind == .Rect && c.color == SURFACE do return c
	return {}
}

@(private = "file")
text :: proc(u: ^gui.Ui, s: string) -> gui.Cmd {
	for c in gui.commands(u) do if c.kind == .Text && c.text == s do return c
	return {}
}

@(private = "file")
borders :: proc(u: ^gui.Ui, color: gui.Color) -> (n: int, last: gui.Cmd) {
	for c in gui.commands(u) do if c.kind == .Border && c.color == color do n, last = n + 1, c
	return
}

@(private = "file")
Corner_Case :: struct {
	corner: w.Corner,
	at:     [2]f32, // of a FAILED pill
	point:  [2]f32, // in that quarter of BOUNDS
	target: gui.Layout_Rect,
}

@(private = "file")
CORNERS := [?]Corner_Case {
	{.Top_Right, {500 - 8 - FAILED_W, 58}, {310, 190}, {388, 58, 104, 28}},
	{.Top_Left, {108, 58}, {290, 190}, {108, 58, 104, 28}},
	{.Bottom_Left, {108, 314}, {290, 210}, {108, 314, 104, 28}},
	{.Bottom_Right, {500 - 8 - FAILED_W, 314}, {310, 210}, {388, 314, 104, 28}},
}

@(test)
corner_pill_matches_the_artboard :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	testing.expect_value(t, draw(&u, FAILED), w.Corner_Pill_Result{shown = true})

	box := pill(&u)
	testing.expect_value(t, box.rect, gui.Layout_Rect{500 - 8 - FAILED_W, 58, FAILED_W, 28})
	testing.expect_value(t, box.radius, f32(14))
	testing.expect_value(t, box.top_highlight, gui.Color(0xFFFFFF14))
	n, border := borders(&u, 0xFFFFFF0F)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, border.border_width, f32(1))
	for c in gui.commands(&u) {
		if c.kind != .Shadow do continue
		testing.expect_value(t, c.shadow, gui.Shadow{offset = {0, 2}, blur = 8, color = 0x00000066})
	}

	cross, label, detail := text(&u, "×"), text(&u, "failed"), text(&u, "exit 2")
	testing.expect_value(t, cross.color, RED)
	testing.expect_value(t, cross.rect.x, box.rect.x + 11)
	testing.expect_value(t, label.color, RED)
	testing.expect_value(t, label.font_weight, gui.Font_Weight.Semi_Bold)
	testing.expect_value(t, label.font_size, f32(11))
	testing.expect_value(t, label.rect.x, cross.rect.x + cross.rect.w + 6)
	testing.expect_value(t, detail.color, gui.Color(0xA6ADC8FF))
	testing.expect_value(t, detail.rect.x, label.rect.x + label.rect.w + 6)
	testing.expect_value(t, detail.rect.x + detail.rect.w + 11, box.rect.x + box.rect.w)

	_ = draw(&u, {bounds = BOUNDS, mark = .Dot, label = "needs you", color = BLUE})
	dots := 0
	for c in gui.commands(&u) do if c.kind == .Rect && c.color == BLUE && c.rect.w == 7 && c.rect.h == 7 do dots += 1
	testing.expect_value(t, dots, 1)
}

@(test)
corner_pill_sits_in_each_corner :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	for c in CORNERS {
		props := FAILED
		props.corner = c.corner
		_ = draw(&u, props)
		box := pill(&u).rect
		testing.expect_value(t, [2]f32{box.x, box.y}, c.at)

		props.lift = 34
		_ = draw(&u, props)
		up := c.corner == .Bottom_Left || c.corner == .Bottom_Right
		testing.expect_value(t, pill(&u).rect.y, c.at.y + (-34 if up else 34))
		testing.expect_value(t, w.corner_nearest(BOUNDS, c.point), c.corner)
	}
}

@(test)
corner_pill_drags_to_each_corner_without_layout :: proc(t: ^testing.T) {
	for c in CORNERS {
		u: gui.Ui
		init(t, &u)
		defer gui.destroy(&u)
		_ = draw(&u, FAILED, 0)
		rest := pill(&u).rect
		from := [2]f32{rest.x + 20, rest.y + 10}
		gui.input_mouse_move(&u, from.x, from.y)
		_ = draw(&u, FAILED, 16 * time.Millisecond)
		gui.input_mouse_button(&u, true)
		res := draw(&u, FAILED, 32 * time.Millisecond)
		testing.expect(t, !res.dragging, "a press is no drag yet")
		n, _ := borders(&u, TARGET)
		testing.expect_value(t, n, 0)

		gui.input_mouse_move(&u, c.point.x, c.point.y)
		res = draw(&u, FAILED, 48 * time.Millisecond)
		testing.expect_value(t, res, w.Corner_Pill_Result{shown = true, dragging = true, target = c.corner})
		held := pill(&u)
		testing.expect_value(t, [2]f32{held.rect.x, held.rect.y}, [2]f32{rest.x, rest.y} + c.point - from)
		// Velocity-coupled tilt opposes horizontal drag direction and stays bounded.
		if c.point.x > from.x do testing.expect(t, held.rotation < 0 && held.rotation > -0.1, "tilts counter-clockwise when dragged right")
		if c.point.x < from.x do testing.expect(t, held.rotation > 0 && held.rotation < 0.1, "tilts clockwise when dragged left")

		idle, _ := borders(&u, TARGET)
		testing.expect_value(t, idle, 3)
		active, target := borders(&u, BLUE)
		testing.expect_value(t, active, 1)
		testing.expect_value(t, target.rect, c.target)
		testing.expect_value(t, target.border_width, f32(1.5))
		testing.expect_value(t, target.radius, f32(14))
		filled := false
		for cmd in gui.commands(&u) do filled ||= cmd.kind == .Rect && cmd.color == 0x89B4FA24 && cmd.rect == c.target
		testing.expect(t, filled, "the nearest target is filled")
		testing.expect_value(t, u.frames[u.cur].tree.count, u.frames[1 - u.cur].tree.count) // the same tree: only looks changed

		gui.input_mouse_button(&u, false)
		res = draw(&u, FAILED, 64 * time.Millisecond)
		testing.expect_value(t, res, w.Corner_Pill_Result{shown = true, dropped = true, target = c.corner})

		moved := FAILED
		moved.corner = c.corner
		// Snap-back spring glides to the exact corner rect and stops waking (0 Hz idle).
		now := 64 * time.Millisecond
		for _ in 0 ..< 120 {
			now += 16 * time.Millisecond
			_ = draw(&u, moved, now)
			if _, woken := gui.next_wake(&u); !woken do break
		}
		_, still_waking := gui.next_wake(&u)
		testing.expect(t, !still_waking, "snap-back spring settles to 0 Hz idle")
		box := pill(&u)
		testing.expect_value(t, [2]f32{box.rect.x, box.rect.y}, c.at)
		testing.expect_value(t, box.rotation, f32(0))
		n, _ = borders(&u, TARGET)
		testing.expect_value(t, n, 0)
	}
}

@(test)
corner_pill_click_is_no_drag :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	_ = draw(&u, FAILED)
	r := pill(&u).rect
	gui.input_mouse_move(&u, r.x + 20, r.y + 10)
	_ = draw(&u, FAILED)
	gui.input_mouse_button(&u, true)
	_ = draw(&u, FAILED)
	gui.input_mouse_move(&u, r.x + 22, r.y + 11)
	testing.expect_value(t, draw(&u, FAILED), w.Corner_Pill_Result{shown = true})
	testing.expect_value(t, pill(&u).rect, r)
	gui.input_mouse_button(&u, false)
	testing.expect_value(t, draw(&u, FAILED), w.Corner_Pill_Result{shown = true, clicked = true})

	// A press beside the pill does not drag it either.
	gui.input_mouse_move(&u, 200, 200)
	_ = draw(&u, FAILED)
	gui.input_mouse_button(&u, true)
	_ = draw(&u, FAILED)
	gui.input_mouse_move(&u, r.x + 20, r.y + 10)
	testing.expect_value(t, draw(&u, FAILED), w.Corner_Pill_Result{shown = true})
}

@(test)
corner_pill_without_room_or_label_is_not_shown :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	props := FAILED
	props.label = ""
	testing.expect_value(t, draw(&u, props), w.Corner_Pill_Result{})
	props = FAILED
	props.bounds.w = 44
	testing.expect_value(t, draw(&u, props), w.Corner_Pill_Result{})
	props = FAILED
	props.bounds.h = 60
	testing.expect(t, draw(&u, props).shown)
	props.lift = 34
	testing.expect_value(t, draw(&u, props), w.Corner_Pill_Result{})
	testing.expect_value(t, len(gui.commands(&u)), 0)

	// Too narrow for its text: it is cut, and stays inside.
	props = FAILED
	props.bounds.w = 90
	testing.expect(t, draw(&u, props).shown)
	testing.expect_value(t, pill(&u).rect, gui.Layout_Rect{108, 58, 74, 28})
	clips := 0
	for c in gui.commands(&u) do if c.kind == .Clip_Push do clips += 1
	testing.expect_value(t, clips, 1)
}

@(test)
banner_sits_in_each_corner :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	for c in CORNERS {
		gui.frame_begin(&u, 800, 600, 0)
		box, shown := w.banner(&u, {bounds = BOUNDS, corner = c.corner, lift = 34, text = "Typing"})
		gui.frame_end(&u)
		testing.expect(t, shown)
		testing.expect_value(t, box, w.corner_rect(BOUNDS, {box.w, 28}, c.corner, 8, 34))
		testing.expect_value(t, pill(&u).rect, box)
	}
}

@(test)
corner_pill_frames_do_not_allocate :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	for _ in 0 ..< 3 do _ = draw(&u, FAILED)
	r := pill(&u).rect

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&track)
		gui.input_mouse_move(&u, r.x + 20, r.y + 10)
		_ = draw(&u, FAILED)
		gui.input_mouse_button(&u, true)
		for i in 0 ..< 60 {
			gui.input_mouse_move(&u, r.x + 20 - f32(i) * 4, r.y + 10 + f32(i) * 4)
			_ = draw(&u, FAILED)
		}
		gui.input_mouse_button(&u, false)
		testing.expect(t, draw(&u, FAILED).dropped)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
corner_pill_drop_targets_are_dashed :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	_ = draw(&u, FAILED)
	r := pill(&u).rect
	gui.input_mouse_move(&u, r.x + 16, r.y + 14)
	_ = draw(&u, FAILED)
	gui.input_mouse_button(&u, true)
	_ = draw(&u, FAILED)
	gui.input_mouse_move(&u, r.x - 20, r.y + 14)
	res := draw(&u, FAILED)
	testing.expect(t, res.dragging)

	dashed := 0
	for c in gui.commands(&u) {
		if c.kind == .Border && c.border_dash.x > 0 && c.border_dash.y > 0 do dashed += 1
	}
	testing.expect_value(t, dashed, 4)
}

@(test)
corner_pill_actions_click_without_dragging :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	actions := [?]w.Corner_Pill_Action{{icon = "+"}, {icon = "×"}}
	props := w.Corner_Pill_Props{bounds = BOUNDS, actions = actions[:]}
	testing.expect_value(t, draw(&u, props).shown, true)

	// Find the "+" action text command and click its center.
	plus := text(&u, "+")
	testing.expect(t, plus.rect.w > 0)
	cx, cy := plus.rect.x + plus.rect.w / 2, plus.rect.y + plus.rect.h / 2
	gui.input_mouse_move(&u, cx, cy)
	_ = draw(&u, props)
	gui.input_mouse_button(&u, true)
	_ = draw(&u, props)
	gui.input_mouse_button(&u, false)
	res := draw(&u, props)
	testing.expect(t, res.action_clicked)
	testing.expect_value(t, res.action_index, 0)
	testing.expect(t, !res.dragging && !res.dropped)
}

@(test)
corner_pill_rubber_band_bounds_drag_past_edges :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	_ = draw(&u, FAILED, 0)
	r := pill(&u).rect
	gui.input_mouse_move(&u, r.x + 20, r.y + 10)
	_ = draw(&u, FAILED, 16 * time.Millisecond)
	gui.input_mouse_button(&u, true)
	_ = draw(&u, FAILED, 32 * time.Millisecond)

	// Pull far beyond the left and bottom edges: visual offset stays asymptotically bounded.
	gui.input_mouse_move(&u, BOUNDS.x - 10000, BOUNDS.y + BOUNDS.h + 10000)
	res := draw(&u, FAILED, 48 * time.Millisecond)
	testing.expect(t, res.dragging)
	testing.expect_value(t, res.target, w.Corner.Bottom_Left)
	held := pill(&u).rect
	testing.expect(t, held.x < BOUNDS.x + 8 && held.x > BOUNDS.x + 8 - 56, "left rubber-band bounded")
	testing.expect(t, held.y + held.h > BOUNDS.y + BOUNDS.h - 8 && held.y + held.h < BOUNDS.y + BOUNDS.h - 8 + 56, "bottom rubber-band bounded")
}

@(test)
corner_pill_vector_icons_and_hover_hint :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	actions := [?]w.Corner_Pill_Action {
		{kind = .Overlay_New, hint = "Open in Popup"},
		{kind = .Pop_Out, hint = "Change to Popup"},
		{kind = .Close, hint = "Close Pane"},
	}
	props := w.Corner_Pill_Props{bounds = BOUNDS, actions = actions[:]}
	testing.expect(t, draw(&u, props, 0).shown)
	// Vector icons emit no text commands.
	for c in gui.commands(&u) {
		testing.expect(t, c.kind != .Text, "vector icons emit geometric primitives only")
	}

	// Find the 3 circular 22x22 action buttons and hover the middle one ("Change to Popup").
	btns: [3]gui.Layout_Rect
	count := 0
	for c in gui.commands(&u) {
		if c.kind == .Rect && c.rect.w == 22 && c.rect.h == 22 && count < 3 {
			btns[count] = c.rect
			count += 1
		}
	}
	testing.expect_value(t, count, 3)
	mid := btns[1]
	gui.input_mouse_move(&u, mid.x + 11, mid.y + 11)
	_ = draw(&u, props, 16 * time.Millisecond)
	_ = draw(&u, props, 32 * time.Millisecond)
	hint := text(&u, "Change to Popup")
	testing.expect(t, hint.rect.w > 0, "hovering action button reveals hint pill")
}

@(test)
corner_pill_resting_opacity_springs_to_full_on_hover :: proc(t: ^testing.T) {
	u: gui.Ui
	init(t, &u)
	defer gui.destroy(&u)
	props := FAILED
	props.resting_opacity = f32(0.6)

	// Pointer away: starts translucent at resting_opacity.
	gui.input_mouse_move(&u, 0, 0)
	_ = draw(&u, props, 0)
	rest := pill(&u)
	testing.expect_value(t, rest.opacity, f32(0.6))
	_, woken := gui.next_wake(&u)
	testing.expect(t, !woken, "0 Hz idle at rest")

	// Move pointer onto pill: springs smoothly up to 1.0 and settles.
	gui.input_mouse_move(&u, rest.rect.x + 20, rest.rect.y + 14)
	now := time.Duration(0)
	for _ in 0 ..< 60 {
		now += 16 * time.Millisecond
		_ = draw(&u, props, now)
		if _, w := gui.next_wake(&u); !w do break
	}
	testing.expect_value(t, pill(&u).opacity, f32(1.0))

	// Move pointer away: springs smoothly back to resting_opacity and settles.
	gui.input_mouse_move(&u, 0, 0)
	for _ in 0 ..< 60 {
		now += 16 * time.Millisecond
		_ = draw(&u, props, now)
		if _, w := gui.next_wake(&u); !w do break
	}
	testing.expect_value(t, pill(&u).opacity, f32(0.6))
}
