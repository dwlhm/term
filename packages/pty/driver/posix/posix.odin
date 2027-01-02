#+build darwin, linux
package pty_posix

// Shared Unix PTY driver implementation parameterized by small per-OS hooks
// (openpty/posix_openpt, ioctl winsize, tcgetpgrp, proc name/cwd).

import "core:c"
import "core:strings"
import "core:sync"
import posix "core:sys/posix"
import wait "../../../wait"
import pty "../.."

FALLBACK_SHELL     :: "/bin/sh"
FALLBACK_PATH      :: "/usr/bin:/bin"
EXEC_FAILED_STATUS :: 127
LOGIN_SHELL_ARG    :: "-l"
SLAVE_PATH_MAX     :: 128

@(private = "file")
DEFAULT_CELL_WIDTH_PX :: 10
@(private = "file")
DEFAULT_CELL_HEIGHT_PX :: 20
@(private = "file")
CLASSIC_SIGNAL_END :: 32
@(private = "file")
FIRST_PRIVATE_FD :: posix.STDERR_FILENO + 1
@(private = "file")
INHERITED_FD_END :: 1024

Pair :: struct {
	master:     posix.FD,
	slave:      posix.FD,
	slave_path: [SLAVE_PATH_MAX]u8,
}

Hooks :: struct {
	open_pair:        proc(pair: ^Pair, cols, rows, xpixel, ypixel: u16) -> pty.Pty_Error,
	child_attach_tty: proc(pair: ^Pair, cols, rows, xpixel, ypixel: u16),
	set_winsize:      proc(fd: posix.FD, cols, rows, xpixel, ypixel: u16) -> bool,
	get_winsize:      proc(fd: posix.FD) -> (cols, rows, xpixel, ypixel: u16, ok: bool),
	tcgetpgrp:        proc(fd: posix.FD) -> posix.pid_t,
	proc_name:        proc(pid: posix.pid_t, out_buf: []u8) -> string,
	proc_cwd:         proc(pid: posix.pid_t, out_buf: []u8) -> string,
	sigwinch:         posix.Signal,
}

CAPS :: pty.Capabilities{
	foreground_job_info = true,
	supported_signals   = {.Int, .Term, .Hup, .Kill, .Cont, .Stop, .Quit, .Winch},
	raw_posix_signals   = true,
	pixel_size          = true,
}

@(private = "file")
_hooks: ^Hooks

@(private = "file")
_PTY_FD_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

@(private = "file")
_DRIVER := pty.Driver{
	caps                 = CAPS,
	spawn                = _spawn,
	wait_source          = _wait_source,
	read                 = _read,
	write                = _write,
	set_size             = _set_size,
	children_notify      = _children_notify,
	children_notify_stop = _children_notify_stop,
	signal               = _signal,
	signal_raw           = _signal_raw,
	foreground_pgid      = _foreground_pgid,
	foreground_info      = _foreground_info,
	close                = _close,
	hangup               = _hangup,
	try_reap             = _try_reap,
	child_close          = _child_close,
	tty_size_raw         = _tty_size_raw,
}

// register_with binds the OS hooks and registers the Unix PTY driver.
register_with :: proc(hooks: ^Hooks) {
	if hooks == nil do panic("pty_posix: hooks is nil")
	if hooks.open_pair == nil || hooks.child_attach_tty == nil ||
	   hooks.set_winsize == nil || hooks.get_winsize == nil ||
	   hooks.tcgetpgrp == nil || hooks.proc_name == nil || hooks.proc_cwd == nil {
		panic("pty_posix: required hook proc is nil")
	}
	if _hooks != nil && _hooks != hooks do panic("pty_posix: hooks already registered")
	pty.register(&_DRIVER)
	_hooks = hooks
}

// _child_pid validates c and extracts its positive Unix pid.
@(private = "file")
_child_pid :: proc "contextless" (c: pty.Child) -> (pid: posix.pid_t, ok: bool) {
	if c._raw == 0 || c.pid == 0 || c.pid > u32(max(posix.pid_t)) do return 0, false
	if c._raw != uintptr(c.pid) do return 0, false
	return posix.pid_t(c.pid), true
}

// fd_pty wraps a raw Unix master fd as a pty.Pty (fd + 1 sentinel; negative -> invalid).
fd_pty :: proc "contextless" (fd: posix.FD) -> pty.Pty {
	if fd < 0 do return {}
	return {_raw = uintptr(fd) + 1}
}

// pty_fd extracts the raw Unix master fd from p.
pty_fd :: proc "contextless" (p: pty.Pty) -> (fd: posix.FD, ok: bool) {
	if p._raw == 0 do return -1, false
	return posix.FD(p._raw - 1), true
}

@(private = "file")
_fd_set_cloexec :: proc(fd: posix.FD) {
	if flags := posix.fcntl(fd, .GETFD); flags >= 0 {
		_ = posix.fcntl(fd, .SETFD, flags | c.int(posix.FD_CLOEXEC))
	}
}

@(private = "file")
_fd_set_nonblocking :: proc(fd: posix.FD) {
	if flags := posix.fcntl(fd, .GETFL); flags >= 0 {
		_ = posix.fcntl(fd, .SETFL, flags | c.int(posix.O_NONBLOCK))
	}
}

@(private = "file")
_spawn :: proc(cfg: pty.Pty_Config) -> (master: pty.Pty, child: pty.Child, err: pty.Pty_Error) {
	for entry in cfg.env do if strings.index_byte(entry, '=') <= 0 do return {}, {}, .Invalid_Env
	envp := _exec_env(cfg.env)
	defer _free_cstrings(envp)
	argv := _exec_argv(cfg)
	defer _free_cstrings(argv)
	exe := _exec_path(string(argv[0]), cfg.env, cfg.cwd)
	defer delete(exe)
	if !_executable(exe, cfg.cwd) do return {}, {}, .Exec_Failed
	cwd := strings.clone_to_cstring(cfg.cwd) if len(cfg.cwd) > 0 else nil
	defer delete(cwd)

	cols := u16(clamp(cfg.cols, 1, int(max(u16))))
	rows := u16(clamp(cfg.rows, 1, int(max(u16))))
	xpixel := u16(clamp(cfg.xpixel if cfg.xpixel > 0 else int(cols) * DEFAULT_CELL_WIDTH_PX, 0, int(max(u16))))
	ypixel := u16(clamp(cfg.ypixel if cfg.ypixel > 0 else int(rows) * DEFAULT_CELL_HEIGHT_PX, 0, int(max(u16))))

	pair: Pair
	if open_err := _hooks.open_pair(&pair, cols, rows, xpixel, ypixel); open_err != .None {
		return {}, {}, open_err
	}
	_fd_set_cloexec(pair.master)
	_fd_set_nonblocking(pair.master)

	exec_pipe: [2]posix.FD
	if posix.pipe(&exec_pipe) != .OK {
		posix.close(pair.master)
		posix.close(pair.slave)
		return {}, {}, .Fork_Failed
	}
	if exec_pipe[1] < FIRST_PRIVATE_FD {
		high := posix.FD(posix.fcntl(exec_pipe[1], .DUPFD, c.int(FIRST_PRIVATE_FD)))
		posix.close(exec_pipe[1])
		if high < 0 {
			posix.close(exec_pipe[0])
			posix.close(pair.master)
			posix.close(pair.slave)
			return {}, {}, .Fork_Failed
		}
		exec_pipe[1] = high
	}
	_fd_set_cloexec(exec_pipe[0])
	_fd_set_cloexec(exec_pipe[1])

	pid := posix.fork()
	if pid < 0 {
		posix.close(pair.master)
		posix.close(pair.slave)
		posix.close(exec_pipe[0])
		posix.close(exec_pipe[1])
		return {}, {}, .Fork_Failed
	}
	if pid == 0 do _child_exec(&pair, cols, rows, xpixel, ypixel, cwd, exe, argv, envp, exec_pipe[1])

	posix.close(pair.slave)
	posix.close(exec_pipe[1])
	b: u8
	for posix.read(exec_pipe[0], &b, 1) < 0 && posix.errno() == .EINTR {}
	posix.close(exec_pipe[0])

	return fd_pty(pair.master), {_raw = uintptr(pid), pid = u32(pid)}, .None
}

@(private = "file")
_child_exec :: proc(pair: ^Pair, cols, rows, xpixel, ypixel: u16, cwd, exe: cstring, argv, envp: []cstring, ready: posix.FD) -> ! {
	empty: posix.sigset_t
	posix.sigemptyset(&empty)
	posix.sigprocmask(.SETMASK, &empty, nil)
	for sig in 1 ..< CLASSIC_SIGNAL_END {
		s := posix.Signal(sig)
		if s != .SIGKILL && s != .SIGSTOP do posix.signal(s, auto_cast posix.SIG_DFL)
	}
	posix.close(pair.master)
	_hooks.child_attach_tty(pair, cols, rows, xpixel, ypixel)
	b: u8 = 1
	for posix.write(ready, &b, 1) < 0 && posix.errno() == .EINTR {}
	for fd in FIRST_PRIVATE_FD ..< INHERITED_FD_END do posix.close(posix.FD(fd))
	if cwd != nil do posix.chdir(cwd)
	posix.execve(exe, raw_data(argv), raw_data(envp))
	posix._exit(EXEC_FAILED_STATUS)
}

@(private = "file")
_executable :: proc(exe: cstring, cwd: string) -> bool {
	path := string(exe)
	if len(cwd) > 0 && len(path) > 0 && path[0] != '/' {
		path = strings.concatenate({cwd, "/", path}, context.temp_allocator)
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK || !posix.S_ISREG(st.st_mode) do return false
	return posix.access(cpath, {.X_OK}) == .OK
}

@(private = "file")
_exec_argv :: proc(cfg: pty.Pty_Config) -> []cstring {
	prog, login := cfg.shell, len(cfg.shell) == 0
	if login do prog = _env_value(cfg.env, "SHELL")
	if len(prog) == 0 do prog = FALLBACK_SHELL
	args := len(cfg.argv) + (1 if login else 0)
	out := make([]cstring, args + 2)
	out[0] = strings.clone_to_cstring(prog)
	if login do out[1] = strings.clone_to_cstring(LOGIN_SHELL_ARG)
	for arg, i in cfg.argv do out[i + 1 + (1 if login else 0)] = strings.clone_to_cstring(arg)
	return out
}

@(private = "file")
_exec_path :: proc(prog: string, env: []string, cwd: string) -> cstring {
	if len(prog) == 0 || strings.index_byte(prog, '/') >= 0 do return strings.clone_to_cstring(prog)
	search := _env_value(env, "PATH")
	if len(search) == 0 do search = FALLBACK_PATH
	for dir in strings.split_iterator(&search, ":") {
		base := dir if len(dir) > 0 else "."
		if base[0] != '/' && len(cwd) > 0 do base = strings.concatenate({cwd, "/", base}, context.temp_allocator)
		full := strings.clone_to_cstring(strings.concatenate({base, "/", prog}, context.temp_allocator))
		st: posix.stat_t
		if posix.stat(full, &st) == .OK && posix.S_ISREG(st.st_mode) && posix.access(full, {.X_OK}) == .OK do return full
		delete(full)
	}
	return strings.clone_to_cstring(prog)
}

@(private = "file")
_env_value :: proc(env: []string, key: string) -> string {
	#reverse for entry in env {
		if len(entry) > len(key) && entry[len(key)] == '=' && entry[:len(key)] == key do return entry[len(key) + 1:]
	}
	return ""
}

@(private = "file")
_exec_env :: proc(env: []string) -> []cstring {
	out := make([]cstring, len(env) + 1)
	for entry, i in env do out[i] = strings.clone_to_cstring(entry)
	return out
}

@(private = "file")
_free_cstrings :: proc(list: []cstring) {
	for s in list do delete(s)
	delete(list)
}

@(private = "file")
_wait_source :: proc(p: pty.Pty) -> wait.Source {
	if p._raw == 0 do return {}
	return wait.source_make(&_PTY_FD_OPS, p._raw)
}

@(private = "file")
_read :: proc(p: pty.Pty, buf: []u8) -> (n: int, eof: bool, would_block: bool) {
	fd, ok := pty_fd(p)
	if !ok do return 0, true, false
	if len(buf) == 0 do return 0, false, false
	for {
		r := posix.read(fd, raw_data(buf), uint(len(buf)))
		if r > 0 do return int(r), false, false
		if r == 0 do return 0, true, false
		err := posix.errno()
		if err == .EINTR do continue
		if err == .EAGAIN || err == .EWOULDBLOCK do return 0, false, true
		return 0, true, false // Linux reports EIO when slave closes
	}
}

@(private = "file")
_write :: proc(p: pty.Pty, data: []u8) -> (n: int, would_block: bool, broken: bool) {
	fd, ok := pty_fd(p)
	if !ok do return 0, false, true
	if len(data) == 0 do return 0, false, false
	for {
		r := posix.write(fd, raw_data(data), uint(len(data)))
		if r > 0 do return int(r), false, false
		if r == 0 do return 0, true, false
		err := posix.errno()
		if err == .EINTR do continue
		if err == .EAGAIN || err == .EWOULDBLOCK do return 0, true, false
		return 0, false, true
	}
}

@(private = "file")
_set_size :: proc(p: pty.Pty, cols, rows, xpixel, ypixel: u16) -> bool {
	fd, ok := pty_fd(p)
	if !ok do return false
	return _hooks.set_winsize(fd, cols, rows, xpixel, ypixel)
}

@(private = "file")
_tty_size_raw :: proc(raw_handle: uintptr) -> (cols, rows, xpixel, ypixel: u16, ok: bool) {
	if raw_handle == 0 do return
	return _hooks.get_winsize(posix.FD(raw_handle - 1))
}

// Single-owner process-wide SIGCHLD wake registration.
@(private = "file")
_chld_wake: uintptr
@(private = "file")
_chld_old: posix.sigaction_t
@(private = "file")
_chld_installed: bool

@(private = "file")
_on_sigchld :: proc "c" (_: posix.Signal) {
	saved := posix.errno()
	wait.wake_signal({_raw = sync.atomic_load(&_chld_wake)})
	posix.errno(saved)
}

@(private = "file")
_children_notify :: proc(tok: wait.Wake_Token) -> bool {
	if tok == {} || _chld_installed do return false
	sync.atomic_store(&_chld_wake, tok._raw)
	act := posix.sigaction_t{sa_handler = _on_sigchld, sa_flags = {.RESTART, .NOCLDSTOP}}
	posix.sigemptyset(&act.sa_mask)
	if posix.sigaction(.SIGCHLD, &act, &_chld_old) != .OK {
		sync.atomic_store(&_chld_wake, 0)
		return false
	}
	_chld_installed = true
	return true
}

@(private = "file")
_children_notify_stop :: proc() {
	mask, old_mask: posix.sigset_t
	posix.sigemptyset(&mask)
	posix.sigaddset(&mask, .SIGCHLD)
	posix.pthread_sigmask(.BLOCK, &mask, &old_mask)
	sync.atomic_store(&_chld_wake, 0)
	if _chld_installed {
		posix.sigaction(.SIGCHLD, &_chld_old, nil)
		_chld_installed = false
	}
	posix.pthread_sigmask(.SETMASK, &old_mask, nil)
}

@(private = "file")
_map_signal :: proc(sig: pty.Signal) -> (posix.Signal, bool) {
	switch sig {
	case .Int:   return .SIGINT, true
	case .Term:  return .SIGTERM, true
	case .Hup:   return .SIGHUP, true
	case .Kill:  return .SIGKILL, true
	case .Cont:  return .SIGCONT, true
	case .Stop:  return .SIGSTOP, true
	case .Quit:  return .SIGQUIT, true
	case .Winch:
		if _hooks.sigwinch == posix.Signal(0) do return posix.Signal(0), false
		return _hooks.sigwinch, true
	}
	return posix.Signal(0), false
}

@(private = "file")
_deliver_signal :: proc(p: pty.Pty, child: ^pty.Child, sig: posix.Signal) -> bool {
	if child == nil do return false
	pid, has_pid := _child_pid(child^)
	if !has_pid do return false
	target := -pid
	if fd, ok := pty_fd(p); ok {
		if fg := _hooks.tcgetpgrp(fd); fg > 0 do target = -fg
	}
	return posix.kill(target, sig) == .OK
}

@(private = "file")
_signal :: proc(p: pty.Pty, child: ^pty.Child, sig: pty.Signal) -> (ok: bool, supported: bool) {
	psig, mapped := _map_signal(sig)
	if !mapped do return false, false
	return _deliver_signal(p, child, psig), true
}

@(private = "file")
_signal_raw :: proc(p: pty.Pty, child: ^pty.Child, raw_sig: i32) -> (ok: bool, supported: bool) {
	if raw_sig < 1 || raw_sig > 64 do return false, true
	return _deliver_signal(p, child, posix.Signal(raw_sig)), true
}

@(private = "file")
_foreground_pgid :: proc(p: pty.Pty) -> u32 {
	fd, ok := pty_fd(p)
	if !ok do return 0
	fg := _hooks.tcgetpgrp(fd)
	return u32(fg) if fg > 0 else 0
}

@(private = "file")
_foreground_info :: proc(p: pty.Pty, name_buf, cwd_buf: []u8) -> (pgid: u32, name: string, cwd: string) {
	fd, ok := pty_fd(p)
	if !ok do return
	fg := _hooks.tcgetpgrp(fd)
	if fg <= 0 do return
	return u32(fg), _hooks.proc_name(fg, name_buf), _hooks.proc_cwd(fg, cwd_buf)
}

@(private = "file")
_close :: proc(p: ^pty.Pty) {
	if p == nil do return
	if fd, ok := pty_fd(p^); ok do posix.close(fd)
	p^ = {}
}

@(private = "file")
_kill_all :: proc(target: posix.pid_t) {
	posix.kill(target, .SIGCONT)
	posix.kill(target, .SIGHUP)
	posix.kill(target, .SIGKILL)
}

@(private = "file")
_hangup :: proc(p: ^pty.Pty, child: ^pty.Child) {
	pid: posix.pid_t
	has_child := false
	if child != nil {
		pid, has_child = _child_pid(child^)
	}
	if p != nil {
		if fd, ok := pty_fd(p^); ok {
			fg := _hooks.tcgetpgrp(fd)
			if fg > 0 && (!has_child || fg != pid) do _kill_all(-fg)
			posix.close(fd)
		}
		p^ = {}
	}
	if !has_child do return
	_kill_all(-pid)
	_kill_all(pid)
	_, _, _ = _try_reap(child)
}

@(private = "file")
_try_reap :: proc(child: ^pty.Child) -> (status: pty.Exit_Status, reaped: bool, gone: bool) {
	if child == nil do return {}, false, true
	pid, ok := _child_pid(child^)
	if !ok {
		child^ = {}
		return {}, false, true
	}
	raw_status: c.int
	r := posix.waitpid(pid, &raw_status, {.NOHANG})
	if r == pid {
		child^ = {}
		// WIFEXITED first: on Linux core:sys/posix's WIFSIGNALED is true for exit 0.
		if posix.WIFEXITED(raw_status) {
			return {kind = .Exited, code = i32(posix.WEXITSTATUS(raw_status))}, true, false
		}
		if posix.WIFSIGNALED(raw_status) {
			sig := i32(posix.WTERMSIG(raw_status))
			return {kind = .Signaled, code = 128 + sig, raw_signal = sig}, true, false
		}
		return {}, true, false
	}
	if r < 0 && posix.errno() == .ECHILD {
		child^ = {}
		return {}, false, true
	}
	return {}, false, false
}

@(private = "file")
_child_close :: proc(child: ^pty.Child) {
	if child != nil do child^ = {}
}
