package gui

// Motion primitives: numbers over time, to put in Visual.offset, rotation,
// opacity or a widget's own state. Nothing here allocates.

import "core:math"
import "core:time"

// From this damping ratio on a spring counts as critically damped: closer to 1
// the underdamped form divides by almost nothing.
@(private = "file")
CRITICAL_ZETA :: f32(0.9999)

@(private = "file")
SWAY_FRAME :: 16 * time.Millisecond

// spring_step moves a damped spring dt seconds on from position x and velocity
// v. omega is its undamped angular frequency in rad/s and zeta its damping
// ratio: below 1 it overshoots target, from CRITICAL_ZETA on it does not. Zeta
// over 1 counts as 1, below 0 as 0.
//
// It is the exact solution of x'' = -omega^2 (x - target) - 2 zeta omega x', so
// the size of the steps does not change where the spring is at a given time.
// Without a positive dt nothing moves; without a positive omega there is no
// spring, and x just keeps its velocity.
spring_step :: proc "contextless" (x, v, target, omega, zeta, dt: f32) -> (nx, nv: f32) {
	if !(dt > 0) do return x, v
	if !(omega > 0) do return x + v * dt, v
	from := x - target
	if from == 0 && v == 0 do return target, 0
	if zeta >= CRITICAL_ZETA {
		decay := math.exp(-omega * dt)
		b := v + omega * from
		return target + (from + b * dt) * decay, (v - b * omega * dt) * decay
	}
	z := max(zeta, 0)
	damping := z * omega
	freq := omega * math.sqrt(1 - z * z)
	decay := math.exp(-damping * dt)
	sin, cos := math.sincos(freq * dt)
	b := (v + damping * from) / freq
	return target + (from * cos + b * sin) * decay, (v * cos - (from * freq + damping * b) * sin) * decay
}

// spring_step_2d moves two independent axes with the same (omega, zeta, dt),
// computing exp, sqrt and sincos once instead of twice. Results match two
// calls to spring_step.
spring_step_2d :: proc "contextless" (pos, vel, target: [2]f32, omega, zeta, dt: f32) -> (npos, nvel: [2]f32) {
	if !(dt > 0) do return pos, vel
	if !(omega > 0) do return pos + vel * dt, vel
	from := pos - target
	if from.x == 0 && from.y == 0 && vel.x == 0 && vel.y == 0 do return target, {}
	if zeta >= CRITICAL_ZETA {
		decay := math.exp(-omega * dt)
		b := vel + omega * from
		return target + (from + b * dt) * decay, (vel - b * omega * dt) * decay
	}
	z := max(zeta, 0)
	damping := z * omega
	freq := omega * math.sqrt(1 - z * z)
	decay := math.exp(-damping * dt)
	sin, cos := math.sincos(freq * dt)
	bx := (vel.x + damping * from.x) / freq
	by := (vel.y + damping * from.y) / freq
	npos = {
		target.x + (from.x * cos + bx * sin) * decay,
		target.y + (from.y * cos + by * sin) * decay,
	}
	nvel = {
		(vel.x * cos - (from.x * freq + damping * bx) * sin) * decay,
		(vel.y * cos - (from.y * freq + damping * by) * sin) * decay,
	}
	return npos, nvel
}

// rubber_band applies hyperbolic resistance to overflow past a boundary:
// f(d) = c*d*L / (L + c*|d|). It is odd-symmetric, C1-continuous, strictly
// monotonic, has slope tension (c) at 0, and stays strictly inside (-limit, limit).
rubber_band :: proc "contextless" (overflow, limit: f32, tension: f32 = 0.55) -> f32 {
	if !(limit > 0) || !(tension > 0) || !(abs(overflow) <= max(f32)) || overflow == 0 do return 0
	scaled := tension * overflow
	return (scaled * limit) / (limit + abs(scaled))
}

// exp_smooth is the exact zero-order-hold solution of tau*y' + y = target over
// dt seconds, so smoothing behaves identically across frame rates.
exp_smooth :: proc "contextless" (current, target, tau, dt: f32) -> f32 {
	if !(dt > 0) || current == target do return current
	if !(tau > 0) do return target
	return current + (target - current) * (1 - math.exp(-dt / tau))
}

// sway is a sideways wobble in pixels, within -amplitude ..= amplitude, for
// Visual.offset.x. It grows from 0 over ramp_s seconds after start (a time of
// frame_begin's clock). Seeds, e.g. item ids, set the phase, so neighbours do
// not move as one. While active it asks for the next animation frame; when not
// it is 0 and asks for nothing.
sway :: proc(ui: ^Ui, active: bool, start: time.Duration, seed: u64, amplitude: f32 = 2.2, freq_hz: f32 = 2.6, ramp_s: f32 = 0.14) -> f32 {
	if !active do return 0
	request_wake(ui, ui.now + SWAY_FRAME)
	// f64 keeps the phase exact however long it runs.
	t := max(time.duration_seconds(ui.now - start), 0)
	grown: f32 = 1
	if ramp_s > 0 {
		p := min(f32(t) / ramp_s, 1)
		grown = p * p * (3 - 2 * p)
	}
	// Fibonacci hashing: consecutive seeds land far apart on the circle.
	turn := f64(seed * 0x9E3779B97F4A7C15 >> 32) / f64(1 << 32)
	return amplitude * grown * f32(math.sin(math.TAU * (t * f64(freq_hz) + turn)))
}

// wobble is sway as an angle in radians, within -max_rad ..= max_rad, for
// Visual.rotation: the node rocks around its own center.
wobble :: proc(ui: ^Ui, active: bool, start: time.Duration, seed: u64, max_rad: f32 = 0.024, freq_hz: f32 = 3.2, ramp_s: f32 = 0.14) -> f32 {
	return sway(ui, active, start, seed, max_rad, freq_hz, ramp_s)
}
