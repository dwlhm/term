#+build darwin, linux
package pty_host_tests

// Real-OS contract suite for packages/pty against driver/host (Darwin openpty
// and Linux posix_openpt), integrated with packages/wait/driver/host.

import "core:c"
import "core:mem"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import wait "../../../../wait"
import wait_host "../../../../wait/driver/host"
import wait_posix "../../../../wait/driver/posix"
import pty "../../.."
import pty_host ".."
import pty_posix "../../posix"

@(init)
_register :: proc "contextless" () {
	wait_host.register()
}

@(private = "file")
_ensure_pty :: proc() {
	pty_host.register()
}

@(private = "file")
_now_ns :: proc() -> i64 {
	return time.tick_now()._nsec
}

// _read_until drives pty.read through wait.Poll_Set until want appears, EOF, or timeout.
@(private = "file")
_read_until :: proc(p: pty.Pty, want: string, timeout_ms: int) -> string {
	set: wait.Poll_Set
	if wait.init(&set, 4) != .None do return ""
	defer wait.destroy(&set)

	State :: struct {
		p:    pty.Pty,
		out:  ^[dynamic]u8,
		eof:  bool,
		done: bool,
	}
	out := make([dynamic]u8, context.temp_allocator)
	st := State{p = p, out = &out}
	on_ready :: proc(user: rawptr, ev: wait.Event, _: wait.Ended_Reason) {
		st := (^State)(user)
		buf: [4096]u8
		for {
			n, eof, wb := pty.read(st.p, buf[:])
			if n > 0 do append(st.out, ..buf[:n])
			if eof {
				st.eof = true
				break
			}
			if wb || n == 0 do break
		}
		if ev == .Ended do st.done = true
	}

	w, werr := wait.watch(&set, pty.wait_source(p), on_ready, &st, {.Readable})
	if werr != .None do return ""
	defer wait.unwatch(&set, w)

	deadline := _now_ns() + i64(timeout_ms) * 1_000_000
	for _now_ns() < deadline && !st.eof && !strings.contains(string(out[:]), want) {
		if st.done {
			st.done = false
			if nw, err := wait.watch(&set, pty.wait_source(p), on_ready, &st, {.Readable}); err == .None {
				w = nw
			} else {
				break
			}
		}
		wait.wait(&set, min(deadline, _now_ns() + 50_000_000))
	}
	return string(out[:])
}

@(private = "file")
_reap_within :: proc(child: ^pty.Child, bound_ms: int) -> (status: pty.Exit_Status, reaped: bool, gone: bool) {
	deadline := _now_ns() + i64(bound_ms) * 1_000_000
	for _now_ns() <= deadline {
		status, reaped, gone = pty.try_reap(child)
		if reaped || gone do return
		time.sleep(time.Millisecond)
	}
	return
}

@(private = "file")
_env_values :: proc(out, key: string) -> []string {
	vals := make([dynamic]string, context.temp_allocator)
	rest := out
	for line in strings.split_lines_iterator(&rest) {
		l := strings.trim_right(line, "\r")
		if strings.has_prefix(l, key) && len(l) > len(key) && l[len(key)] == '=' {
			append(&vals, l[len(key) + 1:])
		}
	}
	return vals[:]
}

@(private = "file")
_slice_eq :: proc(a, b: []string) -> bool {
	if len(a) != len(b) do return false
	for x, i in a do if x != b[i] do return false
	return true
}

@(private = "file")
_slice_has :: proc(list: []string, s: string) -> bool {
	for x in list do if x == s do return true
	return false
}

@(private = "file")
_cleanup :: proc(master: ^pty.Pty, child: ^pty.Child) {
	pty.hangup(master, child)
	_, _, _ = _reap_within(child, 500)
}

@(test)
test_P1_master_flags_and_child_fds :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	cfg := pty.Pty_Config{
		shell = "/bin/sh",
		argv  = {"-c", "lsof -a -p $$ -d 0-255 -F f | sed -n 's/^f//p' | tr '\\n' ' '; echo END"},
		cols  = 80,
		rows  = 24,
		env   = {"PATH=/bin:/usr/bin:/usr/sbin"},
	}
	master, child, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	defer _cleanup(&master, &child)

	fd, ok := pty_posix.pty_fd(master)
	if !testing.expect(t, ok && fd >= 0, "pty_fd") do return
	flags := posix.fcntl(fd, .GETFL)
	testing.expect(t, flags & c.int(posix.O_NONBLOCK) != 0, "master is non-blocking")
	fd_flags := posix.fcntl(fd, .GETFD)
	testing.expect(t, fd_flags & c.int(posix.FD_CLOEXEC) != 0, "master is close-on-exec")

	out := _read_until(master, "END", 3000)
	end_idx := strings.index(out, "END")
	if !testing.expectf(t, end_idx >= 0, "END not found in %q", out) do return
	fds := strings.fields(out[:end_idx], context.temp_allocator)
	defer free_all(context.temp_allocator)
	testing.expectf(t, len(fds) == 3 && _slice_has(fds, "0") && _slice_has(fds, "1") && _slice_has(fds, "2"), "child fds: %v", fds)
}

@(test)
test_P2_P3_hangup_leaves_no_child :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	for script in ([]string{"/bin/sleep 100", "trap '' HUP; while :; do /bin/sleep 1; done"}) {
		cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", script}, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
		master, child, err := pty.spawn(cfg)
		if !testing.expect_value(t, err, pty.Pty_Error.None) do return
		pid := child.pid
		time.sleep(50 * time.Millisecond)
		pty.hangup(&master, &child)
		testing.expect(t, !pty.pty_valid(master), "hangup closes and zeroes master")
		_, reaped, gone := _reap_within(&child, 50)
		testing.expectf(t, reaped || gone, "%q reapable within 50 ms of hangup", script)
		testing.expect(t, !pty.child_valid(child), "reaped child handle is zero")
		status: c.int
		r := posix.waitpid(posix.pid_t(pid), &status, {.NOHANG})
		testing.expectf(t, r == -1 && posix.errno() == .ECHILD, "%q: no child left (waitpid %d, errno %v)", script, r, posix.errno())
	}
}

@(test)
test_P4_child_sees_the_last_size :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "/bin/sleep 0.3; stty size; echo END"}, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
	master, child, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	defer _cleanup(&master, &child)
	testing.expect(t, pty.set_size(master, 100, 30, 0, 0))
	testing.expect(t, pty.set_size(master, 132, 43, 0, 0))
	out := _read_until(master, "END", 3000)
	testing.expectf(t, strings.contains(out, "43 132"), "stty size after last resize: %q", out)
}

@(test)
test_P7_missing_program_is_exec_failed :: proc(t: ^testing.T) {
	_ensure_pty()
	for prog in ([]string{"/nonexistent", "/etc/hosts", "/usr", "no-such-program-on-path"}) {
		cfg := pty.Pty_Config{shell = prog, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
		master, child, err := pty.spawn(cfg)
		testing.expectf(t, err == .Exec_Failed && !pty.pty_valid(master) && !pty.child_valid(child), "%s: %v", prog, err)
	}
}

@(test)
test_spawn_env_isolation_and_validation :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	for bad in ([]string{"NO_EQUALS", "=x", ""}) {
		cfg := pty.Pty_Config{shell = "/usr/bin/true", cols = 80, rows = 24, env = {"A=1", bad}}
		master, child, err := pty.spawn(cfg)
		testing.expectf(t, err == .Invalid_Env && !pty.pty_valid(master) && !pty.child_valid(child), "%q: %v", bad, err)
	}

	posix.setenv("PTY_HOST_TEST_OWN", "leak", true)
	defer posix.unsetenv("PTY_HOST_TEST_OWN")
	// Through cat: Nix's env quotes values containing '=' when stdout is a tty.
	cfg := pty.Pty_Config{
		shell = "/bin/sh",
		argv  = {"-c", "/usr/bin/env | /bin/cat; echo ENV_DONE"},
		cols  = 80,
		rows  = 24,
		env   = {"A=1", "B=x=y", "END=1"},
	}
	master, child, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	out := _read_until(master, "ENV_DONE", 3000)
	pty.hangup(&master, &child)
	_, _, _ = _reap_within(&child, 500)
	testing.expectf(t, _slice_eq(_env_values(out, "A"), {"1"}), "A=1: %q", out)
	testing.expectf(t, _slice_eq(_env_values(out, "B"), {"x=y"}), "B=x=y: %q", out)
	testing.expectf(t, len(_env_values(out, "PTY_HOST_TEST_OWN")) == 0, "own env not leaked: %q", out)
	testing.expectf(t, len(_env_values(out, "TERM")) == 0, "no TERM added: %q", out)

	// Direct exec of /usr/bin/env preserves duplicate keys in exact order.
	cfg_dup := pty.Pty_Config{
		shell = "/usr/bin/env",
		cols  = 80,
		rows  = 24,
		env   = {"A=1", "A=2", "END=1"},
	}
	m_dup, c_dup, err_dup := pty.spawn(cfg_dup)
	if !testing.expect_value(t, err_dup, pty.Pty_Error.None) do return
	out_dup := _read_until(m_dup, "END=1", 3000)
	pty.hangup(&m_dup, &c_dup)
	_, _, _ = _reap_within(&c_dup, 500)
	testing.expectf(t, _slice_eq(_env_values(out_dup, "A"), {"1", "2"}), "duplicate A preserved: %q", out_dup)
}

@(test)
test_spawn_path_fallback_login_and_no_stray_dash_l :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)

	// Bare name resolved on env's PATH, skipping directories.
	cfg_pos := pty.Pty_Config{shell = "sh", argv = {"-c", "echo PATH_OK"}, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
	m_pos, c_pos, err_pos := pty.spawn(cfg_pos)
	if !testing.expect_value(t, err_pos, pty.Pty_Error.None) do return
	out_pos := _read_until(m_pos, "PATH_OK", 3000)
	_cleanup(&m_pos, &c_pos)
	testing.expectf(t, strings.contains(out_pos, "PATH_OK"), "bare sh via env PATH: %q", out_pos)

	cfg_dir := pty.Pty_Config{shell = "bin", cols = 80, rows = 24, env = {"PATH=/usr:/nowhere"}}
	_, c_dir, err_dir := pty.spawn(cfg_dir)
	testing.expect(t, err_dir == .Exec_Failed && !pty.child_valid(c_dir), "directory on PATH must not exec")

	// Without PATH, searches fallback (/usr/bin:/bin).
	cfg_env := pty.Pty_Config{shell = "env", cols = 80, rows = 24, env = {"ONLY_ME=1"}}
	m1, c1, err1 := pty.spawn(cfg_env)
	if !testing.expect_value(t, err1, pty.Pty_Error.None) do return
	out1 := _read_until(m1, "ONLY_ME", 3000)
	pty.hangup(&m1, &c1)
	_, _, _ = _reap_within(&c1, 500)
	testing.expectf(t, strings.contains(out1, "ONLY_ME=1"), "env via fallback PATH: %q", out1)

	// Empty shell runs env's SHELL as a login shell.
	cfg_sh := pty.Pty_Config{argv = {"-c", "echo \"ARGS=$0\""}, cols = 80, rows = 24, env = {"SHELL=/bin/sh", "PATH=/usr/bin:/bin"}}
	m2, c2, err2 := pty.spawn(cfg_sh)
	if !testing.expect_value(t, err2, pty.Pty_Error.None) do return
	out2 := _read_until(m2, "ARGS=/bin/sh", 3000)
	pty.hangup(&m2, &c2)
	_, _, _ = _reap_within(&c2, 500)
	testing.expectf(t, strings.contains(out2, "ARGS=/bin/sh"), "SHELL from env: %q", out2)

	// Named program without args gets no stray -l.
	cfg_bare := pty.Pty_Config{shell = "/usr/bin/printenv", cols = 80, rows = 24, env = {"ONLY_ME=1"}}
	m3, c3, err3 := pty.spawn(cfg_bare)
	if !testing.expect_value(t, err3, pty.Pty_Error.None) do return
	out3 := _read_until(m3, "ONLY_ME", 3000)
	pty.hangup(&m3, &c3)
	_, _, _ = _reap_within(&c3, 500)
	testing.expectf(t, strings.contains(out3, "ONLY_ME=1"), "printenv without stray -l: %q", out3)
}

@(test)
test_write_and_read_roundtrip_via_wait_poll_set :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "read line; echo GOT:$line"}, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
	master, child, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	defer pty.hangup(&master, &child)

	input := transmute([]u8)string("ping123\n")
	n, wb, broken := pty.write(master, input)
	testing.expect(t, n == len(input) && !wb && !broken, "write input to PTY")

	out := _read_until(master, "GOT:ping123", 3000)
	testing.expectf(t, strings.contains(out, "GOT:ping123"), "echoed line: %q", out)

	st, reaped, _ := _reap_within(&child, 3000)
	testing.expect(t, reaped && st.kind == .Exited && st.code == 0 && st.raw_signal == 0, "clean exit 0 (not signaled on Linux)")
	testing.expect(t, !pty.child_valid(child), "reaped child zeroed")
	pty.close(&master)
	testing.expect(t, !pty.pty_valid(master), "close zeroes master")
}

@(test)
test_children_notify_wakes_poll_set_on_exit :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 4), wait.Error.None) do return
	defer wait.destroy(&set)

	if !testing.expect(t, pty.children_notify(wait.wake_token(&set)), "children_notify") do return
	defer pty.children_notify_stop()
	testing.expect(t, !pty.children_notify(wait.wake_token(&set)), "single owner enforced")

	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "/bin/sleep 0.05; exit 7"}, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
	master, child, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	defer pty.hangup(&master, &child)

	reaped := false
	status: pty.Exit_Status
	deadline := _now_ns() + 3_000_000_000
	for _now_ns() < deadline && !reaped {
		wait.wait(&set, deadline)
		if wait.woken(&set) {
			st, ok, _ := pty.try_reap(&child)
			if ok {
				status = st
				reaped = true
			}
		}
	}
	testing.expect(t, reaped, "children_notify woke Poll_Set for child exit")
	testing.expect_value(t, status.kind, pty.Exit_Kind.Exited)
	testing.expect_value(t, status.code, i32(7))
	testing.expect_value(t, status.raw_signal, i32(0))
	pty.close(&master)
}

@(test)
test_signal_right_after_spawn_after_close_and_never_after_reap :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 15 * time.Second)

	// 20x immediate SIGTERM after spawn reaches child cleanly.
	for i in 0 ..< 20 {
		cfg := pty.Pty_Config{shell = "/bin/sleep", argv = {"30"}, cols = 80, rows = 24}
		master, child, err := pty.spawn(cfg)
		if !testing.expect_value(t, err, pty.Pty_Error.None) do return
		delivered, supported := pty.signal(master, &child, .Term)
		st, reaped, _ := _reap_within(&child, 3000)
		if !reaped {
			pty.hangup(&master, &child)
			_, _, _ = _reap_within(&child, 500)
		} else {
			pty.close(&master)
		}
		killed := reaped && st.kind == .Signaled && st.raw_signal == i32(posix.Signal.SIGTERM) && st.code == 128 + i32(posix.Signal.SIGTERM)
		if !testing.expectf(t, delivered && supported && killed, "spawn %d: delivered=%v supported=%v st=%v", i, delivered, supported, st) do return
	}

	// Signal after master close still reaches child's process group while child is unreaped.
	cfg2 := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "trap '' HUP; exec /bin/sleep 30"}, cols = 80, rows = 24, env = {"PATH=/bin:/usr/bin"}}
	m2, c2, err2 := pty.spawn(cfg2)
	if !testing.expect_value(t, err2, pty.Pty_Error.None) do return
	time.sleep(50 * time.Millisecond)
	pty.close(&m2)
	testing.expect(t, !pty.pty_valid(m2), "master closed")
	delivered, sup := pty.signal_raw(m2, &c2, i32(posix.Signal.SIGKILL))
	testing.expect(t, delivered && sup, "signal_raw after master close reaches child group")
	st2, reaped2, _ := _reap_within(&c2, 3000)
	testing.expect(t, reaped2 && st2.kind == .Signaled && st2.raw_signal == i32(posix.Signal.SIGKILL), "killed by SIGKILL")

	// After reap, signal/signal_raw refuse without touching any pid.
	ok_after, _ := pty.signal(m2, &c2, .Kill)
	testing.expect(t, !ok_after, "signal after reap must return false")
	ok_raw_after, _ := pty.signal_raw(m2, &c2, i32(posix.Signal.SIGKILL))
	testing.expect(t, !ok_raw_after, "signal_raw after reap must return false")
}

@(test)
test_foreground_info_and_zero_alloc :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	cfg := pty.Pty_Config{shell = "/bin/sh", argv = {"-c", "echo ready; exec /bin/sleep 30"}, cwd = "/tmp", cols = 80, rows = 24}
	master, child, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	defer _cleanup(&master, &child)

	_read_until(master, "ready", 3000)
	time.sleep(100 * time.Millisecond)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	before := track.total_allocation_count
	name_buf, cwd_buf: [256]u8
	read_buf: [64]u8
	_ = pty.wait_source(master)
	_, _, _ = pty.read(master, read_buf[:])
	_, _, _ = pty.write(master, transmute([]u8)string(""))
	_, _, _ = pty.try_reap(&child)
	pgid, name, cwd := pty.foreground_info(master, name_buf[:], cwd_buf[:])
	fg := pty.foreground_pgid(master)
	resized := pty.set_size(master, 100, 40, 0, 0)
	testing.expect_value(t, track.total_allocation_count, before)
	testing.expect(t, resized, "set_size")
	testing.expect_value(t, pgid, child.pid)
	testing.expect_value(t, fg, child.pid)
	testing.expectf(t, name == "sleep", "foreground name: %q", name)
	testing.expectf(t, strings.has_suffix(cwd, "/tmp"), "foreground cwd: %q", cwd)
}

@(test)
test_contract_edge_cases_and_malformed_handles :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)

	caps := pty.capabilities()
	testing.expect(t, caps.foreground_job_info && caps.raw_posix_signals && caps.pixel_size, "unix caps")
	testing.expect(t, .Winch in caps.supported_signals, "SIGWINCH supported")

	_, _, _, _, bad_tty_ok := pty.tty_size({})
	testing.expect(t, !bad_tty_ok, "tty_size({}) must fail")

	name_buf, cwd_buf: [64]u8
	zpgid, zname, zcwd := pty.foreground_info({}, name_buf[:], cwd_buf[:])
	testing.expect(t, zpgid == 0 && zname == "" && zcwd == "", "foreground_info({})")

	_, r_nil, g_nil := pty.try_reap(nil)
	testing.expect(t, !r_nil && g_nil, "try_reap(nil)")

	// Malformed Child handles (pid=0 or pid=max(u32) casting to pid_t(-1)) must
	// never reach kill(0, ...) or kill(-1, ...) or waitpid(0/-1, ...).
	for bad_child in ([]pty.Child{{_raw = 1, pid = 0}, {_raw = 1, pid = max(u32)}}) {
		bc := bad_child
		ok1, _ := pty.signal({}, &bc, .Kill)
		ok2, _ := pty.signal_raw({}, &bc, i32(posix.Signal.SIGKILL))
		pty.hangup(nil, &bc)
		_, br, bg := pty.try_reap(&bc)
		testing.expect(t, !ok1 && !ok2 && !br && bg && !pty.child_valid(bc), "malformed Child safely rejected")
	}

	// Real spawn: test SIGWINCH, nil child signal, out-of-range raw_sig,
	// hangup(&p, nil), hangup(nil, &c), double-hangup, and double-reap.
	cfg := pty.Pty_Config{shell = "/bin/sleep", argv = {"30"}, cols = 80, rows = 24}
	m, c, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return

	winch_ok, winch_sup := pty.signal(m, &c, .Winch)
	testing.expect(t, winch_ok && winch_sup, "SIGWINCH delivered")

	nil_ok, _ := pty.signal(m, nil, .Int)
	testing.expect(t, !nil_ok, "signal with nil child refused")
	nil_raw_ok, _ := pty.signal_raw(m, nil, i32(posix.Signal.SIGINT))
	testing.expect(t, !nil_raw_ok, "signal_raw with nil child refused")

	for bad_sig in ([]i32{0, -1, 65}) {
		ok_bad, sup_bad := pty.signal_raw(m, &c, bad_sig)
		testing.expectf(t, !ok_bad && sup_bad, "out-of-range raw_sig %d refused", bad_sig)
	}

	// hangup(&m, nil) closes master without zeroing c; then hangup(nil, &c) kills c.
	pty.hangup(&m, nil)
	testing.expect(t, !pty.pty_valid(m) && pty.child_valid(c), "hangup(&m, nil) closes only master")
	pty.hangup(nil, &c)
	_, reaped, gone := _reap_within(&c, 500)
	testing.expect(t, (reaped || gone) && !pty.child_valid(c), "hangup(nil, &c) terminates child")

	// Double hangup and double reap are safe idempotent no-ops.
	pty.hangup(&m, &c)
	_, r2, g2 := pty.try_reap(&c)
	testing.expect(t, !r2 && g2, "double try_reap reports gone")
}

@(test)
test_tty_raw_and_size :: proc(t: ^testing.T) {
	_ensure_pty()
	master := posix.posix_openpt({.RDWR, .NOCTTY})
	if !testing.expect(t, master >= 0, "posix_openpt") do return
	defer posix.close(master)
	if !testing.expect(t, posix.grantpt(master) == .OK && posix.unlockpt(master) == .OK, "grant/unlock") do return
	slave := posix.open(posix.ptsname(master), {.RDWR, .NOCTTY})
	if !testing.expect(t, slave >= 0, "open slave") do return
	defer posix.close(slave)

	testing.expect(t, pty.set_size(pty_posix.fd_pty(master), 112, 34, 1120, 680), "set_size on raw master")
	slave_s := wait_posix.fd_stream(slave, owned = false)
	tty_both, tty_ok := pty.tty_from_stream(slave_s, slave_s)
	testing.expect(t, tty_ok && pty.tty_valid(tty_both), "tty_from_stream on slave pty")
	cols, rows, xp, yp, ok := pty.tty_size(tty_both)
	testing.expect(t, ok, "tty_size ok")
	testing.expect_value(t, cols, u16(112))
	testing.expect_value(t, rows, u16(34))
	testing.expect_value(t, xp, u16(1120))
	testing.expect_value(t, yp, u16(680))

	saved: pty.Tty_Saved
	orig_tio: posix.termios
	if testing.expect(t, posix.tcgetattr(slave, &orig_tio) == .OK, "tcgetattr before raw") {
		testing.expect(t, pty.tty_raw_enter(tty_both, &saved), "tty_raw_enter")
		testing.expect(t, saved.active, "saved active")
		raw_tio: posix.termios
		if testing.expect(t, posix.tcgetattr(slave, &raw_tio) == .OK, "tcgetattr in raw") {
			testing.expect(t, .ECHO not_in raw_tio.c_lflag && .ICANON not_in raw_tio.c_lflag, "raw clears ECHO and ICANON")
		}
		pty.tty_raw_exit(tty_both, &saved)
		testing.expect(t, !saved.active, "saved inactive after exit")
		restored_tio: posix.termios
		if testing.expect(t, posix.tcgetattr(slave, &restored_tio) == .OK, "tcgetattr after exit") {
			testing.expect_value(t, restored_tio.c_lflag, orig_tio.c_lflag)
		}
	}

	// Asymmetric: pipe as input + slave pty as output -> size works, raw_enter fails.
	pipe_fds: [2]posix.FD
	if testing.expect(t, posix.pipe(&pipe_fds) == .OK, "pipe") {
		defer { posix.close(pipe_fds[0]); posix.close(pipe_fds[1]) }
		pipe_s := wait_posix.fd_stream(pipe_fds[0], owned = false)
		tty_out, ok_out := pty.tty_from_stream(pipe_s, slave_s)
		testing.expect(t, ok_out, "asymmetric tty_from_stream")
		testing.expect(t, !pty.tty_raw_enter(tty_out, &saved), "raw_enter fails on pipe input")
		c2, r2, _, _, ok2 := pty.tty_size(tty_out)
		testing.expect(t, ok2 && c2 == 112 && r2 == 34, "tty_size works on tty output")
	}
}
