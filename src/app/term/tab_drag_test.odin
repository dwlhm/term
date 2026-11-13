package term

import "core:math"
import "core:testing"
import ui "../../../packages/ui"
import chrome_splits "../../../packages/ui/splits"

@(private = "file")
_verify_spring_retarget :: proc(t: ^testing.T, dt, omega, zeta: f32) {
	s := ui.Spring_1D{val = 0.0, vel = 0.0, target = 100.0}
	for _ in 0 ..< 8 {
		ui.spring_1d_step(&s, dt, omega, zeta)
	}
	testing.expect(t, s.vel > 1.0, "spring should have momentum mid-flight")
	val_before := s.val
	s.target = 40.0
	ui.spring_1d_step(&s, dt, omega, zeta)
	testing.expect(t, math.abs(s.val - val_before) < 50.0, "position must not teleport on retarget")

	converged := false
	for _ in 0 ..< 200 {
		if !ui.spring_1d_step(&s, dt, omega, zeta) {
			converged = true
			break
		}
	}
	testing.expect(t, converged, "retargeted spring must converge")
	testing.expect_value(t, s.val, 40.0)
	testing.expect_value(t, s.vel, 0.0)
}

@test
test_spring_1d_continuity_and_convergence :: proc(t: ^testing.T) {
	s := ui.Spring_1D{val = 0.0, vel = 0.0, target = 100.0}
	dt: f32 = 1.0 / 60.0
	omega: f32 = 30.0
	zeta: f32 = 0.88

	converged := false
	prev_val := s.val
	for _ in 0 ..< 200 {
		moving := ui.spring_1d_step(&s, dt, omega, zeta)
		testing.expect(t, !math.is_nan(s.val) && !math.is_nan(s.vel), "values must not be NaN")
		if !moving {
			converged = true
			break
		}
		step_delta := math.abs(s.val - prev_val)
		testing.expect(t, step_delta <= math.abs(s.vel) * dt + 0.01, "position updates smoothly")
		prev_val = s.val
	}
	testing.expect(t, converged, "spring must converge within 200 steps")
	testing.expect_value(t, s.val, 100.0)
	testing.expect_value(t, s.vel, 0.0)

	_verify_spring_retarget(t, dt, omega, zeta)
}

@(private = "file")
_verify_drop_zones :: proc(t: ^testing.T) {
	pane_r := [4]f32{100.0, 100.0, 400.0, 300.0}
	gap: f32 = 8.0

	zl, rl := chrome_splits.split_compute_drop_zone(pane_r, {110.0, 200.0}, gap)
	testing.expect_value(t, zl, chrome_splits.Split_Drop_Zone.Left)
	testing.expect_value(t, rl, [4]f32{100.0, 100.0, 196.0, 300.0})

	zr, rr := chrome_splits.split_compute_drop_zone(pane_r, {490.0, 200.0}, gap)
	testing.expect_value(t, zr, chrome_splits.Split_Drop_Zone.Right)
	testing.expect_value(t, rr, [4]f32{304.0, 100.0, 196.0, 300.0})

	zt, rt := chrome_splits.split_compute_drop_zone(pane_r, {250.0, 110.0}, gap)
	testing.expect_value(t, zt, chrome_splits.Split_Drop_Zone.Top)
	testing.expect_value(t, rt, [4]f32{100.0, 100.0, 400.0, 146.0})

	zb, rb := chrome_splits.split_compute_drop_zone(pane_r, {250.0, 390.0}, gap)
	testing.expect_value(t, zb, chrome_splits.Split_Drop_Zone.Bottom)
	testing.expect_value(t, rb, [4]f32{100.0, 254.0, 400.0, 146.0})

	z_out, _ := chrome_splits.split_compute_drop_zone(pane_r, {50.0, 50.0}, gap)
	testing.expect_value(t, z_out, chrome_splits.Split_Drop_Zone.None)
}

@test
test_tab_drag_mode_transitions :: proc(t: ^testing.T) {
	layout: Layout_State
	layout_init(&layout)

	testing.expect(t, !tab_drag_is_active(&layout), "initially inactive")
	testing.expect(t, !tab_drag_is_animating(&layout), "initially not animating")

	layout.tab_drag.phase = .Reorder
	testing.expect(t, tab_drag_is_active(&layout), "reorder is active")

	layout.tab_drag.phase = .Dock_Split
	testing.expect(t, tab_drag_is_active(&layout), "dock split is active")

	layout.tab_drag.phase = .Detach_Window
	testing.expect(t, tab_drag_is_active(&layout), "detach window is active")

	layout.tab_drag.phase = .Fly_Back
	testing.expect(t, tab_drag_is_animating(&layout), "fly back must animate")

	layout.tab_drag.phase = .Idle
	layout.tab_drag.lift_spring = {val = 0.8, vel = -2.0, target = 0.0}
	testing.expect(t, tab_drag_is_animating(&layout), "active lift spring must report animating")

	_verify_drop_zones(t)
}
