package pty_fake

// Deterministic fake PTY driver for OS-independent unit tests.

import wait "../../../wait"
import pty "../.."

State :: struct {
	next_id:      u32,
	spawn_err:    pty.Pty_Error,
	read_data:    []u8,
	read_eof:     bool,
	read_block:   bool,
	write_block:  bool,
	write_broken: bool,
	written:      [64]u8,
	written_n:    int,
	last_cols:    u16,
	last_rows:    u16,
	notify_tok:   wait.Wake_Token,
	signals:      int,
	last_sig:     pty.Signal,
	last_raw_sig: i32,
	closes:       int,
	hangups:      int,
	reap_ready:   bool,
	reap_gone:    bool,
	reap_status:  pty.Exit_Status,
	fg_pgid:       u32,
	fg_name:       string,
	fg_cwd:        string,
	tty_raw_enters: int,
	tty_raw_exits:  int,
	tty_raw_fail:   bool,
}

state: State

@(private = "file")
_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

DRIVER := pty.Driver{
	caps = {
		foreground_job_info = true,
		supported_signals   = {.Int, .Term, .Hup, .Kill, .Cont, .Stop, .Quit, .Winch},
		raw_posix_signals   = true,
		pixel_size          = true,
	},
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
	tty_raw_enter        = _tty_raw_enter,
	tty_raw_exit         = _tty_raw_exit,
	tty_size             = _tty_size,
}

reset :: proc() {
	state = {next_id = 1}
}

register_for_test :: proc() -> ^pty.Driver {
	reset()
	return pty.register_for_test(&DRIVER)
}

@(private = "file")
_spawn :: proc(cfg: pty.Pty_Config) -> (pty.Pty, pty.Child, pty.Pty_Error) {
	if state.spawn_err != .None do return {}, {}, state.spawn_err
	id := state.next_id
	state.next_id += 1
	return {_raw = uintptr(id)}, {_raw = uintptr(id), pid = id}, .None
}

@(private = "file")
_wait_source :: proc(p: pty.Pty) -> wait.Source {
	if !pty.pty_valid(p) do return {}
	return wait.source_make(&_OPS, p._raw)
}

@(private = "file")
_read :: proc(p: pty.Pty, buf: []u8) -> (n: int, eof: bool, would_block: bool) {
	if len(state.read_data) > 0 {
		k := copy(buf, state.read_data)
		state.read_data = state.read_data[k:]
		return k, false, false
	}
	return 0, state.read_eof, state.read_block
}

@(private = "file")
_write :: proc(p: pty.Pty, data: []u8) -> (n: int, would_block: bool, broken: bool) {
	if state.write_broken do return 0, false, true
	if state.write_block do return 0, true, false
	if len(data) == 0 do return 0, false, false
	room := len(state.written) - state.written_n
	if room == 0 do return 0, true, false
	k := min(len(data), room)
	copy(state.written[state.written_n:], data[:k])
	state.written_n += k
	return k, false, false
}

@(private = "file")
_set_size :: proc(p: pty.Pty, cols, rows, xpixel, ypixel: u16) -> bool {
	state.last_cols, state.last_rows = cols, rows
	return true
}

@(private = "file")
_children_notify :: proc(tok: wait.Wake_Token) -> bool {
	if state.notify_tok != {} do return false
	state.notify_tok = tok
	return true
}

@(private = "file")
_children_notify_stop :: proc() {
	state.notify_tok = {}
}

@(private = "file")
_signal :: proc(p: pty.Pty, child: ^pty.Child, sig: pty.Signal) -> (ok: bool, supported: bool) {
	state.signals += 1
	state.last_sig = sig
	return true, true
}

@(private = "file")
_signal_raw :: proc(p: pty.Pty, child: ^pty.Child, raw_sig: i32) -> (ok: bool, supported: bool) {
	state.signals += 1
	state.last_raw_sig = raw_sig
	return true, true
}

@(private = "file")
_foreground_pgid :: proc(p: pty.Pty) -> u32 {
	return state.fg_pgid
}

@(private = "file")
_foreground_info :: proc(p: pty.Pty, name_buf, cwd_buf: []u8) -> (pgid: u32, name: string, cwd: string) {
	kn := copy(name_buf, state.fg_name)
	kc := copy(cwd_buf, state.fg_cwd)
	return state.fg_pgid, string(name_buf[:kn]), string(cwd_buf[:kc])
}

@(private = "file")
_close :: proc(p: ^pty.Pty) {
	state.closes += 1
	p^ = {}
}

@(private = "file")
_hangup :: proc(p: ^pty.Pty, child: ^pty.Child) {
	state.hangups += 1
	if p != nil do p^ = {}
	if child != nil && pty.child_valid(child^) && (state.reap_ready || state.reap_gone) {
		child^ = {}
	}
}

@(private = "file")
_try_reap :: proc(child: ^pty.Child) -> (status: pty.Exit_Status, reaped: bool, gone: bool) {
	if state.reap_ready {
		child^ = {}
		return state.reap_status, true, false
	}
	if state.reap_gone {
		child^ = {}
		return {}, false, true
	}
	return {}, false, false
}

@(private = "file")
_child_close :: proc(child: ^pty.Child) {
	if child != nil do child^ = {}
}

@(private = "file")
_tty_raw_enter :: proc(tty: pty.Tty, saved: ^pty.Tty_Saved) -> bool {
	if state.tty_raw_fail do return false
	state.tty_raw_enters += 1
	saved.active = true
	return true
}

@(private = "file")
_tty_raw_exit :: proc(tty: pty.Tty, saved: ^pty.Tty_Saved) {
	state.tty_raw_exits += 1
	saved^ = {}
}

@(private = "file")
_tty_size :: proc(tty: pty.Tty) -> (cols, rows, xpixel, ypixel: u16, ok: bool) {
	if tty._out == 0 do return
	return state.last_cols, state.last_rows, 0, 0, state.last_cols > 0 && state.last_rows > 0
}
