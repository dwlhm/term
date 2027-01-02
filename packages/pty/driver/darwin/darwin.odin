#+build darwin
package pty_darwin

// Darwin PTY driver hooks: openpty/login_tty, TIOCSWINSZ/TIOCGWINSZ,
// tcgetpgrp, proc_name, and proc_pidinfo(PROC_PIDVNODEPATHINFO).

import "core:c"
import "core:sync"
import posix "core:sys/posix"
import pty "../.."
import pty_posix "../posix"

foreign import libc "system:System.framework"
@(default_calling_convention = "c")
foreign libc {
	ioctl        :: proc(fd: c.int, request: c.ulong, #c_vararg args: ..rawptr) -> c.int ---
	openpty      :: proc(amaster, aslave: ^c.int, name: [^]u8, termp: rawptr, winp: ^_Winsize) -> c.int ---
	login_tty    :: proc(fd: c.int) -> c.int ---
	tcgetpgrp    :: proc(fd: c.int) -> c.int ---
	proc_name    :: proc(pid: c.int, buffer: rawptr, buffersize: c.uint32_t) -> c.int ---
	proc_pidinfo :: proc(pid: c.int, flavor: c.int, arg: c.uint64_t, buffer: rawptr, buffersize: c.int) -> c.int ---
}

@(private = "file")
_TIOCSWINSZ :: 0x80087467
@(private = "file")
_TIOCGWINSZ :: 0x40087468
@(private = "file")
_PROC_PIDVNODEPATHINFO :: 9
@(private = "file")
_PROC_PIDVNODEPATHINFO_SIZE :: 2352
@(private = "file")
_CWD_PATH_OFFSET :: 152
@(private = "file")
_MAXPATHLEN :: 1024
@(private = "file")
_PROC_NAME_BUF :: 256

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
	sigwinch         = posix.Signal(28), // <sys/signal.h>: SIGWINCH = 28
}

register :: proc() {
	pty_posix.register_with(&_HOOKS)
}

@(private = "file")
_open_pair :: proc(pair: ^pty_posix.Pair, cols, rows, xpixel, ypixel: u16) -> pty.Pty_Error {
	ws := _Winsize{ws_row = c.ushort(rows), ws_col = c.ushort(cols), ws_xpixel = c.ushort(xpixel), ws_ypixel = c.ushort(ypixel)}
	master, slave: c.int
	sync.mutex_lock(&_spawn_mutex)
	res := openpty(&master, &slave, nil, nil, &ws)
	sync.mutex_unlock(&_spawn_mutex)
	if res != 0 do return .Master_Open_Failed
	pair.master, pair.slave = posix.FD(master), posix.FD(slave)
	return .None
}

@(private = "file")
_child_attach_tty :: proc(pair: ^pty_posix.Pair, cols, rows, xpixel, ypixel: u16) {
	login_tty(c.int(pair.slave))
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
	name_buf: [_PROC_NAME_BUF]u8
	ret := proc_name(c.int(pid), &name_buf[0], c.uint32_t(len(name_buf)))
	if ret <= 0 do return ""
	return _copy_cstr(name_buf[:min(int(ret), len(name_buf))], out_buf)
}

@(private = "file")
_proc_cwd :: proc(pid: posix.pid_t, out_buf: []u8) -> string {
	if pid <= 0 || len(out_buf) == 0 do return ""
	vnode_buf: [_PROC_PIDVNODEPATHINFO_SIZE]u8
	ret := proc_pidinfo(c.int(pid), _PROC_PIDVNODEPATHINFO, 0, &vnode_buf[0], _PROC_PIDVNODEPATHINFO_SIZE)
	if ret < _PROC_PIDVNODEPATHINFO_SIZE do return ""
	return _copy_cstr(vnode_buf[_CWD_PATH_OFFSET:_CWD_PATH_OFFSET + _MAXPATHLEN], out_buf)
}

@(private = "file")
_copy_cstr :: proc(src: []u8, out: []u8) -> string {
	n := 0
	for n < len(src) && src[n] != 0 do n += 1
	k := copy(out, src[:n])
	return string(out[:k])
}
