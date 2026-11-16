package state_sync_tests

// Shared fixtures for the State Sync v1 contract tests: a core-side Terminal,
// the attach state, and a client mirror wired the way a session core and a
// client will be (build a frame, apply it, acknowledge it), with no codec.

import "core:strings"
import "core:testing"
import ss ".."
import build "../build"
import terminal "../../../src/core/terminal"

Rig :: struct {
	term:   terminal.Terminal,
	sync:   ss.Attach_Sync,
	mirror: ss.Screen_Mirror,
	events: [dynamic]ss.Event,
}

ALL_CAPS :: ss.Caps{.State_Sync, .Semantic_Input, .Images, .Surfaces, .History}

rig_open :: proc(t: ^testing.T, rows, cols: int, budget := ss.History_Budget{0, ss.DEFAULT_HISTORY_MAX}) -> ^Rig {
	r := new(Rig)
	terminal.terminal_init(&r.term, rows, cols)
	testing.expect_value(t, ss.sync_init(&r.sync, ALL_CAPS, budget), ss.Error.None)
	testing.expect_value(t, ss.mirror_init(&r.mirror, budget), ss.Error.None)
	return r
}

rig_close :: proc(r: ^Rig) {
	ss.mirror_destroy(&r.mirror)
	ss.sync_destroy(&r.sync)
	terminal.terminal_destroy(&r.term)
	delete(r.events)
	free(r)
}

rig_feed :: proc(r: ^Rig, bytes: string) {
	terminal.terminal_feed_string(&r.term, bytes)
}

// rig_frame builds the next frame without applying it (memory: temp allocator).
rig_frame :: proc(t: ^testing.T, r: ^Rig) -> (f: ss.Frame, ok: bool) {
	// The rig plays the core: what the program sent besides screen state goes
	// into the frame.
	outbox := make([dynamic]terminal.Terminal_Event, context.temp_allocator)
	terminal.terminal_take_events(&r.term, &outbox)
	events := make([dynamic]ss.Event, context.temp_allocator)
	for ev in outbox {
		append(&events, build.event_of(ev, context.temp_allocator))
		terminal.terminal_event_free(&r.term, ev)
	}
	err := build.frame_build(&r.term, &r.sync, &f, context.temp_allocator, events[:])
	testing.expect_value(t, err, ss.Error.None)
	return f, err == .None
}

// rig_deliver applies f to the mirror and acknowledges it, as a client does.
rig_deliver :: proc(t: ^testing.T, r: ^Rig, f: ^ss.Frame) -> bool {
	err := ss.mirror_apply(&r.mirror, f, &r.events)
	testing.expect_value(t, err, ss.Error.None)
	if err != .None do return false
	ack := ss.sync_ack(&r.sync, f.seq)
	testing.expect_value(t, ack, ss.Error.None)
	return ack == .None
}

// rig_pump: one full round trip; returns the frame that travelled.
rig_pump :: proc(t: ^testing.T, r: ^Rig) -> (f: ss.Frame, ok: bool) {
	f = rig_frame(t, r) or_return
	return f, rig_deliver(t, r, &f)
}

row_text :: proc(row: ss.Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	for run in row.runs do strings.write_string(&b, run.text)
	return strings.to_string(b)
}

// mirror_text: the visible row as the client shows it ("" when missing).
mirror_text :: proc(r: ^Rig, row: int, grid: ss.Grid_Id = 0) -> string {
	mr, ok := ss.mirror_row(&r.mirror, grid, row)
	return row_text(mr) if ok else ""
}

// core_text: the same row read straight from the core's grid, trailing blanks
// trimmed, for comparing the mirror against the source of truth.
core_text :: proc(r: ^Rig, row: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for col in 0 ..< r.term.cols {
		c := terminal.terminal_get_cell(&r.term, row, col)
		if .Wide_Continuation in c.flags do continue
		strings.write_rune(&b, rune(c.char) if c.char != 0 else ' ')
	}
	return strings.trim_right(strings.to_string(b), " ")
}

// mirror_matches_core: every visible row of grid 0 reads the same on both
// sides. Trailing spaces are trimmed on both: a styled blank is sent (it has a
// visible background) while core_text cannot tell it from a default one;
// styles are compared on their own (expect_cell_style).
mirror_matches_core :: proc(t: ^testing.T, r: ^Rig, loc := #caller_location) -> bool {
	for row in 0 ..< r.term.rows {
		want, got := core_text(r, row), strings.trim_right(mirror_text(r, row), " ")
		if want == got do continue
		testing.expectf(t, false, "row %d: core %q, mirror %q", row, want, got, loc = loc)
		return false
	}
	return true
}
