package platform_osauth

// Proof of presence for a local owner, asked in the process that wants the
// right: Touch ID in a graphical session, otherwise the account password on
// the caller's TTY. The core records the claim but never verifies it: a
// same-uid local process can still bypass this (kompas-v3.txt:259).

import "base:intrinsics"
import "core:c"
import "core:mem"
import "core:strings"
import "core:sys/posix"

foreign import libc "system:c"
foreign import libpam "system:pam"

Auth_Method :: enum u8 { None, Touch_Id, Password }
Auth_Error :: enum u8 { None, Cancelled, Unavailable, Failed }

PASSWORD_MAX :: 128

osauth_ask :: proc(reason: string, tty: posix.FD, gui_allowed := true) -> (Auth_Method, Auth_Error) {
	if gui_allowed && _gui_session() {
		method, err := _ask_touchid(reason)
		if err != .Unavailable do return method, err
	}
	if tty < 0 || bool(posix.isatty(tty)) == false do return .None, .Unavailable
	return _ask_password(reason, tty)
}

// read_password writes prompt to tty, then reads one line with echo off and
// always restores the mode it found, including on a terminating signal. The
// prompt is what tells the user that the silence is a password read. It is
// also the seam the tests use: no PAM call happens here.
read_password :: proc(tty: posix.FD, prompt: string, buf: []u8) -> (n: int, err: Auth_Error) {
	if len(buf) == 0 do return 0, .Unavailable
	saved: posix.termios
	if posix.tcgetattr(tty, &saved) != .OK do return 0, .Unavailable
	quiet := saved
	quiet.c_lflag -= {.ECHO, .ECHONL}
	if posix.tcsetattr(tty, .TCSANOW, &quiet) != .OK do return 0, .Unavailable
	_guard_enter(tty, saved)
	defer _guard_leave(tty, saved)
	if !_write_all(tty, prompt) do return 0, .Unavailable
	// ECHONL is off: end the line the user's Enter did not.
	defer _ = _write_all(tty, "\n")
	for n < len(buf) {
		got := posix.read(tty, raw_data(buf[n:n + 1]), 1)
		if got > 0 {
			if buf[n] == '\n' || buf[n] == '\r' do break
			n += 1
			continue
		}
		if got < 0 && posix.errno() == .EINTR do continue
		return n, .Cancelled
	}
	return n, .None
}

_ask_password :: proc(reason: string, tty: posix.FD) -> (Auth_Method, Auth_Error) {
	user := _pam_user()
	if len(user) == 0 do return .None, .Failed
	buf: [PASSWORD_MAX]u8
	prompt := strings.concatenate({reason, ": password for ", user, ": "}, context.temp_allocator)
	n, err := read_password(tty, prompt, buf[:])
	if err != .None do return .None, err
	defer mem.zero(raw_data(buf[:n]), n)
	return _pam_authenticate(user, buf[:n])
}

@(private = "file")
_write_all :: proc(fd: posix.FD, text: string) -> bool {
	rest := transmute([]u8)text
	for len(rest) > 0 {
		got := posix.write(fd, raw_data(rest), uint(len(rest)))
		if got < 0 && posix.errno() == .EINTR do continue
		if got <= 0 do return false
		rest = rest[got:]
	}
	return true
}

// The termios guard is process-wide: only one password prompt runs at a time.
_guard_fd:   posix.FD
_guard_saved: posix.termios
_guard_old:  [3]posix.sigaction_t
_guard_active: i32
_GUARD_SIGNALS := [3]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}

_guard_enter :: proc(fd: posix.FD, saved: posix.termios) {
	_guard_fd, _guard_saved = fd, saved
	for sig, i in _GUARD_SIGNALS {
		act := posix.sigaction_t{sa_handler = _on_read_signal}
		posix.sigemptyset(&act.sa_mask)
		_ = posix.sigaction(sig, &act, &_guard_old[i])
	}
	intrinsics.atomic_store(&_guard_active, 1)
}

_guard_leave :: proc(fd: posix.FD, saved: posix.termios) {
	intrinsics.atomic_store(&_guard_active, 0)
	local := saved
	_ = posix.tcsetattr(fd, .TCSAFLUSH, &local)
	for sig, i in _GUARD_SIGNALS do _ = posix.sigaction(sig, &_guard_old[i], nil)
}

_on_read_signal :: proc "c" (sig: posix.Signal) {
	if intrinsics.atomic_load(&_guard_active) == 1 {
		_ = posix.tcsetattr(_guard_fd, .TCSAFLUSH, &_guard_saved)
		intrinsics.atomic_store(&_guard_active, 0)
	}
	act := posix.sigaction_t{sa_handler = auto_cast posix.SIG_DFL}
	posix.sigemptyset(&act.sa_mask)
	_ = posix.sigaction(sig, &act, nil)
	_ = posix.kill(posix.getpid(), sig)
}

Pam_Message :: struct { msg_style: c.int, msg: cstring }
Pam_Response :: struct { resp: cstring, resp_retcode: c.int }
// `messages` points to an array of message pointers, as Linux-PAM and OpenPAM
// pass it: `const struct pam_message **msg` (linux-pam v1.5.3
// libpam/include/security/_pam_types.h:287; macOS security/pam_types.h:64).
Pam_Conv_Fn :: #type proc "c" (count: c.int, messages: [^]^Pam_Message, responses: ^[^]Pam_Response, data: rawptr) -> c.int
Pam_Conv :: struct { conv: Pam_Conv_Fn, appdata_ptr: rawptr }

@(default_calling_convention = "c")
foreign libpam {
	pam_start :: proc(service: cstring, user: cstring, conv: ^Pam_Conv, handle: ^rawptr) -> c.int ---
	pam_authenticate :: proc(handle: rawptr, flags: c.int) -> c.int ---
	pam_end :: proc(handle: rawptr, status: c.int) -> c.int ---
}

@(default_calling_convention = "c")
foreign libc {
	malloc :: proc(size: uint) -> rawptr ---
	free :: proc(ptr: rawptr) ---
}

_pam_authenticate :: proc(user: string, password: []u8) -> (Auth_Method, Auth_Error) {
	service := strings.clone_to_cstring(_AUTH_SERVICE, context.temp_allocator)
	who := strings.clone_to_cstring(user, context.temp_allocator)
	pw := password
	conv := Pam_Conv{conv = _pam_conv, appdata_ptr = rawptr(&pw)}
	handle: rawptr
	if pam_start(service, who, &conv, &handle) != 0 do return .None, .Failed
	status := pam_authenticate(handle, 0)
	_ = pam_end(handle, status)
	if status != 0 do return .None, .Failed
	return .Password, .None
}

_pam_conv :: proc "c" (count: c.int, messages: [^]^Pam_Message, responses: ^[^]Pam_Response, data: rawptr) -> c.int {
	if count <= 0 || count > 16 || responses == nil || data == nil do return 6
	pw := cast(^[]u8)data
	out := ([^]Pam_Response)(malloc(uint(count) * size_of(Pam_Response)))
	if out == nil do return 6
	responses^ = out
	for i in 0..<int(count) {
		out[i] = {}
		style := 0
		if messages != nil && messages[i] != nil do style = int(messages[i].msg_style)
		if style != 1 do continue // only PAM_PROMPT_ECHO_OFF gets the password
		copy := ([^]u8)(malloc(uint(len(pw^) + 1)))
		if copy == nil do return 6
		mem.copy(raw_data(copy[:len(pw^)]), raw_data(pw^), len(pw^))
		copy[len(pw^)] = 0
		out[i].resp = cast(cstring)copy
	}
	return 0
}
