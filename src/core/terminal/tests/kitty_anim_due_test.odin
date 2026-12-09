package terminal_tests

import "core:testing"
import ext "../extension"

@(private = "file")
_make_anim_img :: proc(state: ext.Kitty_Anim_State, cur: int, last_tick: i64, gaps: []int) -> ext.Kitty_Image {
	img: ext.Kitty_Image
	img.id = 1
	img.width = 1
	img.height = 1
	img.is_active = true
	img.pixels = make([]u8, 4)
	img.animation.frames = make([dynamic]ext.Kitty_Frame, 0, len(gaps))
	for g, i in gaps {
		px := make([]u8, 4)
		px[0] = u8(i + 1)
		px[3] = 255
		append(&img.animation.frames, ext.Kitty_Frame{
			frame_num   = i + 1,
			duration_ms = g,
			pixels      = px,
			width       = 1,
			height      = 1,
		})
	}
	img.animation.state = state
	img.animation.current_frame = cur
	img.animation.last_tick_ms = last_tick
	return img
}

@(private = "file")
_free_anim_img :: proc(img: ^ext.Kitty_Image) {
	delete(img.pixels)
	ext.kitty_animation_destroy(&img.animation, context.allocator)
}

@(test)
test_kitty_animation_due_ms_states :: proc(t: ^testing.T) {
	// Stopped -> !ok
	{
		img := _make_anim_img(.Stopped, 0, 1000, {500, 500})
		defer _free_anim_img(&img)
		_, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, !ok, "stopped animation must not be due")
	}
	// Running 2 frames, last_tick=1000, gap=500 -> due_ms=1500
	{
		img := _make_anim_img(.Running, 0, 1000, {500, 200})
		defer _free_anim_img(&img)
		due, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, ok, "running 2-frame animation must be due")
		testing.expect_value(t, due, i64(1500))
	}
	// last_tick=0 -> due now (<= 0)
	{
		img := _make_anim_img(.Running, 0, 0, {500, 200})
		defer _free_anim_img(&img)
		due, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, ok, "running animation with last_tick==0 must be due")
		testing.expect(t, due <= 0, "last_tick==0 must be due immediately")
	}
	// Loading at last frame -> !ok (waits for new frames)
	{
		img := _make_anim_img(.Loading, 1, 1000, {500, 200})
		defer _free_anim_img(&img)
		_, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, !ok, "loading at last frame must not be due")
	}
	// Loops exhausted (transitions to .Stopped) -> !ok
	{
		img := _make_anim_img(.Running, 1, 1000, {100, 100})
		defer _free_anim_img(&img)
		img.animation.loop_count = 1
		img.animation.current_loop = 0
		ticked := ext.kitty_animation_tick(&img, 1200)
		testing.expect(t, ticked, "final tick should run")
		testing.expect_value(t, img.animation.state, ext.Kitty_Anim_State.Stopped)
		_, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, !ok, "exhausted animation must not be due")
	}
	// All-gapless -> !ok (no busy loop)
	{
		img := _make_anim_img(.Running, 0, 1000, {0, 0})
		defer _free_anim_img(&img)
		_, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, !ok, "all-gapless animation must not be due")
	}
	// Gapless current frame with a timed successor -> due immediately at last_tick_ms
	{
		img := _make_anim_img(.Running, 0, 1000, {0, 200})
		defer _free_anim_img(&img)
		due, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, ok, "gapless current with timed successor must be due")
		testing.expect_value(t, due, i64(1000))
	}
	// Loading with only gapless frames remaining -> !ok
	{
		img := _make_anim_img(.Loading, 0, 1000, {200, 0})
		defer _free_anim_img(&img)
		_, ok := ext.kitty_animation_due_ms(&img)
		testing.expect(t, !ok, "loading with only gapless frames remaining must not be due")
	}
}

@(test)
test_kitty_animation_due_ms_matches_tick_property :: proc(t: ^testing.T) {
	Case :: struct {
		state:     ext.Kitty_Anim_State,
		cur:       int,
		last_tick: i64,
		gaps:      [2]int,
	}
	cases := [?]Case{
		{.Running, 0, 1000, {500, 200}},
		{.Running, 0, 1000, {0, 200}},   // gapless frame 0 -> due immediately at last_tick_ms
		{.Running, 0, 0, {500, 200}},    // last_tick == 0 -> due now
		{.Loading, 0, 5000, {120, 120}}, // loading not at last frame
	}
	for &c in cases {
		img := _make_anim_img(c.state, c.cur, c.last_tick, c.gaps[:])
		defer _free_anim_img(&img)
		due, ok := ext.kitty_animation_due_ms(&img)
		if !testing.expect(t, ok, "active case must report ok=true") do continue
		testing.expect(t, !ext.kitty_animation_tick(&img, due - 1), "now < due_ms must not tick")
		testing.expect(t, ext.kitty_animation_tick(&img, due), "now >= due_ms must tick")
	}
}
