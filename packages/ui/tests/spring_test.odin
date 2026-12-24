package ui_tests

import "core:math"
import "core:testing"
import ui "../"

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

@test
test_box_contains_point_edges_and_empty :: proc(t: ^testing.T) {
	b := ui.box_from_rect({10, 20, 100, 30})
	testing.expect(t, ui.box_contains_point(b, 10, 20), "top-left corner is inside")
	testing.expect(t, ui.box_contains_point(b, 110, 50), "bottom-right corner is inside")
	testing.expect(t, !ui.box_contains_point(b, 9.9, 30), "left of the box is outside")
	testing.expect(t, !ui.box_contains_point(b, 50, 50.1), "below the box is outside")
	testing.expect(t, !ui.box_contains_point(ui.box_from_rect({10, 20, 0, 30}), 10, 30), "a zero-width box holds no point")
	testing.expect(t, !ui.box_contains_point(ui.box_from_rect({10, 20, 30, 0}), 20, 20), "a zero-height box holds no point")
}
