package feature_program_tests

// term.flow without a session: asking a person, a deadline, retries, and the
// exit code a package's error picks.

import "core:strings"
import "core:testing"

@(test)
test_flow_asks_and_checks_the_answer :: proc(t: ^testing.T) {
	r := rig_run(`local flow = require "term.flow"
return term.program { name = "t", main = function(p)
  p:print(flow.ask(p, { text = "colour?", choices = { "red", "blue" } }))
  p:print(flow.ask(p, { text = "name?" }))
  p:print(pcall(flow.ask, p, { text = "more?" }))
end }`, input = "green\r\nblue\n  ann  \n")
	testing.expectf(t, r.code == 0 && strings.has_prefix(r.out, "blue\nann\nfalse\tno answer: the input ended\n") &&
		strings.count(r.err, "colour? [red/blue]") == 2 && strings.contains(r.err, `"green" is not one of: red, blue`), "%s", rig_describe(r))
}

@(test)
test_flow_within_and_retry :: proc(t: ^testing.T) {
	r := rig_run(`local flow = require "term.flow"
return term.program { name = "t", main = function(p)
  p:print(flow.within(p, 5, function(a) p:sleep(0.01); return a * 2 end, 21))
  local ok, e = pcall(flow.within, p, 0.05, function() p:sleep(30) end)
  p:print(ok, term.error_code(e), tostring(e))
  local n = 0
  p:print(flow.retry(3, function() n = n + 1; if n < 3 then error("not yet", 0) end; return "third time" end))
  ok, e = pcall(flow.retry, 2, function() error("never", 0) end)
  p:print(ok, e, n)
end }`)
	testing.expectf(t, r.code == 0 && r.out == "42\nfalse\ttimeout\tit did not end within 0.05 s\nthird time\nfalse\tnever\t3\n", "%s", rig_describe(r))
}

@(test)
test_a_coded_error_picks_the_exit_code :: proc(t: ^testing.T) {
	for c in ([?]struct {
		code: string,
		exit: int,
	}{{"timeout", 3}, {"refused", 4}, {"args", 2}, {"cancelled", 5}, {"other", 1}}) {
		r := rig_run(strings.concatenate({`return term.program { name = "t", main = function(p) error(term.error("`, c.code, `", "why")) end }`}, context.temp_allocator))
		testing.expectf(t, r.code == c.exit && strings.contains(r.err, "t: why"), "%s: %s", c.code, rig_describe(r))
	}
}
