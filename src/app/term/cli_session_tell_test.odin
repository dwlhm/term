package term

// The request verbs' arguments (no session core needed): each verb takes
// only its own flags, valued flags need a valid value, and a bad call is a
// usage error before anything is sent.

import "core:testing"

@(test)
test_request_args_take_only_their_flags :: proc(t: ^testing.T) {
	a, ok := _req_parse("tell", []string{"3", "hi", "-t", "2.5", "--parent", "7", "--async"}, {.Async, .Timeout, .Parent, .Json})
	testing.expect(t, ok && len(a.words) == 2 && a.words[1] == "hi", "words")
	testing.expect(t, a.set == {.Async, .Timeout, .Parent} && a.timeout_s == 2.5 && a.parent == 7, "flags and values")
	_, ok = _req_parse("tell", []string{"3", "hi", "--failed"}, {.Async})
	testing.expect(t, !ok, "a flag of another verb")
	for bad in ([][]string{{"-t"}, {"-t", "0"}, {"-t", "-1"}, {"-t", "x"}, {"--parent", "0"}, {"--session", "0"}, {"--session", "abc"}}) {
		_, ok = _req_parse("next", bad, {.Timeout, .Parent, .Session})
		testing.expectf(t, !ok, "%v is rejected", bad)
	}
}

@(test)
test_request_verbs_reject_bad_calls :: proc(t: ^testing.T) {
	calls := [][]string{
		{"tell"}, {"tell", "1"}, {"tell", "x", "hi"}, {"tell", "1", "hi", "extra"},
		{"result"}, {"result", "0"}, {"result", "1", "2"}, {"result", "1", "2", "--follow"},
		{"result", "1", "--cancel", "--wait"}, {"result", "1", "2", "--cancel"},
		{"next", "1", "2"}, {"next", "x"}, {"next", "--async"},
		{"answer", "1"}, {"answer", "x", "hi", "--session", "1"}, {"progress", "1", "hi", "--failed"},
	}
	for c in calls {
		handled, code := app_cli_agent(c)
		testing.expectf(t, handled && code == 1, "%v: handled %v, exit %d", c, handled, code)
	}
}
