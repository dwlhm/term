package pty

// fd-level PTY primitives: spawn a program on a fresh PTY, resize it, signal
// and describe its foreground job, hang it up.

import "core:c"
import "core:strings"
import posix "core:sys/posix"

// The program when Pty_Config.shell is empty and env has no SHELL.
FALLBACK_SHELL :: "/bin/sh"

// What a bare program name is searched on when env has no PATH.
FALLBACK_PATH :: "/usr/bin:/bin"

// What the child exits with when execve fails (no such program, not runnable).
EXEC_FAILED_STATUS :: 127

// The argument that makes the default shell a login shell.
LOGIN_SHELL_ARG :: "-l"

// The size a PTY reports for a cell when the caller gives no pixel size.
@(private = "file")
DEFAULT_CELL_WIDTH_PX :: 10
@(private = "file")
DEFAULT_CELL_HEIGHT_PX :: 20

// The child resets signals 1..<CLASSIC_SIGNAL_END to their default action.
@(private = "file")
CLASSIC_SIGNAL_END :: 32

// The child closes every fd from FIRST_PRIVATE_FD up to INHERITED_FD_END:
// fds 0-2 are the PTY.
@(private = "file")
FIRST_PRIVATE_FD :: posix.STDERR_FILENO + 1
@(private = "file")
INHERITED_FD_END :: 1024

// fd flag helpers go through core:sys/posix on purpose: a second foreign
// `fcntl` declaration with a different signature makes -o:speed builds panic
// in the LLVM backend once another package also calls posix.fcntl.
@(private = "file")
_fd_set_cloexec :: proc(fd: posix.FD) {
	if flags := posix.fcntl(fd, .GETFD); flags >= 0 do posix.fcntl(fd, .SETFD, flags | c.int(posix.FD_CLOEXEC))
}

@(private = "file")
_fd_set_nonblocking :: proc(fd: posix.FD) {
	if flags := posix.fcntl(fd, .GETFL); flags >= 0 do posix.fcntl(fd, .SETFL, flags | c.int(posix.O_NONBLOCK))
}

// The longest slave device path _pty_open keeps (with its NUL).
@(private)
SLAVE_PATH_MAX :: 128

@(private)
_Pty_Pair :: struct {
	master:     posix.FD,
	slave:      posix.FD,
	slave_path: [SLAVE_PATH_MAX]u8,
}

@(private = "file")
_winsize :: proc(cols, rows, xpixel, ypixel: int) -> Winsize {
	return Winsize{
		ws_row    = c.ushort(rows),
		ws_col    = c.ushort(cols),
		ws_xpixel = c.ushort(xpixel if xpixel > 0 else cols * DEFAULT_CELL_WIDTH_PX),
		ws_ypixel = c.ushort(ypixel if ypixel > 0 else rows * DEFAULT_CELL_HEIGHT_PX),
	}
}

// pty_spawn_raw forks cfg's program on a new PTY with cfg.env as its whole
// environment (.Invalid_Env when an entry is not KEY=value). The master is
// O_NONBLOCK|FD_CLOEXEC and owned by the caller (release with pty_hangup).
// Every allocation happens in the parent before fork: the child only execs.
// It returns once the child leads its own session on the PTY with default
// signal dispositions, so a signal sent right away (pty_signal) reaches it.
// Before, kill(-pid) found no such group yet and the signal was lost.
pty_spawn_raw :: proc(cfg: Pty_Config) -> (master_fd: i32, pid: i32, err: Pty_Error) {
	for entry in cfg.env do if strings.index_byte(entry, '=') <= 0 do return -1, -1, .Invalid_Env
	envp := _exec_env(cfg.env)
	defer _free_cstrings(envp)
	argv := _exec_argv(cfg)
	defer _free_cstrings(argv)
	exe := _exec_path(string(argv[0]), cfg.env, cfg.cwd)
	defer delete(exe)
	if !_executable(exe, cfg.cwd) do return -1, -1, .Exec_Failed
	cwd := strings.clone_to_cstring(cfg.cwd) if len(cfg.cwd) > 0 else nil
	defer delete(cwd)

	ws := _winsize(max(1, cfg.cols), max(1, cfg.rows), cfg.xpixel, cfg.ypixel)
	pair: _Pty_Pair
	if open_err := _pty_open(&pair, &ws); open_err != .None do return -1, -1, open_err
	_fd_set_cloexec(pair.master)
	_fd_set_nonblocking(pair.master)
	// The child writes one byte once it is set up. The parent waits for that
	// byte, not for EOF: a fork on another thread before FD_CLOEXEC is set may
	// hold a copy of the write end for as long as its program runs.
	exec_pipe: [2]posix.FD
	if posix.pipe(&exec_pipe) != .OK {
		posix.close(pair.master)
		posix.close(pair.slave)
		return -1, -1, .Fork_Failed
	}
	if exec_pipe[1] < FIRST_PRIVATE_FD { // the child's dup2 onto 0-2 must not take it
		high := posix.FD(posix.fcntl(exec_pipe[1], .DUPFD, c.int(FIRST_PRIVATE_FD)))
		posix.close(exec_pipe[1])
		exec_pipe[1] = high
	}
	_fd_set_cloexec(exec_pipe[0])
	_fd_set_cloexec(exec_pipe[1])

	child := posix.fork()
	if child < 0 {
		posix.close(pair.master)
		posix.close(pair.slave)
		posix.close(exec_pipe[0])
		posix.close(exec_pipe[1])
		return -1, -1, .Fork_Failed
	}
	if child == 0 do _child_exec(&pair, &ws, cwd, exe, argv, envp, exec_pipe[1])
	posix.close(pair.slave)
	posix.close(exec_pipe[1])
	b: u8
	for posix.read(exec_pipe[0], &b, 1) < 0 && posix.errno() == .EINTR {} // 0 = EOF: the child is gone
	posix.close(exec_pipe[0])
	return i32(pair.master), i32(child), .None
}

// _child_exec runs in the forked child: default signal state, the PTY as
// controlling terminal on fds 0-2 (then one byte on ready tells the parent),
// nothing else inherited, then execve.
@(private = "file")
_child_exec :: proc(pair: ^_Pty_Pair, ws: ^Winsize, cwd, exe: cstring, argv, envp: []cstring, ready: posix.FD) -> ! {
	empty: posix.sigset_t
	posix.sigemptyset(&empty)
	posix.sigprocmask(.SETMASK, &empty, nil)
	// Ignored dispositions survive exec (the caller may ignore SIGPIPE).
	for sig in 1..<CLASSIC_SIGNAL_END {
		s := posix.Signal(sig)
		if s != .SIGKILL && s != .SIGSTOP do posix.signal(s, auto_cast posix.SIG_DFL)
	}
	posix.close(pair.master)
	_child_attach_tty(pair, ws)
	b: u8 = 1
	for posix.write(ready, &b, 1) < 0 && posix.errno() == .EINTR {}
	for fd in FIRST_PRIVATE_FD..<INHERITED_FD_END do posix.close(posix.FD(fd))
	if cwd != nil do posix.chdir(cwd)
	posix.execve(exe, raw_data(argv), raw_data(envp))
	posix._exit(EXEC_FAILED_STATUS)
}

// _executable: exe (relative ones from cwd, as the child resolves them) is a
// regular file this process may execute. Checked before the fork: the child
// cannot report a failed execve without a pipe the parent waits on to EOF,
// which another thread's fork may hold open (see pty_spawn_raw). An execve
// that fails anyway still exits EXEC_FAILED_STATUS.
@(private = "file")
_executable :: proc(exe: cstring, cwd: string) -> bool {
	path := string(exe)
	if len(cwd) > 0 && len(path) > 0 && path[0] != '/' do path = strings.concatenate({cwd, "/", path}, context.temp_allocator)
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK || !posix.S_ISREG(st.st_mode) do return false
	return posix.access(cpath, {.X_OK}) == .OK
}

// argv = [program, args...] exactly as given; no program → env's SHELL (else
// FALLBACK_SHELL) as a login shell (LOGIN_SHELL_ARG). A caller that wants a
// named shell to be a login shell passes LOGIN_SHELL_ARG itself.
@(private = "file")
_exec_argv :: proc(cfg: Pty_Config) -> []cstring {
	prog, login := cfg.shell, len(cfg.shell) == 0
	if login do prog = _env_value(cfg.env, "SHELL")
	if len(prog) == 0 do prog = FALLBACK_SHELL
	args := len(cfg.argv) + (1 if login else 0)
	out := make([]cstring, args + 2) // program, args, nil
	out[0] = strings.clone_to_cstring(prog)
	if login do out[1] = strings.clone_to_cstring(LOGIN_SHELL_ARG)
	for arg, i in cfg.argv do out[i + 1 + (1 if login else 0)] = strings.clone_to_cstring(arg)
	return out
}

// _exec_path resolves a bare program name against the PATH the child runs with
// (env's, else FALLBACK_PATH), as execvp would: execve takes only a path.
// Relative PATH entries count from the child's cwd. A name that is found
// nowhere stays as given, so execve fails (EXEC_FAILED_STATUS).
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

// _env_value: the value of key's last entry in env ("" when there is none).
@(private = "file")
_env_value :: proc(env: []string, key: string) -> string {
	#reverse for entry in env {
		if len(entry) > len(key) && entry[len(key)] == '=' && entry[:len(key)] == key do return entry[len(key) + 1:]
	}
	return ""
}

// _exec_env: env as execve's nil-terminated envp.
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

// pty_hangup releases a PTY child: SIGCONT+SIGHUP+SIGKILL to the foreground
// job (when it is not the child's group), close the master, then the same to
// the child's process group and the child. pid <= 0 skips the child. Reaps
// only if the child is already gone (WNOHANG).
pty_hangup :: proc(master_fd: i32, pid: i32) {
	if master_fd >= 0 {
		fg := tcgetpgrp(c.int(master_fd))
		if fg > 0 && fg != c.int(pid) do _kill_all(posix.pid_t(-fg))
		posix.close(posix.FD(master_fd))
	}
	if pid <= 0 do return
	_kill_all(posix.pid_t(-pid))
	_kill_all(posix.pid_t(pid))
	status: c.int
	posix.waitpid(posix.pid_t(pid), &status, {.NOHANG})
}

@(private = "file")
_kill_all :: proc(target: posix.pid_t) {
	posix.kill(target, .SIGCONT)
	posix.kill(target, .SIGHUP)
	posix.kill(target, .SIGKILL)
}

// pty_set_size applies a window size (TIOCSWINSZ) to the PTY behind master_fd.
pty_set_size :: proc(master_fd: i32, cols, rows, xpixel, ypixel: u16) -> bool {
	if master_fd < 0 do return false
	ws := Winsize{ws_row = c.ushort(rows), ws_col = c.ushort(cols), ws_xpixel = c.ushort(xpixel), ws_ypixel = c.ushort(ypixel)}
	return ioctl(c.int(master_fd), TIOCSWINSZ, &ws) == 0
}

// pty_signal delivers sig the way the terminal driver delivers ^C: to the
// PTY's foreground process group, or to the child's group when the PTY has
// none (master_fd < 0 once it hung up). false when no process got it.
pty_signal :: proc(master_fd: i32, pid: i32, sig: posix.Signal) -> bool {
	target := posix.pid_t(-pid)
	if master_fd >= 0 {
		if fg := tcgetpgrp(c.int(master_fd)); fg > 0 do target = posix.pid_t(-fg)
	}
	return posix.kill(target, sig) == .OK
}

// pty_foreground_pgid returns the PTY's foreground process group ID (0 on error).
pty_foreground_pgid :: proc(master_fd: i32) -> i32 {
	if master_fd < 0 do return 0
	fg := tcgetpgrp(c.int(master_fd))
	return i32(fg) if fg > 0 else 0
}

// pty_foreground_info: the foreground process group of the PTY and the name
// and cwd of its leader, written into the caller's buffers (no allocation).
pty_foreground_info :: proc(master_fd: i32, name_buf, cwd_buf: []u8) -> (pgid: i32, name: string, cwd: string) {
	if master_fd < 0 do return
	fg := tcgetpgrp(c.int(master_fd))
	if fg <= 0 do return
	return i32(fg), _proc_name(fg, name_buf), _proc_cwd(fg, cwd_buf)
}
