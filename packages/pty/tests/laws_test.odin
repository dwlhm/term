package pty_tests

// The PTY laws (Term core Spec v0, tab pty) with real children:
// P1 the master is non-blocking and close-on-exec, the child gets fds 0-2
// only; P2 after pty_hangup and a reap the child is gone (ECHILD); P3 a
// child that ignores SIGHUP is gone within HANGUP_BOUND_MS all the same;
// P4 the child reads the size pty_set_size set last.

import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import pty "../"

// HANGUP_BOUND_MS: how long a hung-up child may take to be reapable.
@(private = "file")
HANGUP_BOUND_MS :: 50

@(private = "file")
_spawn :: proc(t: ^testing.T, script: string) -> (master, pid: i32, ok: bool) {
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", script}, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin:/usr/sbin"}} // lsof is in /usr/sbin on macOS
	err: pty.Pty_Error
	master, pid, err = pty.pty_spawn_raw(cfg)
	return master, pid, testing.expect_value(t, err, pty.Pty_Error.None)
}

// _reap waits up to bound_ms for pid to be reaped (either here, or already
// reaped by pty_hangup's own non-blocking waitpid -> -1 / ECHILD).
@(private = "file")
_reap :: proc(pid: i32, bound_ms: int) -> bool {
	deadline := time.tick_now()._nsec + i64(bound_ms) * 1_000_000
	for time.tick_now()._nsec <= deadline {
		status: c.int
		r := posix.waitpid(posix.pid_t(pid), &status, {.NOHANG})
		if r == posix.pid_t(pid) || (r == -1 && posix.errno() == .ECHILD) do return true
		time.sleep(time.Millisecond)
	}
	return false
}

@(test)
test_P1_master_flags_and_child_fds :: proc(t: ^testing.T) {
	// lsof lists the shell's own descriptors (it opens none in the shell).
	master, pid, ok := _spawn(t, "lsof -a -p $$ -d 0-255 -F f | sed -n 's/^f//p' | tr '\\n' ' '; echo END")
	if !ok do return
	defer pty.pty_hangup(master, pid)
	flags := posix.fcntl(posix.FD(master), .GETFL)
	testing.expect(t, flags & c.int(posix.O_NONBLOCK) != 0, "master is non-blocking")
	fd_flags := posix.fcntl(posix.FD(master), .GETFD)
	testing.expect(t, fd_flags & c.int(posix.FD_CLOEXEC) != 0, "master is close-on-exec")
	out := read_until(master, "END", 3000)
	fds := strings.fields(out[:strings.index(out, "END")], context.temp_allocator)
	defer free_all(context.temp_allocator)
	testing.expectf(t, len(fds) == 3 && slice_has(fds, "0") && slice_has(fds, "1") && slice_has(fds, "2"), "child fds: %v", fds)
}

@(test)
test_P2_P3_hangup_leaves_no_child :: proc(t: ^testing.T) {
	for script in ([]string{"/bin/sleep 100", "trap '' HUP; while :; do /bin/sleep 1; done"}) {
		master, pid, ok := _spawn(t, script)
		if !ok do return
		time.sleep(50 * time.Millisecond) // the trap is set
		pty.pty_hangup(master, pid)
		testing.expectf(t, _reap(pid, HANGUP_BOUND_MS), "%q is reapable within %d ms of the hangup", script, HANGUP_BOUND_MS)
		status: c.int
		r := posix.waitpid(posix.pid_t(pid), &status, {.NOHANG})
		testing.expectf(t, r == -1 && posix.errno() == .ECHILD, "%q: no child left (waitpid %d, errno %v)", script, r, posix.errno())
	}
}

@(test)
test_P4_child_sees_the_last_size :: proc(t: ^testing.T) {
	master, pid, ok := _spawn(t, "/bin/sleep 0.3; stty size; echo END")
	if !ok do return
	defer pty.pty_hangup(master, pid)
	testing.expect(t, pty.pty_set_size(master, 100, 30, 0, 0))
	testing.expect(t, pty.pty_set_size(master, 132, 43, 0, 0))
	out := read_until(master, "END", 3000)
	testing.expectf(t, strings.contains(out, "43 132"), "stty size after the last resize: %q", out)
}

@(private = "file")
slice_has :: proc(list: []string, s: string) -> bool {
	for x in list do if x == s do return true
	return false
}

// P7: a program that is not there, or not executable, is Exec_Failed and
// makes no child; not a session that dies at once.
@(test)
test_P7_a_missing_program_is_exec_failed :: proc(t: ^testing.T) {
	for prog in ([]string{"/nonexistent", "/etc/hosts", "/usr", "no-such-program-on-path"}) {
		cfg := pty.Pty_Config{shell = prog, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
		master, pid, err := pty.pty_spawn_raw(cfg)
		testing.expectf(t, err == .Exec_Failed && master == -1 && pid == -1, "%s: %v (master %d, pid %d)", prog, err, master, pid)
	}
}
