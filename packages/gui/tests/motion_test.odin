package gui_tests

// Long press, Visual.offset and rotation, the motion primitives and check_circle.

import "core:math"
import "core:mem"
import "core:testing"
import "core:time"
import gui ".."
import w "../widgets"

@(private = "file")
RED :: gui.Color(0xFF0000FF)
@(private = "file")
BLACK :: gui.Color(0x000000FF)
@(private = "file")
MS :: time.Millisecond

// measure counts its calls through user, since layout measures only what it lays out.
@(private = "file")
measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	if user != nil do (^int)(user)^ += 1
	return {f32(len(text)) * 10, 10}
}

@(private = "file")
motion_ui :: proc(ui: ^gui.Ui, measured: ^int = nil, long_press := gui.DEFAULT_CONFIG.long_press_duration) {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 64
	cfg.measure_text = measure
	cfg.measure_user = measured
	cfg.long_press_duration = long_press
	_ = gui.init(ui, cfg)
}

@(private = "file")
at :: proc(x, y, w, h: f32) -> gui.Style {
	return {position = .Absolute, inset = {left = gui.px(x), top = gui.px(y)}, width = gui.px(w), height = gui.px(h)}
}

// ---------------------------------------------------------------------------
// Long press

// press_frame builds one node at 100,100 50x40 and returns its response.
@(private = "file")
press_frame :: proc(ui: ^gui.Ui, now: time.Duration, flags: gui.Node_Flags = {.Hit, .Long_Press}) -> gui.Response {
	gui.frame_begin(ui, 400, 400, now)
	n := gui.node_open(ui, "target", at(100, 100, 50, 40), {flags = flags})
	r := gui.response(ui, n)
	gui.node_close(ui)
	gui.frame_end(ui)
	return r
}

// press puts the button down on the target at time now.
@(private = "file")
press :: proc(ui: ^gui.Ui, now: time.Duration) -> gui.Response {
	press_frame(ui, now)
	gui.input_mouse_move(ui, 110, 110)
	gui.input_mouse_button(ui, true)
	return press_frame(ui, now)
}

@(test)
long_press_fires_once_and_its_release_is_no_click :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	start := 5 * time.Second
	testing.expect_value(t, press(&ui, start), gui.Response{.Hovered, .Pressed})
	wake, ok := gui.next_wake(&ui)
	testing.expect(t, ok && wake == start + 420 * MS, "a frame is due when the press is long enough")

	// A frame in between, for whatever reason, keeps the wake.
	testing.expect_value(t, press_frame(&ui, start + 419 * MS), gui.Response{.Hovered, .Pressed})
	wake, ok = gui.next_wake(&ui)
	testing.expect(t, ok && wake == start + 420 * MS, "the wake outlives other frames")
	testing.expect(t, gui.wants_frame(&ui, wake), "the host builds the frame")

	testing.expect_value(t, press_frame(&ui, wake), gui.Response{.Hovered, .Pressed, .Long_Pressed})
	testing.expect(t, gui.wants_frame(&ui, wake), "one more frame shows what it changed")
	testing.expect_value(t, press_frame(&ui, wake), gui.Response{.Hovered, .Pressed})
	testing.expect(t, !gui.wants_frame(&ui, wake + time.Second), "then it rests")
	testing.expect_value(t, press_frame(&ui, wake + time.Second), gui.Response{.Hovered, .Pressed})

	gui.input_mouse_button(&ui, false)
	testing.expect_value(t, press_frame(&ui, wake + 2 * time.Second), gui.Response{.Hovered})

	// The next press is a click again.
	testing.expect(t, .Long_Pressed not_in press(&ui, wake + 3 * time.Second), "a new press starts anew")
	gui.input_mouse_button(&ui, false)
	testing.expect_value(t, press_frame(&ui, wake + 3 * time.Second), gui.Response{.Hovered, .Clicked})
}

@(test)
a_plain_hit_node_keeps_its_slow_clicks :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	plain := gui.Node_Flags{.Hit}
	press_frame(&ui, 0, plain)
	gui.input_mouse_move(&ui, 110, 110)
	gui.input_mouse_button(&ui, true)
	testing.expect_value(t, press_frame(&ui, 0, plain), gui.Response{.Hovered, .Pressed})
	_, ok := gui.next_wake(&ui)
	testing.expect(t, !ok, "no timer runs")
	held := 2 * gui.DEFAULT_CONFIG.long_press_duration
	testing.expect_value(t, press_frame(&ui, held, plain), gui.Response{.Hovered, .Pressed})
	gui.input_mouse_button(&ui, false)
	testing.expect_value(t, press_frame(&ui, held, plain), gui.Response{.Hovered, .Clicked})

	// A button of the widgets, too.
	button_frame :: proc(ui: ^gui.Ui, now: time.Duration) -> (r: gui.Response) {
		gui.frame_begin(ui, 400, 400, now)
		if w.row(ui) do r = w.button(ui, "OK")
		gui.frame_end(ui)
		return
	}
	button_frame(&ui, held)
	gui.input_mouse_move(&ui, 10, 10)
	gui.input_mouse_button(&ui, true)
	button_frame(&ui, held)
	button_frame(&ui, 2 * held)
	gui.input_mouse_button(&ui, false)
	testing.expect(t, .Clicked in button_frame(&ui, 2 * held), "a held button still clicks")
}

@(test)
a_press_let_go_in_time_is_a_click :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	press(&ui, 0)
	gui.input_mouse_button(&ui, false)
	// The frame may come late; the button is up all the same.
	testing.expect_value(t, press_frame(&ui, time.Second), gui.Response{.Hovered, .Clicked})
	_, ok := gui.next_wake(&ui)
	testing.expect(t, !ok, "no wake is left behind")

	// Down and up between two frames.
	gui.input_mouse_button(&ui, true)
	gui.input_mouse_button(&ui, false)
	testing.expect_value(t, press_frame(&ui, 2 * time.Second), gui.Response{.Hovered, .Clicked})
}

@(test)
moving_past_the_slop_cancels_a_long_press :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)

	// Up to the slop it still counts.
	press(&ui, 0)
	gui.input_mouse_move(&ui, 116, 110)
	press_frame(&ui, 100 * MS)
	testing.expect(t, .Long_Pressed in press_frame(&ui, 420 * MS), "6 px is within the slop")
	gui.input_mouse_button(&ui, false)
	press_frame(&ui, 500 * MS)

	// Past it the press is off for good, even back where it began and even when
	// no frame saw the pointer away.
	press(&ui, time.Second)
	gui.input_mouse_move(&ui, 117, 110)
	gui.input_mouse_move(&ui, 110, 110)
	press_frame(&ui, time.Second + 100 * MS)
	_, ok := gui.next_wake(&ui)
	testing.expect(t, !ok, "nothing to wait for")
	testing.expect_value(t, press_frame(&ui, 3 * time.Second), gui.Response{.Hovered, .Pressed})
	gui.input_mouse_button(&ui, false)
	testing.expect_value(t, press_frame(&ui, 3 * time.Second), gui.Response{.Hovered, .Clicked})
}

@(test)
a_release_batched_with_the_next_press_stays_no_click :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	press(&ui, 0)
	testing.expect(t, .Long_Pressed in press_frame(&ui, 420 * MS), "long press")
	gui.input_mouse_button(&ui, false)
	gui.input_mouse_button(&ui, true)
	testing.expect(t, .Clicked not_in press_frame(&ui, 500 * MS), "the release belongs to the long press")
}

@(test)
long_press_off_or_beside_a_node :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui, long_press = 0)
	defer gui.destroy(&ui)
	press(&ui, 0)
	_, ok := gui.next_wake(&ui)
	testing.expect(t, !ok, "0 asks for no wake")
	testing.expect_value(t, press_frame(&ui, time.Hour), gui.Response{.Hovered, .Pressed})
	gui.input_mouse_button(&ui, false)
	testing.expect_value(t, press_frame(&ui, time.Hour), gui.Response{.Hovered, .Clicked})

	on: gui.Ui
	motion_ui(&on)
	defer gui.destroy(&on)
	press_frame(&on, 0)
	gui.input_mouse_move(&on, 10, 10)
	gui.input_mouse_button(&on, true)
	press_frame(&on, 0)
	_, ok = gui.next_wake(&on)
	testing.expect(t, !ok, "a press on nothing waits for nothing")
}

// ---------------------------------------------------------------------------
// Visual.offset

// offset_frame: a card at 100,100 80x60 moved by offset, with a clipping child
// at 10,10 that holds a text, and a sibling after the card.
@(private = "file")
offset_frame :: proc(ui: ^gui.Ui, offset: [2]f32, child_offset: [2]f32 = {}) -> (card, child: gui.Response, seen: gui.Layout_Rect) {
	gui.frame_begin(ui, 400, 400, 0)
	look := gui.Visual {
		bg           = RED,
		border_color = BLACK,
		border_width = 1,
		shadow       = {color = BLACK},
		image        = {key = 1},
		custom       = 7,
		flags        = {.Hit},
		offset       = offset,
	}
	n := gui.node_open(ui, "card", at(100, 100, 80, 60), look)
	card = gui.response(ui, n)
	seen, _ = gui.node_rect(ui, n)
	c := gui.node_open(ui, "child", at(10, 10, 40, 20), {bg = BLACK, flags = {.Clip, .Hit}, offset = child_offset})
	child = gui.response(ui, c)
	gui.node_open(ui, "text", {}, {text_color = RED}, "hi")
	gui.node_close(ui)
	gui.node_close(ui)
	gui.node_close(ui)
	gui.node_open(ui, "sibling", at(300, 300, 10, 10), {bg = 0x00FF00FF})
	gui.node_close(ui)
	gui.frame_end(ui)
	return
}

@(test)
offset_moves_the_subtree_without_layout :: proc(t: ^testing.T) {
	ui: gui.Ui
	measured: int
	motion_ui(&ui, &measured)
	defer gui.destroy(&ui)
	offset_frame(&ui, {})
	offset_frame(&ui, {})
	testing.expect(t, !ui.has_damage, "at rest")
	before: [16]gui.Cmd
	count := copy(before[:], gui.commands(&ui))
	measured = 0

	offset_frame(&ui, {2.5, -4})
	cmds := gui.commands(&ui)
	testing.expect_value(t, len(cmds), count)
	for c, i in cmds {
		want := before[i].rect
		if c.kind != .Clip_Pop && c.color != 0x00FF00FF do want.x, want.y = want.x + 2.5, want.y - 4
		testing.expect_value(t, c.kind, before[i].kind)
		testing.expect_value(t, c.rect, want)
	}
	testing.expect_value(t, measured, 0)
	testing.expect_value(t, ui.stats.clean, ui.stats.nodes - 1) // all but the root, which is not counted

	// Damage: the card and its shadow's 2 px in both places, in whole pixels.
	testing.expect_value(t, ui.damage, gui.Layout_Rect{98, 94, 87, 68})
	offset_frame(&ui, {2.5, -4})
	testing.expect(t, !ui.has_damage, "an unchanged offset repaints nothing")

	// Offsets add up down the tree, and going back to none repaints too.
	offset_frame(&ui, {2, 0}, {3, 1})
	for c in gui.commands(&ui) {
		if c.kind == .Clip_Push || c.kind == .Text do testing.expect(t, c.rect.x == 115 && c.rect.y == 111, "sum of both")
	}
	offset_frame(&ui, {})
	testing.expect(t, ui.has_damage, "the way back")
	testing.expect_value(t, gui.commands(&ui)[0].rect, before[0].rect)
}

@(test)
offset_moves_hits_and_node_rect :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	offset_frame(&ui, {50, 0})
	gui.input_mouse_move(&ui, 105, 105) // on the card only without its offset
	card, _, seen := offset_frame(&ui, {50, 0})
	testing.expect_value(t, card, gui.Response{})
	testing.expect_value(t, seen, gui.Layout_Rect{150, 100, 80, 60})
	gui.input_mouse_move(&ui, 165, 115)
	_, child, _ := offset_frame(&ui, {50, 0})
	testing.expect_value(t, child, gui.Response{.Hovered})
}

@(test)
offset_change_reaches_a_memo_copy :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	frame :: proc(ui: ^gui.Ui, x: f32) -> (ran: bool) {
		gui.frame_begin(ui, 400, 400, 0)
		gui.node_open(ui, "outer", at(10, 10, 100, 100), {offset = {x, 0}})
		if gui.memo(ui, 1) {
			ran = true
			gui.node_open(ui, "leaf", at(5, 5, 20, 20), {bg = RED})
			gui.node_close(ui)
		}
		gui.node_close(ui)
		gui.frame_end(ui)
		return
	}
	frame(&ui, 0)
	testing.expect(t, !frame(&ui, 7), "the memo body is skipped")
	testing.expect_value(t, gui.commands(&ui)[0].rect, gui.Layout_Rect{22, 15, 20, 20})
	testing.expect(t, ui.has_damage, "the copy repaints")
}

@(test)
offset_that_is_no_number_counts_as_none :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	offset_frame(&ui, {math.nan_f32(), math.inf_f32(-1)})
	testing.expect_value(t, gui.commands(&ui)[0].rect, gui.Layout_Rect{100, 100, 80, 60})
}

// ---------------------------------------------------------------------------
// Visual.rotation

// rotation_frame: a card at 100,100 80x60 with a shadow, a clipping child at
// 10,10 that holds a text, and a sibling after the card.
@(private = "file")
rotation_frame :: proc(ui: ^gui.Ui, rotation: f32, child_rotation: f32 = 0, offset: [2]f32 = {}) {
	gui.frame_begin(ui, 400, 400, 0)
	gui.node_open(ui, "card", at(100, 100, 80, 60), {bg = RED, shadow = {color = BLACK}, offset = offset, rotation = rotation})
	gui.node_open(ui, "child", at(10, 10, 40, 20), {bg = BLACK, flags = {.Clip}, rotation = child_rotation})
	gui.node_open(ui, "text", {}, {text_color = RED}, "hi")
	gui.node_close(ui)
	gui.node_close(ui)
	gui.node_close(ui)
	gui.node_open(ui, "sibling", at(300, 300, 10, 10), {bg = 0x00FF00FF})
	gui.node_close(ui)
	gui.frame_end(ui)
}

// spun is where c puts the point p of its rect: turned around its pivot.
@(private = "file")
spun :: proc(c: gui.Cmd, p: [2]f32) -> [2]f32 {
	return spin(p, c.pivot, c.rotation)
}

@(private = "file")
spin :: proc(p, pivot: [2]f32, angle: f32) -> [2]f32 {
	sin, cos := math.sincos(angle)
	d := p - pivot
	return pivot + {d.x * cos - d.y * sin, d.x * sin + d.y * cos}
}

@(test)
rotation_turns_the_subtree_without_layout :: proc(t: ^testing.T) {
	ui: gui.Ui
	measured: int
	motion_ui(&ui, &measured)
	defer gui.destroy(&ui)
	rotation_frame(&ui, 0)
	rotation_frame(&ui, 0)
	testing.expect(t, !ui.has_damage, "at rest")
	before: [16]gui.Cmd
	count := copy(before[:], gui.commands(&ui))
	for c in before[:count] do testing.expect(t, c.rotation == 0 && c.pivot == {}, "no rotation, no pivot")
	measured = 0

	rotation_frame(&ui, 0.5)
	cmds := gui.commands(&ui)
	testing.expect_value(t, len(cmds), count)
	for c, i in cmds {
		testing.expect_value(t, c.kind, before[i].kind)
		testing.expect_value(t, c.rect, before[i].rect)
		still := c.kind == .Clip_Pop || c.color == 0x00FF00FF
		testing.expect_value(t, c.rotation, 0 if still else 0.5)
		testing.expect_value(t, c.pivot, [2]f32{} if still else [2]f32{140, 130})
	}
	testing.expect_value(t, measured, 0)
	testing.expect_value(t, ui.stats.clean, ui.stats.nodes - 1) // all but the root, which is not counted
	testing.expect(t, ui.has_damage, "it repaints")
	rotation_frame(&ui, 0.5)
	testing.expect(t, !ui.has_damage, "an unchanged rotation repaints nothing")

	// The pivot goes along with the node's offset.
	rotation_frame(&ui, 0.5, offset = {7, -3})
	testing.expect_value(t, gui.commands(&ui)[0].pivot, [2]f32{147, 127})
}

@(test)
rotation_damage_covers_the_turned_corners :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	rotation_frame(&ui, 0)

	// The card and its shadow's 2 px, 84x64 around 140,130, on their side: the
	// union of both is a square.
	rotation_frame(&ui, math.PI / 2)
	d := ui.damage
	testing.expect(t, d.x <= 98 && d.x >= 97 && d.y <= 88 && d.y >= 87, "top left")
	testing.expect(t, d.x + d.w >= 182 && d.x + d.w <= 183 && d.y + d.h >= 172 && d.y + d.h <= 173, "bottom right")

	// Every corner of every step, and of the step before it, is inside.
	last := f32(math.PI / 2)
	for angle in ([?]f32{0.3, -0.7, 2, 0.01, 0}) {
		rotation_frame(&ui, angle)
		d = ui.damage
		for a in ([?]f32{last, angle}) {
			for corner in ([?][2]f32{{98, 98}, {182, 98}, {98, 162}, {182, 162}}) {
				p := spin(corner, {140, 130}, a)
				testing.expectf(t, p.x >= d.x - 1e-3 && p.x <= d.x + d.w + 1e-3 && p.y >= d.y - 1e-3 && p.y <= d.y + d.h + 1e-3, "%v is outside %v", p, d)
			}
		}
		last = angle
	}
	rotation_frame(&ui, 0)
	testing.expect(t, !ui.has_damage, "at rest again")
}

@(test)
rotation_damage_covers_a_node_that_vanishes :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	frame :: proc(ui: ^gui.Ui, shown: bool) {
		gui.frame_begin(ui, 400, 400, 0)
		if shown {
			gui.node_open(ui, "bar", at(100, 100, 100, 10), {bg = RED, rotation = math.PI / 2})
			gui.node_close(ui)
		}
		gui.frame_end(ui)
	}
	frame(&ui, true)
	frame(&ui, false)
	testing.expect(t, ui.damage.y <= 55 && ui.damage.y + ui.damage.h >= 155, "its upright box is cleared")
}

@(test)
nested_rotations_stay_rigid :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	OUTER :: f32(0.4)
	// The last one undoes the outer angle: only a move is left.
	for inner in ([?]f32{0.3, -1.1, -OUTER}) {
		rotation_frame(&ui, OUTER, inner)
		seen := 0
		for c in gui.commands(&ui) {
			if c.color != BLACK || c.kind != .Rect do continue
			seen += 1
			expect_close(t, c.rotation, OUTER + inner, 1e-6)
			// The child turns around its own center, then all around the card's.
			for corner in ([?][2]f32{{0, 0}, {40, 0}, {0, 20}, {40, 20}}) {
				want := spin(spin(corner + {110, 110}, {130, 120}, inner), {140, 130}, OUTER)
				got := spun(c, corner + {c.rect.x, c.rect.y})
				expect_close(t, got.x, want.x, 1e-3)
				expect_close(t, got.y, want.y, 1e-3)
			}
		}
		testing.expect_value(t, seen, 1)
	}

	// A third level under it, and the child's own children, follow as well.
	gui.frame_begin(&ui, 400, 400, 0)
	gui.node_open(&ui, "a", at(100, 100, 80, 60), {rotation = 0.4})
	gui.node_open(&ui, "b", at(10, 10, 40, 20), {rotation = 0.3})
	gui.node_open(&ui, "c", at(4, 6, 10, 8), {bg = RED, rotation = 0.2})
	for _ in 0 ..< 3 do gui.node_close(&ui)
	gui.frame_end(&ui)
	c := gui.commands(&ui)[0]
	want := spin(spin(spin({114, 116}, {119, 120}, 0.2), {130, 120}, 0.3), {140, 130}, 0.4)
	got := spun(c, {c.rect.x, c.rect.y})
	expect_close(t, got.x, want.x, 1e-3)
	expect_close(t, got.y, want.y, 1e-3)
}

@(test)
rotation_that_is_no_number_counts_as_none :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	rotation_frame(&ui, 0)
	for bad in ([?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		for _ in 0 ..< 2 {
			rotation_frame(&ui, bad)
			for c in gui.commands(&ui) do testing.expect(t, c.rotation == 0 && c.pivot == {}, "not rotated")
			testing.expect(t, !ui.has_damage, "and nothing to repaint")
		}
	}
	rotation_frame(&ui, 0.5, math.nan_f32())
	for c in gui.commands(&ui) {
		if c.kind == .Text do testing.expect(t, c.rotation == 0.5 && c.pivot == {140, 130}, "the parent's still counts")
	}
}

// ---------------------------------------------------------------------------
// Motion

@(private = "file")
expect_close :: proc(t: ^testing.T, got, want, tolerance: f32, loc := #caller_location) {
	testing.expectf(t, abs(got - want) <= tolerance, "%v, want %v within %v", got, want, tolerance, loc = loc)
}

@(test)
spring_step_solves_the_damped_oscillator :: proc(t: ^testing.T) {
	for zeta in ([?]f32{0.05, 0.3, 0.7, 0.99, 0.9998, 0.9999, 1}) {
		// The equation itself, integrated in small midpoint steps.
		OMEGA :: 12.0
		STEPS :: 20_000
		dt := 0.25 / f64(STEPS)
		x, v := f64(3), f64(-20)
		accel :: proc(x, v, zeta: f64) -> f64 {return -OMEGA * OMEGA * (x - 10) - 2 * zeta * OMEGA * v}
		for _ in 0 ..< STEPS {
			mx, mv := x + v * dt / 2, v + accel(x, v, f64(zeta)) * dt / 2
			x, v = x + mv * dt, v + accel(mx, mv, f64(zeta)) * dt
		}
		nx, nv := gui.spring_step(3, -20, 10, OMEGA, zeta, 0.25)
		expect_close(t, nx, f32(x), 1e-3)
		expect_close(t, nv, f32(v), 2e-2)

		// Any split of the time ends at the same place.
		sx, sv := f32(3), f32(-20)
		for _ in 0 ..< 25 do sx, sv = gui.spring_step(sx, sv, 10, OMEGA, zeta, 0.01)
		expect_close(t, sx, nx, 1e-3)
		expect_close(t, sv, nv, 2e-2)
	}
}

@(test)
spring_step_settles_and_takes_odd_input :: proc(t: ^testing.T) {
	overshoot :: proc(zeta: f32) -> (peak, last: f32) {
		x, v: f32
		for _ in 0 ..< 600 {
			x, v = gui.spring_step(x, v, 1, 20, zeta, 1.0 / 60)
			peak = max(peak, x)
		}
		return peak, x
	}
	peak, last := overshoot(0.4)
	testing.expect(t, peak > 1.1, "underdamped overshoots")
	expect_close(t, last, 1, 1e-4)
	peak, last = overshoot(1)
	testing.expect(t, peak <= 1 + 1e-5, "critically damped does not")
	expect_close(t, last, 1, 1e-4)

	x, v := gui.spring_step(2, 3, 10, 12, 1, 0)
	testing.expect(t, x == 2 && v == 3, "no time, no motion")
	x, v = gui.spring_step(2, 3, 10, 12, 1, -1)
	testing.expect(t, x == 2 && v == 3, "nor backwards")
	x, v = gui.spring_step(2, 3, 10, 0, 0.5, 2)
	testing.expect(t, x == 8 && v == 3, "no spring, no pull")
	x, v = gui.spring_step(2, 3, 10, 12, 0.5, 1e6)
	testing.expect(t, x == 10 && v == 0, "a huge step is at rest on the target")
	for zeta in ([?]f32{-1, 0}) { // no damping, but no growth either
		x, v = gui.spring_step(2, 0, 10, 1, zeta, math.TAU)
		expect_close(t, x, 2, 1e-3)
	}
}

@(test)
spring_step_2d_matches_independent_axes :: proc(t: ^testing.T) {
	pos, vel, target := [2]f32{3, -15}, [2]f32{-20, 42}, [2]f32{10, 25}
	for zeta in ([?]f32{0.0, 0.35, 0.72, 0.9999, 1.0, 1.4}) {
		for dt in ([?]f32{0.0, 0.008, 0.016, 0.1, 1.0}) {
			np, nv := gui.spring_step_2d(pos, vel, target, 24, zeta, dt)
			x, vx := gui.spring_step(pos.x, vel.x, target.x, 24, zeta, dt)
			y, vy := gui.spring_step(pos.y, vel.y, target.y, 24, zeta, dt)
			expect_close(t, np.x, x, 1e-5)
			expect_close(t, np.y, y, 1e-5)
			expect_close(t, nv.x, vx, 1e-5)
			expect_close(t, nv.y, vy, 1e-5)
		}
	}
	// Exact rest fast path.
	np, nv := gui.spring_step_2d(target, {}, target, 24, 0.7, 0.016)
	testing.expect_value(t, np, target)
	testing.expect_value(t, nv, [2]f32{})
}

@(test)
rubber_band_is_symmetric_monotonic_and_bounded :: proc(t: ^testing.T) {
	limit, tension := f32(56), f32(0.55)
	testing.expect_value(t, gui.rubber_band(0, limit, tension), 0)
	testing.expect_value(t, gui.rubber_band(10, 0, tension), 0)
	testing.expect_value(t, gui.rubber_band(10, limit, -1), 0)
	testing.expect_value(t, gui.rubber_band(math.nan_f32(), limit, tension), 0)
	testing.expect_value(t, gui.rubber_band(math.inf_f32(1), limit, tension), 0)

	// Derivative at origin approaches tension.
	eps := f32(1e-3)
	expect_close(t, gui.rubber_band(eps, limit, tension) / eps, tension, 1e-3)

	// Odd symmetry, strict monotonicity, asymptotic upper bound.
	prev: f32 = 0
	for d in ([?]f32{1, 10, 50, 200, 2000, 1e6}) {
		pos := gui.rubber_band(d, limit, tension)
		neg := gui.rubber_band(-d, limit, tension)
		expect_close(t, neg, -pos, 1e-5)
		testing.expect(t, pos > prev && pos < limit, "strictly monotonic and bounded")
		prev = pos
	}
	testing.expect(t, prev > limit * 0.99, "approaches limit asymptotically")
}

@(test)
exp_smooth_is_frame_rate_independent :: proc(t: ^testing.T) {
	tau := f32(0.045)
	a: f32 = 0
	for _ in 0 ..< 60 do a = gui.exp_smooth(a, 100, tau, 1.0 / 60.0)
	b: f32 = 0
	for _ in 0 ..< 120 do b = gui.exp_smooth(b, 100, tau, 1.0 / 120.0)
	c := gui.exp_smooth(0, 100, tau, 1.0)
	expect_close(t, a, c, 1e-3)
	expect_close(t, b, c, 1e-3)
	testing.expect_value(t, gui.exp_smooth(42, 100, tau, 0), 42)
	testing.expect_value(t, gui.exp_smooth(42, 100, 0, 0.016), 100)
}

@(private = "file")
sway_at :: proc(ui: ^gui.Ui, now: time.Duration, active: bool, seed: u64, start: time.Duration = 0) -> f32 {
	gui.frame_begin(ui, 100, 100, now)
	defer gui.frame_end(ui)
	return gui.sway(ui, active, start, seed)
}

@(test)
sway_ramps_up_staggers_and_wakes :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)

	testing.expect_value(t, sway_at(&ui, time.Second, false, 1), 0)
	_, ok := gui.next_wake(&ui)
	testing.expect(t, !ok, "at rest it asks for nothing")

	start := time.Second
	testing.expect_value(t, sway_at(&ui, start, true, 1, start), 0) // from where it stood
	wake, woken := gui.next_wake(&ui)
	testing.expect(t, woken && wake == start + 16 * MS, "the next animation frame")
	testing.expect_value(t, sway_at(&ui, start - 50 * MS, true, 1, start), 0) // a start still to come

	for seed in u64(1) ..= 8 {
		top, early, previous: f32
		for ms in 0 ..< 1000 {
			x := sway_at(&ui, start + time.Duration(ms) * MS, true, seed, start)
			testing.expect(t, abs(x - previous) < 0.1, "no jump")
			previous = x
			top = max(top, abs(x))
			if ms <= 14 do early = max(early, abs(x))
		}
		testing.expect(t, top > 2.1 && top <= 2.2, "it reaches its amplitude and no more")
		testing.expect(t, early < 0.1, "it starts gently")
	}

	// Neighbours are out of step, and hours do not wear the motion down.
	now := start + 10 * time.Hour
	a, b := sway_at(&ui, now, true, 1, start), sway_at(&ui, now, true, 2, start)
	testing.expect(t, abs(a - b) > 0.1, "staggered")
	next := sway_at(&ui, now + MS, true, 1, start)
	testing.expect(t, next != a && abs(next - a) < 0.1, "still smooth")
}

@(private = "file")
wobble_at :: proc(ui: ^gui.Ui, now: time.Duration, active: bool, seed: u64, start: time.Duration = 0) -> f32 {
	gui.frame_begin(ui, 100, 100, now)
	defer gui.frame_end(ui)
	return gui.wobble(ui, active, start, seed)
}

@(test)
wobble_ramps_up_staggers_and_wakes :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)

	testing.expect_value(t, wobble_at(&ui, time.Second, false, 1), 0)
	_, ok := gui.next_wake(&ui)
	testing.expect(t, !ok, "at rest it asks for nothing")

	start := time.Second
	testing.expect_value(t, wobble_at(&ui, start, true, 1, start), 0)
	wake, woken := gui.next_wake(&ui)
	testing.expect(t, woken && wake == start + 16 * MS, "the next animation frame")
	for seed in u64(1) ..= 8 {
		top, early: f32
		for ms in 0 ..< 1000 {
			a := abs(wobble_at(&ui, start + time.Duration(ms) * MS, true, seed, start))
			top = max(top, a)
			if ms <= 14 do early = max(early, a)
		}
		testing.expect(t, top > 0.0235 && top <= 0.024, "it reaches its largest angle and no more")
		testing.expect(t, early < 0.001, "it starts gently")
	}
	now := start + time.Second
	a, b := wobble_at(&ui, now, true, 1, start), wobble_at(&ui, now, true, 2, start)
	testing.expect(t, abs(a - b) > 0.001, "staggered")
}

@(test)
motion_allocates_nothing :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	x, v: f32
	for i in 0 ..< 20 {
		x, v = gui.spring_step(x, v, 5, 20, 0.5, 0.016)
		offset_frame(&ui, {x, sway_at(&ui, time.Duration(i) * 16 * MS, true, 3)})
		rotation_frame(&ui, wobble_at(&ui, time.Duration(i) * 16 * MS, true, 3), x)
		press(&ui, time.Duration(i) * time.Second)
		press_frame(&ui, time.Duration(i) * time.Second + 420 * MS)
		gui.input_mouse_button(&ui, false)
		press_frame(&ui, time.Duration(i) * time.Second + 500 * MS)
		circle_frame(&ui, i % 2 == 0)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

// ---------------------------------------------------------------------------
// check_circle

@(private = "file")
circle_frame :: proc(ui: ^gui.Ui, checked: bool) -> (row: gui.Response) {
	gui.frame_begin(ui, 200, 200, 0)
	n := gui.node_open(ui, "row", at(10, 10, 100, 40), {flags = {.Hit}})
	row = gui.response(ui, n)
	w.check_circle(ui, checked, RED, BLACK, 0x112233FF, 20)
	gui.node_close(ui)
	gui.frame_end(ui)
	return
}

@(test)
check_circle_shows_its_state_and_takes_no_clicks :: proc(t: ^testing.T) {
	ui: gui.Ui
	motion_ui(&ui)
	defer gui.destroy(&ui)
	circle := gui.Layout_Rect{10, 10, 20, 20}

	circle_frame(&ui, false)
	cmds := gui.commands(&ui)
	testing.expect_value(t, len(cmds), 2)
	if len(cmds) == 2 {
		testing.expect(t, cmds[0].kind == .Rect && cmds[0].color == 0x112233FF, "background")
		testing.expect(t, cmds[0].rect == circle && cmds[0].radius == 10, "a circle")
		testing.expect(t, cmds[0].top_highlight != 0 && cmds[0].bottom_shade != 0, "bevel")
		testing.expect(t, cmds[1].kind == .Border && cmds[1].color == BLACK && cmds[1].rect == circle, "ring")
	}

	circle_frame(&ui, true)
	cmds = gui.commands(&ui)
	testing.expect_value(t, len(cmds), 2)
	if len(cmds) == 2 {
		testing.expect(t, cmds[0].kind == .Rect && cmds[0].color == RED && cmds[0].rect == circle, "filled with the accent")
		testing.expect(t, cmds[1].kind == .Rect && cmds[1].radius == 4, "dot")
		testing.expect_value(t, cmds[1].rect, gui.Layout_Rect{16, 16, 8, 8})
	}

	gui.input_mouse_move(&ui, 20, 20)
	testing.expect_value(t, circle_frame(&ui, true), gui.Response{.Hovered})
	testing.expect(t, gui.errors_take(&ui) == nil, "no errors")
}
