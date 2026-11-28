package term

// Argument parsing and usage validation for `termctl tell` and `termctl queue`:
// each verb accepts only its specified flags, requires valid values for valued
// flags, and rejects bad options or incompatible flag combinations.

import "core:testing"
import proto "../../features/session_proto"

@(test)
test_queue_args_tell_parsing :: proc(t: ^testing.T) {
	a, ok := _queue_parse("tell", []string{"54", "build", "-t", "5s", "--urgency", "high", "--json"}, {.Json, .Urgency, .Timeout, .Done, .Cancel})
	testing.expect(t, ok && len(a.words) == 2 && a.words[0] == "54" && a.words[1] == "build", "words")
	testing.expect(t, a.set == {.Json, .Urgency, .Timeout} && a.timeout_ms == 5000 && a.urgency == .High, "values")

	d, dok := _queue_parse("tell", []string{"54#7", "--done", "ok", "passed"}, {.Done, .Cancel, .Json})
	testing.expect(t, dok && d.done_result == .Ok && len(d.words) == 2 && d.words[1] == "passed")

	c, cok := _queue_parse("tell", []string{"54#7", "--cancel"}, {.Done, .Cancel, .Json})
	testing.expect(t, cok && .Cancel in c.set)

	_, nok := _queue_parse("tell", []string{"54", "hi", "--state", "pending"}, {.Json, .Urgency, .Timeout, .Done, .Cancel})
	testing.expect(t, !nok, "queue-only flag rejected for tell")
}

@(test)
test_queue_args_subcommands_parsing :: proc(t: ^testing.T) {
	q, qok := _queue_parse("queue", []string{"54", "--state", "pending", "--urgency", "critical", "--json"}, {.Json, .State, .Urgency})
	testing.expect(t, qok && q.state == .Pending && q.urgency == .Critical && .Json in q.set)

	s, sok := _queue_parse("queue show", []string{"54#7", "--since", "2", "--json"}, {.Json, .Since})
	testing.expect(t, sok && len(s.words) == 1 && s.since_raw == "2" && .Json in s.set)

	cl, clok := _queue_parse("queue claim", []string{"54", "--max", "3", "--no-wait", "-t", "10s"}, {.Max, .No_Wait, .Timeout, .Json})
	testing.expect(t, clok && cl.max_count == 3 && .No_Wait in cl.set && cl.timeout_ms == 10000)

	w, wok := _queue_parse("queue wait", []string{"54#7", "--for", "done", "-t", "2s"}, {.For, .Timeout, .Since, .Json})
	testing.expect(t, wok && w.wait_for == .Done && w.timeout_ms == 2000)

	st, stok := _queue_parse("queue set", []string{"54", "--max-claim", "8", "--cap", "128"}, {.Max_Claim, .Cap})
	testing.expect(t, stok && st.max_claim == 8 && st.cap == 128)
}

@(test)
test_queue_args_reject_invalid_values :: proc(t: ^testing.T) {
	bad_cases := [][]string{
		{"tell", "54", "hi", "--urgency", "super"},
		{"tell", "54", "hi", "-t", "-1"},
		{"tell", "54", "hi", "-t", "abc"},
		{"tell", "54#7", "--done", "maybe"},
		{"queue", "54", "--state", "working"},
		{"queue claim", "54", "--max", "0"},
		{"queue claim", "54", "--max", "999999"},
		{"queue wait", "54#7", "--for", "finish"},
		{"queue set", "54", "--max-claim", "0"},
		{"queue set", "54", "--cap", "0"},
	}
	all_flags := Queue_Flags{.Json, .Urgency, .Timeout, .Done, .Cancel, .State, .Since, .Max, .No_Wait, .For, .Max_Claim, .Cap}
	for b in bad_cases {
		_, ok := _queue_parse(b[0], b[1:], all_flags)
		testing.expectf(t, !ok, "%v must be rejected as bad flag value", b)
	}
}

@(test)
test_queue_cli_rejects_bad_calls :: proc(t: ^testing.T) {
	bad_calls := [][]string{
		{"tell"},
		{"tell", "--done", "ok", "--cancel"},
		{"tell", "invalid_id", "--done", "ok"},
		{"queue", "show"},
		{"queue", "show", "bad_id"},
		{"queue", "claim", "bad#id#extra"},
		{"queue", "release"},
		{"queue", "release", "not_a_task"},
		{"queue", "wait"},
		{"queue", "wait", "54"},
		{"queue", "set"},
	}
	for c in bad_calls {
		code := app_cli_termctl(c)
		testing.expectf(t, code != 0, "%v: expected failure, got %d", c, code)
	}
}
