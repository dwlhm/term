package term

// CLI pre-validation tests for `term session read --tail` (spec 4.4, T21–T23).

import "core:testing"
import "core:time"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

@(test)
test_T21_tail_two_conditions_error :: proc(t: ^testing.T) {
	bad := [][]string{
		{"1", "--tail", "--until", "x", "--exit"},
		{"1", "--tail", "--prompt", "--idle"},
		{"1", "--tail", "--until", "x", "--prompt"},
		{"1", "--tail", "--quiet", "1", "--exit"},
	}
	for args in bad {
		opts, ok := app_cli_parse_read(args)
		testing.expect(t, !ok, "rejects multiple conditions")
		testing.expect_value(t, opts.err_msg, "give one condition")
	}
}

@(test)
test_T22_condition_without_tail_error :: proc(t: ^testing.T) {
	bad := [][]string{
		{"1", "--until", "ready"},
		{"1", "--prompt"},
		{"1", "--exit"},
		{"1", "--idle"},
		{"1", "--quiet", "2"},
	}
	for args in bad {
		opts, ok := app_cli_parse_read(args)
		testing.expect(t, !ok, "rejects condition without --tail")
		testing.expect(
			t,
			opts.err_msg == "--until needs --tail" ||
			opts.err_msg == "--prompt needs --tail" ||
			opts.err_msg == "--exit needs --tail" ||
			opts.err_msg == "--idle needs --tail" ||
			opts.err_msg == "--quiet needs --tail",
			"requires condition needs --tail error",
		)
	}
}

@(test)
test_T23_tail_with_last_or_elements_error :: proc(t: ^testing.T) {
	bad := [][]string{
		{"1", "--tail", "--last"},
		{"1", "--tail", "--elements"},
	}
	for args in bad {
		opts, ok := app_cli_parse_read(args)
		testing.expect(t, !ok, "rejects --tail with --last/--elements")
		testing.expect_value(
			t,
			opts.err_msg,
			"--tail follows the screen: not with --last/--elements",
		)
	}
}

@(test)
test_tail_prompt_waits_past_startup_before_failing_osc133 :: proc(t: ^testing.T) {
	opts := Cli_Read_Options{id = 1, tail = true, prompt = true}
	snap := proto.Snapshot{prompt_gen = 0, prompt_state = .None}

	code, done := _check_initial(opts, &snap)
	testing.expect(t, !done && code == 0, "does not fail on frame 0 before shell init finishes")

	recent := time.now()
	c_recent, m_recent := _check_missing_osc133(opts, &snap, recent)
	testing.expect(t, !m_recent && c_recent == 0, "waits within OSC 133 startup grace")

	old := time.time_add(time.now(), -6 * time.Second)
	c_old, m_old := _check_missing_osc133(opts, &snap, old)
	testing.expect(t, m_old && c_old == 1, "fails with exit 1 after grace if OSC 133 never arrives")

	opts_timeout := Cli_Read_Options{id = 1, tail = true, prompt = true, timeout_sec = 10}
	c_to, m_to := _check_missing_osc133(opts_timeout, &snap, old)
	testing.expect(t, !m_to && c_to == 0, "explicit -t timeout governs instead of grace")

	exec_snap := proto.Snapshot{prompt_gen = 5, input_gen = 4, prompt_state = .Executing}
	c_exec, d_exec := _check_initial(opts, &exec_snap)
	testing.expect(t, !d_exec && c_exec == 0, "does not finish while OSC 133 reports Executing")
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
