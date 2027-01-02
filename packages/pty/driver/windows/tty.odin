#+build windows
package pty_windows

// Windows Console host TTY operations: raw mode via GetConsoleMode /
// SetConsoleMode stored in opaque pty.Tty_Saved._opaque, and terminal size
// via GetConsoleScreenBufferInfo.

import "core:mem"
import windows "core:sys/windows"
import pty "../.."

@(private = "file")
_Win_Tty_Saved :: struct {
	in_mode:  windows.DWORD,
	out_mode: windows.DWORD,
	has_out:  bool,
}

#assert(size_of(_Win_Tty_Saved) <= len(pty.Tty_Saved{}._opaque))

@(private = "package")
_tty_raw_enter :: proc(tty: pty.Tty, saved: ^pty.Tty_Saved) -> bool {
	if saved == nil || tty._in == 0 do return false
	if saved.active do return true
	in_h := windows.HANDLE(tty._in)
	orig_in: windows.DWORD
	if !windows.GetConsoleMode(in_h, &orig_in) do return false

	raw_in := (orig_in & ~(windows.ENABLE_ECHO_INPUT | windows.ENABLE_LINE_INPUT | windows.ENABLE_PROCESSED_INPUT)) |
		windows.ENABLE_VIRTUAL_TERMINAL_INPUT
	if !windows.SetConsoleMode(in_h, raw_in) do return false

	state := _Win_Tty_Saved{in_mode = orig_in}
	if tty._out != 0 {
		out_h := windows.HANDLE(tty._out)
		orig_out: windows.DWORD
		if windows.GetConsoleMode(out_h, &orig_out) {
			raw_out := orig_out | windows.ENABLE_PROCESSED_OUTPUT | windows.ENABLE_VIRTUAL_TERMINAL_PROCESSING
			if windows.SetConsoleMode(out_h, raw_out) {
				state.out_mode = orig_out
				state.has_out = true
			}
		}
	}

	saved^ = {}
	mem.copy(&saved._opaque[0], &state, size_of(_Win_Tty_Saved))
	saved.active = true
	return true
}

@(private = "package")
_tty_raw_exit :: proc(tty: pty.Tty, saved: ^pty.Tty_Saved) {
	if saved == nil || !saved.active || tty._in == 0 do return
	state: _Win_Tty_Saved
	mem.copy(&state, &saved._opaque[0], size_of(_Win_Tty_Saved))
	_ = windows.SetConsoleMode(windows.HANDLE(tty._in), state.in_mode)
	if state.has_out && tty._out != 0 {
		_ = windows.SetConsoleMode(windows.HANDLE(tty._out), state.out_mode)
	}
	saved^ = {}
}

@(private = "package")
_tty_size :: proc(tty: pty.Tty) -> (cols, rows, xpixel, ypixel: u16, ok: bool) {
	if tty._out == 0 do return
	info: windows.CONSOLE_SCREEN_BUFFER_INFO
	if !windows.GetConsoleScreenBufferInfo(windows.HANDLE(tty._out), &info) do return
	w := int(info.srWindow.Right) - int(info.srWindow.Left) + 1
	h := int(info.srWindow.Bottom) - int(info.srWindow.Top) + 1
	if w <= 0 || h <= 0 do return
	return u16(min(w, int(max(u16)))), u16(min(h, int(max(u16)))), 0, 0, true
}
