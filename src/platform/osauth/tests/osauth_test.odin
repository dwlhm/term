package platform_osauth_tests

// No real Touch ID prompt and no real PAM call: the TTY seam, the PAM
// conversation callback and the "no GUI, no TTY" answer are exercised here.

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
	shown: [256]u8
	seen := _read_until(p.master, shown[:], PROMPT)
	testing.expect(t, strings.contains(seen, PROMPT), "the prompt was shown before the read")
	wrote := posix.write(p.master, raw_data(transmute([]u8)string("hunter2\n")), 8)
	testing.expect_value(t, wrote, 8)
	// Drain the closing newline: TCSAFLUSH in the reader waits for it.
	after: [256]u8
	rest := _read_until(p.master, after[:], "\n")
	res: Read_Result
	got := posix.read(done[0], raw_data(([^]u8)(&res)[:size_of(res)]), uint(size_of(res)))
	testing.expect_value(t, int(got), size_of(res))
	testing.expect_value(t, res.n, 7)
	testing.expect_value(t, res.problem, u8(osauth.Auth_Error.None))
	testing.expect(t, strings.contains(string(res.text[:res.n]), "hunter2"))
	now: posix.termios
	_ = posix.tcgetattr(p.slave, &now)
	testing.expect_value(t, now.c_lflag, before.c_lflag)
	testing.expect(t, !strings.contains(rest, "hunter2"), "the typed password was not echoed to the master")
	testing.expect(t, strings.contains(rest, "\n"), "the line was ended after Enter")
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
	// Drain the prompt: TCSAFLUSH in the signal handler waits for it.
	shown: [256]u8
	testing.expect(t, strings.contains(_read_until(p.master, shown[:], PROMPT), PROMPT), "the prompt was shown")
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

// Linux-PAM and OpenPAM both pass a pointer to an array of message pointers:
// `conv->conv (1, &pmsg, &pam_resp, ...)` (linux-pam v1.5.3
// libpam/pam_vprompt.c:83) for `const struct pam_message **msg`
// (_pam_types.h:287).
@(test)
test_pam_conv_answers_echo_off_prompt_from_pointer_array :: proc(t: ^testing.T) {
	password := transmute([]u8)string("hunter2")
	ask := osauth.Pam_Message{msg_style = 1, msg = "Password: "} // PAM_PROMPT_ECHO_OFF
	resp := _call_pam_conv(&ask, &password)
	if !testing.expect(t, resp != nil, "a response array") do return
	defer osauth.free(resp)
	if !testing.expect(t, resp[0].resp != nil, "the password answers the echo-off prompt") do return
	defer osauth.free(rawptr(resp[0].resp))
	testing.expect_value(t, string(resp[0].resp), "hunter2")

	info := osauth.Pam_Message{msg_style = 4, msg = "info"} // PAM_TEXT_INFO
	quiet := _call_pam_conv(&info, &password)
	if !testing.expect(t, quiet != nil, "a response array") do return
	defer osauth.free(quiet)
	testing.expect(t, quiet[0].resp == nil, "no password for a text message")
}

// Calls the callback through the C shape PAM uses, not its Odin signature.
@(private = "file")
_call_pam_conv :: proc(msg: ^osauth.Pam_Message, password: ^[]u8) -> [^]osauth.Pam_Response {
	C_Conv :: #type proc "c" (count: c.int, messages: rawptr, responses: ^[^]osauth.Pam_Response, data: rawptr) -> c.int
	conv := cast(C_Conv)rawptr(osauth._pam_conv)
	pmsg := msg
	resp: [^]osauth.Pam_Response
	if conv(1, rawptr(&pmsg), &resp, rawptr(password)) != 0 do return nil
	return resp
}

PROMPT :: "termctl test: password for someone: "

Read_Result :: struct { n: i32, problem: u8, text: [64]u8 }

@(private = "file")
_read_child :: proc(fd: posix.FD, out: posix.FD) {
	res: Read_Result
	n, err := osauth.read_password(fd, PROMPT, res.text[:])
	res.n, res.problem = i32(n), u8(err)
	_ = posix.write(out, raw_data(([^]u8)(&res)[:size_of(res)]), uint(size_of(res)))
	posix._exit(0)
}

@(private = "file")
_signal_child :: proc(fd: posix.FD) {
	buf: [64]u8
	_, _ = osauth.read_password(fd, PROMPT, buf[:])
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
_drain :: proc(fd: posix.FD, buf: []u8) -> int {
	flags := posix.fcntl(fd, .GETFL)
	_ = posix.fcntl(fd, .SETFL, flags | c.int(posix.O_NONBLOCK))
	defer _ = posix.fcntl(fd, .SETFL, flags)
	n := posix.read(fd, raw_data(buf), uint(len(buf)))
	return max(int(n), 0)
}

// _read_until collects what fd shows until it holds want or ~400 ms pass.
@(private = "file")
_read_until :: proc(fd: posix.FD, buf: []u8, want: string) -> string {
	n := 0
	for i := 0; i < 200 && n < len(buf); i += 1 {
		n += _drain(fd, buf[n:])
		if strings.contains(string(buf[:n]), want) do break
		time.sleep(2 * time.Millisecond)
	}
	return string(buf[:n])
}
