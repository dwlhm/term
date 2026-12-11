package headless

// Handover across a core restart. A planned restart saves each screen as a
// snapshot (the model's paint plus its OSC 7501 status); the next engine
// rebuilds the screen from it and replays the tail (what the program printed
// since), whose replies nobody sent yet. After a crash there is no snapshot:
// the tail alone rebuilds the screen and its replies were sent long ago. A
// replay tells no viewer anything but a new epoch. Reading and writing the
// snapshot is the embedder's.

import terminal "../vt"
import extension "../vt/extension"

// SNAPSHOT_HISTORY: scrollback lines a snapshot keeps.
SNAPSHOT_HISTORY :: 10_000

// engine_snapshot appends session id's snapshot to out; false = no such
// running session (an exited one needs none).
engine_snapshot :: proc(e: ^Engine, id: u32, out: ^[dynamic]u8) -> bool {
	s := engine_session(e, id)
	if s == nil || session_exited(s) do return false
	terminal.terminal_paint(&s.term, out, SNAPSHOT_HISTORY)
	extension.osc_7501_encode(&s.program_status, out)
	return true
}

// engine_replay rebuilds session id's screen from snapshot (nil = none: a
// crash) and tail. After a planned handover (answer_tail, with a snapshot)
// the tail's replies go to the program: nobody answered them; otherwise
// they were sent before the crash.
engine_replay :: proc(e: ^Engine, id: u32, snapshot, tail: []u8, answer_tail: bool) {
	s := engine_session(e, id)
	if s == nil do return
	_begin(e)
	s.replaying = true
	if snapshot != nil {
		terminal.terminal_feed_bytes(&s.term, snapshot)
		_drop_replies(s) // answered before the restart
		_ = terminal.terminal_consume_damage(&s.term)
		_request_lost_surfaces(s)
	}
	terminal.terminal_feed_bytes(&s.term, tail)
	s.replaying = false
	if snapshot != nil && answer_tail do _replies(e, s)
	else do _drop_replies(s)
	engine_drop_events(e, id) // its notifications were shown already
	_ = terminal.terminal_consume_damage(&s.term)
	engine_repaint(e, id) // a viewer can attach before the tail is in
}

@(private = "file")
_drop_replies :: proc(s: ^Session) {
	buf: [REPLY_CHUNK]u8
	for terminal.terminal_drain_response(&s.term, buf[:]) > 0 {}
}

// _request_lost_surfaces asks the program to redraw the surfaces whose
// image the snapshot could not carry.
@(private = "file")
_request_lost_surfaces :: proc(s: ^Session) {
	ks := terminal.terminal_kitty_state(&s.term)
	for i in 0 ..< len(s.term.surfaces) {
		surf := &s.term.surfaces[i]
		if surf.image_id == 0 do continue
		if extension.kitty_graphics_get_image(ks, surf.image_id) == nil {
			model_notify_surface_resize(s, surf.id, surf.grid.col_count, surf.grid.row_count)
		}
	}
}
