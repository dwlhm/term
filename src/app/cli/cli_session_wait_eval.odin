package cli

// Condition evaluation and output of `termctl wait` and `read --tail`.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:text/regex"
import "core:time"
import proto "../../../packages/session_wire"

// WAIT_POLL_MS: how long one request to the core waits before the session is
// looked at again; events end it sooner.
WAIT_POLL_MS :: 500

@(private = "file")
_rows_match_regex :: proc(rows: []proto.Snap_Row, re: regex.Regular_Expression) -> bool {
	for row in rows {
		line := strings.trim_right(_row_text(row), " ")
		if _, matched := regex.match(re, line, context.temp_allocator, context.temp_allocator); matched {
			return true
		}
	}
	return false
}

@(private = "file")
_row_text :: proc(row: proto.Snap_Row) -> string {
	b := strings.builder_make(context.temp_allocator)
	for run in row.runs do strings.write_string(&b, run.text)
	return strings.to_string(b)
}

@(private = "file")
_finish_cli_exit :: proc(has_code: bool, exit_code: i32, status: proto.Finish_Status) -> int {
	if has_code do return int(exit_code)
	if status == .Error do return EXIT_ERROR
	return EXIT_OK
}

// _row_may_match: a row event worth a look at the session (a row does not
// say when a Blocked was reported; the snapshot does).
@(private = "package")
_row_may_match :: proc(opts: Cli_Wait_Options, row: proto.Session_Row, init_finish_seq: u32) -> bool {
	if _wait_has_cond(opts, .Finish) && row.finish_seq > init_finish_seq do return true
	return _wait_cond_met_by(opts, row.state) != nil
}

@(private = "package")
_check_idle_cond :: proc(
	opts: Cli_Wait_Options,
	last_activity: time.Time,
) -> (cond: Wait_Cond, met: bool) {
	elapsed := time.since(last_activity)
	for i in 0 ..< opts.cond_count {
		c := opts.conds[i]
		if c.kind == .Quiet && elapsed >= c.idle_dur {
			return c, true
		}
	}
	return {}, false
}

@(private = "package")
_next_poll_ms :: proc(opts: Cli_Wait_Options, start, last_activity: time.Time) -> u32 {
	to_ms: u32 = WAIT_POLL_MS
	if opts.timeout_sec > 0 {
		rem := opts.timeout_sec - time.duration_seconds(time.since(start))
		to_ms = min(to_ms, u32(clamp(rem * 1000.0, 1.0, WAIT_POLL_MS)))
	}
	idle_elapsed := time.since(last_activity)
	for i in 0 ..< opts.cond_count {
		c := opts.conds[i]
		if c.kind != .Quiet do continue
		rem_ms := time.duration_milliseconds(c.idle_dur - idle_elapsed)
		to_ms = min(to_ms, u32(clamp(rem_ms, 1.0, WAIT_POLL_MS)))
	}
	return to_ms
}

@(private = "file")
_match_finish :: proc(
	c: Wait_Cond,
	snap: ^proto.Snapshot,
	init_finish_seq: u32,
	finish_ev: Maybe(proto.Finish_Event),
) -> (m: Wait_Match) {
	if ev, has := finish_ev.?; has && ev.seq > init_finish_seq {
		return {
			matched       = true,
			cond          = c,
			has_exit      = ev.has_code,
			exit_code     = ev.exit_code,
			cli_exit_code = _finish_cli_exit(ev.has_code, ev.exit_code, ev.status),
		}
	}
	if snap.finish_seq > init_finish_seq {
		return {
			matched       = true,
			cond          = c,
			has_exit      = snap.has_finish_code,
			exit_code     = snap.finish_code,
			cli_exit_code = _finish_cli_exit(snap.has_finish_code, snap.finish_code, snap.finish_status),
		}
	}
	return {}
}

@(private = "package")
_match_snap_cond :: proc(
	opts: Cli_Wait_Options,
	snap: ^proto.Snapshot,
	init_finish_seq: u32,
	finish_ev: Maybe(proto.Finish_Event) = nil,
	include_history: bool = false,
) -> (m: Wait_Match) {
	for i in 0 ..< opts.cond_count {
		c := opts.conds[i]
		#partial switch c.kind {
		case .Finish:
			if m = _match_finish(c, snap, init_finish_seq, finish_ev); m.matched do return m
		case .Text:
			if (include_history && _rows_match_regex(snap.history, c.re)) || _rows_match_regex(snap.screen, c.re) {
				return {matched = true, cond = c}
			}
		}
	}
	state := proto.Session_State.Exit if snap.exited else snap.state
	if !_state_since(state, snap.finish_seq, snap.status_gen, opts.since) do return {}
	if c, met := _wait_cond_met_by(opts, state).?; met {
		#partial switch state {
		case .Exit:   return {true, c, true, snap.exit_code, EXIT_OK}
		case .Prompt: return {true, c, snap.has_finish_code, snap.finish_code, EXIT_OK}
		}
		return {matched = true, cond = c}
	}
	return {}
}

@(private = "package")
_report_early_exit :: proc(opts: Cli_Wait_Options, exit_code: i32) -> int {
	if opts.cond_count > 0 {
		fmt.eprintfln(
			"term: session %d exited (%d) before %s",
			opts.id, exit_code, _wait_conds_summary(opts),
		)
		return EXIT_EXITED
	}
	return EXIT_OK
}

@(private = "file")
_print_row_json :: proc(line: string) {
	out := struct {
		ev:   string,
		line: string,
	}{ev = "line", line = line}
	b, _ := json.marshal(out, allocator = context.temp_allocator)
	fmt.println(string(b))
}

@(private = "package")
_print_rows :: proc(rows: []proto.Snap_Row, opts: Cli_Wait_Options) {
	if !opts.print_rows do return
	for row in rows {
		txt := _row_text(row)
		if opts.clean do txt = app_clean_text(txt, context.temp_allocator)
		if opts.as_json {
			_print_row_json(txt)
		} else {
			fmt.println(txt)
		}
	}
}

Wait_Json :: struct {
	session: u32,
	reached: string, // the condition that held
	state:   string,
	exit:    Maybe(i32),
	finish:  Maybe(Finish_Json),
}

@(private = "package")
_wait_json :: proc(id: u32, m: Wait_Match, state: proto.Session_State, snap: ^proto.Snapshot) -> string {
	out := Wait_Json{
		session = id,
		reached = m.cond.raw,
		state   = proto.session_state_name(state),
		exit    = m.exit_code if m.has_exit else nil,
		finish  = cli_finish_json(snap.finish_seq, snap.finish_status, snap.has_finish_code, snap.finish_code),
	}
	b, _ := json.marshal(out, allocator = context.temp_allocator)
	return string(b)
}

// _report_wait prints what ended the wait: for --while the state the session
// is in now, else the condition.
@(private = "package")
_report_wait :: proc(opts: Cli_Wait_Options, m: Wait_Match, state: proto.Session_State, snap: ^proto.Snapshot) {
	if opts.as_json {
		fmt.println(_wait_json(opts.id, m, state, snap))
		return
	}
	fmt.println(proto.session_state_name(state) if m.cond.kind == .While else m.cond.raw)
}
