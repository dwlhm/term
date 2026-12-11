package feature_session_core

// Session lifecycle in the core: create/adopt, program output, exit, kill.

import "core:sys/posix"
import "core:time"
import terminal "../../../packages/vt"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import hl "../../../packages/headless"
import vt_media "../../../packages/vt_media"
import codec "../../../packages/ipc/codec"

core_session_find :: proc(c: ^Core, id: u32) -> ^Core_Session {
	for &s in c.sessions do if s.used && s.id == id do return &s
	return nil
}

// _session_new allocates the Terminal for id; its link goes to the session's holder.
@(private)
_session_new :: proc(c: ^Core, id: u32, holder: int, size: proto.Size_Msg) -> ^Core_Session {
	for &s in c.sessions {
		if s.used do continue
		s = {used = true, id = id, holder = holder, started_unix = (c.clock.unix_ns / i64(time.Second)), output_ns = c.clock.mono_ns, size = size, sm = hl.sm_init()}
		pixel_cache_init(&s.px_cache)
		core_block_init(&s.block, context.allocator)
		s.link = {core = c, id = id}
		s.sess = new(hl.Session)
		hl.model_init(&s.sess.model, {cols = int(size.cols), rows = int(size.rows), xpixel = int(size.xpixel), ypixel = int(size.ypixel)}, id, {
			on_osc_133 = core_state_on_osc133, on_osc_7501 = core_state_on_osc7501,
			on_e2e_pair = core_pair_on_key,
			on_clear = core_link_on_clear, on_alt_screen = core_link_on_alt_screen,
			on_retire_row = core_link_on_retire_row, write = _link_write, user = &s.link,
		}, vt_media.loader(), context.allocator)
		c.next_id = max(c.next_id, id + 1)
		return &s
	}
	return nil
}

@(private = "file")
_link_write :: proc(user: rawptr, data: []u8) {
	l := (^Core_Link)(user)
	if s := core_session_find(l.core, l.id); s != nil && !s.exited {
		core_holder_send(l.core, s.holder, proto.MSG_INPUT, s.id, data)
	}
}

// core_session_resize sizes s's terminal and its PTY; an in-band resize
// report (?2048) is queued only after the holder was told (model_resize).
core_session_resize :: proc(c: ^Core, s: ^Core_Session, size: proto.Size_Msg) {
	report := hl.model_resize(s.sess, int(size.cols), int(size.rows), int(size.xpixel), int(size.ypixel))
	_holder_resize(c, s, size)
	if report do hl.model_report_resize(s.sess)
}

@(private = "file")
_holder_resize :: proc(c: ^Core, s: ^Core_Session, size: proto.Size_Msg) {
	if s.exited do return
	b: [8]u8
	w := codec.wire_writer(b[:])
	proto.enc_size(&w, size)
	core_holder_send(c, s.holder, proto.MSG_RESIZE, s.id, codec.wire_bytes_written(&w))
}

// core_session_create asks the current holder to start spec as a new session.
core_session_create :: proc(c: ^Core, spec_payload: []u8, size: proto.Size_Msg) -> ^Core_Session {
	hi := core_current_holder(c)
	if hi < 0 && core_start_holder(c) do hi = core_current_holder(c)
	if hi < 0 do return nil
	s := _session_new(c, core_session_new_id(c), hi, size)
	if s == nil do return nil
	core_state_forget(c, s.id) // a session no holder handed back left its id free
	c.state_dirty = true
	r := codec.wire_reader(spec_payload)
	spec: proto.Spawn_Msg
	proto.dec_spawn(&r, &spec)
	if r.ok {
		if len(spec.name) > 0 {
			s.name_len = copy(s.name_buf[:], spec.name)
		}
		if len(spec.cwd) > 0 {
			s.sess.info.cwd_len = copy(s.sess.info.cwd_buf[:], spec.cwd)
		}
	}
	core_holder_send(c, hi, proto.MSG_SPAWN, s.id, spec_payload)
	core_broadcast_row(c, s)
	return s
}

// core_session_new_id: the next id from c.next_id that is neither 0 (no
// session, on the wire and in every lookup) nor held by a live session, so a
// wrapped counter never hands out one twice. At most CORE_MAX_SESSIONS are
// live, so the search ends within CORE_MAX_SESSIONS + 2 steps.
core_session_new_id :: proc(c: ^Core) -> u32 {
	id := c.next_id
	for _ in 0 ..< CORE_MAX_SESSIONS + 2 {
		if id != 0 && core_session_find(c, id) == nil do break
		id += 1
	}
	c.next_id = id + 1
	return id
}

// core_session_adopt takes over a session a holder already runs.
core_session_adopt :: proc(c: ^Core, hi: int, held: proto.Held_Session) {
	if held.id == 0 || core_session_find(c, held.id) != nil {
		// Id 0 names no session, and two holders claiming one id leave it
		// unaddressable: either way, end the newcomer's.
		core_holder_send(c, hi, proto.MSG_RELEASE, held.id)
		return
	}
	s := _session_new(c, held.id, hi, held.size)
	if s == nil do return
	core_state_apply(c, s)
	s.started_unix = held.started_unix
	s.sess.info.pid = i32(held.pid)
	if held.exited do core_session_exited(c, s, held.exit, "")
}

// core_session_adopt_tail rebuilds the screen: from the planned-restart
// snapshot plus the tail since (output nobody answered yet: its replies go to
// the program), or from the tail alone after a crash (its replies were sent
// long ago: dropped) followed by a size nudge so full-screen programs repaint.
core_session_adopt_tail :: proc(c: ^Core, s: ^Core_Session, tail: []u8) {
	h := &c.holders[s.holder] if s.holder >= 0 else nil
	// A tail that keeps crashing cores is skipped: programs keep running, their screens start empty.
	if h != nil && h.poisoned do return
	s.replaying = true
	exact := core_restore_snapshot(c, s)
	clear(&c.replies)
	_feed(c, s, tail)
	s.replaying = false
	core_sync_drop_events(s) // a replayed tail's notifications were shown already
	_ = terminal.terminal_consume_damage(&s.sess.term)
	// A viewer can attach between WELCOME (empty screen) and this tail.
	core_attach_repaint(c, s)
	if exact && h != nil && h.handover && len(c.replies) > 0 && !s.exited {
		core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, c.replies[:])
	}
	if s.exited || exact do return
	size := proto.Size_Msg{cols = u16(s.sess.term.cols), rows = u16(s.sess.term.rows)}
	nudge := size
	nudge.rows = max(1, size.rows - 1)
	_holder_resize(c, s, nudge)
	_holder_resize(c, s, size)
}

core_session_output :: proc(c: ^Core, s: ^Core_Session, bytes: []u8) {
	clear(&c.replies)
	_feed(c, s, bytes)
	_ = terminal.terminal_consume_damage(&s.sess.term)
	core_sync_take_events(s)
	if len(c.replies) > 0 do core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, c.replies[:])
	if s.stitch != nil && s.stitch.active {
		// A stitch is scrolling this screen: the viewers get one repaint at the
		// end instead of every intermediate page.
		s.stitch.last_out_ns = c.clock.mono_ns
	} else {
		for &a in s.attaches do if a.used do core_attach_push(c, s, &a, bytes)
	}
	// A command starting or ending prints something: look at the foreground once it settles.
	s.output_ns = c.clock.mono_ns
	s.gen += 1
	s.settle_due_ns = s.output_ns + CORE_SETTLE_MS * 1_000_000
	core_state_schedule_settle(s, s.output_ns)
	edges := core_shell_edges(s)
	if edges.prompted || s.sess.term.parser.prompt_state == .Prompt {
		s.prompt_gen = s.gen
	}
	if u8(s.sess.program_status.state) != s.last_status_state {
		s.last_status_state = u8(s.sess.program_status.state)
		s.status_gen = s.gen
	}
	core_watch_output(c, s, edges)
	core_row_changed(c, s)
}

// core_settle_due asks the holder for the foreground process of sessions
// whose output settled.
core_settle_due :: proc(c: ^Core, now: i64) {
	for &s in c.sessions {
		if !s.used || s.settle_due_ns == 0 || now < s.settle_due_ns do continue
		s.settle_due_ns = 0
		if s.exited || s.proc_pending do continue
		s.proc_pending = true
		core_holder_send(c, s.holder, proto.MSG_PROC_QUERY, s.id)
	}
}

core_session_spawned :: proc(c: ^Core, s: ^Core_Session, pid: i32, started_unix: i64) {
	s.sess.info.pid = pid
	if started_unix > 0 do s.started_unix = started_unix
	core_broadcast_row(c, s)
}

core_session_exited :: proc(c: ^Core, s: ^Core_Session, exit: proto.Exit_Msg, reason: string) {
	if s.exited do return
	s.exited, s.exit = true, exit
	s.sess.info.alive, s.sess.info.exit_code = false, int(exit.code)
	core_pair_cancel(c, s)
	core_state_on_exit(c, s)
	core_holder_send(c, s.holder, proto.MSG_RELEASE, s.id)
	for &a in s.attaches {
		if !a.used do continue
		if len(reason) > 0 do ipc.server_stream_close(&c.srv, a.peer, a.channel, reason)
		else do ipc.server_stream_finish(&c.srv, a.peer, a.channel)
		a = {}
	}
	core_watch_trigger(c, s, .Exit)
	core_lease_session_ended(c, s, false)
	core_broadcast_row(c, s)
}

core_session_proc_info :: proc(c: ^Core, s: ^Core_Session, info: proto.Proc_Info_Msg) {
	s.proc_pending = false
	hl.session_set_info(s.sess, s.sess.info.pid, info.pgid, s.sess.info.alive, s.sess.info.exit_code, info.name, info.cwd)
	core_state_on_proc_info(c, s, info)
	core_row_changed(c, s)
}

// core_session_kill ends the program (the holder hangs up its process group)
// and forgets the session.
core_session_kill :: proc(c: ^Core, s: ^Core_Session) {
	hup := _i32_bytes(i32(posix.Signal.SIGHUP))
	if !s.exited do core_holder_send(c, s.holder, proto.MSG_SIGNAL, s.id, hup[:])
	core_holder_send(c, s.holder, proto.MSG_RELEASE, s.id)
	core_pair_cancel(c, s)
	core_stitch_abort(c, s)
	for &a in s.attaches do if a.used do ipc.server_stream_close(&c.srv, a.peer, a.channel, "killed")
	id := s.id
	core_watch_target_gone(c, s)
	core_lease_session_ended(c, s, true)
	// Told while s still names its owner and name, which a grant may match by.
	b := _i32_bytes(i32(id))
	core_notify_session(c, s, proto.MSG_REMOVED, b[:])
	core_session_free(c, s)
	c.state_dirty = true
}

core_session_free :: proc(c: ^Core, s: ^Core_Session) {
	for &a in s.attaches do core_sync_release(&a)
	pixel_cache_clear(&s.px_cache)
	core_stitch_free(s)
	delete(s.lease.held) // a lease still open when the session goes
	for r in s.ref_table do delete(r.text)
	delete(s.ref_table)
	core_block_destroy(&s.block)
	if s.sess != nil {
		hl.model_destroy(s.sess)
		free(s.sess)
	}
	s^ = {}
}

@(private)
_i32_bytes :: proc(v: i32) -> [4]u8 {
	b: [4]u8
	w := codec.wire_writer(b[:])
	codec.ww_i32(&w, v)
	return b
}

// _feed gives the program's bytes to the session's Terminal, the only parser
// (D1), and appends its answers to queries (DA, DSR, kitty…) to replies.
@(private = "file")
_feed :: proc(c: ^Core, s: ^Core_Session, bytes: []u8) {
	replies := &c.replies
	core_feed_clock(c, s)
	terminal.terminal_feed_bytes(&s.sess.term, bytes)
	buf: [4096]u8
	for {
		n := terminal.terminal_drain_response(&s.sess.term, buf[:])
		if n <= 0 do break
		append(replies, ..buf[:n])
	}
}

// core_feed_clock tells the session's Terminal the time of the bytes about to
// be fed: the engine reads no clock (core spec V2), the core is its clock.
core_feed_clock :: proc(c: ^Core, s: ^Core_Session) {
	terminal.terminal_set_clock(&s.sess.term, c.clock.unix_ns / i64(time.Millisecond))
}
