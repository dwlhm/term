package feature_session_core

// Session rows for viewers and the CLI: LIST (with fresh foreground info from
// the holders) and EVENT whenever a row's visible facts change.

import "core:hash"
import "core:time"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import extension "../../../packages/vt/extension"
import hl "../../../packages/headless"
import codec "../../../packages/ipc/codec"

// core_row_get: the row's title may be written into title_buf, which must
// outlive the row.
core_row_get :: proc(c: ^Core, s: ^Core_Session, title_buf: []u8) -> proto.Session_Row {
	sess := s.sess
	attached := false
	for &a in s.attaches do attached ||= a.used && !a.observe
	process := hl.session_process_name(sess)
	if len(process) == 0 && sess.program_status.app_len > 0 do process = extension.program_status_app(&sess.program_status)
	cmd := hl.block_command(s.sess)
	if sess != nil do hl.session_set_command(sess, cmd)
	p := &sess.term.parser if sess != nil else nil
	osc7 := hl.model_cwd_path(sess)
	return {
		id              = s.id,
		state           = s.sess.sm.state,
		source          = s.sess.sm.source,
		suspect         = s.sess.sm.suspect,
		active          = s.sess.sm.state == .Running || s.sess.sm.state == .Blocked,
		attached        = attached,
		pid             = u32(max(sess.info.pid, 0)),
		elapsed_s       = u32(max(i64(0), (c.clock.unix_ns / i64(time.Second)) - s.started_unix)) if s.started_unix > 0 else 0,
		quiet_s         = u32(max(i64(0), c.clock.mono_ns - s.sess.output_ns) / 1_000_000_000),
		exit_code       = i32(hl.session_exit_code(s.sess)),
		cols            = u16(sess.term.grid.col_count) if sess != nil else 0,
		rows            = u16(sess.term.grid.row_count) if sess != nil else 0,
		cmd_seq         = p.cmd_seq if p != nil else 0,
		last_cmd_exit   = p.last_cmd_exit if p != nil else 0,
		has_cmd_exit    = p.has_cmd_exit if p != nil else false,
		finish_seq      = s.sess.sm.finish_seq,
		finish_status   = s.sess.sm.last_finish_status,
		has_finish_code = s.sess.sm.has_finish_code,
		finish_code     = s.sess.sm.last_finish_code,
		name            = core_session_name(s),
		process         = process,
		command         = cmd,
		cwd             = osc7 if len(osc7) > 0 else hl.session_process_cwd(sess),
		title           = hl.session_resolve_title(sess, title_buf, c.home),
		status          = extension.program_status_msg(&sess.program_status),
		app             = extension.program_status_app(&s.sess.sm.report),
		kind            = extension.program_status_kind(&s.sess.sm.report),
		controller      = hl.lease_owner_name(s.sess),
		controller_pass = hl.lease_passes(s.sess),
	}
}

core_row_write :: proc(w: ^codec.Wire_Writer, c: ^Core, s: ^Core_Session) {
	title_buf: [256]u8
	proto.enc_row(w, core_row_get(c, s, title_buf[:]))
}

// core_row_changed broadcasts an EVENT when what a row shows changed
// (elapsed time is not part of it).
core_row_changed :: proc(c: ^Core, s: ^Core_Session) {
	w := codec.wire_writer(c.msg)
	core_row_write(&w, c, s)
	row := codec.wire_bytes_written(&w)
	// Skip elapsed_s and quiet_s (clocks, not facts that changed).
	h := hash.fnv64a(row[:proto.ROW_CLOCK_OFF]) ~ hash.fnv64a(row[proto.ROW_CLOCK_END:])
	if h == s.row_hash do return
	s.row_hash = h
	core_notify_session(c, s, proto.MSG_EVENT, row)
}

core_broadcast_row :: proc(c: ^Core, s: ^Core_Session) {
	s.row_hash = 0
	core_row_changed(c, s)
}



// core_list_request asks every live session's holder for its foreground
// process; the SESSIONS reply goes out when all answered or CORE_PROC_WAIT_MS passed.
core_list_request :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Empty_Request
	if !ipc.request_decode(req, &m, proto.dec_empty) do return
	slot: ^Core_List
	for &l in c.lists do if !l.used { slot = &l; break }
	if slot == nil {
		core_viewer_fail(c, req, .Busy, "too many session lists are being gathered")
		return
	}
	for &s in c.sessions {
		if !s.used || hl.session_exited(s.sess) || s.proc_pending do continue
		s.proc_pending = true
		core_holder_send(c, s.holder, proto.MSG_PROC_QUERY, s.id)
	}
	slot^ = {used = true, req = req^, due_ns = c.clock.mono_ns + CORE_PROC_WAIT_MS * 1_000_000}
	core_lists_due(c)
}

core_lists_due :: proc(c: ^Core) {
	pending := false
	for &s in c.sessions do pending ||= s.used && s.proc_pending && s.holder >= 0
	for &l in c.lists {
		if !l.used || (pending && c.clock.mono_ns < l.due_ns) do continue
		_send_sessions(c, &l.req)
		l = {}
	}
}

@(private = "file")
_send_sessions :: proc(c: ^Core, req: ^ipc.Request) {
	v := core_viewer_of(c, req.peer)
	if v == nil do return
	shown := 0
	for &s in c.sessions do if s.used && core_viewer_may_read(v, &s, c.clock.mono_ns) do shown += 1
	w := codec.wire_writer(c.msg)
	codec.ww_u32(&w, u32(shown))
	for &s in c.sessions do if s.used && core_viewer_may_read(v, &s, c.clock.mono_ns) do core_row_write(&w, c, &s)
	if w.ok do ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
	else do core_viewer_fail(c, req, .Busy, "the session rows do not fit in one answer")
}

core_session_count :: proc(c: ^Core) -> int {
	n := 0
	for &s in c.sessions do if s.used do n += 1
	return n
}
