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
	if zeta >= CRITICAL_ZETA {
		decay := math.exp(-omega * dt)
		b := v + omega * from
		return target + (from + b * dt) * decay, (v - b * omega * dt) * decay
	}
	damping := max(zeta, 0) * omega
	freq := omega * math.sqrt(1 - max(zeta, 0) * max(zeta, 0))
	decay := math.exp(-damping * dt)
	sin, cos := math.sincos(freq * dt)
	b := (v + damping * from) / freq
	return target + (from * cos + b * sin) * decay, (v * cos - (from * freq + damping * b) * sin) * decay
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
