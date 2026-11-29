package platform_osauth_tests

// No real Touch ID prompt and no real PAM call: only the TTY seam and the
// "no GUI, no TTY" answer are exercised here.

import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import osauth "../"

Pty :: struct { master, slave: posix.FD }

@(test)
test_no_gui_and_no_tty_is_unavailable :: proc(t: ^testing.T) {
	devnull := posix.open("/dev/null", {})
	defer posix.close(devnull)
	if !testing.expect(t, devnull >= 0, "open /dev/null") do return
	method, err := osauth.osauth_ask("why", devnull, gui_allowed = false)
	testing.expect_value(t, method, osauth.Auth_Method.None)
	testing.expect_value(t, err, osauth.Auth_Error.Unavailable)
	method, err = osauth.osauth_ask("why", -1, gui_allowed = false)
	testing.expect_value(t, method, osauth.Auth_Method.None)
	testing.expect_value(t, err, osauth.Auth_Error.Unavailable)
}

@(test)
test_password_read_has_no_echo_and_restores_termios :: proc(t: ^testing.T) {
	p, ok := _pty_pair()
	if !testing.expect(t, ok, "a pty pair") do return
	defer _pty_close(p)
	before := _set_echo(p.slave, true)
	done: [2]posix.FD
	if !testing.expect(t, posix.pipe(&done) == .OK, "a result pipe") do return
	defer posix.close(done[0])
	pid := posix.fork()
	if !testing.expect(t, pid >= 0, "fork") do return
	if pid == 0 do _read_child(p.slave, done[1])
	posix.close(done[1])
	defer _reap(pid)
	if !testing.expect(t, _wait_no_echo(p.slave), "echo was off while reading") do return
	wrote := posix.write(p.master, raw_data(transmute([]u8)string("hunter2\n")), 8)
	testing.expect_value(t, wrote, 8)
	res: Read_Result
	got := posix.read(done[0], raw_data(([^]u8)(&res)[:size_of(res)]), uint(size_of(res)))
	testing.expect_value(t, int(got), size_of(res))
	testing.expect_value(t, res.n, 7)
	testing.expect_value(t, res.problem, u8(osauth.Auth_Error.None))
	testing.expect(t, strings.contains(string(res.text[:res.n]), "hunter2"))
	now: posix.termios
	_ = posix.tcgetattr(p.slave, &now)
	testing.expect_value(t, now.c_lflag, before.c_lflag)
	testing.expect(t, _drain(p.master) == 0, "the typed password was not echoed to the master")
}

@(test)
test_signal_during_password_read_restores_termios :: proc(t: ^testing.T) {
	p, ok := _pty_pair()
	if !testing.expect(t, ok, "a pty pair") do return
	defer _pty_close(p)
	before := _set_echo(p.slave, true)
	pid := posix.fork()
	if !testing.expect(t, pid >= 0, "fork") do return
	if pid == 0 do _signal_child(p.slave)
	if !_wait_no_echo(p.slave) do return
	_ = posix.kill(pid, .SIGTERM)
	status: c.int
	waited := posix.waitpid(pid, &status, {})
	testing.expect(t, waited == pid, "waitpid after SIGTERM")
	testing.expect(t, posix.WIFSIGNALED(status), "the signal reached the reader")
	now: posix.termios
	_ = posix.tcgetattr(p.slave, &now)
	testing.expect_value(t, now.c_lflag, before.c_lflag)
	testing.expect(t, _echo_is_on(p.slave), "echo came back on the signal path")
}

Read_Result :: struct { n: i32, problem: u8, text: [64]u8 }

@(private = "file")
_read_child :: proc(fd: posix.FD, out: posix.FD) {
	res: Read_Result
	n, err := osauth.read_password(fd, res.text[:])
	res.n, res.problem = i32(n), u8(err)
	_ = posix.write(out, raw_data(([^]u8)(&res)[:size_of(res)]), uint(size_of(res)))
	posix._exit(0)
}

@(private = "file")
_signal_child :: proc(fd: posix.FD) {
	buf: [64]u8
	_, _ = osauth.read_password(fd, buf[:])
	posix._exit(0)
}

@(private = "file")
_pty_pair :: proc() -> (p: Pty, ok: bool) {
	p.master = posix.posix_openpt({.RDWR, .NOCTTY})
	if p.master < 0 do return
	if posix.grantpt(p.master) != .OK || posix.unlockpt(p.master) != .OK {
		posix.close(p.master)
		return
	}
	p.slave = posix.open(posix.ptsname(p.master), {.RDWR, .NOCTTY})
	if p.slave < 0 {
		posix.close(p.master)
	} else {
		ok = true
	}
	return
}

@(private = "file")
_pty_close :: proc(p: Pty) {
	posix.close(p.slave)
	posix.close(p.master)
}

@(private = "file")
_reap :: proc(pid: posix.pid_t) {
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
}

@(private = "file")
_set_echo :: proc(fd: posix.FD, on: bool) -> posix.termios {
	now: posix.termios
	_ = posix.tcgetattr(fd, &now)
	changed := now
	if on {
		changed.c_lflag += {.ECHO}
	} else {
		changed.c_lflag -= {.ECHO}
	}
	_ = posix.tcsetattr(fd, .TCSANOW, &changed)
	return now
}

@(private = "file")
_echo_is_on :: proc(fd: posix.FD) -> bool {
	now: posix.termios
	if posix.tcgetattr(fd, &now) != .OK do return false
	return posix.CLocal_Flag_Bits.ECHO in now.c_lflag
}

@(private = "file")
_wait_no_echo :: proc(fd: posix.FD) -> bool {
	for i := 0; i < 200; i += 1 {
		if !_echo_is_on(fd) do return true
		time.sleep(2 * time.Millisecond)
	}
	return false
}

@(private = "file")
_drain :: proc(fd: posix.FD) -> int {
	flags := posix.fcntl(fd, .GETFL)
	_ = posix.fcntl(fd, .SETFL, flags | c.int(posix.O_NONBLOCK))
	defer _ = posix.fcntl(fd, .SETFL, flags)
	buf: [256]u8
	n := posix.read(fd, raw_data(buf[:]), uint(len(buf)))
	return max(int(n), 0)
}
