package gui_tests

// Corner pill: the look of the default theme, its place in each corner, the drag with its drop
// targets, and rejected input. Also the banner's corners, which use the same geometry.

import "core:mem"
import "core:testing"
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
draw :: proc(u: ^gui.Ui, props: w.Corner_Pill_Props) -> w.Corner_Pill_Result {
	gui.frame_begin(u, 800, 600, 0)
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
		_ = draw(&u, FAILED)
		rest := pill(&u).rect
		from := [2]f32{rest.x + 20, rest.y + 10}
		gui.input_mouse_move(&u, from.x, from.y)
		_ = draw(&u, FAILED)
		gui.input_mouse_button(&u, true)
		res := draw(&u, FAILED)
		testing.expect(t, !res.dragging, "a press is no drag yet")
		n, _ := borders(&u, TARGET)
		testing.expect_value(t, n, 0)

		gui.input_mouse_move(&u, c.point.x, c.point.y)
		res = draw(&u, FAILED)
		testing.expect_value(t, res, w.Corner_Pill_Result{shown = true, dragging = true, target = c.corner})
		held := pill(&u)
		testing.expect_value(t, [2]f32{held.rect.x, held.rect.y}, [2]f32{rest.x, rest.y} + c.point - from)
		testing.expect_value(t, held.rotation, f32(-0.035))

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
		res = draw(&u, FAILED)
		testing.expect_value(t, res, w.Corner_Pill_Result{shown = true, dropped = true, target = c.corner})
		box := pill(&u)
		testing.expect_value(t, [2]f32{box.rect.x, box.rect.y}, c.at)
		testing.expect_value(t, box.rotation, f32(0))

		moved := FAILED
		moved.corner = c.corner
		testing.expect_value(t, draw(&u, moved), w.Corner_Pill_Result{shown = true})
		box = pill(&u)
		testing.expect_value(t, [2]f32{box.rect.x, box.rect.y}, c.at)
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
	testing.expect_value(t, draw(&u, FAILED), w.Corner_Pill_Result{shown = true})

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
