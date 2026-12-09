package state_sync_tests

// OSC 9;4 progress travels from the core's Terminal to a viewer's: the core
// parses it, a HINTS change carries it, the wire keeps it, and the viewer's
// mirror Terminal holds it for the tab bar.

import "core:testing"
import ss ".."
import cells "../cells"
import wire "../wire"
import terminal "../../../src/core/terminal"
import extension "../../../src/core/terminal/extension"

@(test)
test_progress_reaches_the_viewer :: proc(t: ^testing.T) {
	r := rig_open(t, 4, 20)
	defer rig_close(r)
	viewer: terminal.Terminal
	terminal.terminal_init(&viewer, 4, 20)
	defer terminal.terminal_destroy(&viewer)
	cm: cells.Cell_Mirror
	cells.cells_init(&cm, &viewer)
	defer cells.cells_destroy(&cm)

	deliver :: proc(t: ^testing.T, r: ^Rig, cm: ^cells.Cell_Mirror) -> (ss.Frame, bool) {
		f, ok := rig_pump(t, r)
		if !ok do return {}, false
		bytes := make([dynamic]u8, context.temp_allocator)
		wire.encode_frame(&f, &bytes)
		back: ss.Frame
		if !testing.expect(t, wire.decode_frame(bytes[:], &back, context.temp_allocator), "frame decodes") do return {}, false
		return back, testing.expect_value(t, cells.cells_apply(cm, &back), ss.Error.None)
	}

	if _, ok := deliver(t, r, &cm); !ok do return
	rig_feed(r, "\x1b]9;4;1;42\x07")
	f, ok := deliver(t, r, &cm)
	if !ok do return
	h, has := f.hints.?
	testing.expect(t, has, "a progress change sends HINTS")
	testing.expect_value(t, h.progress, ss.Progress{state = 1, value = 42})
	testing.expect_value(t, viewer.progress, extension.Terminal_Progress{state = .Normal, value = 42})

	rig_feed(r, "\x1b]9;4;0\x07")
	if _, ok2 := deliver(t, r, &cm); !ok2 do return
	testing.expect_value(t, viewer.progress, extension.Terminal_Progress{})
}
