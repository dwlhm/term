package term

// Unit tests for `termctl read --until <condition>` parsing and tail mechanics (W2-2b).

import "core:strings"
import "core:testing"
import "core:time"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

@(test)
test_until_parse_valid_and_repeated :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({
		"1", "--until", "prompt", "--until", "exit",
		"--until", "idle:500ms", "--until=idle:2s", "--until", "idle:1m",
		"--until", "text:^done [0-9]+", "-t", "5s",
	})
	testing.expect(t, ok, opts.err_msg)
	testing.expect_value(t, opts.until_count, 6)
	testing.expect_value(t, opts.untils[0].kind, Read_Until_Kind.Prompt)
	testing.expect_value(t, opts.untils[1].kind, Read_Until_Kind.Exit)
	testing.expect_value(t, opts.untils[2].kind, Read_Until_Kind.Idle)
	testing.expect_value(t, opts.untils[2].idle_dur, 500 * time.Millisecond)
	testing.expect_value(t, opts.untils[3].idle_dur, 2 * time.Second)
	testing.expect_value(t, opts.untils[4].idle_dur, 60 * time.Second)
	testing.expect_value(t, opts.untils[5].kind, Read_Until_Kind.Text)
	testing.expect_value(t, opts.untils[5].raw, "text:^done [0-9]+")
	testing.expect_value(t, opts.timeout_sec, 5.0)
}

@(test)
test_until_rejects_w3_1_states :: proc(t: ^testing.T) {
	for state in ([]string{"running", "blocked", "finish"}) {
		opts, ok := app_cli_parse_read({"1", "--until", state})
		testing.expect(t, !ok, "rejects W3-1 state")
		testing.expect(
			t,
			strings.contains(opts.err_msg, "needs the session state (W3-1)"),
			opts.err_msg,
		)
	}
}

@(test)
test_until_rejects_unknown_broken_regex_and_duration :: proc(t: ^testing.T) {
	bad := [][]string{
		{"1", "--until"},
		{"1", "--until", "ready"},
		{"1", "--until", "idle"},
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
test_tail_prompt_waits_past_startup_before_failing_osc133 :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({"1", "--until", "prompt"})
	testing.expect(t, ok, opts.err_msg)
	snap := proto.Snapshot{prompt_gen = 0, prompt_state = .None}

	code, done := _check_initial(opts, &snap)
	testing.expect(t, !done && code == 0, "does not fail on frame 0 before shell init finishes")

	recent := time.now()
	c_recent, m_recent := _check_missing_osc133(opts, &snap, recent)
	testing.expect(t, !m_recent && c_recent == 0, "waits within OSC 133 startup grace")

	old := time.time_add(time.now(), -6 * time.Second)
	c_old, m_old := _check_missing_osc133(opts, &snap, old)
	testing.expect(t, m_old && c_old == 1, "fails with exit 1 after grace if OSC 133 never arrives")

	opts_timeout, ok_to := app_cli_parse_read({"1", "--until", "prompt", "-t", "10"})
	testing.expect(t, ok_to, opts_timeout.err_msg)
	c_to, m_to := _check_missing_osc133(opts_timeout, &snap, old)
	testing.expect(t, !m_to && c_to == 0, "explicit -t timeout governs instead of grace")

	exec_snap := proto.Snapshot{prompt_gen = 5, input_gen = 4, prompt_state = .Executing}
	c_exec, d_exec := _check_initial(opts, &exec_snap)
	testing.expect(t, !d_exec && c_exec == 0, "does not finish while OSC 133 reports Executing")
}

@(test)
test_until_regex_and_idle_matching :: proc(t: ^testing.T) {
	opts, ok := app_cli_parse_read({"1", "--until", "text:^done [0-9]+$", "--until", "idle:1s"})
	testing.expect(t, ok, opts.err_msg)

	runs := [1]proto.Snap_Run{{text = "done 42   "}}
	rows := [1]proto.Snap_Row{{runs = runs[:]}}
	snap := proto.Snapshot{screen = rows[:]}
	cond, _, has_exit, matched := _match_snap_cond(opts, &snap, include_history = false)
	testing.expect(t, matched && !has_exit, "regex matches trimmed screen line")
	testing.expect_value(t, cond.raw, "text:^done [0-9]+$")

	now := time.now()
	_, met_now := _check_idle_cond(opts, now)
	testing.expect(t, !met_now, "idle not met immediately")

	past := time.time_add(now, -2 * time.Second)
	idle_cond, met_past := _check_idle_cond(opts, past)
	testing.expect(t, met_past, "idle met after duration")
	testing.expect_value(t, idle_cond.raw, "idle:1s")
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
