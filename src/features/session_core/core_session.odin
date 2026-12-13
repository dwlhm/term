package feature_session_core

// Session lifecycle in the core: create/adopt, program output, exit, kill.

import "core:strings"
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
		s = {used = true, id = id, holder = holder}
		pixel_cache_init(&s.px_cache)
		s.link = {core = c, id = id}
		s.sess = hl.engine_add(&c.engine, id, {cols = int(size.cols), rows = int(size.rows), xpixel = int(size.xpixel), ypixel = int(size.ypixel)}, {
			write = _link_write, user = &s.link,
		}, vt_media.loader(), c.clock.mono_ns)
		if s.sess == nil {
			core_session_free(c, &s)
			return nil
		}
		s.sess.size = size // what its creator asked for: a leader of that size changes nothing
		s.sess.started_unix = c.clock.unix_ns / i64(time.Second)
		core_bridge_attach_vt(&s)
		c.next_id = max(c.next_id, id + 1)
		return &s
	}
	return nil
}

@(private = "file")
_link_write :: proc(user: rawptr, data: []u8) {
	l := (^Core_Link)(user)
	if s := core_session_find(l.core, l.id); s != nil && !hl.session_exited(s.sess) {
		core_holder_send(l.core, s.holder, proto.MSG_INPUT, s.id, data)
	}
}

// core_holder_resize tells s's holder its PTY's size (hl.Resize_Req).
core_holder_resize :: proc(c: ^Core, s: ^Core_Session, size: proto.Size_Msg) {
	if hl.session_exited(s.sess) do return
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
			hl.session_set_name(s.sess, spec.name)
		}
		if len(spec.cwd) > 0 {
			s.sess.info.cwd_len = copy(s.sess.info.cwd_buf[:], spec.cwd)
		}
		// What will run stands for the foreground until the holder reports
		// one: a program that is no shell is Running from the start. It may
		// never print, and only output (or a LIST) asks for the foreground.
		if spec.argc > 0 {
			prog := spec.argv[0]
			if slash := strings.last_index_byte(prog, '/'); slash >= 0 do prog = prog[slash + 1:]
			_, _ = hl.engine_proc_info(&c.engine, s.id, 0, prog, spec.cwd, c.clock.mono_ns)
			core_engine_flush(c)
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
	s.sess.started_unix = held.started_unix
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
	snapshot := core_take_snapshot(c, s.id)
	defer delete(snapshot)
	exact := snapshot != nil
	core_feed_clock(c, s)
	hl.engine_replay(&c.engine, s.id, snapshot, tail, h != nil && h.handover)
	core_engine_flush(c)
	if hl.session_exited(s.sess) || exact do return
	size := proto.Size_Msg{cols = u16(s.sess.term.cols), rows = u16(s.sess.term.rows)}
	nudge := size
	nudge.rows = max(1, size.rows - 1)
	core_holder_resize(c, s, nudge)
	core_holder_resize(c, s, size)
}

core_session_output :: proc(c: ^Core, s: ^Core_Session, bytes: []u8) {
	core_feed_clock(c, s)
	_ = hl.engine_pty_data(&c.engine, s.id, bytes, c.clock.mono_ns)
	_ = terminal.terminal_consume_damage(&s.sess.term)
	core_engine_flush(c) // the model's answers to the program, then the raw-stream attaches
	// A command starting or ending prints something: look at the foreground once it settles.
	s.settle_due_ns = s.sess.output_ns + CORE_SETTLE_MS * 1_000_000
	core_row_changed(c, s)
}

// core_settle_due asks the holder for the foreground process of sessions
// whose output settled.
core_settle_due :: proc(c: ^Core, now: i64) {
	for &s in c.sessions {
		if !s.used || s.settle_due_ns == 0 || now < s.settle_due_ns do continue
		s.settle_due_ns = 0
		if hl.session_exited(s.sess) || s.proc_pending do continue
		s.proc_pending = true
		core_holder_send(c, s.holder, proto.MSG_PROC_QUERY, s.id)
	}
}

core_session_spawned :: proc(c: ^Core, s: ^Core_Session, pid: i32, started_unix: i64) {
	s.sess.info.pid = pid
	core_confine_spawned(c, s.id, pid)
	if started_unix > 0 do s.sess.started_unix = started_unix
	// The foreground once the program's exec settled: its own name and cwd
	// (before the exec the PTY's process group is the holder's child).
	s.settle_due_ns = c.clock.mono_ns + CORE_SETTLE_MS * 1_000_000
	core_broadcast_row(c, s)
}

core_session_exited :: proc(c: ^Core, s: ^Core_Session, exit: proto.Exit_Msg, reason: string) {
	if hl.session_exited(s.sess) do return
	core_bridge_stop(c, s, false)
	_confinement_ended(c, s, true)
	_, _, _ = hl.engine_pty_exit(&c.engine, s.id, exit, c.clock.mono_ns) // the row below shows a lease that ended
	core_holder_send(c, s.holder, proto.MSG_RELEASE, s.id)
	// A raw stream already carries the last bytes; a state-sync attach ends
	// once its last frame went out (core_exit_attaches_due), since frames
	// are made once a round and keep to the ack window (PROTOCOL.md: at most
	// one frame unacknowledged).
	for &a in s.attaches {
		if !a.used do continue
		if ea := core_attach_engine(c, &a); len(reason) == 0 && ea != nil && ea.sync != nil {
			s.exit_close_ns = c.clock.mono_ns + CORE_EXIT_FRAME_MS * 1_000_000
			continue
		}
		_attach_end(c, &a, reason)
	}
	core_engine_flush(c)
	core_broadcast_row(c, s)
}

// core_exit_attaches_due ends the state-sync attaches of exited sessions
// whose last frame was sent (after core_sync_flush made this round's
// frames), or that waited CORE_EXIT_FRAME_MS for it (a viewer that does
// not ack).
core_exit_attaches_due :: proc(c: ^Core, now: i64) {
	for &s in c.sessions {
		if !s.used || s.exit_close_ns == 0 do continue
		open, ended := false, false
		for &a in s.attaches {
			if !a.used do continue
			ea := core_attach_engine(c, &a)
			if ea != nil && ea.sync != nil && (ea.frame_gen != s.sess.gen || ea.sync.full) && now < s.exit_close_ns {
				open = true
				continue
			}
			_attach_end(c, &a, "")
			ended = true
		}
		if !open do s.exit_close_ns = 0
		if ended {
			core_engine_flush(c)
			core_broadcast_row(c, &s)
		}
	}
}

// _attach_end closes a's stream (reason "" = the program ended) and forgets a.
@(private = "file")
_attach_end :: proc(c: ^Core, a: ^Core_Attach, reason: string) {
	if len(reason) > 0 do ipc.server_stream_close(&c.srv, a.peer, a.channel, reason)
	else do ipc.server_stream_finish(&c.srv, a.peer, a.channel)
	hl.engine_detach(&c.engine, a.id)
	delete(a.px_wait)
	a^ = {}
}

core_session_proc_info :: proc(c: ^Core, s: ^Core_Session, info: proto.Proc_Info_Msg) {
	s.proc_pending = false
	_, _ = hl.engine_proc_info(&c.engine, s.id, info.pgid, info.name, info.cwd, c.clock.mono_ns)
	core_engine_flush(c)
	core_row_changed(c, s)
}

// core_session_kill ends the program (the holder hangs up its process group)
// and forgets the session.
core_session_kill :: proc(c: ^Core, s: ^Core_Session) {
	hup := _i32_bytes(i32(posix.Signal.SIGHUP))
	if !hl.session_exited(s.sess) do core_holder_send(c, s.holder, proto.MSG_SIGNAL, s.id, hup[:])
	core_holder_send(c, s.holder, proto.MSG_RELEASE, s.id)
	for &a in s.attaches do if a.used do ipc.server_stream_close(&c.srv, a.peer, a.channel, "killed")
	id := s.id
	lease_ended := hl.engine_removed(&c.engine, id, c.clock.mono_ns)
	core_engine_flush(c)
	if lease_ended do core_broadcast_row(c, s)
	// Told while s still names its owner and name, which a grant may match by.
	b := _i32_bytes(i32(id))
	core_notify_session(c, s, proto.MSG_REMOVED, b[:])
	_confinement_ended(c, s, false)
	core_session_free(c, s)
	c.state_dirty = true
}

// _confinement_ended: s no longer runs; its confinement lasts while its
// POSIX session has processes (core_confine_alive). A kill before SPAWNED
// (exited false, no pid yet) leaves it awaiting the spawn, which the holder
// still reports (core_confine_spawned); an exit before it is a failed spawn.
@(private = "file")
_confinement_ended :: proc(c: ^Core, s: ^Core_Session, exited: bool) {
	g := core_confine_of_session(&c.confines, s.id)
	if g == nil || !g.session_live || (g.sid == 0 && !exited) do return
	g.session_live, c.state_dirty = false, true
	core_viewers_place_pending(c)
}

core_session_free :: proc(c: ^Core, s: ^Core_Session) {
	core_bridge_stop(c, s, false)
	for &a in s.attaches do delete(a.px_wait)
	pixel_cache_clear(&s.px_cache)
	if s.sess != nil do hl.engine_free(&c.engine, s.id)
	s^ = {}
}

@(private)
_i32_bytes :: proc(v: i32) -> [4]u8 {
	b: [4]u8
	w := codec.wire_writer(b[:])
	codec.ww_i32(&w, v)
	return b
}

// core_feed_clock tells the session's Terminal the time of the bytes about to
// be fed: the engine reads no clock (core spec V2), the core is its clock.
core_feed_clock :: proc(c: ^Core, s: ^Core_Session) {
	terminal.terminal_set_clock(&s.sess.term, c.clock.unix_ns / i64(time.Millisecond))
}
