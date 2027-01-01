package gui_widgets

// A turning arc: something is running, for as long as it is drawn.

import "core:math"
import "core:time"
import gui ".."

SPINNER_TURN :: 900 * time.Millisecond // one full turn
SPINNER_FRAME :: 33 * time.Millisecond // it may turn for hours: 30 frames a second are enough for its size
@(private = "file")
SPINNER_ARC :: f32(0.7) // share of the circle that is drawn

// spinner draws an arc size wide with a line of width. Its angle comes from frame_begin's clock
// alone, so all spinners turn together and none keeps state. Asks for its next frame.
spinner :: proc(ui: ^gui.Ui, size, width: f32, color: gui.Color) {
	now := gui.frame_time(ui)
	gui.request_wake(ui, now + SPINNER_FRAME)
	turned := f32(f64(now % SPINNER_TURN) / f64(SPINNER_TURN))
	around := math.PI * (size - width) // the middle of the line
	_ = box(ui, {width = gui.px(size), height = gui.px(size), shrink = 0}, {
		border_color = color,
		border_width = width,
		border_dash  = {around * SPINNER_ARC, around * (1 - SPINNER_ARC)}, // one dash and one gap
		radius       = size / 2,
		rotation     = turned * math.TAU,
	})
}
