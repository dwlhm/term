#+build linux
package pty_linux

// Linux PTY driver hooks: posix_openpt/grantpt/unlockpt/ptsname, setsid,
// TIOCSWINSZ/TIOCGWINSZ, tcgetpgrp, and /proc/<pid>/{comm,cwd}.

import "core:c"
import "core:fmt"
import "core:sync"
import posix "core:sys/posix"
import pty "../.."
import pty_posix "../posix"

foreign import libc "system:c"
@(default_calling_convention = "c")
foreign libc {
	ioctl     :: proc(fd: c.int, request: c.ulong, #c_vararg args: ..rawptr) -> c.int ---
	tcgetpgrp :: proc(fd: c.int) -> c.int ---
}

@(private = "file")
_TIOCSWINSZ :: 0x5414
@(private = "file")
_TIOCGWINSZ :: 0x5413
@(private = "file")
_PROC_PATH_BUF :: 64

@(private = "file")
_Winsize :: struct {
	ws_row:    c.ushort,
	ws_col:    c.ushort,
	ws_xpixel: c.ushort,
	ws_ypixel: c.ushort,
}

@(private = "file")
_spawn_mutex: sync.Mutex

@(private = "file")
_HOOKS := pty_posix.Hooks{
	open_pair        = _open_pair,
	child_attach_tty = _child_attach_tty,
	set_winsize      = _set_winsize,
	get_winsize      = _get_winsize,
	tcgetpgrp        = _tcgetpgrp,
	proc_name        = _proc_name,
	proc_cwd         = _proc_cwd,
	sigwinch         = posix.Signal(28), // <asm-generic/signal.h>: SIGWINCH = 28
}

register :: proc() {
	pty_posix.register_with(&_HOOKS)
}

@(private = "file")
_open_pair :: proc(pair: ^pty_posix.Pair, cols, rows, xpixel, ypixel: u16) -> pty.Pty_Error {
	sync.mutex_lock(&_spawn_mutex)
	defer sync.mutex_unlock(&_spawn_mutex)
	master := posix.posix_openpt({.RDWR, .NOCTTY, .NONBLOCK})
	if int(master) < 0 do return .Master_Open_Failed
	if posix.grantpt(master) != .OK || posix.unlockpt(master) != .OK {
		posix.close(master)
		return .Master_Open_Failed
	}
	name := string(posix.ptsname(master))
	if len(name) == 0 || len(name) >= len(pair.slave_path) {
		posix.close(master)
		return .Slave_Open_Failed
	}
	copy(pair.slave_path[:], name)
	pair.slave_path[len(name)] = 0
	pair.slave = posix.open(cstring(&pair.slave_path[0]), {.RDWR, .NOCTTY, .CLOEXEC})
	if int(pair.slave) < 0 {
		posix.close(master)
		return .Slave_Open_Failed
	}
	pair.master = master
	return .None
}

@(private = "file")
_child_attach_tty :: proc(pair: ^pty_posix.Pair, cols, rows, xpixel, ypixel: u16) {
	posix.setsid()
	posix.close(pair.slave)
	slave := posix.open(cstring(&pair.slave_path[0]), {.RDWR})
	if int(slave) < 0 do return
	ws := _Winsize{ws_row = c.ushort(rows), ws_col = c.ushort(cols), ws_xpixel = c.ushort(xpixel), ws_ypixel = c.ushort(ypixel)}
	ioctl(c.int(slave), _TIOCSWINSZ, &ws)
	posix.dup2(slave, posix.STDIN_FILENO)
	posix.dup2(slave, posix.STDOUT_FILENO)
	posix.dup2(slave, posix.STDERR_FILENO)
	if int(slave) > 2 do posix.close(slave)
}

@(private = "file")
_set_winsize :: proc(fd: posix.FD, cols, rows, xpixel, ypixel: u16) -> bool {
	ws := _Winsize{ws_row = c.ushort(rows), ws_col = c.ushort(cols), ws_xpixel = c.ushort(xpixel), ws_ypixel = c.ushort(ypixel)}
	return ioctl(c.int(fd), _TIOCSWINSZ, &ws) == 0
}

@(private = "file")
_get_winsize :: proc(fd: posix.FD) -> (cols, rows, xpixel, ypixel: u16, ok: bool) {
	ws: _Winsize
	if ioctl(c.int(fd), _TIOCGWINSZ, &ws) != 0 || ws.ws_col == 0 || ws.ws_row == 0 do return
	return u16(ws.ws_col), u16(ws.ws_row), u16(ws.ws_xpixel), u16(ws.ws_ypixel), true
}

@(private = "file")
_tcgetpgrp :: proc(fd: posix.FD) -> posix.pid_t {
	return posix.pid_t(tcgetpgrp(c.int(fd)))
}

@(private = "file")
_proc_name :: proc(pid: posix.pid_t, out_buf: []u8) -> string {
	if pid <= 0 || len(out_buf) == 0 do return ""
	path_buf: [_PROC_PATH_BUF]u8
	path := fmt.bprintf(path_buf[:len(path_buf) - 1], "/proc/%d/comm", pid)
	path_buf[len(path)] = 0
	fd := posix.open(cstring(&path_buf[0]), {.CLOEXEC})
	if fd < 0 do return ""
	defer posix.close(fd)
	n := posix.read(fd, raw_data(out_buf), uint(len(out_buf)))
	if n <= 0 do return ""
	k := int(n)
	for k > 0 && (out_buf[k - 1] == '\n' || out_buf[k - 1] == ' ') do k -= 1
	return string(out_buf[:k])
}

@(private = "file")
_proc_cwd :: proc(pid: posix.pid_t, out_buf: []u8) -> string {
	if pid <= 0 || len(out_buf) == 0 do return ""
	path_buf: [_PROC_PATH_BUF]u8
	path := fmt.bprintf(path_buf[:len(path_buf) - 1], "/proc/%d/cwd", pid)
	path_buf[len(path)] = 0
	n := posix.readlink(cstring(&path_buf[0]), raw_data(out_buf), c.size_t(len(out_buf)))
	if n <= 0 do return ""
	return string(out_buf[:n])
}
