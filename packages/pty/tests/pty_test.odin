package pty_tests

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

@(private = "file")
slice_eq :: proc(a, b: []string) -> bool {
	if len(a) != len(b) do return false
	for x, i in a do if x != b[i] do return false
	return true
}

// wait_exit reaps pid (up to 3 s) and returns its status.
@(private = "file")
wait_exit :: proc(pid: i32) -> (status: c.int, reaped: bool) {
	for _ in 0..<300 {
		if posix.waitpid(posix.pid_t(pid), &status, {.NOHANG}) == posix.pid_t(pid) do return status, true
		time.sleep(10 * time.Millisecond)
	}
	return
}

@(test)
test_spawn_raw_env_is_the_whole_environment_and_hangup :: proc(t: ^testing.T) {
	// Nothing of this process's environment reaches the program: env is all.
	posix.setenv("PTY_TEST_OWN", "leak", true)
	defer posix.unsetenv("PTY_TEST_OWN")
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "/usr/bin/env; /bin/sleep 30"}, cols = 80, rows = 24, env = {"A=1", "B=x=y", "END=1"}}
	master, pid, err := pty.pty_spawn_raw(cfg)
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "END=1", 3000)
	testing.expectf(t, slice_eq(env_values(out, "A"), {"1"}), "A=1: %q", out)
	testing.expectf(t, slice_eq(env_values(out, "B"), {"x=y"}), "B=x=y: %q", out)
	testing.expectf(t, len(env_values(out, "PTY_TEST_OWN")) == 0, "own environment not inherited: %q", out)
	testing.expectf(t, len(env_values(out, "TERM")) == 0, "no TERM added: %q", out)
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
test_spawn_raw_rejects_an_entry_without_a_key :: proc(t: ^testing.T) {
	for bad in ([]string{"NO_EQUALS", "=x", ""}) {
		cfg := pty.Pty_Config{shell = "/usr/bin/true", cols = 80, rows = 24, env = {"A=1", bad}}
		master, pid, err := pty.pty_spawn_raw(cfg)
		testing.expectf(t, err == .Invalid_Env && master == -1 && pid == -1, "%q: %v %d %d", bad, err, master, pid)
	}
}

@(test)
test_foreground_info_by_fd :: proc(t: ^testing.T) {
	// Absolute path: a PATH lookup may find a multicall binary (GNU coreutils in a Nix shell) named "coreutils".
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "echo ready; exec /bin/sleep 30"}, cwd = "/tmp", cols = 80, rows = 24}
	master, pid, err := pty.pty_spawn_raw(cfg)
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
test_spawn_raw_resolves_bare_name_on_envs_path :: proc(t: ^testing.T) {
	cfg := pty.Pty_Config{shell = "sh", argv = {"-c", "echo BARE_OK; sleep 30"}, cols = 80, rows = 24, env = {"PATH=/usr/bin:/bin"}}
	master, pid, err := pty.pty_spawn_raw(cfg)
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "BARE_OK", 3000)
	pty.pty_hangup(master, pid)
	testing.expectf(t, strings.contains(out, "BARE_OK"), "bare `sh` runs from PATH: %q", out)

	// The child's PATH (env) decides, and a directory named like the program
	// is skipped: /usr is searched first and has a `bin` directory.
	cfg2 := pty.Pty_Config{shell = "bin", cols = 80, rows = 24, env = {"PATH=/usr:/nowhere"}}
	master2, pid2, err2 := pty.pty_spawn_raw(cfg2)
	testing.expect_value(t, err2, pty.Pty_Error.None)
	// Reap before hanging up: the child leads the PTY's session once spawn
	// returns, so an early hangup would end it with SIGHUP instead.
	status, _ := wait_exit(pid2)
	pty.pty_hangup(master2, -1)
	testing.expect(t, posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 127, "unresolved name exits 127")
}

@(test)
test_spawn_raw_without_path_searches_the_fallback :: proc(t: ^testing.T) {
	// FALLBACK_PATH is /usr/bin:/bin, where env lives on macOS and Linux.
	cfg := pty.Pty_Config{shell = "env", cols = 80, rows = 24, env = {"ONLY_ME=1"}}
	master, pid, err := pty.pty_spawn_raw(cfg)
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "ONLY_ME", 3000)
	testing.expectf(t, strings.contains(out, "ONLY_ME=1"), "env found without PATH: %q", out)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

@(test)
test_spawn_raw_no_program_runs_envs_shell_as_login_shell :: proc(t: ^testing.T) {
	cfg := pty.Pty_Config{argv = {"-c", "echo \"ARGS=$0\""}, cols = 80, rows = 24, env = {"SHELL=/bin/sh", "PATH=/usr/bin:/bin"}}
	master, pid, err := pty.pty_spawn_raw(cfg)
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "ARGS=/bin/sh", 3000)
	testing.expectf(t, strings.contains(out, "ARGS=/bin/sh"), "SHELL from env runs: %q", out)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

@(test)
test_spawn_raw_runs_a_program_without_args_as_given :: proc(t: ^testing.T) {
	// Regression: a named program with no arguments got the login-shell "-l"
	// (`term session new -- lazygit` ran `lazygit -l`, its log tail mode).
	bare := pty.Pty_Config{shell = "/usr/bin/printenv", cols = 80, rows = 24, env = {"ONLY_ME=1"}}
	master, pid, err := pty.pty_spawn_raw(bare)
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "ONLY_ME", 3000)
	testing.expectf(t, strings.contains(out, "ONLY_ME=1"), "printenv ran with no args (a stray -l would print nothing): %q", out)
	pty.pty_hangup(master, pid)
	posix.waitpid(posix.pid_t(pid), nil, {})
}

@(test)
test_spawn_raw_passes_duplicate_keys_as_given :: proc(t: ^testing.T) {
	// Composing env (which entry wins) is the caller's: the package passes it on.
	cfg := pty.Pty_Config{shell = "/usr/bin/env", cols = 80, rows = 24, env = {"A=1", "A=2", "END=1"}}
	master, pid, err := pty.pty_spawn_raw(cfg)
	testing.expect_value(t, err, pty.Pty_Error.None)
	out := read_until(master, "END=1", 3000)
	testing.expectf(t, slice_eq(env_values(out, "A"), {"1", "2"}), "both A entries: %q", out)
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
		master, pid, err := pty.pty_spawn_raw(cfg)
		if !testing.expect_value(t, err, pty.Pty_Error.None) do return
		delivered := pty.pty_signal(master, pid, .SIGTERM)
		status, reaped := wait_exit(pid)
		if !reaped {
			pty.pty_hangup(master, pid)
			posix.waitpid(posix.pid_t(pid), nil, {})
		}
		posix.close(posix.FD(master))
		killed := reaped && posix.WIFSIGNALED(status) && posix.WTERMSIG(status) == .SIGTERM
		if !testing.expectf(t, delivered && killed, "spawn %d: SIGTERM delivered %v, program killed by it %v", i, delivered, killed) do return
	}
}
