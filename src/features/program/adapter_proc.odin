package feature_program

// An adapter's process: started in a process group of its own with the
// control socket as fd 3, stdin from /dev/null and stdout on the program's
// stderr (the program's stdout is its answer); ended with the whole group,
// so whatever it started goes with it.

import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:time"

ADAPTER_ARGV_MAX :: 32
ADAPTER_END_GRACE :: time.Second // SIGTERM, then SIGKILL

// _adapter_spawn starts argv (looked up on PATH) in cwd; the parent's end of
// the control socket, or an error. Everything the child uses is made before
// fork (the program may run beside other threads).
@(private)
_adapter_spawn :: proc(argv: []string, cwd: string, stdout: posix.FD) -> (pid: posix.pid_t, ctl: posix.FD, err: string) {
	if len(argv) == 0 || len(argv) > ADAPTER_ARGV_MAX do return 0, -1, "an adapter is 1 to 32 words of argv"
	args := make([]cstring, len(argv) + 1, context.temp_allocator)
	for a, i in argv do args[i] = strings.clone_to_cstring(a, context.temp_allocator)
	dir := strings.clone_to_cstring(cwd, context.temp_allocator) if cwd != "" else nil
	sv: [2]posix.FD
	if posix.socketpair(.UNIX, .STREAM, {}, &sv) != .OK do return 0, -1, "cannot make the control socket"
	null_fd := posix.open("/dev/null", {.RDWR, .CLOEXEC})
	_ = posix.fcntl(sv[0], .SETFD, posix.FD_CLOEXEC)
	pid = posix.fork()
	if pid == 0 do _adapter_child(args, dir, sv[1], null_fd, stdout)
	posix.close(sv[1])
	if null_fd >= 0 do posix.close(null_fd)
	if pid < 0 {
		posix.close(sv[0])
		return 0, -1, "cannot fork"
	}
	_ = posix.setpgid(pid, pid) // also in the child: whichever runs first
	return pid, sv[0], ""
}

@(private = "file")
_adapter_child :: proc(args: []cstring, dir: cstring, ctl, null_fd, stdout: posix.FD) -> ! {
	_ = posix.setpgid(0, 0)
	if stdout >= 0 do posix.dup2(stdout, 1)
	if null_fd >= 0 do posix.dup2(null_fd, 0)
	if ctl == 3 {
		_ = posix.fcntl(ctl, .SETFD, c.int(0))
	} else {
		posix.dup2(ctl, 3)
		posix.close(ctl)
	}
	if dir != nil && posix.chdir(dir) != .OK do posix._exit(126)
	posix.execvp(args[0], raw_data(args))
	posix._exit(127)
}

// _adapter_status: whether pid ended and how (block = wait for it).
@(private)
_adapter_status :: proc(pid: posix.pid_t, block: bool) -> (ended: bool, code: int, sig: int) {
	status: c.int
	for {
		got := posix.waitpid(pid, &status, {} if block else {.NOHANG})
		if got == -1 && posix.errno() == .EINTR do continue
		if got != pid do return got == -1, 0, 0 // -1: already reaped elsewhere
		break
	}
	// WIFEXITED first: on Linux core:sys/posix's WIFSIGNALED is true for exit
	// status 0 (its musl port does `(x & 0xffff) - 1 < 0xff` signed; glibc's
	// bits/waitstatus.h gives false), so exit 0 would read as signal 0.
	if !posix.WIFEXITED(status) && posix.WIFSIGNALED(status) do return true, 0, int(posix.WTERMSIG(status))
	return true, int(posix.WEXITSTATUS(status)), 0
}

// _adapter_end ends pid's group and reaps pid: what is left of the group
// gets SIGTERM, up to ADAPTER_END_GRACE to go, then SIGKILL; going = it
// closed its control channel, so it may be exiting already and has the
// grace for that before SIGTERM. How pid ended.
@(private)
_adapter_end :: proc(pid: posix.pid_t, going := false) -> (code: int, sig: int) {
	start := time.tick_now()
	for going && time.tick_since(start) < ADAPTER_END_GRACE {
		if ended, cd, sg := _adapter_status(pid, false); ended {
			_ = posix.killpg(pid, .SIGKILL)
			return cd, sg
		}
		time.sleep(5 * time.Millisecond)
	}
	_ = posix.killpg(pid, .SIGTERM)
	start = time.tick_now()
	for time.tick_since(start) < ADAPTER_END_GRACE {
		if ended, cd, sg := _adapter_status(pid, false); ended {
			_ = posix.killpg(pid, .SIGKILL) // what it started and left behind
			return cd, sg
		}
		time.sleep(10 * time.Millisecond)
	}
	_ = posix.killpg(pid, .SIGKILL)
	_, code, sig = _adapter_status(pid, true)
	return
}
