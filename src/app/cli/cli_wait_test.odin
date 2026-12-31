package cli

// Unit tests for `termctl wait` (conditions, marks) and `read --tail`.

import "core:strings"
import "core:testing"
import "core:time"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"

@(test)
test_until_parse_valid_and_repeated :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({
		"--until", "prompt", "--until", "running", "--until", "blocked",
		"--until", "finish", "--until", "exit",
		"--until", "idle:500ms", "--until=idle:2s", "--until", "idle:1m",
		"--until", "text:^done [0-9]+", "--until", "idle", "-t", "5s",
	})
	testing.expect(t, ok, opts.err_msg)
	testing.expect_value(t, opts.cond_count, 10)
	testing.expect_value(t, opts.conds[0].kind, Wait_Cond_Kind.Prompt)
	testing.expect_value(t, opts.conds[1].kind, Wait_Cond_Kind.Running)
	testing.expect_value(t, opts.conds[2].kind, Wait_Cond_Kind.Blocked)
	testing.expect_value(t, opts.conds[3].kind, Wait_Cond_Kind.Finish)
	testing.expect_value(t, opts.conds[4].kind, Wait_Cond_Kind.Exit)
	testing.expect_value(t, opts.conds[5].kind, Wait_Cond_Kind.Quiet)
	testing.expect_value(t, opts.conds[5].idle_dur, 500 * time.Millisecond)
	testing.expect_value(t, opts.conds[6].idle_dur, 2 * time.Second)
	testing.expect_value(t, opts.conds[7].idle_dur, 60 * time.Second)
	testing.expect_value(t, opts.conds[8].kind, Wait_Cond_Kind.Text)
	testing.expect_value(t, opts.conds[8].raw, "text:^done [0-9]+")
	testing.expect_value(t, opts.conds[9].kind, Wait_Cond_Kind.Agent_Idle)
	testing.expect_value(t, opts.timeout_sec, 5.0)
}

@(test)
test_wait_parse_while_since_and_output :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({"--while", "running", "--while=blocked", "--since", "4.99.2", "--timeout=10", "--json"})
	testing.expect(t, ok, opts.err_msg)
	testing.expect_value(t, opts.cond_count, 2)
	testing.expect_value(t, opts.conds[0].kind, Wait_Cond_Kind.While)
	testing.expect_value(t, opts.conds[0].state, proto.Session_State.Running)
	testing.expect_value(t, opts.conds[1].state, proto.Session_State.Blocked)
	mark, has := opts.since.?
	testing.expect(t, has, "--since is kept")
	testing.expect_value(t, mark, Send_Mark{finish_seq = 4, gen = 99, block_id = 2})
	testing.expect_value(t, opts.timeout_sec, 10.0)
	testing.expect(t, opts.as_json, "--json")

	many: [dynamic]string
	defer delete(many)
	for _ in 0 ..= MAX_WAIT_CONDS do append(&many, "--while=running")
	_, ok = app_cli_parse_wait(many[:])
	testing.expect(t, !ok, "too many conditions")
}

@(test)
test_wait_parse_rejects :: proc(t: ^testing.T) {
	bad := [][]string{
		{},
		{"-t", "5"},
		{"--since", "1.2.3"},
		{"--while"},
		{"--while", "exit"},
		{"--while", "idle:5s"},
		{"--while", "running", "--since"},
		{"--while", "running", "--since", "1.2"},
		{"--while", "running", "--since", "1.2.3.4"},
		{"--while", "running", "--since", "1.-2.3"},
		{"--while", "running", "--since", "4294967296.1.1"},
		{"--while", "running", "-t"},
		{"--while", "running", "-t", "0"},
		{"--while", "running", "--output", "yaml"},
		{"--while", "running", "--json=1"},
		{"--while", "running", "--tail"},
		{"--while", "running", "extra"},
	}
	for args in bad {
		opts, ok := app_cli_parse_wait(args)
		testing.expectf(t, !ok, "%v rejected", args)
		testing.expectf(t, len(opts.err_msg) > 0, "%v has a message", args)
	}
}

@(test)
test_mark_text_round_trip :: proc(t: ^testing.T) {
	marks := []Send_Mark{{}, {finish_seq = 7, gen = 123, block_id = 5}, {finish_seq = max(u32), gen = max(u64), block_id = max(u32)}}
	for m in marks {
		got, ok := send_mark_parse(send_mark_text(m))
		testing.expect(t, ok, "a printed mark parses")
		testing.expect_value(t, got, m)
	}
}

@(test)
test_while_ends_in_any_other_state_but_not_by_exit :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({"--while", "running"})
	testing.expect(t, ok, opts.err_msg)
	for state in proto.Session_State {
		snap := proto.Snapshot{state = state, exit_code = 9}
		m := _match_snap_cond(opts, &snap, 0)
		testing.expectf(t, m.matched == (state != .Running && state != .Exit), "while running, now %v", state)
	}
	gone := proto.Snapshot{state = .Running, exited = true}
	testing.expect(t, !_match_snap_cond(opts, &gone, 0).matched, "an exited session did not just leave running")
	code, done := _check_initial(opts, &gone, 0)
	testing.expect(t, done, "an exit ends the wait")
	testing.expect_value(t, code, EXIT_EXITED)
}

// The state before the send must not end a wait for the turn after it.
@(test)
test_since_ignores_the_state_from_before_the_mark :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({"--while", "running", "--since", "3.50.0"})
	testing.expect(t, ok, opts.err_msg)

	old_idle := proto.Snapshot{state = .Idle, finish_seq = 3, gen = 50, status_gen = 40}
	testing.expect(t, !_match_snap_cond(opts, &old_idle, 3).matched, "idle from before the send")
	new_idle := proto.Snapshot{state = .Idle, finish_seq = 4, gen = 60, status_gen = 60}
	testing.expect(t, _match_snap_cond(opts, &new_idle, 3).matched, "the turn ended, even before the wait began")

	old_blocked := proto.Snapshot{state = .Blocked, finish_seq = 3, gen = 55, status_gen = 50}
	testing.expect(t, !_match_snap_cond(opts, &old_blocked, 3).matched, "the question just answered")
	new_blocked := proto.Snapshot{state = .Blocked, finish_seq = 3, gen = 60, status_gen = 51}
	testing.expect(t, _match_snap_cond(opts, &new_blocked, 3).matched, "a new question")

	prompt, ok2 := app_cli_parse_wait({"--until", "prompt", "--since", "3.50.0"})
	testing.expect(t, ok2, prompt.err_msg)
	old_prompt := proto.Snapshot{state = .Prompt, source = .Osc133, finish_seq = 3}
	testing.expect(t, !_match_snap_cond(prompt, &old_prompt, 3).matched, "prompt from before the send")
	old_prompt.finish_seq = 4
	testing.expect(t, _match_snap_cond(prompt, &old_prompt, 3).matched, "prompt after the command")
}

@(test)
test_until_finish_since_sees_a_command_that_already_ended :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({"--until", "finish", "--since", "3.50.0"})
	testing.expect(t, ok, opts.err_msg)
	snap := proto.Snapshot{state = .Prompt, source = .Osc133, finish_seq = 4, finish_status = .Error, has_finish_code = true, finish_code = 7}
	code, done := _check_initial(opts, &snap, 3)
	testing.expect(t, done, "already finished")
	testing.expect_value(t, code, 7)
}

@(test)
test_wait_json_names_state_and_finish :: proc(t: ^testing.T) {
	snap := proto.Snapshot{finish_seq = 4, finish_status = .Error, has_finish_code = true, finish_code = 7}
	cond, _, ok := app_parse_while_cond("running")
	testing.expect(t, ok)
	got := _wait_json(12, {matched = true, cond = cond}, .Prompt, &snap)
	testing.expect_value(t, got, `{"session":12,"reached":"while running","state":"prompt","exit":null,"finish":{"seq":4,"exit_code":7,"status":"error"}}`)
}

@(test)
test_until_running_and_blocked_immediate_on_initial_state :: proc(t: ^testing.T) {
	run_opts, ok1 := app_cli_parse_wait({"--until", "running"})
	testing.expect(t, ok1, run_opts.err_msg)
	run_snap := proto.Snapshot{state = .Running, source = .Osc133}
	code, done := _check_initial(run_opts, &run_snap, 0)
	testing.expect(t, done && code == 0, "stops immediately when already running")

	blk_opts, ok2 := app_cli_parse_wait({"--until", "blocked"})
	testing.expect(t, ok2, blk_opts.err_msg)
	blk_snap := proto.Snapshot{state = .Blocked, source = .Osc7501}
	bcode, bdone := _check_initial(blk_opts, &blk_snap, 0)
	testing.expect(t, bdone && bcode == 0, "stops immediately when already blocked")

	m_wait := _match_snap_cond(blk_opts, &run_snap, 0)
	testing.expect(t, !m_wait.matched, "blocked does not match while running")
}

@(test)
test_until_finish_ignores_old_seq_and_maps_exit_codes :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({"--until", "finish"})
	testing.expect(t, ok, opts.err_msg)

	// Old finish already present at wait start (seq=3) must not trigger.
	init_snap := proto.Snapshot{
		state = .Prompt, source = .Osc133,
		finish_seq = 3, finish_status = .Ok, has_finish_code = true, finish_code = 7,
	}
	ic, id := _check_initial(opts, &init_snap, init_snap.finish_seq)
	testing.expect(t, !id && ic == 0, "old finish does not trigger on start")

	// Next finish with exit code 42 -> cli_exit_code == 42.
	ev_code := proto.Finish_Event{id = 1, seq = 4, has_code = true, exit_code = 42, status = .Ok}
	m1 := _match_snap_cond(opts, &init_snap, 3, ev_code)
	testing.expect(t, m1.matched && m1.has_exit && m1.exit_code == 42 && m1.cli_exit_code == 42, "finish propagates program exit code")

	// Next finish with status Error and no code -> cli_exit_code == 1, has_exit == false.
	ev_err := proto.Finish_Event{id = 1, seq = 4, has_code = false, status = .Error}
	m2 := _match_snap_cond(opts, &init_snap, 3, ev_err)
	testing.expect(t, m2.matched && !m2.has_exit && m2.cli_exit_code == 1, "finish error without code exits 1")

	// Next finish via snapshot seq bump (status Ok, no code) -> cli_exit_code == 0.
	next_snap := proto.Snapshot{state = .Prompt, source = .Pgrp, finish_seq = 4, finish_status = .Ok}
	m3 := _match_snap_cond(opts, &next_snap, 3)
	testing.expect(t, m3.matched && !m3.has_exit && m3.cli_exit_code == 0, "finish ok without code exits 0")
}

@(test)
test_until_rejects_unknown_broken_regex_and_duration :: proc(t: ^testing.T) {
	bad := [][]string{
		{"--until"},
		{"--until", "ready"},
		{"--until", "text"},
		{"--until", "idle:"},
		{"--until", "idle:0s"},
		{"--until", "idle:-1s"},
		{"--until", "idle:abc"},
		{"--until", "idle:5"},
		{"--until", "idle:5x"},
		{"--until", "text:"},
		{"--until", "text:[unclosed"},
	}
	for args in bad {
		opts, ok := app_cli_parse_wait(args)
		testing.expect(t, !ok, "must reject invalid --until")
		testing.expect(t, len(opts.err_msg) > 0, "must set clear error message")
	}
}

@(test)
test_removed_old_flags_rejected :: proc(t: ^testing.T) {
	old := [][]string{
		{"--prompt"},
		{"--exit"},
		{"--idle"},
		{"--quiet", "1"},
		{"--tail", "--prompt"},
		{"--tail", "--new"},
	}
	for args in old {
		opts, ok := app_cli_parse_read("1", args)
		testing.expect(t, !ok, "old flag must be rejected")
		testing.expect(t, strings.has_prefix(opts.err_msg, "unknown option"), opts.err_msg)
	}
}

@(test)
test_read_until_points_to_wait :: proc(t: ^testing.T) {
	moved := [][]string{
		{"--until"},
		{"--until", "finish"},
		{"--until=idle"},
		{"--tail", "--until", "exit"},
		{"--until", "prompt", "--last"},
		{"--until", "exit", "--elements"},
	}
	for args in moved {
		opts, ok := app_cli_parse_read("1", args)
		testing.expect(t, !ok, "read --until is gone")
		testing.expect_value(t, opts.err_msg, READ_UNTIL_MOVED)
	}
}

@(test)
test_tail_with_last_or_elements_rejected :: proc(t: ^testing.T) {
	bad := [][]string{
		{"--tail", "--last"},
		{"--tail", "--elements"},
	}
	for args in bad {
		opts, ok := app_cli_parse_read("1", args)
		testing.expect(t, !ok, "rejects --tail with --last/--elements")
		testing.expect_value(
			t,
			opts.err_msg,
			"--tail follows the screen: not with --last/--elements",
		)
	}
}

@(test)
test_wait_prompt_uses_core_state_and_source_grace :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({"--until", "prompt"})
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

	opts_timeout, ok_to := app_cli_parse_wait({"--until", "prompt", "-t", "10"})
	testing.expect(t, ok_to, opts_timeout.err_msg)
	c_to, m_to := _check_missing_osc133(opts_timeout, &run_pgrp, old)
	testing.expect(t, !m_to && c_to == 0, "explicit -t timeout governs instead of grace")

	prompt_snap := proto.Snapshot{state = .Prompt, source = .Osc133, has_finish_code = true, finish_code = 0}
	cp, dp := _check_initial(opts, &prompt_snap, 0)
	testing.expect(t, dp && cp == 0, "matches immediately when core state is prompt")
}

@(test)
test_until_regex_and_idle_matching :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_wait({"--until", "text:^done [0-9]+$", "--until", "idle:1s"})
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
	opts, ok := app_cli_parse_wait({"--until", "idle"})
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
test_wait_poll_action_goes_on_only_after_a_core_timeout :: proc(t: ^testing.T) {
	testing.expect_value(t, _wait_poll_action({kind = .None}), Wait_Poll_Action.Proceed)

	idle := plat_ipc.Error{
		kind   = .Failed,
		code   = u8(proto.Fail_Code.Timeout),
		reason = "the screen did not settle in time",
	}
	testing.expect_value(t, _wait_poll_action(idle), Wait_Poll_Action.Timed_Out)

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
		testing.expect_value(t, _wait_poll_action(err), Wait_Poll_Action.Fail)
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
	testing.expect_value(t, cells[9], "opencode")
	testing.expect_value(t, cells[8], "rev")
	testing.expect_value(t, cells[CLI_COLUMNS - 1], "needs approval")
}
