package pty

// Pseudo-terminals for a process that runs programs on them: spawn a program
// on a fresh PTY, read/write/resize it, signal and describe its foreground job,
// close or hang it up, reap its child, and observe child exits through a
// wait.Wake_Token. No thread, no ring, no policy: the caller polls the master,
// and the program's environment is the caller's to compose (Pty_Config.env).

import wait "../wait"

Pty_Error :: enum {
	None,
	Master_Open_Failed,
	Slave_Open_Failed,
	Fork_Failed,
	// An env entry has no '=' or an empty key: execve would pass it on as is.
	Invalid_Env,
	// The program is not found on the child's PATH, is not a regular file or
	// may not be executed: no child is made (law P7).
	Exec_Failed,
	Unsupported,
}

Pty_Config :: struct {
	// The program: an absolute or relative path, or a bare name looked up on
	// env's PATH. Empty: env's SHELL (else the driver's default shell) as a
	// login shell.
	shell:  string,
	argv:   []string,
	cwd:    string,
	rows:   int,
	cols:   int,
	xpixel: int,
	ypixel: int,
	// The program's whole environment, one KEY=value each, passed on as given:
	// nothing of this process's own environment is added.
	env:    []string,
}

// Pty: opaque master PTY handle. Zero value = invalid (Unix stores fd + 1).
Pty :: struct {
	_raw: uintptr,
}

// Child: opaque child process handle, kept separate from Pty so reaping and
// master EOF are independent. Zero value = invalid; try_reap zeroes it once
// the child is reaped or gone so a reaped pid is never signalled again.
Child :: struct {
	_raw: uintptr,
	pid:  u32,
}

// Tty: opaque handle to the host terminal (in and/or out). Zero = invalid.
Tty :: struct {
	_in:  uintptr,
	_out: uintptr,
}

// Tty_Saved: opaque saved terminal state for tty_raw_enter / tty_raw_exit.
Tty_Saved :: struct {
	_opaque: [128]u8,
	active:  bool,
}

Exit_Kind :: enum u8 {
	Exited,
	Signaled,
}

Exit_Status :: struct {
	kind:       Exit_Kind,
	code:       i32, // 0..255 on Unix, full 32-bit exit code on Windows, 128+raw_signal if Signaled
	raw_signal: i32, // OS signal number when kind == .Signaled, else 0
}

Signal :: enum u8 {
	Int,
	Term,
	Hup,
	Kill,
	Cont,
	Stop,
	Quit,
	Winch,
}

Capabilities :: struct {
	foreground_job_info: bool,
	supported_signals:   bit_set[Signal],
	raw_posix_signals:   bool,
	pixel_size:          bool,
}

Driver :: struct {
	caps:                 Capabilities,
	spawn:                proc(cfg: Pty_Config) -> (Pty, Child, Pty_Error),
	wait_source:          proc(p: Pty) -> wait.Source,
	read:                 proc(p: Pty, buf: []u8) -> (n: int, eof: bool, would_block: bool),
	write:                proc(p: Pty, data: []u8) -> (n: int, would_block: bool, broken: bool),
	set_size:             proc(p: Pty, cols, rows, xpixel, ypixel: u16) -> bool,
	children_notify:      proc(tok: wait.Wake_Token) -> bool,
	children_notify_stop: proc(),
	signal:               proc(p: Pty, child: ^Child, sig: Signal) -> (ok: bool, supported: bool),
	signal_raw:           proc(p: Pty, child: ^Child, raw_sig: i32) -> (ok: bool, supported: bool),
	foreground_pgid:      proc(p: Pty) -> u32,
	foreground_info:      proc(p: Pty, name_buf, cwd_buf: []u8) -> (pgid: u32, name: string, cwd: string),
	close:                proc(p: ^Pty),
	hangup:               proc(p: ^Pty, child: ^Child),
	try_reap:             proc(child: ^Child) -> (status: Exit_Status, reaped: bool, gone: bool),
	child_close:          proc(child: ^Child),
	tty_raw_enter:        proc(tty: Tty, saved: ^Tty_Saved) -> bool,
	tty_raw_exit:         proc(tty: Tty, saved: ^Tty_Saved),
	tty_size:             proc(tty: Tty) -> (cols, rows, xpixel, ypixel: u16, ok: bool),
}

pty_valid :: proc "contextless" (p: Pty) -> bool {
	return p._raw != 0
}

child_valid :: proc "contextless" (c: Child) -> bool {
	return c._raw != 0
}

tty_valid :: proc "contextless" (t: Tty) -> bool {
	return t._in != 0 || t._out != 0
}

tty_raw_handles :: proc "contextless" (t: Tty) -> (in_h, out_h: uintptr) {
	return t._in, t._out
}
