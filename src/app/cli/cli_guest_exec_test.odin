package cli

import "core:c"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import proto "../../../packages/session_wire"
import auth "../../platform/osauth"

Guest_Capture :: struct {
	pid, start_ns: i32,
	name:         string,
	output_fd:    posix.FD,
	called:       bool,
	calls:        int,
	claim:        u8,
	early_bytes:  int,
}

Auth_Capture :: struct {
	method: auth.Auth_Method,
	problem: auth.Auth_Error,
	calls:  int,
	reason: string,
	tty:    posix.FD,
}

_fake_guest_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (auth.Auth_Method, auth.Auth_Error) {
	cap := cast(^Auth_Capture)data
	cap.calls += 1
	cap.reason, cap.tty = reason, tty
	return cap.method, cap.problem
}

// The callback is the core: it records the instance and gives the child a
// chance to exec if the gate is broken, then reads the pipe for proof.
@(private = "file")
_capture_guest_register :: proc(pid: i32, start_ns: i64, name: string, c: proto.Contract, claim: u8, data: rawptr) -> (int, string) {
	cap := cast(^Guest_Capture)data
	cap.pid, cap.start_ns, cap.name, cap.called = pid, i32(start_ns), name, true
	cap.calls += 1
	cap.claim = claim
	time.sleep(20 * time.Millisecond)
	buf: [64]u8
	n := posix.read(cap.output_fd, raw_data(buf[:]), uint(len(buf)))
	if n > 0 do cap.early_bytes = int(n)
	return 0, ""
}

@(private = "file")
_guest_exec_capture :: proc(cmd: []string) -> (code: int, cap: Guest_Capture, output: string) {
	granted := Auth_Capture{method = .Touch_Id}
	return _guest_exec_with_auth(cmd, _fake_guest_auth, &granted)
}

@(private = "file")
_guest_exec_with_auth :: proc(cmd: []string, ask: Guest_Auth, ask_data: rawptr) -> (code: int, cap: Guest_Capture, output: string) {
	out: [2]posix.FD
	if posix.pipe(&out) != .OK do return -1, cap, ""
	defer posix.close(out[0])
	flags := posix.fcntl(out[0], .GETFL)
	_ = posix.fcntl(out[0], .SETFL, flags | c.int(posix.O_NONBLOCK))
	cap.output_fd = out[0]
	opts := app_cli_guest_parse(concat_guest_args(cmd))
	code = _guest_run(opts.opts, proto.Contract{}, ask, ask_data, _capture_guest_register, &cap, out[1])
	posix.close(out[1])
	buf: [256]u8
	if n := posix.read(out[0], raw_data(buf[:]), uint(len(buf))); n > 0 do output = strings.clone(string(buf[:n]), context.temp_allocator)
	return
}

@(private = "file")
concat_guest_args :: proc(cmd: []string) -> []string {
	args: [dynamic]string
	append(&args, "--as", "tester", "--")
	for a in cmd do append(&args, a)
	return args[:]
}

@(test)
test_guest_registers_the_pid_it_execs :: proc(t: ^testing.T) {
	code, cap, output := _guest_exec_capture({"sh", "-c", "echo $$"})
	if !testing.expect_value(t, code, 0) do return
	testing.expect(t, cap.called, "the core saw the registration")
	testing.expectf(t, cap.early_bytes == 0, "the child printed %d bytes before START was answered", cap.early_bytes)
	printed, ok := strconv.parse_int(strings.trim_space(output), 10)
	testing.expectf(t, ok && printed == int(cap.pid), "pid %d registered, %q printed", cap.pid, output)
	testing.expect(t, cap.start_ns != 0, "the core saw a real start time")
	testing.expect_value(t, cap.name, "tester")
}

@(test)
test_guest_passes_the_child_exit_code :: proc(t: ^testing.T) {
	code, cap, _ := _guest_exec_capture({"sh", "-c", "exit 7"})
	testing.expect_value(t, code, 7)
	testing.expect(t, cap.called && cap.early_bytes == 0)
}

@(test)
test_guest_turns_a_child_signal_into_128_plus_n :: proc(t: ^testing.T) {
	code, cap, _ := _guest_exec_capture({"sh", "-c", "kill -TERM $$"})
	testing.expectf(t, code == 143, "expected 128+SIGTERM, got %d", code)
	testing.expect(t, cap.called && cap.early_bytes == 0)
}

@(test)
test_guest_auth_failure_exits_five_before_the_fork :: proc(t: ^testing.T) {
	base := os.get_env("TMPDIR", context.temp_allocator)
	if len(base) == 0 do base = "/tmp"
	marker := fmt.tprintf("%s/guest-no-auth-%d", base, os.get_pid())
	defer os.remove(marker)
	denied := Auth_Capture{problem = .Failed}
	code, cap, output := _guest_exec_with_auth({"sh", "-c", fmt.tprintf("touch %s", marker)}, _fake_guest_auth, &denied)
	testing.expectf(t, code == 5, "auth failure should exit 5, got %d", code)
	testing.expect_value(t, denied.calls, 1)
	testing.expect_value(t, cap.calls, 0)
	testing.expect(t, !os.exists(marker), "the program was never forked or run")
	testing.expect_value(t, output, "")
	testing.expect(t, strings.contains(denied.reason, "termctl guest tester: start a guest with"))
}

@(test)
test_guest_touch_id_claim_reaches_start :: proc(t: ^testing.T) {
	granted := Auth_Capture{method = .Touch_Id}
	code, cap, _ := _guest_exec_with_auth({"sh", "-c", "exit 0"}, _fake_guest_auth, &granted)
	testing.expectf(t, code == 0, "an allowed guest runs, got %d", code)
	testing.expect_value(t, cap.calls, 1)
	testing.expect_value(t, cap.claim, proto.AUTH_TOUCH_ID)
}
