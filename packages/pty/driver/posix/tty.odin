#+build darwin, linux
package pty_posix

// Unix host TTY driver operations: raw mode via termios stored in opaque
// pty.Tty_Saved._opaque, and terminal size via OS winsize hook.

import "core:mem"
import posix "core:sys/posix"
import pty "../.."

#assert(size_of(posix.termios) <= len(pty.Tty_Saved{}._opaque))

@(private = "package")
_tty_raw_enter :: proc(tty: pty.Tty, saved: ^pty.Tty_Saved) -> bool {
	if saved == nil || tty._in == 0 do return false
	if saved.active do return true
	fd := posix.FD(tty._in - 1)
	orig: posix.termios
	if posix.tcgetattr(fd, &orig) != .OK do return false
	raw := orig
	raw.c_iflag -= {.IGNBRK, .BRKINT, .PARMRK, .ISTRIP, .INLCR, .IGNCR, .ICRNL, .IXON}
	raw.c_oflag -= {.OPOST}
	raw.c_lflag -= {.ECHO, .ECHONL, .ICANON, .ISIG, .IEXTEN}
	raw.c_cflag -= {.PARENB, .CSTOPB}
	raw.c_cflag += {.CS8}
	raw.c_cc[.VMIN] = 0
	raw.c_cc[.VTIME] = 0
	if posix.tcsetattr(fd, .TCSAFLUSH, &raw) != .OK do return false
	saved^ = {}
	mem.copy(&saved._opaque[0], &orig, size_of(posix.termios))
	saved.active = true
	return true
}

@(private = "package")
_tty_raw_exit :: proc(tty: pty.Tty, saved: ^pty.Tty_Saved) {
	if saved == nil || !saved.active || tty._in == 0 do return
	fd := posix.FD(tty._in - 1)
	orig: posix.termios
	mem.copy(&orig, &saved._opaque[0], size_of(posix.termios))
	posix.tcsetattr(fd, .TCSAFLUSH, &orig)
	saved^ = {}
}

@(private = "package")
_tty_size :: proc(tty: pty.Tty) -> (cols, rows, xpixel, ypixel: u16, ok: bool) {
	if tty._out == 0 do return
	return _hooks.get_winsize(posix.FD(tty._out - 1))
}
