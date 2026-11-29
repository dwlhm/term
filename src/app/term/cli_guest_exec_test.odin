package term

import "core:c"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import proto "../../features/session_proto"

Guest_Capture :: struct {
	pid, start_ns: i32,
	name:         string,
	output_fd:    posix.FD,
	called:       bool,
	early_bytes:  int,
}

// The callback is the core: it records the instance and gives the child a
// chance to exec if the gate is broken, then reads the pipe for proof.
@(private = "file")
_capture_guest_register :: proc(pid: i32, start_ns: i64, name: string, c: proto.Contract, data: rawptr) -> (int, string) {
	cap := cast(^Guest_Capture)data
	cap.pid, cap.start_ns, cap.name, cap.called = pid, i32(start_ns), name, true
	time.sleep(20 * time.Millisecond)
	buf: [64]u8
	n := posix.read(cap.output_fd, raw_data(buf[:]), uint(len(buf)))
	if n > 0 do cap.early_bytes = int(n)
	return 0, ""
}

@(private = "file")
_guest_exec_capture :: proc(cmd: []string) -> (code: int, cap: Guest_Capture, output: string) {
	out: [2]posix.FD
	if posix.pipe(&out) != .OK do return -1, cap, ""
	defer posix.close(out[0])
	flags := posix.fcntl(out[0], .GETFL)
	_ = posix.fcntl(out[0], .SETFL, flags | c.int(posix.O_NONBLOCK))
	cap.output_fd = out[0]
	opts := app_cli_guest_parse(concat_guest_args(cmd))
	code = _guest_run(opts.opts, proto.Contract{}, _capture_guest_register, &cap, out[1])
	posix.close(out[1])
	buf: [256]u8
	if n := posix.read(out[0], raw_data(buf[:]), uint(len(buf))); n > 0 do output = string(buf[:n])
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
