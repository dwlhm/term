package cli

// The wrapper registers a process instance first: the child waits on a pipe
// and opens no session connection until the core answers MSG_GUEST_START.

import "base:intrinsics"
import "core:c"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import pi "../../platform/procinfo"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import auth "../../platform/osauth"
import codec "../../../packages/ipc/codec"

Guest_Auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (auth.Auth_Method, auth.Auth_Error)
Guest_Register :: proc(pid: i32, start_ns: i64, name: string, c: proto.Contract, method: u8, data: rawptr) -> (code: int, err: string)

@(private = "file")
_guest_child_pid: i32

@(private = "file")
_on_guest_signal :: proc "c" (sig: posix.Signal) {
	pid := intrinsics.atomic_load(&_guest_child_pid)
	if pid > 0 do _ = posix.kill(posix.pid_t(pid), sig)
}

@(private = "file")
_guest_install_signals :: proc() {
	act := posix.sigaction_t{sa_handler = _on_guest_signal}
	posix.sigemptyset(&act.sa_mask)
	for sig in ([]posix.Signal{.SIGINT, .SIGTERM, .SIGHUP}) do posix.sigaction(sig, &act, nil)
}

_guest_run :: proc(opts: Guest_Options, c: proto.Contract, ask: Guest_Auth, ask_data: rawptr, register: Guest_Register, data: rawptr, stdout_fd: posix.FD) -> int {
	reason := fmt.tprintf("termctl guest %s: start a guest with %s", opts.name, _guest_class_summary(c))
	method, problem := ask(reason, posix.STDIN_FILENO, ask_data)
	if problem != .None {
		fmt.eprintfln("termctl guest: Auth_Failed (%s)", _guest_auth_error_text(problem))
		return EXIT_REJECTED
	}
	argv := _guest_argv(opts.cmd)
	defer delete(argv)
	gate: [2]posix.FD
	if posix.pipe(&gate) != .OK {
		fmt.eprintln("termctl guest: cannot make the start pipe")
		return EXIT_ERROR
	}
	_guest_install_signals()
	pid := posix.fork()
	if pid < 0 {
		posix.close(gate[0]); posix.close(gate[1])
		fmt.eprintln("termctl guest: cannot fork")
		return EXIT_ERROR
	}
	if pid == 0 do _guest_child(gate, argv, stdout_fd)
	intrinsics.atomic_store(&_guest_child_pid, i32(pid))
	defer intrinsics.atomic_store(&_guest_child_pid, 0)
	return _guest_parent(pid, gate, opts, c, u8(method), register, data)
}

@(private = "file")
_guest_parent :: proc(pid: posix.pid_t, gate: [2]posix.FD, opts: Guest_Options, c: proto.Contract, method: u8, register: Guest_Register, data: rawptr) -> int {
	posix.close(gate[0])
	_, start_ns, ok := pi.proc_info(i32(pid))
	if !ok {
		posix.close(gate[1]); _guest_fail_child(pid, "cannot read the child's start time")
		return EXIT_ERROR
	}
	code, err := register(i32(pid), start_ns, opts.name, c, method, data)
	if code != EXIT_OK {
		posix.close(gate[1]); _guest_fail_child(pid, err)
		return code
	}
	ready := [1]u8{'o'}
	n := posix.write(gate[1], raw_data(ready[:]), 1)
	posix.close(gate[1])
	if n != 1 {
		_guest_fail_child(pid, "cannot release the child")
		return EXIT_ERROR
	}
	return _guest_wait(pid)
}

@(private = "file")
_guest_fail_child :: proc(pid: posix.pid_t, err: string) {
	if len(err) > 0 do fmt.eprintfln("termctl guest: %s", err)
	_ = posix.kill(pid, .SIGKILL)
	_ = _guest_wait(pid)
}

@(private = "file")
_guest_wait :: proc(pid: posix.pid_t) -> int {
	status: c.int
	for {
		if posix.waitpid(pid, &status, {}) == -1 {
			if posix.errno() == .EINTR do continue
			return EXIT_ERROR
		}
		break
	}
	if posix.WIFEXITED(status) do return int(posix.WEXITSTATUS(status))
	if posix.WIFSIGNALED(status) do return EXIT_SIGNAL_BASE + int(posix.WTERMSIG(status))
	return EXIT_ERROR
}

@(private = "file")
_guest_argv :: proc(cmd: []string) -> []cstring {
	argv := make([]cstring, len(cmd) + 1)
	for a, i in cmd do argv[i] = strings.clone_to_cstring(a)
	return argv
}

@(private = "file")
_guest_child :: proc(gate: [2]posix.FD, argv: []cstring, stdout_fd: posix.FD) -> ! {
	posix.close(gate[1])
	ready: [1]u8
	for {
		n := posix.read(gate[0], raw_data(ready[:]), 1)
		if n > 0 do break
		if n < 0 && posix.errno() == .EINTR do continue
		posix._exit(1)
	}
	posix.close(gate[0])
	if stdout_fd >= 0 {
		_ = posix.dup2(stdout_fd, posix.FD(1))
		if stdout_fd > 2 do posix.close(stdout_fd)
	}
	posix.execvp(argv[0], raw_data(argv))
	posix._exit(127)
}

// _guest_core_register sends the instance the parent really forked, with the
// start time proc_info reports for it; the core intersects it with our grant.
_guest_core_register :: proc(pid: i32, start_ns: i64, name: string, c: proto.Contract, method: u8, data: rawptr) -> (int, string) {
	conn: plat_ipc.Client
	if code := app_agent_open(&conn, true); code != EXIT_OK do return code, "cannot open the session core"
	defer plat_ipc.client_close(&conn)
	buf: [8192]u8
	w := codec.wire_writer(buf[:])
	proto.enc_guest_start(&w, {pid = u32(pid), start_ns = start_ns, name = name, contract = c, auth = method})
	_, err := plat_ipc.client_call(&conn, proto.MSG_GUEST_START, codec.wire_bytes_written(&w))
	if err.kind != .None do return _guest_error_code(err), rt.error_text(err)
	return 0, ""
}

@(private = "file")
_guest_auth_error_text :: proc(err: auth.Auth_Error) -> string {
	switch err {
	case .Cancelled: return "cancelled"
	case .Unavailable: return "unavailable"
	case .Failed: return "failed"
	case .None: return "none"
	}
	return "none"
}

@(private = "file")
_guest_error_code :: proc(err: plat_ipc.Error) -> int {
	if err.kind == .No_Server do return EXIT_USAGE
	if err.kind == .Failed {
		if err.code == u8(proto.Fail_Code.Forbidden) || err.code == u8(proto.Fail_Code.Busy) do return EXIT_REJECTED
		if err.code == u8(proto.Fail_Code.Bad_Request) do return EXIT_USAGE
	}
	return EXIT_ERROR
}
