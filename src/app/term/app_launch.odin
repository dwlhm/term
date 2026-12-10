package term

// Term.app auto-start coordinator with inter-process lock (FM-5 A-I3).
// Probe -> lock -> double-check probe -> launch -> wait socket ready (<= 5s).

import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:time"

import proto "../../features/session_proto"
import ctrl_feat "../../features/control"

when ODIN_OS == .Darwin {
	foreign import _launch_libc "system:System.framework"
} else {
	foreign import _launch_libc "system:c"
}
@(default_calling_convention = "c")
foreign _launch_libc {
	@(link_name = "flock")
	_flock_call :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

_LOCK_EX :: c.int(2)
_LOCK_NB :: c.int(4)

App_Launcher :: #type proc(session_dir: string) -> bool

Launch_Kind :: enum {
	Open_Bundle,
	Spawn_Exe,
}

Launch_Plan :: struct {
	kind:   Launch_Kind,
	prog:   string,
	argv0:  string,
	bundle: string,
}

app_resolve_launch_plan :: proc(realpath_exe: string, os_name: string) -> (plan: Launch_Plan, ok: bool) {
	if len(realpath_exe) == 0 do return {}, false
	if os_name == "darwin" {
		pattern :: ".app/Contents/MacOS/"
		if idx := strings.index(realpath_exe, pattern); idx >= 0 {
			return Launch_Plan{
				kind   = .Open_Bundle,
				prog   = "open",
				argv0  = "open",
				bundle = realpath_exe[:idx + 4],
			}, true
		}
	}
	return Launch_Plan{
		kind   = .Spawn_Exe,
		prog   = realpath_exe,
		argv0  = "term",
		bundle = "",
	}, true
}

@(private = "file")
_child_exec_plan :: proc(plan: Launch_Plan, p_c, b_c: cstring) -> ! {
	posix.setsid()
	if posix.fork() != 0 do posix._exit(0)
	null_fd := posix.open("/dev/null", {.RDWR})
	if null_fd >= 0 {
		posix.dup2(null_fd, 0)
		posix.dup2(null_fd, 1)
		posix.dup2(null_fd, 2)
	}
	empty: posix.sigset_t
	posix.sigemptyset(&empty)
	posix.pthread_sigmask(.SETMASK, &empty, nil)
	#partial switch plan.kind {
	case .Open_Bundle:
		argv := [?]cstring{"open", "-a", b_c, nil}
		posix.execvp("open", raw_data(argv[:]))
	case .Spawn_Exe:
		argv := [?]cstring{"term", nil}
		posix.execv(p_c, raw_data(argv[:]))
	}
	posix._exit(127)
}

@(private = "file")
_detached_exec :: proc(plan: Launch_Plan) -> bool {
	p_buf, b_buf: [1024]u8
	p_c, b_c: cstring
	if len(plan.prog) + 1 > len(p_buf) do return false
	copy(p_buf[:len(plan.prog)], plan.prog)
	p_buf[len(plan.prog)] = 0
	p_c = cstring(raw_data(p_buf[:]))

	if plan.kind == .Open_Bundle {
		if len(plan.bundle) + 1 > len(b_buf) do return false
		copy(b_buf[:len(plan.bundle)], plan.bundle)
		b_buf[len(plan.bundle)] = 0
		b_c = cstring(raw_data(b_buf[:]))
	}

	pid := posix.fork()
	if pid < 0 do return false
	if pid == 0 do _child_exec_plan(plan, p_c, b_c)
	status: c.int
	for posix.waitpid(pid, &status, {}) == -1 && posix.errno() == .EINTR {}
	return true
}

@(private)
app_default_launcher :: proc(session_dir: string) -> bool {
	raw_buf: [1024]u8
	raw_exe := proto.self_exe(raw_buf[:])
	if len(raw_exe) == 0 do return false

	craw_buf: [1024]u8
	copy(craw_buf[:len(raw_exe)], raw_exe)
	craw_buf[len(raw_exe)] = 0

	rp_buf: [1024]u8
	rp := posix.realpath(cstring(raw_data(craw_buf[:])), raw_data(rp_buf[:]))
	if rp == nil do return false

	plan, ok := app_resolve_launch_plan(string(cstring(rp)), ODIN_OS_STRING)
	if !ok do return false
	return _detached_exec(plan)
}

app_launcher: App_Launcher = app_default_launcher

app_probe_socket :: proc() -> bool {
	at_buf: [256]u8
	at, aerr := proto.control_endpoint(at_buf[:])
	if aerr.kind != .None do return false
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply, err := ctrl_feat.control_request(at, "ping", reply_buf[:])
	return err.kind == .None && strings.has_prefix(reply, "ok")
}

app_ensure_running :: proc(timeout: time.Duration = 5 * time.Second) -> (ready: bool, launched: bool) {
	if app_probe_socket() do return true, false
	dir_buf: [256]u8
	dir, derr := proto.session_dir(dir_buf[:])
	if derr.kind != .None do return false, false

	fd, got_lock := _app_lock_acquire(dir)
	if got_lock {
		defer _app_lock_release(fd)
		if app_probe_socket() do return true, false
		if app_launcher != nil {
			_ = app_launcher(dir)
			launched = true
		}
		ready = app_wait_socket_ready(timeout)
		return ready, launched
	}
	ready = app_wait_socket_ready(timeout)
	return ready, false
}

app_wait_socket_ready :: proc(timeout: time.Duration) -> bool {
	deadline := time.tick_now()._nsec + i64(timeout)
	interval := 20 * time.Millisecond
	for time.tick_now()._nsec < deadline {
		if app_probe_socket() do return true
		time.sleep(interval)
		if interval < 100 * time.Millisecond do interval += 10 * time.Millisecond
	}
	return app_probe_socket()
}

@(private)
_app_lock_acquire :: proc(dir: string) -> (fd: posix.FD, ok: bool) {
	suffix :: "/app_start.lock"
	if len(dir) + len(suffix) + 1 > 512 do return -1, false
	cbuf: [512]u8
	copy(cbuf[:len(dir)], dir)
	copy(cbuf[len(dir):], suffix)
	cbuf[len(dir) + len(suffix)] = 0
	cpath := cstring(raw_data(cbuf[:]))

	fd = posix.open(cpath, {.RDWR, .CREAT, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 do return -1, false

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !posix.S_ISREG(st.st_mode) || st.st_uid != posix.getuid() {
		posix.close(fd)
		return -1, false
	}
	unsafe_bits := posix.mode_t{.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
	if card(st.st_mode & unsafe_bits) != 0 {
		posix.close(fd)
		return -1, false
	}
	if _flock_call(fd, _LOCK_EX | _LOCK_NB) != 0 {
		posix.close(fd)
		return -1, false
	}
	cur: posix.stat_t
	if posix.lstat(cpath, &cur) != .OK || cur.st_dev != st.st_dev || cur.st_ino != st.st_ino {
		posix.close(fd)
		return -1, false
	}
	return fd, true
}

@(private = "file")
_app_lock_release :: proc(fd: posix.FD) {
	if fd >= 0 do posix.close(fd)
}
