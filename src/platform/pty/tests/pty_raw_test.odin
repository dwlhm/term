package platform_pty_tests

import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import pty "../"

// read_until reads master_fd until want appears, EOF or the timeout.
@(private = "file")
read_until :: proc(fd: i32, want: string, timeout_ms: int) -> string {
	out := make([dynamic]u8, context.temp_allocator)
	buf: [4096]u8
	deadline := time.tick_now()._nsec + i64(timeout_ms) * 1_000_000
	for time.tick_now()._nsec < deadline && !strings.contains(string(out[:]), want) {
		pfd := posix.pollfd{fd = posix.FD(fd), events = {.IN}}
		if posix.poll(&pfd, 1, 50) <= 0 do continue
		n := posix.read(posix.FD(fd), &buf[0], len(buf))
		if n <= 0 && posix.errno() != .EAGAIN do break
		if n > 0 do append(&out, ..buf[:n])
	}
	return string(out[:])
}

@(test)
test_spawn_raw_env_override_and_hangup :: proc(t: ^testing.T) {
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "echo T=$TERM X=$HOLDER_X; sleep 30"}, cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg, {"TERM=dumb", "HOLDER_X=1"})
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "X=1", 3000)
	testing.expectf(t, strings.contains(out, "T=dumb X=1"), "extra_env overrides TERM: %q", out)
	flags := posix.fcntl(posix.FD(master), .GETFL)
	testing.expect(t, flags & c.int(posix.O_NONBLOCK) != 0, "master is non-blocking")

	pty.pty_hangup(master, pid)
	reaped := false
	for _ in 0..<100 {
		status: c.int
		r := posix.waitpid(posix.pid_t(pid), &status, {.NOHANG})
		if r == posix.pid_t(pid) || r < 0 {
			reaped = true
			break
		}
		time.sleep(10 * time.Millisecond)
	}
	testing.expect(t, reaped, "hung-up child exits")
}

@(test)
test_foreground_info_by_fd :: proc(t: ^testing.T) {
	// Absolute path: a PATH lookup may find a multicall binary (GNU coreutils in a Nix shell) named "coreutils".
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "echo ready; exec /bin/sleep 30"}, cwd = "/tmp", cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg, nil)
	testing.expect_value(t, err, pty.Pty_Error.None)
	defer pty.pty_hangup(master, pid)
	read_until(master, "ready", 3000)
	time.sleep(100 * time.Millisecond)
	name_buf, cwd_buf: [256]u8
	pgid, name, cwd := pty.pty_foreground_info(master, name_buf[:], cwd_buf[:])
	testing.expect_value(t, pgid, pid)
	testing.expectf(t, name == "sleep", "foreground name: %q", name)
	testing.expectf(t, strings.has_suffix(cwd, "/tmp"), "foreground cwd: %q", cwd)
	testing.expect(t, pty.pty_set_size(master, 100, 40, 0, 0), "TIOCSWINSZ by fd")
}

@(test)
test_spawn_raw_resolves_bare_name_on_path :: proc(t: ^testing.T) {
	cfg := pty.Pty_Config{shell = "sh", argv = {"-c", "echo BARE_OK; sleep 30"}, cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg, nil)
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "BARE_OK", 3000)
	pty.pty_hangup(master, pid)
	testing.expectf(t, strings.contains(out, "BARE_OK"), "bare `sh` runs from PATH: %q", out)

	// The child's PATH (extra_env) decides, and a directory named like the
	// program is skipped: /usr is searched first and has a `bin` directory.
	cfg2 := pty.Pty_Config{shell = "bin", cols = 80, rows = 24}
	master2, pid2, err2 := pty.pty_spawn_raw(cfg2, {"PATH=/usr:/nowhere"})
	testing.expect_value(t, err2, pty.Pty_Error.None)
	// Reap before hanging up: the child leads the PTY's session once spawn
	// returns, so an early hangup would end it with SIGHUP instead.
	status: c.int
	for _ in 0..<300 {
		if posix.waitpid(posix.pid_t(pid2), &status, {.NOHANG}) == posix.pid_t(pid2) do break
		time.sleep(10 * time.Millisecond)
	}
	pty.pty_hangup(master2, -1)
	testing.expect(t, posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 127, "unresolved name exits 127")
}

@(test)
test_spawn_raw_runs_a_program_without_args_as_given :: proc(t: ^testing.T) {
	// Regression: a named program with no arguments got the login-shell "-l"
	// (`term session new -- lazygit` ran `lazygit -l`, its log tail mode).
	bare := pty.Pty_Config{shell = "/usr/bin/printenv", cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(bare, {"ONLY_ME=1"})
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "ONLY_ME", 3000)
	testing.expectf(t, strings.contains(out, "ONLY_ME=1"), "printenv ran with no args (a stray -l would print nothing): %q", out)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

@(test)
test_agent_session_markers_are_not_inherited :: proc(t: ^testing.T) {
	for entry in ([]string{
		"CLAUDECODE=1", "CLAUDE_CODE_SESSION_ID=abc", "CLAUDE_CODE_CHILD_SESSION=1",
		"CLAUDE_CODE_MESSAGING_TOKEN=secret", "CODEX_THREAD_ID=t", "CODEX_SANDBOX=seatbelt",
		"CODEX_SANDBOX_NETWORK_DISABLED=1",
	}) {
		testing.expectf(t, pty._is_agent_session_env(entry), "%s is an agent session marker", entry)
	}
	for entry in ([]string{
		"CLAUDE_CODE_MAX_OUTPUT_TOKENS=8000", "CLAUDECODEX=1", "CODEX_HOME=/x", "HOME=/u", "CLAUDE_CODE_SESSION_ID",
	}) {
		testing.expectf(t, !pty._is_agent_session_env(entry), "%s passes", entry)
	}
}

// env_values: every value of key in env-style output (one K=V per line).
@(private = "file")
env_values :: proc(out, key: string) -> []string {
	vals := make([dynamic]string, context.temp_allocator)
	rest := out
	for line in strings.split_lines_iterator(&rest) {
		l := strings.trim_right(line, "\r")
		if strings.has_prefix(l, key) && len(l) > len(key) && l[len(key)] == '=' do append(&vals, l[len(key) + 1:])
	}
	return vals[:]
}

@(test)
test_spawn_raw_last_extra_env_entry_wins :: proc(t: ^testing.T) {
	// The holder appends TERM_SESSION_ID after the client's -e entries: a
	// client's own TERM_SESSION_ID must not survive as a second entry.
	cfg := pty.Pty_Config{shell = "/usr/bin/env", cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg, {"TERM_SESSION_ID=client", "A=1", "A=2", "TERM_SESSION_ID=7", "END=1"})
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "END=1", 3000)
	testing.expectf(t, slice_eq(env_values(out, "TERM_SESSION_ID"), {"7"}), "one TERM_SESSION_ID, the last: %q", out)
	testing.expectf(t, slice_eq(env_values(out, "A"), {"2"}), "one A, the last: %q", out)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

@(test)
test_spawn_raw_drops_the_holders_agent_markers :: proc(t: ^testing.T) {
	// A holder started from an agent's shell has its markers; the child must not.
	posix.setenv("CLAUDE_CODE_CHILD_SESSION", "1", true)
	posix.setenv("CLAUDE_CODE_MAX_OUTPUT_TOKENS", "8000", true)
	defer posix.unsetenv("CLAUDE_CODE_CHILD_SESSION")
	defer posix.unsetenv("CLAUDE_CODE_MAX_OUTPUT_TOKENS")
	cfg := pty.Pty_Config{shell = "/usr/bin/env", cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg, {"END=1"})
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "END=1", 3000)
	testing.expectf(t, len(env_values(out, "CLAUDE_CODE_CHILD_SESSION")) == 0, "agent marker dropped: %q", out)
	testing.expectf(t, slice_eq(env_values(out, "CLAUDE_CODE_MAX_OUTPUT_TOKENS"), {"8000"}), "agent setting kept: %q", out)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

@(private = "file")
slice_eq :: proc(a, b: []string) -> bool {
	if len(a) != len(b) do return false
	for x, i in a do if x != b[i] do return false
	return true
}

@(test)
test_spawn_raw_clean_env_keeps_only_the_allowlist :: proc(t: ^testing.T) {
	posix.setenv("SECRET_TOKEN_FOR_TEST", "x", true)
	posix.setenv("TERM_SESSION_DIR", "/tmp/term-test-dir", true)
	posix.setenv("LC_CTYPE", "UTF-8", true)
	defer posix.unsetenv("SECRET_TOKEN_FOR_TEST")
	defer posix.unsetenv("TERM_SESSION_DIR")
	defer posix.unsetenv("LC_CTYPE")
	cfg := pty.Pty_Config{shell = "/usr/bin/env", cols = 80, rows = 24, clean_env = true}
	master, pid, err := pty.pty_spawn_raw(cfg, {"MINE=1", "END=1"})
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "END=1", 3000)
	testing.expectf(t, len(env_values(out, "SECRET_TOKEN_FOR_TEST")) == 0, "token dropped: %q", out)
	testing.expectf(t, slice_eq(env_values(out, "TERM_SESSION_DIR"), {"/tmp/term-test-dir"}), "Term's own dir kept: %q", out)
	testing.expectf(t, slice_eq(env_values(out, "LC_CTYPE"), {"UTF-8"}), "locale kept: %q", out)
	testing.expectf(t, slice_eq(env_values(out, "MINE"), {"1"}), "-e entries still win: %q", out)
	testing.expectf(t, slice_eq(env_values(out, "TERM_PROGRAM"), {"term"}), "Term's identity set: %q", out)
	testing.expectf(t, len(env_values(out, "HOME")) == 1, "HOME kept: %q", out)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

@(test)
test_spawn_raw_does_not_claim_to_be_kitty :: proc(t: ^testing.T) {
	// KITTY_WINDOW_ID tells programs they run in kitty, and some then drive
	// `kitty @` remote control, which Term lacks. Graphics support is found by
	// a Kitty graphics query (a=q), which Term answers.
	cfg := pty.Pty_Config{shell = "/usr/bin/env", cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg, {"END=1"})
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "END=1", 3000)
	kitty := env_values(out, "KITTY_WINDOW_ID")
	testing.expectf(t, len(kitty) == 0, "no KITTY_WINDOW_ID, got %v", kitty)
	prog := env_values(out, "TERM_PROGRAM")
	testing.expectf(t, slice_eq(prog, {"term"}), "Term names itself, got %v", prog)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

// A signal sent as soon as pty_spawn_raw returns reaches the program: the
// child already leads its own session on the PTY with default dispositions,
// so kill(-pid) cannot miss it and no inherited handler can take it.
@(test)
test_signal_right_after_spawn_reaches_the_program :: proc(t: ^testing.T) {
	for i in 0 ..< 20 {
		cfg := pty.Pty_Config{shell = "/bin/sleep", argv = {"30"}, cols = 80, rows = 24}
		master, pid, err := pty.pty_spawn_raw(cfg, nil)
		if !testing.expect_value(t, err, pty.Pty_Error.None) do return
		delivered := pty.pty_signal(master, pid, .SIGTERM)
		status: c.int
		reaped := false
		for _ in 0 ..< 300 {
			if posix.waitpid(posix.pid_t(pid), &status, {.NOHANG}) == posix.pid_t(pid) {
				reaped = true
				break
			}
			time.sleep(10 * time.Millisecond)
		}
		if !reaped {
			pty.pty_hangup(master, pid)
			posix.waitpid(posix.pid_t(pid), nil, {})
		}
		posix.close(posix.FD(master))
		killed := reaped && posix.WIFSIGNALED(status) && posix.WTERMSIG(status) == .SIGTERM
		if !testing.expectf(t, delivered && killed, "spawn %d: SIGTERM delivered %v, program killed by it %v", i, delivered, killed) do return
	}
}

@(test)
test_spawn_raw_sets_terms_identity :: proc(t: ^testing.T) {
	// Terminal Baseline 2026 (Core 79, Modern 57/58): a spawned program finds
	// TERM, COLORTERM and TERM_PROGRAM set by Term, whatever the holder
	// inherited. TERM=xterm-256color names a terminfo entry every system ships;
	// COLORTERM=truecolor is the de-facto signal for SGR 38;2 / 48;2.
	keys := [3]cstring{"TERM", "COLORTERM", "TERM_PROGRAM"}
	saved: [3]cstring
	for k, i in keys {
		if v := posix.getenv(k); v != nil do saved[i] = strings.clone_to_cstring(string(v), context.temp_allocator)
		posix.setenv(k, "foreign", true)
	}
	defer for k, i in keys {
		if saved[i] != nil do posix.setenv(k, saved[i], true)
		else do posix.unsetenv(k)
	}
	cfg := pty.Pty_Config{shell = "/usr/bin/env", cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg, {"END=1"})
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "END=1", 3000)
	testing.expectf(t, slice_eq(env_values(out, "TERM"), {"xterm-256color"}), "TERM: %v", env_values(out, "TERM"))
	testing.expectf(t, slice_eq(env_values(out, "COLORTERM"), {"truecolor"}), "COLORTERM: %v", env_values(out, "COLORTERM"))
	testing.expectf(t, slice_eq(env_values(out, "TERM_PROGRAM"), {"term"}), "TERM_PROGRAM: %v", env_values(out, "TERM_PROGRAM"))
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}
