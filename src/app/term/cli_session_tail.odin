package term

// Tail/wait runner for `termctl read [--tail] [--until <cond>]...` (W2-2b).
// Event-driven generational polling via SNAPSHOT and SETTLE.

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

Tail_Event_Watch :: struct {
	id:              u32,
	init_finish_seq: u32,
	opts:            Cli_Read_Options,
	has_finish:      bool,
	finish_ev:       proto.Finish_Event,
	state_changed:   bool,
}

_cli_read_tail :: proc(c: ^plat_ipc.Client, opts: Cli_Read_Options) -> int {
	snap, snap_err := _fetch_snap(c, opts.id, 0, -1)
	if snap_err.kind != .None do return app_fail(snap_err)
	init_finish_seq := snap.finish_seq
	if init_code, done := _check_initial(opts, &snap, init_finish_seq); done do return init_code
	_print_rows(snap.screen, opts.clean, opts.as_json)

	last_gen, last_top := snap.gen, snap.top_line
	start := time.now()
	last_activity := start
	watch := Tail_Event_Watch{id = opts.id, init_finish_seq = init_finish_seq, opts = opts}
	for {
		if code, done := _check_loop_timers(opts, &snap, start, last_activity); done do return code
		watch.state_changed = false
		res, set_err := _settle_poll(c, opts, last_gen, start, last_activity, &watch)
		if !watch.has_finish && !watch.state_changed {
			switch _tail_settle_action(set_err) {
			case .Retry: continue
			case .Fail:  return app_fail(set_err)
			case .Proceed:
			}
			if res.exited do return _handle_tail_exited(c, opts, res.exit_code, last_top, &watch)
		}
		snap, snap_err = _fetch_snap(c, opts.id, 1000, last_top)
		if snap_err.kind != .None do return app_fail(snap_err)
		if snap.gen != last_gen do last_activity = time.now()
		if code, finished := _process_tail_update(opts, &snap, &watch); finished do return code
		last_gen, last_top = snap.gen, snap.top_line
	}
}

@(private = "file")
_on_tail_event :: proc(data: rawptr, ev: plat_ipc.Client_Event) -> plat_ipc.Event_Action {
	w := (^Tail_Event_Watch)(data)
	notice, ok := ev.(plat_ipc.Notice)
	if !ok do return .Continue
	switch notice.kind {
	case proto.MSG_FINISH:
		r := plat_ipc.wire_reader(notice.body)
		fe := proto.dec_finish_event(&r)
		if !plat_ipc.wr_done(&r) || fe.id != w.id || fe.seq <= w.init_finish_seq do return .Continue
		if !w.has_finish {
			w.has_finish = true
			w.finish_ev = fe
		}
		if _read_has_cond(w.opts, .Finish) do return .Stop
	case proto.MSG_EVENT:
		r := plat_ipc.wire_reader(notice.body)
		row := proto.dec_row(&r)
		if !plat_ipc.wr_done(&r) || row.id != w.id do return .Continue
		if _row_matches_state_cond(w.opts, row, w.init_finish_seq) {
			w.state_changed = true
			return .Stop
		}
	}
	return .Continue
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
	init_finish_seq: u32,
) -> (code: int, done: bool) {
	if m := _match_snap_cond(opts, snap, init_finish_seq); m.matched {
		_print_rows(snap.screen, opts.clean, opts.as_json)
		_report_until(opts, m.cond.raw, m.exit_code, m.has_exit)
		return m.cli_exit_code, true
	}
	if snap.exited || snap.state == .Exit {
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
	if snap.source != .Pgrp do return 0, false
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
	watch: ^Tail_Event_Watch,
) -> (proto.Settle_Result, plat_ipc.Error) {
	to_ms := _next_poll_ms(opts, start, last_activity)
	buf: [24]u8
	w := plat_ipc.wire_writer(buf[:])
	proto.enc_settle_req(&w, {id = opts.id, since = last_gen, quiet_ms = 50, timeout_ms = to_ms})
	call_opts := plat_ipc.Call_Opts{
		timeout  = time.Duration(to_ms + 2000) * time.Millisecond,
		on_event = _on_tail_event,
		data     = watch,
	}
	a, err := plat_ipc.client_call(c, proto.MSG_SETTLE, plat_ipc.wire_bytes_written(&w), call_opts)
	if err.kind != .None do return {}, err
	r := plat_ipc.wire_reader(a.body)
	return proto.dec_settle_result(&r), {}
}

@(private = "file")
_handle_tail_exited :: proc(
	c: ^plat_ipc.Client,
	opts: Cli_Read_Options,
	exit_code: i32,
	last_top: i64,
	watch: ^Tail_Event_Watch,
) -> int {
	if snap, err := _fetch_snap(c, opts.id, 1000, last_top); err.kind == .None {
		_print_rows(snap.history, opts.clean, opts.as_json)
		snap.exited = true
		snap.state = .Exit
		snap.exit_code = exit_code
		if m := _match_snap_cond(opts, &snap, watch.init_finish_seq, watch.finish_ev, watch.has_finish, true); m.matched {
			_report_until(opts, m.cond.raw, m.exit_code, m.has_exit)
			return m.cli_exit_code
		}
	}
	if cond, has_exit := _read_find_cond(opts, .Exit); has_exit {
		_report_until(opts, cond.raw, exit_code, true)
		return 0
	}
	return _report_early_exit(opts, exit_code)
}

@(private = "file")
_process_tail_update :: proc(
	opts: Cli_Read_Options,
	snap: ^proto.Snapshot,
	watch: ^Tail_Event_Watch,
) -> (code: int, finished: bool) {
	_print_rows(snap.history, opts.clean, opts.as_json)
	if m := _match_snap_cond(opts, snap, watch.init_finish_seq, watch.finish_ev, watch.has_finish, true); m.matched {
		_report_until(opts, m.cond.raw, m.exit_code, m.has_exit)
		return m.cli_exit_code, true
	}
	return 0, false
}
