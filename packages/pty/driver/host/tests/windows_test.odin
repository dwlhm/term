#+build windows
package pty_host_tests

// Real-OS contract suite for packages/pty on Windows (ConPTY + Job Object +
// Console TTY), integrated with packages/wait/driver/host. Covers platform-contracts.md
// § 4 and § 13 Tests 1 & 2 (pre-26100 windows-2022 and 26100+ windows-2025).

import "core:mem"
import "core:strings"
import windows "core:sys/windows"
import "core:testing"
import "core:time"
import wait "../../../../wait"
import wait_host "../../../../wait/driver/host"
import pty "../../.."
import pty_host ".."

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

@(private = "file")
_ms_since :: proc(t0: time.Tick) -> f64 {
	return f64(time.tick_since(t0)) / f64(time.Millisecond)
}

@(private = "file")
_BASE_ENV := [?]string{
	`SystemRoot=C:\Windows`,
	`COMSPEC=C:\Windows\System32\cmd.exe`,
	`PATH=C:\Windows\System32;C:\Windows`,
}

@(private = "file")
_base_env :: proc() -> []string {
	return _BASE_ENV[:]
}

// _read_until drives pty.read through wait.Poll_Set until want appears, EOF, or timeout.
@(private = "file")
_read_until :: proc(p: pty.Pty, want: string, timeout_ms: int) -> (out_str: string, got_eof: bool) {
	set: wait.Poll_Set
	if wait.init(&set, 4) != .None do return "", false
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
	if werr != .None do return "", false
	defer wait.unwatch(&set, w)

	deadline := _now_ns() + i64(timeout_ms) * 1_000_000
	for _now_ns() < deadline && !st.eof {
		if len(want) > 0 && strings.contains(string(out[:]), want) do break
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
	return string(out[:]), st.eof
}

@(private = "file")
_reap_within :: proc(child: ^pty.Child, bound_ms: int) -> (status: pty.Exit_Status, reaped: bool, gone: bool) {
	deadline := _now_ns() + i64(bound_ms) * 1_000_000
	for _now_ns() <= deadline {
		status, reaped, gone = pty.try_reap(child)
		if reaped || gone do return
		time.sleep(2 * time.Millisecond)
	}
	return
}

@(private = "file")
_cleanup :: proc(master: ^pty.Pty, child: ^pty.Child) {
	pty.hangup(master, child)
	_, _, _ = _reap_within(child, 1000)
}

@(test)
test_windows_pty_invalid_env_and_missing_program :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 10 * time.Second)
	for bad in ([]string{"NO_EQUALS", "=x", ""}) {
		cfg := pty.Pty_Config{shell = `C:\Windows\System32\cmd.exe`, cols = 80, rows = 24, env = {"A=1", bad}}
		m, c, err := pty.spawn(cfg)
		testing.expectf(t, err == .Invalid_Env && !pty.pty_valid(m) && !pty.child_valid(c), "%q: %v", bad, err)
	}
	for prog in ([]string{`C:\nonexistent-term-prog.exe`, `C:\Windows`, "no-such-program-on-path"}) {
		cfg := pty.Pty_Config{shell = prog, cols = 80, rows = 24, env = _base_env()}
		m, c, err := pty.spawn(cfg)
		testing.expectf(t, err == .Exec_Failed && !pty.pty_valid(m) && !pty.child_valid(c), "%s: %v", prog, err)
	}
}

@(test)
test_windows_pty_spawn_read_write_resize_and_env_isolation :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 20 * time.Second)

	// Env isolation: parent env var must not leak into child.
	k_own := [?]u16{'P', 'T', 'Y', '_', 'H', 'O', 'S', 'T', '_', 'T', 'E', 'S', 'T', '_', 'O', 'W', 'N', 0}
	v_own := [?]u16{'l', 'e', 'a', 'k', 0}
	_ = windows.SetEnvironmentVariableW(cstring16(&k_own[0]), cstring16(&v_own[0]))
	defer _ = windows.SetEnvironmentVariableW(cstring16(&k_own[0]), nil)

	cfg := pty.Pty_Config{
		shell = "cmd.exe",
		argv  = {"/c", "set && echo ENV_DONE"},
		cols  = 80,
		rows  = 24,
		env   = {
			`SystemRoot=C:\Windows`,
			`PATH=C:\Windows\System32;C:\Windows`,
			"A=1",
			"B=x=y",
		},
	}
	m, c, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	out, _ := _read_until(m, "ENV_DONE", 5000)
	_cleanup(&m, &c)
	testing.expectf(t, strings.contains(out, "A=1"), "A=1 in %q", out)
	testing.expectf(t, strings.contains(out, "B=x=y"), "B=x=y in %q", out)
	testing.expectf(t, !strings.contains(out, "PTY_HOST_TEST_OWN"), "own env must not leak: %q", out)

	// Write/read roundtrip + resize + zero-alloc steady state.
	cfg2 := pty.Pty_Config{
		shell = "cmd.exe",
		argv  = {"/v:on", "/c", "set /p line= && echo GOT:!line!"},
		cols  = 80,
		rows  = 24,
		env   = _base_env(),
	}
	m2, c2, err2 := pty.spawn(cfg2)
	if !testing.expect_value(t, err2, pty.Pty_Error.None) do return
	defer _cleanup(&m2, &c2)

	testing.expect(t, pty.set_size(m2, 120, 40, 0, 0), "ResizePseudoConsole")

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	prev_alloc := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	before := track.total_allocation_count
	rbuf: [64]u8
	_ = pty.wait_source(m2)
	_, _, _ = pty.read(m2, rbuf[:])
	_, _, _ = pty.write(m2, transmute([]u8)string(""))
	_, _, _ = pty.try_reap(&c2)
	_ = pty.set_size(m2, 100, 30, 0, 0)
	testing.expect_value(t, track.total_allocation_count, before)
	context.allocator = prev_alloc

	input := transmute([]u8)string("ping123\r\n")
	wn, wwb, wbroken := pty.write(m2, input)
	testing.expect(t, wn == len(input) && !wwb && !wbroken, "write to ConPTY")
	out2, _ := _read_until(m2, "GOT:ping123", 5000)
	testing.expectf(t, strings.contains(out2, "GOT:ping123"), "roundtrip output: %q", out2)
}

@(test)
test_windows_pty_exit_code_32bit_and_children_notify :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 15 * time.Second)
	set: wait.Poll_Set
	if !testing.expect_value(t, wait.init(&set, 4), wait.Error.None) do return
	defer wait.destroy(&set)

	if !testing.expect(t, pty.children_notify(wait.wake_token(&set)), "children_notify") do return
	defer pty.children_notify_stop()
	testing.expect(t, !pty.children_notify(wait.wake_token(&set)), "single owner enforced")

	cfg := pty.Pty_Config{
		shell = "cmd.exe",
		argv  = {"/c", "exit /b 300"},
		cols  = 80,
		rows  = 24,
		env   = _base_env(),
	}
	m, c, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	defer pty.close(&m)

	reaped := false
	woken_hit := false
	status: pty.Exit_Status
	deadline := _now_ns() + 5_000_000_000
	for _now_ns() < deadline && !reaped {
		wait.wait(&set, deadline)
		if wait.woken(&set) do woken_hit = true
		if st, ok, _ := pty.try_reap(&c); ok {
			status = st
			reaped = true
		}
	}
	testing.expect(t, reaped && woken_hit, "children_notify woke Poll_Set for child exit")
	testing.expect_value(t, status.kind, pty.Exit_Kind.Exited)
	testing.expect_value(t, status.code, i32(300))
	testing.expect_value(t, status.raw_signal, i32(0))
	testing.expect(t, !pty.child_valid(c), "reaped child zeroed")
}

@(test)
test_windows_pty_hangup_kills_process_tree_via_job_object :: proc(t: ^testing.T) {
	_ensure_pty()
	testing.set_fail_timeout(t, 15 * time.Second)

	cfg := pty.Pty_Config{
		shell = "cmd.exe",
		argv  = {"/c", "ping -n 60 127.0.0.1 >nul"},
		cols  = 80,
		rows  = 24,
		env   = _base_env(),
	}
	m, c, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	time.sleep(150 * time.Millisecond)

	pty.hangup(&m, &c)
	testing.expect(t, !pty.pty_valid(m), "hangup closes and zeroes master")
	_, reaped, gone := _reap_within(&c, 1500)
	testing.expect(t, reaped || gone, "Job Object hangup kills child tree promptly")
	testing.expect(t, !pty.child_valid(c), "child zeroed after reap")

	ok_after, _ := pty.signal(m, &c, .Kill)
	testing.expect(t, !ok_after, "signal after reap must return false")
}

@(test)
test_windows_pty_close_with_unread_full_output_no_hang :: proc(t: ^testing.T) {
	// platform-contracts.md § 13 Test 1: close() must finish in < 2 s on both
	// windows-2022 (pre-26100) and windows-2025 (26100+) even when the output
	// pipe is completely full/unread and input was also written.
	_ensure_pty()
	testing.set_fail_timeout(t, 15 * time.Second)

	cfg := pty.Pty_Config{
		shell = "cmd.exe",
		argv  = {"/c", "for /l %i in (1,1,4000) do @echo 0123456789abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz"},
		cols  = 80,
		rows  = 24,
		env   = _base_env(),
	}
	m, c, err := pty.spawn(cfg)
	if !testing.expect_value(t, err, pty.Pty_Error.None) do return
	defer {
		pty.hangup(nil, &c)
		_, _, _ = _reap_within(&c, 1500)
	}

	// Write input while leaving output completely unread so both pipes have traffic.
	in_noise: [4096]u8
	for &b in in_noise do b = 'x'
	_, _, _ = pty.write(m, in_noise[:])
	time.sleep(250 * time.Millisecond)

	t0 := time.tick_now()
	pty.close(&m)
	took_ms := _ms_since(t0)
	testing.expectf(t, took_ms < 2000.0, "pty.close with unread full output took %.1f ms (limit 2000 ms)", took_ms)
	testing.expect(t, !pty.pty_valid(m), "master zeroed after close")
}

@(test)
test_windows_pty_close_preserves_child_exit_and_normal_exit_drains_last_output :: proc(t: ^testing.T) {
	// platform-contracts.md § 13 Test 2:
	// (a) Child exit code remains readable after master is closed.
	// (b) When child exits normally, draining master until EOF receives the
	//     final output without losing trailing bytes and without calling close() first.
	_ensure_pty()
	testing.set_fail_timeout(t, 20 * time.Second)

	// Part (a): wait until child has exited/emitted marker, close master first,
	// then reap child and verify exact exit code still readable after master close.
	cfg_a := pty.Pty_Config{
		shell = "cmd.exe",
		argv  = {"/c", "echo ABOUT_TO_EXIT && exit /b 42"},
		cols  = 80,
		rows  = 24,
		env   = _base_env(),
	}
	ma, ca, erra := pty.spawn(cfg_a)
	if !testing.expect_value(t, erra, pty.Pty_Error.None) do return
	_, _ = _read_until(ma, "", 5000) // drain to EOF so ClosePseudoConsole does not kill cmd.exe mid-startup
	pty.close(&ma)
	testing.expect(t, !pty.pty_valid(ma), "master closed")
	st_a, reaped_a, _ := _reap_within(&ca, 3000)
	testing.expectf(t, reaped_a && st_a.kind == .Exited && st_a.code == 42, "child exit after master close: reaped=%v st=%v", reaped_a, st_a)

	// Part (b): normal exit drains final output to EOF without losing trailing marker.
	cfg_b := pty.Pty_Config{
		shell = "cmd.exe",
		argv  = {"/c", "echo FIRST_LINE && echo FINAL_TAIL_MARKER_98765"},
		cols  = 80,
		rows  = 24,
		env   = _base_env(),
	}
	mb, cb, errb := pty.spawn(cfg_b)
	if !testing.expect_value(t, errb, pty.Pty_Error.None) do return
	defer _cleanup(&mb, &cb)

	out_b, got_eof := _read_until(mb, "", 5000)
	testing.expectf(t, got_eof, "normal exit must reach EOF on master (out=%q)", out_b)
	testing.expectf(t, strings.contains(out_b, "FINAL_TAIL_MARKER_98765"), "final output preserved: %q", out_b)

	st_b, reaped_b, _ := _reap_within(&cb, 3000)
	testing.expect(t, reaped_b && st_b.kind == .Exited && st_b.code == 0, "clean exit 0")
	pty.close(&mb)
}

@(test)
test_windows_pty_caps_malformed_handles_and_tty :: proc(t: ^testing.T) {
	_ensure_pty()
	caps := pty.capabilities()
	testing.expect(t, !caps.foreground_job_info && !caps.raw_posix_signals && !caps.pixel_size, "windows caps")
	testing.expect(t, .Kill in caps.supported_signals && .Int in caps.supported_signals, "supported signals")
	testing.expect(t, .Winch not_in caps.supported_signals, "Winch unsupported on Windows")

	for bad_child in ([]pty.Child{{_raw = 1, pid = 0}, {_raw = 1, pid = max(u32)}}) {
		bc := bad_child
		ok1, _ := pty.signal({}, &bc, .Kill)
		ok2, sup2 := pty.signal_raw({}, &bc, 9)
		pty.hangup(nil, &bc)
		_, br, bg := pty.try_reap(&bc)
		testing.expect(t, !ok1 && !ok2 && !sup2 && !br && bg && !pty.child_valid(bc), "malformed Child safely rejected")
	}

	_, _, _, _, ok_size := pty.tty_size({})
	testing.expect(t, !ok_size, "tty_size({}) must fail")

	// Non-console pipe handle must not enter raw mode.
	rh, wh: windows.HANDLE
	if testing.expect(t, bool(windows.CreatePipe(&rh, &wh, nil, 0)), "CreatePipe") {
		defer { windows.CloseHandle(rh); windows.CloseHandle(wh) }
		fake_tty := pty.Tty{_in = uintptr(rh), _out = uintptr(wh)}
		saved: pty.Tty_Saved
		testing.expect(t, !pty.tty_raw_enter(fake_tty, &saved), "tty_raw_enter fails on pipe")
		testing.expect(t, !saved.active, "saved remains inactive")
		_, _, _, _, sz_ok := pty.tty_size(fake_tty)
		testing.expect(t, !sz_ok, "tty_size fails on pipe")
	}
}
