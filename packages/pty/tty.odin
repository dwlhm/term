package pty

// OS-neutral host TTY facade: raw mode for a program reading keys directly
// (client_vt, Lua programs, osauth) and terminal size queries.

import wait "../wait"

// stdin_tty returns the process's controlling terminal from std_stream(.In/.Out).
stdin_tty :: proc() -> (Tty, bool) {
	return tty_from_stream(wait.std_stream(.In), wait.std_stream(.Out))
}

// tty_from_stream builds a Tty from input and output byte streams. Each side
// is populated only if that stream is a terminal, so asymmetric callers (e.g.
// tty stdin with redirected stdout, or pipe stdin with tty stdout) keep exact
// per-direction capability.
tty_from_stream :: proc(in_s, out_s: wait.Stream) -> (t: Tty, ok: bool) {
	if wait.stream_is_tty(in_s) {
		t._in = wait.source_os_handle(wait.stream_wait_source(in_s))
	}
	if wait.stream_is_tty(out_s) {
		t._out = wait.source_os_handle(wait.stream_wait_source(out_s))
	}
	return t, tty_valid(t)
}

// tty_raw_enter puts tty's input into raw mode, storing previous state in saved.
tty_raw_enter :: proc(tty: Tty, saved: ^Tty_Saved) -> bool {
	if saved == nil || tty._in == 0 do return false
	if saved.active do return true
	return _require_driver().tty_raw_enter(tty, saved)
}

// tty_raw_exit restores the terminal mode saved by tty_raw_enter (idempotent).
tty_raw_exit :: proc(tty: Tty, saved: ^Tty_Saved) {
	if saved == nil || !saved.active || tty._in == 0 do return
	_require_driver().tty_raw_exit(tty, saved)
}

// tty_size queries tty's output size in cells and pixels (0 pixels when unknown).
tty_size :: proc(tty: Tty) -> (cols, rows, xpixel, ypixel: u16, ok: bool) {
	if tty._out == 0 do return
	return _require_driver().tty_size(tty)
}
