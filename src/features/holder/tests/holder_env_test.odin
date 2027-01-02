package feature_holder_tests

import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
@(test)
test_clean_env_request_is_honoured_and_not_passed_on :: proc(t: ^testing.T) {
	posix.setenv("HOLDER_TEST_SECRET", "x", true)
	defer posix.unsetenv("HOLDER_TEST_SECRET")
	f := fixture_start()
	c := client_connect(f.path)
	script := `printf "%s|%s|%s" "${TERM_SESSION_ENV-none}" "${HOLDER_TEST_SECRET-none}" "${MINE-none}"`
	client_spawn(c, 1, {"/bin/sh", "-c", script}, env = {rt.SESSION_ENV_CLEAN, "MINE=1"})
	i := client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	testing.expect(t, i >= 0, "EXITED")
	if i >= 0 do testing.expect_value(t, client_output(c, 1, i), "none|none|1")
	// Without the request the holder's own environment still passes.
	client_spawn(c, 2, {"/bin/sh", "-c", script}, env = {"MINE=2"})
	j := client_wait_kind(c, proto.MSG_EXITED, 2, 3000)
	testing.expect(t, j >= 0, "EXITED 2")
	if j >= 0 do testing.expect_value(t, client_output(c, 2, j), "none|x|2")
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
}

// _spawned_env starts a session with the request's entries and returns the
// environment its program got, one K=V per line. Where there is a /proc it is
// read from there: coreutils 9.12 env and printenv quote values when they write to a
// terminal, and a shell in between would hide repeated keys.
@(private = "file")
_spawned_env :: proc(t: ^testing.T, request: []string) -> string {
	f := fixture_start()
	c := client_connect(f.path)
	argv := []string{"/usr/bin/env"}
	if os.exists("/proc/self/environ") do argv = {"/bin/cat", "/proc/self/environ"}
	client_spawn(c, 1, argv, env = request)
	i := client_wait_kind(c, proto.MSG_EXITED, 1, 3000)
	testing.expect(t, i >= 0, "EXITED")
	out := client_output(c, 1, i) if i >= 0 else ""
	out, _ = strings.replace_all(out, "\x00", "\n", context.temp_allocator)
	client_close(c)
	testing.expect_value(t, fixture_stop(f), 0)
	return out
}

// _env_values: every value of key in env-style output (one K=V per line).
@(private = "file")
_env_values :: proc(out, key: string) -> []string {
	vals := make([dynamic]string, context.temp_allocator)
	rest := out
	for line in strings.split_lines_iterator(&rest) {
		l := strings.trim_right(line, "\r")
		if strings.has_prefix(l, key) && len(l) > len(key) && l[len(key)] == '=' do append(&vals, l[len(key) + 1:])
	}
	return vals[:]
}

@(private = "file")
_slice_eq :: proc(a, b: []string) -> bool {
	if len(a) != len(b) do return false
	for x, i in a do if x != b[i] do return false
	return true
}

@(test)
test_agent_session_markers_are_not_inherited :: proc(t: ^testing.T) {
	// A holder started from an agent's shell has its markers; the program must
	// not. The agents' own settings and look-alike names still pass.
	markers := []cstring{
		"CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION",
		"CLAUDE_CODE_MESSAGING_TOKEN", "CODEX_THREAD_ID", "CODEX_SANDBOX",
		"CODEX_SANDBOX_NETWORK_DISABLED", "AI_AGENT", "OPENCODE",
	}
	settings := []cstring{"CLAUDE_CODE_MAX_OUTPUT_TOKENS", "CLAUDECODEX", "CODEX_HOME"}
	for k in markers do posix.setenv(k, "1", true)
	for k in settings do posix.setenv(k, "kept", true)
	defer for k in markers do posix.unsetenv(k)
	defer for k in settings do posix.unsetenv(k)
	out := _spawned_env(t, nil)
	for k in markers {
		got := _env_values(out, string(k))
		testing.expectf(t, len(got) == 0, "%s is an agent session marker, got %v", k, got)
	}
	for k in settings {
		got := _env_values(out, string(k))
		testing.expectf(t, _slice_eq(got, {"kept"}), "%s passes, got %v", k, got)
	}
}

@(test)
test_program_gets_terms_identity_not_another_terminals :: proc(t: ^testing.T) {
	// Terminal Baseline 2026 (Core 79, Modern 57/58): a spawned program finds
	// TERM, COLORTERM and TERM_PROGRAM set by Term, whatever the holder
	// inherited. TERM=xterm-256color names a terminfo entry every system ships;
	// COLORTERM=truecolor is the de-facto signal for SGR 38;2 / 48;2.
	// KITTY_WINDOW_ID tells programs they run in kitty, and some then drive
	// `kitty @` remote control, which Term lacks.
	keys := [?]cstring{"TERM", "COLORTERM", "TERM_PROGRAM", "KITTY_WINDOW_ID", "GHOSTTY_RESOURCES_DIR"}
	saved: [len(keys)]cstring
	for k, i in keys {
		if v := posix.getenv(k); v != nil do saved[i] = strings.clone_to_cstring(string(v), context.temp_allocator)
		posix.setenv(k, "foreign", true)
	}
	defer for k, i in keys {
		if saved[i] != nil do posix.setenv(k, saved[i], true)
		else do posix.unsetenv(k)
	}
	out := _spawned_env(t, nil)
	testing.expectf(t, _slice_eq(_env_values(out, "TERM"), {"xterm-256color"}), "TERM: %v", _env_values(out, "TERM"))
	testing.expectf(t, _slice_eq(_env_values(out, "COLORTERM"), {"truecolor"}), "COLORTERM: %v", _env_values(out, "COLORTERM"))
	testing.expectf(t, _slice_eq(_env_values(out, "TERM_PROGRAM"), {"term"}), "TERM_PROGRAM: %v", _env_values(out, "TERM_PROGRAM"))
	testing.expectf(t, len(_env_values(out, "KITTY_WINDOW_ID")) == 0, "KITTY_WINDOW_ID: %v", _env_values(out, "KITTY_WINDOW_ID"))
	testing.expectf(t, len(_env_values(out, "GHOSTTY_RESOURCES_DIR")) == 0, "GHOSTTY_RESOURCES_DIR: %v", _env_values(out, "GHOSTTY_RESOURCES_DIR"))
}

@(test)
test_request_entries_win_and_the_last_one_counts :: proc(t: ^testing.T) {
	// The holder appends TERM_SESSION_ID after the request's entries: a
	// client's own TERM_SESSION_ID must not survive as a second entry. An
	// entry without a key is not passed on.
	out := _spawned_env(t, {"TERM_SESSION_ID=client", "A=1", "A=2", "TERM=dumb", "NO_EQUALS", "=x"})
	testing.expectf(t, _slice_eq(_env_values(out, "TERM_SESSION_ID"), {"1"}), "one TERM_SESSION_ID, the holder's: %q", out)
	testing.expectf(t, _slice_eq(_env_values(out, "A"), {"2"}), "one A, the last: %q", out)
	testing.expectf(t, _slice_eq(_env_values(out, "TERM"), {"dumb"}), "the request's TERM wins over Term's: %q", out)
	testing.expectf(t, !strings.contains(out, "NO_EQUALS") && !strings.contains(out, "\n=x"), "keyless entries dropped: %q", out)
}

@(test)
test_clean_env_keeps_only_the_allowlist :: proc(t: ^testing.T) {
	posix.setenv("SECRET_TOKEN_FOR_TEST", "x", true)
	posix.setenv("TERM_SESSION_DIR", "/tmp/term-test-dir", true)
	posix.setenv("LC_CTYPE", "UTF-8", true)
	defer posix.unsetenv("SECRET_TOKEN_FOR_TEST")
	defer posix.unsetenv("TERM_SESSION_DIR")
	defer posix.unsetenv("LC_CTYPE")
	out := _spawned_env(t, {rt.SESSION_ENV_CLEAN, "MINE=1"})
	testing.expectf(t, len(_env_values(out, "SECRET_TOKEN_FOR_TEST")) == 0, "token dropped: %q", out)
	testing.expectf(t, _slice_eq(_env_values(out, "TERM_SESSION_DIR"), {"/tmp/term-test-dir"}), "Term's own dir kept: %q", out)
	testing.expectf(t, _slice_eq(_env_values(out, "LC_CTYPE"), {"UTF-8"}), "locale kept: %q", out)
	testing.expectf(t, _slice_eq(_env_values(out, "MINE"), {"1"}), "request entries still win: %q", out)
	testing.expectf(t, _slice_eq(_env_values(out, "TERM_PROGRAM"), {"term"}), "Term's identity set: %q", out)
	testing.expectf(t, len(_env_values(out, "HOME")) == 1, "HOME kept: %q", out)
}

@(test)
test_agent_env_set_and_overrides_outer_host :: proc(t: ^testing.T) {
	want := "term; session=1; guide: termctl docs agent"
	saved: cstring
	if v := posix.getenv("AGENT_ENV"); v != nil do saved = strings.clone_to_cstring(string(v), context.temp_allocator)
	posix.setenv("AGENT_ENV", "outer; session=99; guide: outer docs", true)
	defer {
		if saved != nil do posix.setenv("AGENT_ENV", saved, true)
		else do posix.unsetenv("AGENT_ENV")
	}

	out := _spawned_env(t, {"AGENT_ENV=caller; session=7; guide: caller"})
	testing.expectf(t, _slice_eq(_env_values(out, rt.AGENT_ENV), {want}), "innermost Term overrides outer and caller AGENT_ENV: %q", _env_values(out, rt.AGENT_ENV))

	clean_out := _spawned_env(t, {rt.SESSION_ENV_CLEAN})
	testing.expectf(t, _slice_eq(_env_values(clean_out, rt.AGENT_ENV), {want}), "clean env still sets AGENT_ENV: %q", _env_values(clean_out, rt.AGENT_ENV))
}
