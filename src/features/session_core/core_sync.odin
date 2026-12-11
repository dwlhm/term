package feature_session_core

// State-sync attaches (spec 1): instead of PTY bytes the viewer gets frames of
// the core's screen, length-prefixed on the attach channel's DATA, and sends
// back acknowledgements and semantic input. A frame goes out once the screen
// changed since the last one and the viewer is not too far behind (D3).

import "core:fmt"
import "core:mem/virtual"
import ss "../../../packages/state_sync"
import ssb "../../../packages/state_sync/build"
import wire "../../../packages/state_sync/wire"
import proto "../../../packages/session_wire"
import terminal "../../../packages/vt"
import ipc "../../../packages/ipc"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

// CORE_SYNC_CAPS: what this core can serve on a state-sync attach today
// (surfaces and history go to every state-sync attach; granting them says so).
CORE_SYNC_CAPS :: ss.Caps{.State_Sync, .Semantic_Input, .Images, .Image_Shm, .Surfaces, .History}

// core_sync_grant: the caps an ATTACH asking for want gets: state sync, or
// else a read-only raw stream of the program's bytes (Q4); empty = neither
// was asked for, and the attach is refused. Image_Shm (pixels as fds) only
// for a connection that takes fds: a Viewer's (session_open); one handed to
// an adapter or carried over a pipe (term transport stdio) gets pixels in
// frames.
core_sync_grant :: proc(want: u64, takes_fds: bool) -> ss.Caps {
	asked := transmute(ss.Caps)want
	if !takes_fds do asked -= {.Image_Shm}
	if .State_Sync in asked do return asked & CORE_SYNC_CAPS
	if .Raw_Stream in asked do return {.Raw_Stream}
	return {}
}

// core_sync_model_problem: why a viewer asking for want cannot have state
// sync in model version model ("" = it can, or it asks for no state sync).
core_sync_model_problem :: proc(want: u64, model: u32) -> string {
	if .State_Sync not_in transmute(ss.Caps)want do return ""
	theirs := ss.model_unpack(model)
	if ss.model_compatible(theirs, ss.MODEL_VERSION) do return ""
	ours := ss.MODEL_VERSION
	return fmt.tprintf("state sync model: client %d.%d.%d, core %d.%d.%d", theirs.major, theirs.minor, theirs.patch, ours.major, ours.minor, ours.patch)
}

// core_sync_open makes a an attach of frames; its first frame (a new epoch)
// goes out with the next flush.
core_sync_open :: proc(a: ^Core_Attach, caps: ss.Caps, m: proto.Attach_Msg) {
	budget := ss.History_Budget{m.budget_min, m.budget_max}
	if budget.max == 0 do budget = {ss.DEFAULT_HISTORY_MIN, ss.DEFAULT_HISTORY_MAX}
	budget.min = min(budget.min, budget.max)
	a.sync = new(ss.Attach_Sync)
	_ = ss.sync_init(a.sync, caps, budget)
}

core_sync_release :: proc(a: ^Core_Attach) {
	if a.sync == nil do return
	_free_events(a)
	delete(a.events)
	delete(a.px_wait)
	a.px_wait = nil
	ss.sync_destroy(a.sync)
	free(a.sync)
	a.sync = nil
}

// core_sync_flush sends a frame to every state-sync attach whose screen moved
// on and that may take one. A session a stitch is scrolling sends nothing; its
// end starts a new epoch (core_attach_repaint).
core_sync_flush :: proc(c: ^Core) {
	for &s in c.sessions {
		if !s.used || (s.stitch != nil && s.stitch.active) do continue
		for &a in s.attaches {
			if !a.used || a.sync == nil || !core_attach_recheck(c, &s, &a) do continue
			_pixels_send(c, &s, &a)
			if a.frame_gen == s.sess.gen && !a.sync.full && !ss.sync_history_due(a.sync) do continue
			if may, _ := ss.sync_may_send(a.sync); may do _sync_send(c, &s, &a)
		}
	}
}

@(private = "file")
_sync_send :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach) {
	if c.frame_arena.total_reserved == 0 do _ = virtual.arena_init_growing(&c.frame_arena)
	defer virtual.arena_free_all(&c.frame_arena)
	f: ss.Frame
	if ssb.frame_build(&s.sess.term, a.sync, &f, virtual.arena_allocator(&c.frame_arena), a.events[:]) != .None do return
	defer _free_events(a) // once encoded: the frame carries them, a dropped backlog loses them with it
	clear(&c.frame_out)
	at := wire.begin_message(&c.frame_out)
	wire.encode_frame(&f, &c.frame_out)
	wire.end_message(&c.frame_out, at)
	a.frame_gen = s.sess.gen
	// A frame that does not fit behind the backlog has the backlog dropped, so
	// the viewer misses frames: the next one starts a new epoch.
	if !ipc.server_stream_data(&c.srv, a.peer, a.channel, c.frame_out[:]) do _ = ss.sync_lost(a.sync)
}

// core_sync_input handles what a state-sync viewer sends on its attach
// channel; false = not a state-sync message.
core_sync_input :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, f: ipc.Stream_Input) -> bool {
	switch f.kind {
	case proto.MSG_V_FRAME_ACK:
		if a.sync == nil do return true
		if seq, ok := wire.decode_ack(f.body); ok do _ = ss.sync_ack(a.sync, seq)
	case proto.MSG_V_HISTORY_REQ:
		if a.sync == nil do return true
		r := codec.wire_reader(f.body)
		from, to := codec.wr_i64(&r), codec.wr_i64(&r)
		if codec.wr_done(&r) do _ = ss.sync_request_history(a.sync, from, to)
	case proto.MSG_V_IMAGE_REQ:
		if a.sync != nil do _pixels_want(a, f.body)
	case proto.MSG_V_EVENT:
		if a.sync == nil || a.observe || !core_attach_allows(c, s, a, .Act) do return true
		if input, grid, ok := wire.decode_input(f.body); ok do _sync_event(c, s, a, input, grid)
	case:
		return false
	}
	return true
}

@(private = "file")
_sync_event :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, input: ss.Input, grid: ss.Grid_Id) {
	#partial switch e in input {
	case ss.Resize_Input:
		if e.cols == 0 || e.rows == 0 || !core_attach_allows(c, s, a, .Shape) do return
		a.size = {cols = e.cols, rows = e.rows, xpixel = e.xpixel, ypixel = e.ypixel}
		core_attach_touch(c, s, a)
		return
	case ss.Surface_Input:
		_sync_surface(c, s, a, e)
		return
	case ss.Focus_Input:
		core_attach_touch(c, s, a)
		clear(&c.act)
		if hl.input_for(&s.sess.term, grid, input, &c.act) == .None && !hl.session_exited(s.sess) {
			core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, c.act[:])
		}
		return
	}
	clear(&c.act)
	if hl.input_for(&s.sess.term, grid, input, &c.act) != .None || len(c.act) == 0 do return
	core_attach_type(c, s, a, c.act[:])
}

// core_sync_take_events drains what the program sent besides screen state
// (OSC 9/777 notifications, OSC 52) and queues a copy for every state-sync
// attach; byte attaches got the bytes themselves.
core_sync_take_events :: proc(s: ^Core_Session) {
	t := &s.sess.term
	if len(t.outbox) == 0 do return
	events := make([dynamic]terminal.Terminal_Event, context.temp_allocator)
	terminal.terminal_take_events(t, &events)
	for ev in events {
		for &a in s.attaches do if a.used && a.sync != nil do append(&a.events, ssb.event_of(ev, context.allocator))
		terminal.terminal_event_free(t, ev)
	}
}

// core_sync_drop_events forgets the outbox: bytes replayed into the Terminal
// (an adopted tail, a handover snapshot) are not news for any viewer.
core_sync_drop_events :: proc(s: ^Core_Session) {
	events := make([dynamic]terminal.Terminal_Event, context.temp_allocator)
	terminal.terminal_take_events(&s.sess.term, &events)
	for ev in events do terminal.terminal_event_free(&s.sess.term, ev)
}

@(private = "file")
_free_events :: proc(a: ^Core_Attach) {
	for ev in a.events {
		#partial switch e in ev {
		case ss.Notify_Event:    delete(e.title); delete(e.body)
		case ss.Clipboard_Event: delete(e.data)
		}
	}
	clear(&a.events)
}

// _sync_surface applies a viewer's surface action to the core's surface and
// tells the program (OSC 8400;9 resize, ;6 closed, ;8 focus), as a viewer
// that parses the stream itself does on its own copy.
@(private = "file")
_sync_surface :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, e: ss.Surface_Input) {
	if a.observe do return
	switch e.op {
	case .Resize:
		// EC-10: Only the controlling size leader can trigger surface resizing / OSC 8400;9
		leader := core_size_leader(s)
		if leader != nil && leader != a do return
		cols, rows := max(1, int(e.cols)), max(1, int(e.rows))
		if e.id == ss.ROOT_GRID {
			if hl.model_root_differs(s.sess, cols, rows, 0, 0) do core_session_resize(c, s, {cols = u16(cols), rows = u16(rows)})
		} else {
			_ = hl.model_resize_surface(s.sess, u16(e.id), cols, rows, e.width_px, e.height_px, e.scale_pct)
		}
	case .Close:  hl.model_close_surface(s.sess, u16(e.id))
	case .Focus:  hl.model_focus_surface(s.sess, u16(e.id))
	}
	s.sess.gen += 1 // the surfaces changed: the next flush tells every viewer
}
