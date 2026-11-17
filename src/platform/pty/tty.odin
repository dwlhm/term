package platform_pty

// The terminal this process runs in: raw mode for a program that reads keys
// itself (a script, a client showing a session), and its size.

import "core:c"
import "core:sys/posix"

Tty_Saved :: struct {
	termios: posix.termios,
	active:  bool,
}

// tty_raw_enter puts fd in raw mode (no echo, no line editing, no signals
// from keys, no output processing), keeping what it was in saved; reads
// return what is there without waiting.
tty_raw_enter :: proc(fd: posix.FD, saved: ^Tty_Saved) -> bool {
	if saved.active do return true
	if posix.tcgetattr(fd, &saved.termios) != .OK do return false
	raw := saved.termios
	raw.c_iflag -= {.IGNBRK, .BRKINT, .PARMRK, .ISTRIP, .INLCR, .IGNCR, .ICRNL, .IXON}
	raw.c_oflag -= {.OPOST}
	raw.c_lflag -= {.ECHO, .ECHONL, .ICANON, .ISIG, .IEXTEN}
	raw.c_cflag -= {.PARENB, .CSTOPB}
	raw.c_cflag += {.CS8}
	raw.c_cc[.VMIN] = 0
	raw.c_cc[.VTIME] = 0
	if posix.tcsetattr(fd, .TCSAFLUSH, &raw) != .OK do return false
	saved.active = true
	return true
}

// tty_raw_exit gives fd back the mode tty_raw_enter found.
tty_raw_exit :: proc(fd: posix.FD, saved: ^Tty_Saved) {
	if !saved.active do return
	posix.tcsetattr(fd, .TCSAFLUSH, &saved.termios)
	saved.active = false
}

// tty_size: fd's size in cells and pixels (0 pixels when the terminal does
// not say).
tty_size :: proc(fd: posix.FD) -> (cols, rows, xpixel, ypixel: u16, ok: bool) {
	ws: Winsize
	if ioctl(c.int(fd), TIOCGWINSZ, &ws) != 0 || ws.ws_col == 0 || ws.ws_row == 0 do return
	return u16(ws.ws_col), u16(ws.ws_row), u16(ws.ws_xpixel), u16(ws.ws_ypixel), true
}
