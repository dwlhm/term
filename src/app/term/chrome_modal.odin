package term

import gui "../../../packages/gui"

// Shared modal animation primitives (Command Center, quit and takeover confirmations).
// Modal_Anim is a gui.spring_step from closed to open and back: stable for any dt,
// C1-continuous across mid-flight interruptions.

MODAL_OPEN_OMEGA  :: f32(28.0) // rad/s (~220ms settle)
MODAL_OPEN_ZETA   :: f32(1.0)  // critically damped opacity fade-in
MODAL_CLOSE_OMEGA :: f32(34.0) // rad/s (~185ms settle)
MODAL_CLOSE_ZETA  :: f32(1.0)  // critically damped opacity fade-out (fast start, smooth tail)
MODAL_SETTLE_POS  :: f32(0.001)
MODAL_SETTLE_VEL  :: f32(0.005)
MODAL_OFFSET_Y_PX :: f32(0.0)  // pure opacity fade (no vertical shift)

chrome_modal_ease :: proc "contextless" (t: f32) -> f32 {
	return 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t)
}

Modal_Anim :: struct {
	visible: bool,
	closing: bool,
	t:       f32, // spring position (0 = closed, 1 = open)
	vel:     f32, // spring velocity (units/s)
}

modal_anim_open :: proc "contextless" (a: ^Modal_Anim) {
	if a == nil do return
	// Preserve in-flight t and vel if reopened while closing for C1 continuity.
	if !a.closing {
		a.t = 0
		a.vel = 0
	}
	a.visible = true
	a.closing = false
}

modal_anim_close :: proc "contextless" (a: ^Modal_Anim) {
	if a == nil || !a.visible do return
	a.visible = false
	a.closing = true
}

modal_anim_update :: proc "contextless" (a: ^Modal_Anim, dt: f32) -> (animating: bool) {
	if a == nil do return false
	if !a.visible && !a.closing do return false
	target: f32 = 1.0 if a.visible else 0.0
	omega := MODAL_OPEN_OMEGA if a.visible else MODAL_CLOSE_OMEGA
	zeta := MODAL_OPEN_ZETA if a.visible else MODAL_CLOSE_ZETA

	a.t, a.vel = gui.spring_step(a.t, a.vel, target, omega, zeta, dt)
	if abs(a.t - target) < MODAL_SETTLE_POS && abs(a.vel) < MODAL_SETTLE_VEL {
		a.t = target
		a.vel = 0
		if !a.visible do a.closing = false
		return false
	}
	return true
}

modal_anim_active :: proc "contextless" (a: Modal_Anim) -> bool {
	if a.closing do return true
	if a.visible do return abs(a.t - 1.0) >= MODAL_SETTLE_POS || abs(a.vel) >= MODAL_SETTLE_VEL
	return false
}

modal_anim_opacity :: proc "contextless" (a: Modal_Anim) -> f32 {
	return clamp(a.t, f32(0), f32(1))
}

modal_anim_offset_y :: proc "contextless" (a: Modal_Anim) -> f32 {
	// Lifts gently upward into place on open and drops downward on close.
	return (1.0 - a.t) * MODAL_OFFSET_Y_PX
}

modal_anim_shown :: proc "contextless" (a: Modal_Anim) -> bool {
	return a.visible || a.closing
}
