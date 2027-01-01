package term

// The fill behind the active item of a row: the Group Switcher and the tab strip. Switching
// slides it from the item that was active to the new one.

import "core:time"
import gui "../../../packages/gui"

@(private = "file")
SLIDE_OMEGA :: f32(22) // rad/s, critically damped: there in about a quarter second
@(private = "file")
SLIDE_SETTLE_POS :: f32(0.25) // logical pixels
@(private = "file")
SLIDE_SETTLE_VEL :: f32(4) // logical pixels per second
@(private = "file")
SLIDE_FRAME :: 16 * time.Millisecond

// Active_Slide holds where the fill is, in the row's coordinates.
Active_Slide :: struct {
	shown:      bool, // false until the first active item was placed
	row_id:     u32, // which set of items the row shows
	item_id:    u32, // the item it is at, or on its way to
	pos, vel:   [2]f32, // x and width
	from_x:     f32, // where the current slide began
	from_color: gui.Color,
	color:      gui.Color,
	moving:     bool,
	last_now:   time.Duration,
}

// active_slide_step moves the fill towards the active item at x, w. Only another item of the same
// row slides: one that is renamed, moved or resized takes its fill along at once, and so does a
// row that now shows other items (another row_id). Asks for the next frame while it moves.
active_slide_step :: proc(s: ^Active_Slide, ui: ^gui.Ui, row_id, item_id: u32, x, w: f32, color: gui.Color) {
	now := gui.frame_time(ui)
	target := [2]f32{x, w}
	if !s.shown || row_id != s.row_id {
		s^ = {shown = true, row_id = row_id, item_id = item_id, pos = target, color = color}
		return
	}
	if item_id != s.item_id {
		s.item_id = item_id
		s.from_x, s.from_color = s.pos.x, s.color
		s.moving = true
		s.last_now = now // the time since the last frame was spent at rest
	}
	if !s.moving {
		s.pos, s.color = target, color
		return
	}

	dt := f32(time.duration_seconds(now - s.last_now))
	s.last_now = now
	s.pos, s.vel = gui.spring_step_2d(s.pos, s.vel, target, SLIDE_OMEGA, 1, dt)
	off, speed := s.pos - target, s.vel
	if max(abs(off.x), abs(off.y)) < SLIDE_SETTLE_POS && max(abs(speed.x), abs(speed.y)) < SLIDE_SETTLE_VEL {
		s.pos, s.vel, s.color = target, {}, color
		s.moving = false
		return
	}
	way := abs(x - s.from_x)
	s.color = active_slide_mix(s.from_color, color, 1 - abs(off.x) / way if way > 0 else 1)
	gui.request_wake(ui, now + SLIDE_FRAME)
}

// active_slide_mix blends two 0xRRGGBBAA colors channel by channel.
active_slide_mix :: proc "contextless" (a, b: gui.Color, t: f32) -> gui.Color {
	share := clamp(t, 0, 1)
	out: u32
	for shift := uint(0); shift < 32; shift += 8 {
		from, to := f32(u32(a) >> shift & 0xFF), f32(u32(b) >> shift & 0xFF)
		out |= u32(from + (to - from) * share + 0.5) << shift
	}
	return gui.Color(out)
}

// active_slide_node draws the fill h high in a row row_h high, before the row's items. visual
// brings the look; its radius is set here.
active_slide_node :: proc(s: ^Active_Slide, ui: ^gui.Ui, row_h, h: f32, visual: gui.Visual) {
	visual := visual
	visual.radius = h * 0.5
	gui.node_open(ui, "active_slide", {
		position = .Absolute,
		inset    = {left = gui.px(s.pos.x), top = gui.px((row_h - h) * 0.5)},
		width    = gui.px(s.pos[1]),
		height   = gui.px(h),
	}, visual)
	gui.node_close(ui)
}
