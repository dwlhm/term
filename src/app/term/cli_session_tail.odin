package term

// Tail/wait runner for `termctl read [--tail] [--until <cond>]...` (W2-2b).
// Event-driven generational polling via SNAPSHOT and SETTLE.

import "core:encoding/json"
import "core:fmt"
import "core:time"
import api "../../features/session_api"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

OSC133_STARTUP_GRACE_SEC :: 5.0

Tail_Settle_Action :: enum {
	Proceed,
	Retry,
	Fail,
}

_cli_read_tail :: proc(c: ^plat_ipc.Client, opts: Cli_Read_Options) -> int {
	snap, snap_err := _fetch_snap(c, opts.id, 0, -1)
	if snap_err.kind != .None do return app_fail(snap_err)
	if init_code, done := _check_initial(opts, &snap); done do return init_code
	_print_rows(snap.screen, opts.clean, opts.as_json)

	last_gen, last_top := snap.gen, snap.top_line
	start := time.now()
	last_activity := start
	for {
		if code, done := _check_loop_timers(opts, &snap, start, last_activity); done {
			return code
		}
		res, set_err := _settle_poll(c, opts, last_gen, start, last_activity)
		switch _tail_settle_action(set_err) {
		case .Retry: continue
		case .Fail:  return app_fail(set_err)
		case .Proceed:
		}
		if res.exited do return _handle_tail_exited(c, opts, res.exit_code, last_top)

		snap, snap_err = _fetch_snap(c, opts.id, 1000, last_top)
		if snap_err.kind != .None do return app_fail(snap_err)
		if snap.gen != last_gen do last_activity = time.now()
		if code, finished := _process_tail_update(opts, &snap); finished do return code
		last_gen, last_top = snap.gen, snap.top_line
	}
}

@(private = "package")
_tail_settle_action :: proc(err: plat_ipc.Error) -> Tail_Settle_Action {
	if err.kind == .None do return .Proceed
	if err.kind == .Failed && proto.Fail_Code(err.code) == .Timeout {
		return .Retry
	}
	return .Fail
}

@(private = "file")
_fetch_snap :: proc(
	c: ^plat_ipc.Client,
	id: u32,
	history: u32,
	since: i64,
) -> (snap: proto.Snapshot, err: plat_ipc.Error) {
	return api.api_snapshot(c, id, history, since, context.temp_allocator, 5 * time.Second)
}

@(private = "package")
_check_initial :: proc(
	opts: Cli_Read_Options,
	snap: ^proto.Snapshot,
) -> (code: int, done: bool) {
	if cond, exit_code, has_exit, matched := _match_snap_cond(opts, snap, include_history = false); matched {
		_print_rows(snap.screen, opts.clean, opts.as_json)
		_report_until(opts, cond.raw, exit_code, has_exit)
		return 0, true
	}
	if snap.exited {
		_print_rows(snap.screen, opts.clean, opts.as_json)
		return _report_early_exit(opts, snap.exit_code), true
	}
	return 0, false
}

@(private = "file")
_check_loop_timers :: proc(
	opts: Cli_Read_Options,
	snap: ^proto.Snapshot,
	start: time.Time,
	last_activity: time.Time,
) -> (code: int, done: bool) {
	if code, timed_out := _check_tail_timeout(opts, start); timed_out {
		return code, true
	}
	if cond, idle_met := _check_idle_cond(opts, last_activity); idle_met {
		_report_until(opts, cond.raw, 0, false)
		return 0, true
	}
	if code, missing := _check_missing_osc133(opts, snap, start); missing {
		return code, true
	}
	return 0, false
}

@(private = "package")
_check_missing_osc133 :: proc(
	opts: Cli_Read_Options,
	snap: ^proto.Snapshot,
	start: time.Time,
) -> (code: int, missing: bool) {
	if !_read_has_cond(opts, .Prompt) || opts.timeout_sec > 0 do return 0, false
	if snap.prompt_gen != 0 || snap.prompt_state != .None do return 0, false
	if time.duration_seconds(time.since(start)) < OSC133_STARTUP_GRACE_SEC do return 0, false
	fmt.eprintfln("term: session %d does not mark commands (OSC 133)", opts.id)
	return 1, true
}

@(private = "file")
_check_tail_timeout :: proc(
	opts: Cli_Read_Options,
	start: time.Time,
) -> (code: int, timed_out: bool) {
	if opts.timeout_sec <= 0 do return 0, false
	if time.duration_seconds(time.since(start)) >= opts.timeout_sec {
		fmt.eprintfln(
			"term: timed out after %vs waiting for %s",
			opts.timeout_sec, _read_conds_summary(opts),
		)
		return 3, true
	}
	return 0, false
}

@(private = "file")
_settle_poll :: proc(
	c: ^plat_ipc.Client,
	opts: Cli_Read_Options,
	last_gen: u64,
	start: time.Time,
	last_activity: time.Time,
) -> (proto.Settle_Result, plat_ipc.Error) {
	to_ms := _next_poll_ms(opts, start, last_activity)
	return api.api_settle(c, opts.id, last_gen, 50, to_ms, time.Duration(to_ms + 2000) * time.Millisecond)
}

@(private = "file")
_handle_tail_exited :: proc(
	c: ^plat_ipc.Client,
	opts: Cli_Read_Options,
	exit_code: i32,
	last_top: i64,
) -> int {
	if snap, err := _fetch_snap(c, opts.id, 1000, last_top); err.kind == .None {
		_print_rows(snap.history, opts.clean, opts.as_json)
		snap.exited = true
		snap.exit_code = exit_code
		if cond, code, has_exit, matched := _match_snap_cond(opts, &snap, include_history = true); matched {
			_report_until(opts, cond.raw, code, has_exit)
			return 0
		}
	}
	if cond, has_exit := _read_find_cond(opts, .Exit); has_exit {
		_report_until(opts, cond.raw, exit_code, true)
		return 0
	}
	return _report_early_exit(opts, exit_code)
}

@(private = "file")
_report_early_exit :: proc(opts: Cli_Read_Options, exit_code: i32) -> int {
	if opts.until_count > 0 {
		fmt.eprintfln(
			"term: session %d exited (%d) before %s",
			opts.id, exit_code, _read_conds_summary(opts),
		)
		return 4
	}
	return 0
}

@(private = "file")
_process_tail_update :: proc(
	opts: Cli_Read_Options,
	snap: ^proto.Snapshot,
) -> (code: int, finished: bool) {
	_print_rows(snap.history, opts.clean, opts.as_json)
	if cond, exit_code, has_exit, matched := _match_snap_cond(opts, snap, include_history = true); matched {
		_report_until(opts, cond.raw, exit_code, has_exit)
		return 0, true
	}
	return 0, false
}

@(private = "file")
_print_rows :: proc(rows: []proto.Snap_Row, clean: bool, as_json: bool) {
	for row in rows {
		txt := _read_row_to_string(row)
		if clean do txt = app_clean_text(txt, context.temp_allocator)
		if as_json {
			out := struct {
				ev:   string,
				line: string,
			}{ev = "line", line = txt}
			b, _ := json.marshal(out, allocator = context.temp_allocator)
			fmt.println(string(b))
		} else {
			fmt.println(txt)
		}
	}
}

@(private = "file")
_report_until :: proc(opts: Cli_Read_Options, cond_raw: string, exit_code: i32, has_exit: bool) {
	if opts.as_json {
		if has_exit {
			out := struct {
				ev:    string,
				until: string,
				exit:  i32,
			}{ev = "end", until = cond_raw, exit = exit_code}
			b, _ := json.marshal(out, allocator = context.temp_allocator)
			fmt.println(string(b))
		} else {
			out := struct {
				ev:    string,
				until: string,
			}{ev = "end", until = cond_raw}
			b, _ := json.marshal(out, allocator = context.temp_allocator)
			fmt.println(string(b))
		}
		return
	}
	fmt.eprintfln("until: %s", cond_raw)
	if has_exit {
		fmt.eprintfln("exit: %d", exit_code)
	}
}
