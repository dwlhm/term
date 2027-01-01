package headless

// A session's row: what a list of sessions shows of it (session_wire
// Session_Row), from its state, process, block, title and lease. The
// embedder sends it (LIST, EVENT); the clocks come with the call.

import extension "../vt/extension"
import proto "../session_wire"

// SESSION_NAME_MAX: the name a session keeps (a longer one is cut).
SESSION_NAME_MAX :: 64

// NS_PER_S: nanoseconds in a second.
@(private = "file")
NS_PER_S :: 1_000_000_000

session_set_name :: proc(s: ^Session, name: string) {
	if s == nil do return
	s.name_len = copy(s.name_buf[:], name)
}

// session_name: s's name ("" = none, or no session), as session_process_name.
session_name :: proc(s: ^Session) -> string {
	return string(s.name_buf[:s.name_len]) if s != nil else ""
}

// session_row: s's row at mono_ns / unix_ns; its title may be written into
// title_buf (which must outlive the row), with home shown as "~".
session_row :: proc(s: ^Session, mono_ns, unix_ns: i64, home: string, title_buf: []u8) -> proto.Session_Row {
	process := session_process_name(s)
	if len(process) == 0 && s.program_status.app_len > 0 do process = extension.program_status_app(&s.program_status)
	cmd := block_command(s)
	session_set_command(s, cmd)
	p := &s.term.parser
	osc7 := model_cwd_path(s)
	return {
		id              = s.term.session_id,
		state           = s.sm.state,
		source          = s.sm.source,
		suspect         = s.sm.suspect,
		active          = s.sm.state == .Running || s.sm.state == .Blocked,
		attached        = attach_shown(s),
		pid             = u32(max(s.info.pid, 0)),
		elapsed_s       = u32(max(i64(0), unix_ns / NS_PER_S - s.started_unix)) if s.started_unix > 0 else 0,
		quiet_s         = u32(max(i64(0), mono_ns - s.output_ns) / NS_PER_S),
		exit_code       = i32(session_exit_code(s)),
		cols            = u16(s.term.grid.col_count),
		rows            = u16(s.term.grid.row_count),
		cmd_seq         = p.cmd_seq,
		last_cmd_exit   = p.last_cmd_exit,
		has_cmd_exit    = p.has_cmd_exit,
		finish_seq      = s.sm.finish_seq,
		finish_status   = s.sm.last_finish_status,
		has_finish_code = s.sm.has_finish_code,
		finish_code     = s.sm.last_finish_code,
		name            = session_name(s),
		process         = process,
		command         = cmd,
		cwd             = osc7 if len(osc7) > 0 else session_process_cwd(s),
		title           = session_resolve_title(s, title_buf, home),
		status          = extension.program_status_msg(&s.program_status),
		app             = extension.program_status_app(&s.sm.report),
		kind            = extension.program_status_kind(&s.sm.report),
		controller      = lease_owner_name(s),
		controller_pass = lease_passes(s),
		working         = session_is_working(s, s.sm.state, s.sm.source),
	}
}
