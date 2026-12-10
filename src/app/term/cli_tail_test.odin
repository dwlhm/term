package term

// Unit tests for `termctl read --until <condition>` parsing and tail mechanics (W2-2b).

import "core:strings"
import "core:testing"
import "core:time"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"

@(test)
test_until_parse_valid_and_repeated :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({
		"1", "--until", "prompt", "--until", "running", "--until", "blocked",
		"--until", "finish", "--until", "exit",
		"--until", "idle:500ms", "--until=idle:2s", "--until", "idle:1m",
		"--until", "text:^done [0-9]+", "--until", "idle", "-t", "5s",
	})
	testing.expect(t, ok, opts.err_msg)
	testing.expect_value(t, opts.until_count, 10)
	testing.expect_value(t, opts.untils[0].kind, Read_Until_Kind.Prompt)
	testing.expect_value(t, opts.untils[1].kind, Read_Until_Kind.Running)
	testing.expect_value(t, opts.untils[2].kind, Read_Until_Kind.Blocked)
	testing.expect_value(t, opts.untils[3].kind, Read_Until_Kind.Finish)
	testing.expect_value(t, opts.untils[4].kind, Read_Until_Kind.Exit)
	testing.expect_value(t, opts.untils[5].kind, Read_Until_Kind.Quiet)
	testing.expect_value(t, opts.untils[5].idle_dur, 500 * time.Millisecond)
	testing.expect_value(t, opts.untils[6].idle_dur, 2 * time.Second)
	testing.expect_value(t, opts.untils[7].idle_dur, 60 * time.Second)
	testing.expect_value(t, opts.untils[8].kind, Read_Until_Kind.Text)
	testing.expect_value(t, opts.untils[8].raw, "text:^done [0-9]+")
	testing.expect_value(t, opts.untils[9].kind, Read_Until_Kind.Agent_Idle)
	testing.expect_value(t, opts.timeout_sec, 5.0)
}

@(test)
test_until_running_and_blocked_immediate_on_initial_state :: proc(t: ^testing.T) {
	run_opts, ok1 := app_cli_parse_read({"1", "--until", "running"})
	testing.expect(t, ok1, run_opts.err_msg)
	run_snap := proto.Snapshot{state = .Running, source = .Osc133}
	code, done := _check_initial(run_opts, &run_snap, 0)
	testing.expect(t, done && code == 0, "stops immediately when already running")

	blk_opts, ok2 := app_cli_parse_read({"1", "--until", "blocked"})
	testing.expect(t, ok2, blk_opts.err_msg)
	blk_snap := proto.Snapshot{state = .Blocked, source = .Osc7501}
	bcode, bdone := _check_initial(blk_opts, &blk_snap, 0)
	testing.expect(t, bdone && bcode == 0, "stops immediately when already blocked")

	m_wait := _match_snap_cond(blk_opts, &run_snap, 0)
	testing.expect(t, !m_wait.matched, "blocked does not match while running")
}

@(test)
test_until_finish_ignores_old_seq_and_maps_exit_codes :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({"1", "--until", "finish"})
	testing.expect(t, ok, opts.err_msg)

	// Old finish already present at read start (seq=3) must not trigger.
	init_snap := proto.Snapshot{
		state = .Prompt, source = .Osc133,
		finish_seq = 3, finish_status = .Ok, has_finish_code = true, finish_code = 7,
	}
	ic, id := _check_initial(opts, &init_snap, init_snap.finish_seq)
	testing.expect(t, !id && ic == 0, "old finish does not trigger on start")

	// Next finish with exit code 42 -> cli_exit_code == 42.
	ev_code := proto.Finish_Event{id = 1, seq = 4, has_code = true, exit_code = 42, status = .Ok}
	m1 := _match_snap_cond(opts, &init_snap, 3, ev_code, true)
	testing.expect(t, m1.matched && m1.has_exit && m1.exit_code == 42 && m1.cli_exit_code == 42, "finish propagates program exit code")

	// Next finish with status Error and no code -> cli_exit_code == 1, has_exit == false.
	ev_err := proto.Finish_Event{id = 1, seq = 4, has_code = false, status = .Error}
	m2 := _match_snap_cond(opts, &init_snap, 3, ev_err, true)
	testing.expect(t, m2.matched && !m2.has_exit && m2.cli_exit_code == 1, "finish error without code exits 1")

	// Next finish via snapshot seq bump (status Ok, no code) -> cli_exit_code == 0.
	next_snap := proto.Snapshot{state = .Prompt, source = .Pgrp, finish_seq = 4, finish_status = .Ok}
	m3 := _match_snap_cond(opts, &next_snap, 3)
	testing.expect(t, m3.matched && !m3.has_exit && m3.cli_exit_code == 0, "finish ok without code exits 0")
}

@(test)
test_until_rejects_unknown_broken_regex_and_duration :: proc(t: ^testing.T) {
	bad := [][]string{
		{"1", "--until"},
		{"1", "--until", "ready"},
		{"1", "--until", "text"},
		{"1", "--until", "idle:"},
		{"1", "--until", "idle:0s"},
		{"1", "--until", "idle:-1s"},
		{"1", "--until", "idle:abc"},
		{"1", "--until", "idle:5"},
		{"1", "--until", "idle:5x"},
		{"1", "--until", "text:"},
		{"1", "--until", "text:[unclosed"},
	}
	for args in bad {
		opts, ok := app_cli_parse_read(args)
		testing.expect(t, !ok, "must reject invalid --until")
		testing.expect(t, len(opts.err_msg) > 0, "must set clear error message")
	}
}

@(test)
test_removed_old_flags_rejected :: proc(t: ^testing.T) {
	old := [][]string{
		{"1", "--prompt"},
		{"1", "--exit"},
		{"1", "--idle"},
		{"1", "--quiet", "1"},
		{"1", "--tail", "--prompt"},
		{"1", "--tail", "--new"},
	}
	for args in old {
		opts, ok := app_cli_parse_read(args)
		testing.expect(t, !ok, "old flag must be rejected")
		testing.expect(t, strings.has_prefix(opts.err_msg, "unknown option"), opts.err_msg)
	}
}

@(test)
test_tail_or_until_with_last_or_elements_rejected :: proc(t: ^testing.T) {
	bad := [][]string{
		{"1", "--tail", "--last"},
		{"1", "--tail", "--elements"},
		{"1", "--until", "prompt", "--last"},
		{"1", "--until", "exit", "--elements"},
	}
	for args in bad {
		opts, ok := app_cli_parse_read(args)
		testing.expect(t, !ok, "rejects --tail/--until with --last/--elements")
		testing.expect_value(
			t,
			opts.err_msg,
			"--tail/--until follows the screen: not with --last/--elements",
		)
	}
}

@(test)
test_tail_prompt_uses_core_state_and_source_grace :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({"1", "--until", "prompt"})
	testing.expect(t, ok, opts.err_msg)

	run_pgrp := proto.Snapshot{state = .Running, source = .Pgrp}
	code, done := _check_initial(opts, &run_pgrp, 0)
	testing.expect(t, !done && code == 0, "waits while state is running")

	recent := time.now()
	c_recent, m_recent := _check_missing_osc133(opts, &run_pgrp, recent)
	testing.expect(t, !m_recent && c_recent == 0, "waits within 5s grace while source is pgrp")

	old := time.time_add(time.now(), -6 * time.Second)
	c_old, m_old := _check_missing_osc133(opts, &run_pgrp, old)
	testing.expect(t, m_old && c_old == 1, "fails with exit 1 after 5s if source stays pgrp")

	run_133 := proto.Snapshot{state = .Running, source = .Osc133}
	c_133, m_133 := _check_missing_osc133(opts, &run_133, old)
	testing.expect(t, !m_133 && c_133 == 0, "does not fail grace when source is osc133")

	opts_timeout, ok_to := app_cli_parse_read({"1", "--until", "prompt", "-t", "10"})
	testing.expect(t, ok_to, opts_timeout.err_msg)
	c_to, m_to := _check_missing_osc133(opts_timeout, &run_pgrp, old)
	testing.expect(t, !m_to && c_to == 0, "explicit -t timeout governs instead of grace")

	prompt_snap := proto.Snapshot{state = .Prompt, source = .Osc133, has_finish_code = true, finish_code = 0}
	cp, dp := _check_initial(opts, &prompt_snap, 0)
	testing.expect(t, dp && cp == 0, "matches immediately when core state is prompt")
}

@(test)
test_until_regex_and_idle_matching :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({"1", "--until", "text:^done [0-9]+$", "--until", "idle:1s"})
	testing.expect(t, ok, opts.err_msg)

	runs := [1]proto.Snap_Run{{text = "done 42   "}}
	rows := [1]proto.Snap_Row{{runs = runs[:]}}
	snap := proto.Snapshot{state = .Running, source = .Pgrp, screen = rows[:]}
	m := _match_snap_cond(opts, &snap, 0, include_history = false)
	testing.expect(t, m.matched && !m.has_exit, "regex matches trimmed screen line")
	testing.expect_value(t, m.cond.raw, "text:^done [0-9]+$")

	now := time.now()
	_, met_now := _check_idle_cond(opts, now)
	testing.expect(t, !met_now, "idle not met immediately")

	past := time.time_add(now, -2 * time.Second)
	idle_cond, met_past := _check_idle_cond(opts, past)
	testing.expect(t, met_past, "idle met after duration")
	testing.expect_value(t, idle_cond.raw, "idle:1s")
}

@(test)
test_until_agent_idle_matches_idle_state :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({"1", "--until", "idle"})
	testing.expect(t, ok, opts.err_msg)

	running := proto.Snapshot{state = .Running, source = .Pgrp}
	no_match := _match_snap_cond(opts, &running, 0)
	testing.expect(t, !no_match.matched, "idle condition waits while running")

	idle := proto.Snapshot{state = .Idle, source = .Osc7501}
	match := _match_snap_cond(opts, &idle, 0)
	testing.expect(t, match.matched, "idle condition matches agent-idle state")
	testing.expect_value(t, match.cond.raw, "idle")

	initial, done := _check_initial(opts, &idle, 0)
	testing.expect(t, done && initial == 0, "idle condition stops immediately if already idle")
}

@(test)
test_tail_settle_action_retries_only_core_timeout :: proc(t: ^testing.T) {
	testing.expect_value(t, _tail_settle_action({kind = .None}), Tail_Settle_Action.Proceed)

	idle := plat_ipc.Error{
		kind   = .Failed,
		code   = u8(proto.Fail_Code.Timeout),
		reason = "the screen did not settle in time",
	}
	testing.expect_value(t, _tail_settle_action(idle), Tail_Settle_Action.Retry)

	fatal_errs := []plat_ipc.Error{
		{kind = .Failed, code = u8(proto.Fail_Code.Not_Found)},
		{kind = .Failed, code = u8(proto.Fail_Code.Forbidden)},
		{kind = .Failed, code = u8(proto.Fail_Code.Busy)},
		{kind = .Timeout},
		{kind = .Closed},
		{kind = .Interrupted},
		{kind = .No_Server},
	}
	for err in fatal_errs {
		testing.expect_value(t, _tail_settle_action(err), Tail_Settle_Action.Fail)
	}
}

@(test)
test_ls_cells_show_app_kind_and_msg :: proc(t: ^testing.T) {
	row := proto.Session_Row{
		id = 7, name = "rev", state = .Blocked, app = "opencode", kind = "permission", status = "needs approval",
		cols = 80, rows = 24,
	}
	cells := _cli_cells(row)
	testing.expect_value(t, cells[0], "7")
	testing.expect_value(t, cells[1], "blocked (permission)")
	testing.expect_value(t, cells[5], "80x24") // older columns keep their position
	testing.expect_value(t, cells[10], "opencode")
	testing.expect_value(t, cells[9], "rev")
	testing.expect_value(t, cells[CLI_COLUMNS - 1], "needs approval")
}
