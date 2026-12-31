package cli

// The loop behind `termctl wait` and `read --tail`: wait in the core (SETTLE
// or WATCH), look at the session (SNAPSHOT), judge the conditions.

import "core:fmt"
import "core:mem/virtual"
import "core:time"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

OSC133_STARTUP_GRACE_SEC :: 5.0

Wait_Poll_Action :: enum {
	Proceed,
	Timed_Out, // nothing settled in this poll: look at the session anyway
	Fail,
}

Wait_Watch :: struct {
	id:              u32,
	init_finish_seq: u32,
	opts:            Cli_Wait_Options,
	finish_ev:       Maybe(proto.Finish_Event),
	state_changed:   bool,
	state_hit:       Maybe(proto.Session_State), // a WATCH saw the session become Blocked or Idle
}

_cli_wait_run :: proc(c: ^plat_ipc.Client, opts: Cli_Wait_Options) -> int {
	// Each look at the session is dropped before the next one: a wait may
	// last hours. The conditions live in the caller's temp allocator.
	arena: virtual.Arena
	if virtual.arena_init_growing(&arena) != nil {
		fmt.eprintln("term: out of memory")
		return EXIT_ERROR
	}
	defer virtual.arena_destroy(&arena)
	context.temp_allocator = virtual.arena_allocator(&arena)

	snap, snap_err := _fetch_snap(c, opts.id, 0, -1)
	if snap_err.kind != .None do return app_fail(snap_err)
	init_finish_seq := snap.finish_seq
	if mark, has := opts.since.?; has {
		if snap.finish_seq < mark.finish_seq || snap.gen < mark.gen {
			fmt.eprintfln("term: session %d is behind that mark: its core restarted, or the mark is another session's; read the screen", opts.id)
			return EXIT_ERROR
		}
		init_finish_seq = mark.finish_seq
	}
	if init_code, done := _check_initial(opts, &snap, init_finish_seq); done do return init_code
	_print_rows(snap.screen, opts)

	last_gen, last_top := snap.gen, snap.top_line
	start := time.now()
	last_activity := start
	watch := Wait_Watch{id = opts.id, init_finish_seq = init_finish_seq, opts = opts}
	for {
		if code, done := _check_loop_timers(opts, &snap, start, last_activity); done do return code
		watch.state_changed, watch.state_hit = false, nil
		res, set_err := _poll(c, opts, &snap, start, last_activity, &watch)
		if watch.finish_ev == nil && !watch.state_changed {
			if _wait_poll_action(set_err) == .Fail do return app_fail(set_err)
			if res.exited do return _handle_exited(c, opts, res.exit_code, last_top, &watch)
		}
		free_all(context.temp_allocator)
		snap, snap_err = _fetch_snap(c, opts.id, 1000, last_top)
		if snap_err.kind != .None do return app_fail(snap_err)
		if snap.gen != last_gen do last_activity = time.now()
		if code, finished := _process_update(opts, &snap, &watch); finished do return code
		last_gen, last_top = snap.gen, snap.top_line
	}
}

@(private = "file")
_on_wait_event :: proc(data: rawptr, ev: plat_ipc.Client_Event) -> plat_ipc.Event_Action {
	w := (^Wait_Watch)(data)
	notice, ok := ev.(plat_ipc.Notice)
	if !ok do return .Continue
	switch notice.kind {
	case proto.MSG_FINISH:
		r := codec.wire_reader(notice.body)
		fe := proto.dec_finish_event(&r)
		if !codec.wr_done(&r) || fe.id != w.id || fe.seq <= w.init_finish_seq do return .Continue
		if w.finish_ev == nil do w.finish_ev = fe
		if _wait_has_cond(w.opts, .Finish) do return .Stop
	case proto.MSG_EVENT:
		r := codec.wire_reader(notice.body)
		row := proto.dec_row(&r)
		if !codec.wr_done(&r) || row.id != w.id do return .Continue
		if _row_may_match(w.opts, row, w.init_finish_seq) {
			w.state_changed = true
			return .Stop
		}
	}
	return .Continue
}

@(private = "package")
_wait_poll_action :: proc(err: plat_ipc.Error) -> Wait_Poll_Action {
	if err.kind == .None do return .Proceed
	if err.kind == .Failed && proto.Fail_Code(err.code) == .Timeout {
		return .Timed_Out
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
	opts: Cli_Wait_Options,
	snap: ^proto.Snapshot,
	init_finish_seq: u32,
) -> (code: int, done: bool) {
	if m := _match_snap_cond(opts, snap, init_finish_seq); m.matched {
		_report_wait(opts, m, snap.state, snap)
		return m.cli_exit_code, true
	}
	if snap.exited || snap.state == .Exit {
		_print_rows(snap.screen, opts)
		return _report_early_exit(opts, snap.exit_code), true
	}
	return EXIT_OK, false
}

@(private = "file")
_check_loop_timers :: proc(
	opts: Cli_Wait_Options,
	snap: ^proto.Snapshot,
	start: time.Time,
	last_activity: time.Time,
) -> (code: int, done: bool) {
	if c, timed_out := _check_timeout(opts, start); timed_out {
		return c, true
	}
	if cond, idle_met := _check_idle_cond(opts, last_activity); idle_met {
		_report_wait(opts, {matched = true, cond = cond}, snap.state, snap)
		return EXIT_OK, true
	}
	if c, missing := _check_missing_osc133(opts, snap, start); missing {
		return c, true
	}
	return EXIT_OK, false
}

@(private = "package")
_check_missing_osc133 :: proc(
	opts: Cli_Wait_Options,
	snap: ^proto.Snapshot,
	start: time.Time,
) -> (code: int, missing: bool) {
	if !_wait_has_cond(opts, .Prompt) || opts.timeout_sec > 0 do return EXIT_OK, false
	if snap.source != .Pgrp do return EXIT_OK, false
	if time.duration_seconds(time.since(start)) < OSC133_STARTUP_GRACE_SEC do return EXIT_OK, false
	fmt.eprintfln("term: session %d does not mark commands (OSC 133)", opts.id)
	return EXIT_ERROR, true
}

@(private = "file")
_check_timeout :: proc(
	opts: Cli_Wait_Options,
	start: time.Time,
) -> (code: int, timed_out: bool) {
	if opts.timeout_sec <= 0 do return EXIT_OK, false
	if time.duration_seconds(time.since(start)) >= opts.timeout_sec {
		fmt.eprintfln(
			"term: timed out after %vs waiting for %s",
			opts.timeout_sec, _wait_conds_summary(opts),
		)
		return EXIT_TIMEOUT, true
	}
	return EXIT_OK, false
}

// _poll waits in the core, at most _next_poll_ms, for something new: a state
// the conditions name (WATCH) when there is one, else settled output.
@(private = "file")
_poll :: proc(
	c: ^plat_ipc.Client,
	opts: Cli_Wait_Options,
	snap: ^proto.Snapshot,
	start: time.Time,
	last_activity: time.Time,
	watch: ^Wait_Watch,
) -> (proto.Settle_Result, plat_ipc.Error) {
	to_ms := _next_poll_ms(opts, start, last_activity)
	if events := _state_watch_events(opts, snap.state); events != {} do return _state_watch(c, opts, events, to_ms, watch)
	buf: [24]u8
	w := codec.wire_writer(buf[:])
	proto.enc_settle_req(&w, {id = opts.id, since = snap.gen, quiet_ms = 50, timeout_ms = to_ms})
	call_opts := plat_ipc.Call_Opts{
		timeout  = time.Duration(to_ms + 2000) * time.Millisecond,
		on_event = _on_wait_event,
		data     = watch,
	}
	a, err := plat_ipc.client_call(c, proto.MSG_SETTLE, codec.wire_bytes_written(&w), call_opts)
	if err.kind != .None do return {}, err
	r := codec.wire_reader(a.body)
	return proto.dec_settle_result(&r), {}
}

// _state_watch_events: the states (FM-2) that would end the wait and that the
// core watches itself (WATCH Blocked / Idle, link 0.18.0), so a state that
// lasts only inside one chunk of output is still seen; Exit ends the wait.
// The state the session is in already (one from before the mark) is left out:
// the core would answer a watch for it at once, over and over.
@(private = "package")
_state_watch_events :: proc(opts: Cli_Wait_Options, now: proto.Session_State) -> (events: proto.Watch_Event_Flags) {
	if now != .Blocked && _wait_cond_met_by(opts, .Blocked) != nil do events += {.Blocked}
	if now != .Idle && _wait_cond_met_by(opts, .Idle) != nil do events += {.Idle}
	if events != {} do events += {.Exit}
	return
}

// _state_watch waits up to to_ms for the session to become one of events;
// it answers like a SETTLE (an exit, or a Timeout), and a state reached is
// kept in watch.state_hit.
@(private = "file")
_state_watch :: proc(
	c: ^plat_ipc.Client,
	opts: Cli_Wait_Options,
	events: proto.Watch_Event_Flags,
	to_ms: u32,
	watch: ^Wait_Watch,
) -> (proto.Settle_Result, plat_ipc.Error) {
	buf: [24]u8
	w := codec.wire_writer(buf[:])
	proto.enc_watch_req(&w, {id = opts.id, events = events, timeout_ms = to_ms})
	call_opts := plat_ipc.Call_Opts{
		timeout  = time.Duration(to_ms + 2000) * time.Millisecond,
		on_event = _on_wait_event,
		data     = watch,
	}
	a, err := plat_ipc.client_call(c, proto.MSG_WATCH, codec.wire_bytes_written(&w), call_opts)
	if err.kind != .None do return {}, err
	r := codec.wire_reader(a.body)
	res := proto.dec_watch_result(&r)
	#partial switch res.event {
	case .Exit:
		return {id = res.id, exited = true, exit_code = res.exit_code}, {}
	case .Blocked:
		watch.state_hit = proto.Session_State.Blocked
	case .Idle:
		// After a mark an Idle must end a turn (a program that starts reports
		// Idle too): the snapshot's finish_seq tells.
		if opts.since == nil do watch.state_hit = proto.Session_State.Idle
	}
	watch.state_changed = true
	return {id = res.id}, {}
}

@(private = "file")
_handle_exited :: proc(
	c: ^plat_ipc.Client,
	opts: Cli_Wait_Options,
	exit_code: i32,
	last_top: i64,
	watch: ^Wait_Watch,
) -> int {
	snap, err := _fetch_snap(c, opts.id, 1000, last_top)
	if err.kind == .None do _print_rows(snap.history, opts)
	else do snap = {finish_seq = watch.init_finish_seq} // removed meanwhile: its exit is known
	snap.exited = true
	snap.state = .Exit
	snap.exit_code = exit_code
	if m := _match_snap_cond(opts, &snap, watch.init_finish_seq, watch.finish_ev, true); m.matched {
		_report_wait(opts, m, .Exit, &snap)
		return m.cli_exit_code
	}
	return _report_early_exit(opts, exit_code)
}

@(private = "file")
_process_update :: proc(
	opts: Cli_Wait_Options,
	snap: ^proto.Snapshot,
	watch: ^Wait_Watch,
) -> (code: int, finished: bool) {
	_print_rows(snap.history, opts)
	if state, hit := watch.state_hit.?; hit {
		if cond, met := _wait_cond_met_by(opts, state).?; met {
			_report_wait(opts, {matched = true, cond = cond}, state, snap)
			return EXIT_OK, true
		}
	}
	if m := _match_snap_cond(opts, snap, watch.init_finish_seq, watch.finish_ev, true); m.matched {
		_report_wait(opts, m, snap.state, snap)
		return m.cli_exit_code, true
	}
	return EXIT_OK, false
}
