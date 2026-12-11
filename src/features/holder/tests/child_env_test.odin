package feature_holder_tests

// P5 (Term core Spec v0, tab pty; the policy lives in the holder): a child's
// environment is a pure function of the environment it would inherit, the
// request and the clean flag. A table of cases, no process: the holder's own
// environment never leaks in, the same inputs give the same output.

import "core:slice"
import "core:sys/posix"
import "core:testing"
import holder ".."

@(private = "file")
Env_Case :: struct {
	name:    string,
	own:     []string,
	request: []string,
	clean:   bool,
	has:     []string, // entries the result holds
	lacks:   []string, // keys it does not hold
}

@(test)
test_P5_child_env_is_a_pure_function :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	posix.setenv("P5_PROCESS_ONLY", "leak", true) // in this process, in no case's own
	defer posix.unsetenv("P5_PROCESS_ONLY")
	cases := []Env_Case{
		{name = "own passes", own = {"HOME=/h", "EDITOR=vi"}, has = {"HOME=/h", "EDITOR=vi", "TERM=xterm-256color"}, lacks = {"P5_PROCESS_ONLY"}},
		{name = "agent markers dropped", own = {"CLAUDECODE=1", "CODEX_THREAD_ID=x", "HOME=/h"}, has = {"HOME=/h"}, lacks = {"CLAUDECODE", "CODEX_THREAD_ID"}},
		{name = "clean keeps the allowlist", own = {"HOME=/h", "SECRET=s", "LC_ALL=C"}, clean = true, has = {"HOME=/h", "LC_ALL=C"}, lacks = {"SECRET"}},
		{name = "request wins, later entry wins", own = {"A=own"}, request = {"A=1", "A=2", "=nokey"}, has = {"A=2"}, lacks = {""}},
		{name = "request overrides TERM", own = {"TERM=dumb"}, request = {"TERM=vt100"}, has = {"TERM=vt100"}},
	}
	for c in cases {
		got := holder.child_env(c.own, c.request, c.clean)
		again := holder.child_env(c.own, c.request, c.clean)
		testing.expectf(t, slice.equal(got, again), "%s: the same inputs gave %v then %v", c.name, got, again)
		for want in c.has do testing.expectf(t, slice.contains(got, want), "%s: %q missing from %v", c.name, want, got)
		for key in c.lacks {
			for e in got do testing.expectf(t, !(len(e) > len(key) && e[:len(key)] == key && e[len(key)] == '='), "%s: %q present in %v", c.name, key, got)
		}
		seen := map[string]bool{}
		defer delete(seen)
		for e in got {
			k := e[:max(0, index_eq(e))]
			testing.expectf(t, !seen[k], "%s: key %q twice in %v", c.name, k, got)
			seen[k] = true
		}
	}
}

@(private = "file")
index_eq :: proc(e: string) -> int {
	for i in 0 ..< len(e) do if e[i] == '=' do return i
	return len(e)
}
