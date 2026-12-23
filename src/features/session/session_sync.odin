package feature_session

// A session shown through a state-sync attach: the link delivers frames, not
// PTY bytes. They are cut out of the inbox stream, applied to sess.term as
// cells (state_sync/cells: no parsing) and acknowledged.

import "core:fmt"
import "core:mem/virtual"
import ss "../../../packages/state_sync"
import extension "../../../packages/vt/extension"
import cells "../../../packages/state_sync/cells"
import wire "../../../packages/state_sync/wire"
import hl "../../../packages/headless"

Session_Sync :: struct {
	cm:     cells.Cell_Mirror,
	stream: [dynamic]u8, // inbox bytes not yet a whole message
	msg:    [dynamic]u8,
	arena:  virtual.Arena, // one decoded frame
	asked_below: i64, // the oldest line held when history was last asked for
	px_asked:    map[u64]bool, // pixel hashes asked for and not received (session_sync_pixels.odin)
	epoch:       ss.Epoch,     // of the last frame applied: a new one asks for pixels again
	part:        [dynamic]u8,  // pixels of part_hash streamed so far (a viewer without fds)
	part_hash:   u64,
	px_shown:    bool,         // pixels were taken in since the last drain
}

HISTORY_REQ_LINES :: 256 // lines asked for at a time when the view reaches the end of its history

// A viewer with a hidden window keeps draining bytes but does not ask the core
// for image pixels: nothing can show them until the window is exposed again.
// The next drain after the session unpauses asks for what is still missing.
session_set_pixel_requests_paused :: proc(sess: ^Terminal_Session, paused: bool) {
	if sess != nil do sess.pixel_requests_paused = paused
}

// session_request_history asks the core for the block of history right above
// the oldest line this viewer holds: the view was scrolled to its end. Once
// per oldest line; it stops at line 0 and when the viewer's history is full.
session_request_history :: proc(sess: ^Terminal_Session) {
	if sess == nil || sess.sync == nil || sess.link.history_req == nil do return
	g := &sess.term.grid
	oldest := g.scrolled - i64(g.history_count)
	if oldest <= 0 || cells.cells_history_full(&sess.sync.cm) || sess.sync.asked_below == oldest do return
	sess.sync.asked_below = oldest
	sess.link.history_req(sess.link.user, max(0, oldest - HISTORY_REQ_LINES), oldest)
}

// session_send_input sends one semantic input for a pane (surface_id 0 = the
// main screen) to the core (a state-sync session only); false = sess shows
// PTY bytes, the caller acts locally.
session_send_input :: proc(sess: ^Terminal_Session, surface_id: u16, input: ss.Input) -> bool {
	if sess == nil || sess.sync == nil || sess.link.event == nil do return false
	msg := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(input, ss.Grid_Id(surface_id), &msg)
	sess.link.event(sess.link.user, msg[:])
	return true
}

// session_enable_sync switches sess to frames; called by the link once the
// core granted STATE_SYNC, before any DATA of the attach is read.
session_enable_sync :: proc(sess: ^Terminal_Session) {
	if sess == nil || sess.sync != nil do return
	sess.sync = new(Session_Sync, sess.allocator)
	cells.cells_init(&sess.sync.cm, &sess.term, sess.allocator)
	sess.sync.stream = make([dynamic]u8, sess.allocator)
	sess.sync.msg = make([dynamic]u8, sess.allocator)
	sess.sync.px_asked = make(map[u64]bool, sess.allocator)
	sess.sync.part = make([dynamic]u8, sess.allocator)
	_ = virtual.arena_init_growing(&sess.sync.arena)
}

@(private)
_sync_destroy :: proc(sess: ^Terminal_Session) {
	s := sess.sync
	if s == nil do return
	cells.cells_destroy(&s.cm)
	delete(s.stream)
	delete(s.msg)
	delete(s.px_asked)
	delete(s.part)
	virtual.arena_destroy(&s.arena)
	free(s, sess.allocator)
	sess.sync = nil
}

// _sync_feed takes n inbox bytes into the stream and applies every whole
// frame in it. A stream that does not decode is dropped: the core starts a
// new epoch when the viewer stops acknowledging.
@(private)
_sync_feed :: proc(sess: ^Terminal_Session, bytes: []u8) {
	s := sess.sync
	append(&s.stream, ..bytes)
	for {
		switch wire.take_message(&s.stream, &s.msg) {
		case .Need_More:
			return
		case .Broken:
			fmt.eprintln("session: state-sync stream broken, dropped")
			clear(&s.stream)
			return
		case .Message:
			if c, is_px := wire.decode_pixels(s.msg[:]); is_px do _sync_pixel_chunk(sess, c)
			else do _sync_apply(sess)
		}
	}
}

@(private = "file")
_sync_apply :: proc(sess: ^Terminal_Session) {
	s := sess.sync
	defer virtual.arena_free_all(&s.arena)
	f: ss.Frame
	if !wire.decode_frame(s.msg[:], &f, virtual.arena_allocator(&s.arena)) {
		fmt.eprintln("session: a state-sync frame did not decode")
		return
	}
	if f.epoch != s.epoch {
		clear(&s.px_asked) // a request the core dropped (a full fd queue, no shm) is asked again
		clear(&s.part)     // the core restarts what it was streaming
		s.epoch = f.epoch
	}
	events := make([dynamic]ss.Event, context.temp_allocator)
	if err := cells.cells_apply(&s.cm, &f, &events); err != .None {
		fmt.eprintln("session: state-sync frame refused:", err)
		return
	}
	for ev in events {
		#partial switch e in ev {
		case ss.Notify_Event:    hl.model_notify(sess, _notification(e))
		case ss.Clipboard_Event: hl.model_clipboard_write(sess, string(e.data))
		case ss.Dropped_Event:   hl.model_effects_dropped(sess, int(e.count))
		}
	}
	if sess.link.frame_ack != nil do sess.link.frame_ack(sess.link.user, f.seq)
}

@(private = "file")
_notification :: proc(e: ss.Notify_Event) -> (n: extension.Terminal_Notification) {
	n.title_len = extension.sanitize_copy(n.title_buf[:], e.title)
	n.body_len = extension.sanitize_copy(n.body_buf[:], e.body)
	return
}
