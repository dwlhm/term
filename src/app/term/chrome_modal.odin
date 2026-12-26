package term

// Shared modal animation primitives (Command Center, quit and takeover confirmations).

chrome_modal_ease :: proc "contextless" (t: f32) -> f32 {
	return 1.0 - (1.0 - t) * (1.0 - t) * (1.0 - t)
}

Modal_Anim :: struct {
	visible: bool,
	closing: bool,
	t:       f32,
}

modal_anim_open :: proc "contextless" (a: ^Modal_Anim) {
	if a == nil do return
	a^ = {visible = true}
}

modal_anim_close :: proc "contextless" (a: ^Modal_Anim) {
	if a == nil || !a.visible do return
	a.visible = false
	a.closing = true
}

modal_anim_update :: proc "contextless" (a: ^Modal_Anim, dt: f32) -> (animating: bool) {
	if a == nil do return false
	if a.visible {
		a.t = min(f32(1.0), a.t + dt / 0.12)
	} else if a.closing {
		a.t = max(f32(0.0), a.t - dt / 0.09)
		a.closing = a.t > 0
	}
	return (a.t > 0 && a.t < 1) || a.closing
}

modal_anim_shown :: proc "contextless" (a: Modal_Anim) -> bool {
	return a.visible || a.closing
}
