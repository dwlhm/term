package ui

// Second-order damped spring physics for smooth UI animations.

Spring_1D :: struct {
	val:    f32,
	vel:    f32,
	target: f32,
}

Spring_Rect :: struct {
	x: Spring_1D,
	y: Spring_1D,
	w: Spring_1D,
	h: Spring_1D,
}

spring_1d_step :: proc "contextless" (s: ^Spring_1D, dt, omega, zeta: f32) -> (moving: bool) {
	if s == nil do return false
	accel := -omega * omega * (s.val - s.target) - 2.0 * zeta * omega * s.vel
	s.vel += accel * dt
	s.val += s.vel * dt
	if abs(s.val - s.target) < 0.25 && abs(s.vel) < 1.0 {
		s.val = s.target
		s.vel = 0.0
		return false
	}
	return true
}

spring_rect_step :: proc "contextless" (r: ^Spring_Rect, dt, omega, zeta: f32) -> (moving: bool) {
	if r == nil do return false
	mx := spring_1d_step(&r.x, dt, omega, zeta)
	my := spring_1d_step(&r.y, dt, omega, zeta)
	mw := spring_1d_step(&r.w, dt, omega, zeta)
	mh := spring_1d_step(&r.h, dt, omega, zeta)
	return mx || my || mw || mh
}
