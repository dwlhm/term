package gui_tests

import "core:math"
import "core:testing"
import "core:time"
import gui ".."
import w "../widgets"

@(test)
spinner_turns_and_keeps_asking :: proc(t: ^testing.T) {
	u: gui.Ui
	testing.expect_value(t, gui.init(&u, gui.DEFAULT_CONFIG), nil)
	defer gui.destroy(&u)

	draw :: proc(u: ^gui.Ui, now: time.Duration, shown := true) -> (ring: gui.Cmd) {
		gui.frame_begin(u, 100, 100, now)
		if shown do w.spinner(u, 10, 2, 0x89B4FAFF)
		gui.frame_end(u)
		for c in gui.commands(u) do if c.kind == .Border do ring = c
		return
	}

	// One dash and its gap go round once, so the circle has an opening that can be seen turning.
	ring := draw(&u, 0)
	testing.expect_value(t, ring.rotation, 0)
	testing.expect(t, ring.border_dash.y > 0, "the circle is open")
	testing.expect(t, abs(ring.border_dash.x + ring.border_dash.y - math.PI * 8) < 0.01, "one arc")
	testing.expect(t, !gui.wants_frame(&u, w.SPINNER_FRAME / 2), "no frame before the next step")
	testing.expect(t, gui.wants_frame(&u, w.SPINNER_FRAME), "the next step is due")

	ring = draw(&u, w.SPINNER_TURN / 4)
	testing.expect(t, abs(ring.rotation - math.TAU / 4) < 0.001, "a quarter turn, clockwise")
	testing.expect(t, u.has_damage, "the turn is drawn again")
	ring = draw(&u, 1000 * time.Hour * 24 + w.SPINNER_TURN / 4)
	testing.expect(t, ring.rotation >= 0 && ring.rotation < math.TAU, "the angle stays small however long it runs")

	// Gone: nothing keeps the gui awake.
	_ = draw(&u, 2000 * time.Hour * 24, false)
	testing.expect(t, !gui.wants_frame(&u, 3000 * time.Hour * 24), "no spinner, no wake")
}
