package pty

// OS-neutral PTY contract facade. The program registers one OS driver at
// startup via register(); tests may swap drivers with register_for_test().

import wait "../wait"

@(private)
_driver: ^Driver

@(private = "file")
_validate_driver :: proc(d: ^Driver) {
	if d.spawn == nil do panic("pty: driver slot spawn is nil")
	if d.wait_source == nil do panic("pty: driver slot wait_source is nil")
	if d.read == nil do panic("pty: driver slot read is nil")
	if d.write == nil do panic("pty: driver slot write is nil")
	if d.set_size == nil do panic("pty: driver slot set_size is nil")
	if d.children_notify == nil do panic("pty: driver slot children_notify is nil")
	if d.children_notify_stop == nil do panic("pty: driver slot children_notify_stop is nil")
	if d.signal == nil do panic("pty: driver slot signal is nil")
	if d.signal_raw == nil do panic("pty: driver slot signal_raw is nil")
	if d.foreground_pgid == nil do panic("pty: driver slot foreground_pgid is nil")
	if d.foreground_info == nil do panic("pty: driver slot foreground_info is nil")
	if d.close == nil do panic("pty: driver slot close is nil")
	if d.hangup == nil do panic("pty: driver slot hangup is nil")
	if d.try_reap == nil do panic("pty: driver slot try_reap is nil")
	if d.child_close == nil do panic("pty: driver slot child_close is nil")
	if d.tty_raw_enter == nil do panic("pty: driver slot tty_raw_enter is nil")
	if d.tty_raw_exit == nil do panic("pty: driver slot tty_raw_exit is nil")
	if d.tty_size == nil do panic("pty: driver slot tty_size is nil")
}

@(private)
_require_driver :: proc() -> ^Driver {
	if _driver == nil do panic("pty: driver not registered")
	return _driver
}

// register binds the OS PTY driver once at startup; idempotent for the same
// driver pointer, panics on nil, missing slots, or a conflicting second driver.
register :: proc(d: ^Driver) {
	if d == nil do panic("pty: driver is nil")
	if _driver != nil && _driver != d do panic("pty: driver already registered")
	_validate_driver(d)
	_driver = d
}

// register_for_test replaces the active driver and returns the previous one
// for restoration via defer. Only safe with -define:ODIN_TEST_THREADS=1.
register_for_test :: proc(d: ^Driver) -> ^Driver {
	prev := _driver
	if d != nil do _validate_driver(d)
	_driver = d
	return prev
}

capabilities :: proc() -> Capabilities {
	return _require_driver().caps
}

spawn :: proc(cfg: Pty_Config) -> (Pty, Child, Pty_Error) {
	return _require_driver().spawn(cfg)
}

wait_source :: proc(p: Pty) -> wait.Source {
	if !pty_valid(p) do return {}
	return _require_driver().wait_source(p)
}

read :: proc(p: Pty, buf: []u8) -> (n: int, eof: bool, would_block: bool) {
	if !pty_valid(p) do return 0, true, false
	return _require_driver().read(p, buf)
}

write :: proc(p: Pty, data: []u8) -> (n: int, would_block: bool, broken: bool) {
	if !pty_valid(p) do return 0, false, true
	return _require_driver().write(p, data)
}

set_size :: proc(p: Pty, cols, rows, xpixel, ypixel: u16) -> bool {
	if !pty_valid(p) do return false
	return _require_driver().set_size(p, cols, rows, xpixel, ypixel)
}

children_notify :: proc(tok: wait.Wake_Token) -> bool {
	if tok == {} do return false
	return _require_driver().children_notify(tok)
}

children_notify_stop :: proc() {
	_require_driver().children_notify_stop()
}

signal :: proc(p: Pty, child: ^Child, sig: Signal) -> (ok: bool, supported: bool) {
	d := _require_driver()
	if child == nil || !child_valid(child^) do return false, sig in d.caps.supported_signals
	return d.signal(p, child, sig)
}

signal_raw :: proc(p: Pty, child: ^Child, raw_sig: i32) -> (ok: bool, supported: bool) {
	d := _require_driver()
	if child == nil || !child_valid(child^) do return false, d.caps.raw_posix_signals
	return d.signal_raw(p, child, raw_sig)
}

foreground_pgid :: proc(p: Pty) -> u32 {
	if !pty_valid(p) do return 0
	return _require_driver().foreground_pgid(p)
}

foreground_info :: proc(p: Pty, name_buf, cwd_buf: []u8) -> (pgid: u32, name: string, cwd: string) {
	if !pty_valid(p) do return 0, "", ""
	return _require_driver().foreground_info(p, name_buf, cwd_buf)
}

// close closes the master handle without sending any signal; safe to call twice.
close :: proc(p: ^Pty) {
	if p == nil || !pty_valid(p^) do return
	_require_driver().close(p)
}

// hangup terminates any live foreground group on p, closes p, and signals child
// only while child is still valid (unreaped).
hangup :: proc(p: ^Pty, child: ^Child) {
	if (p == nil || !pty_valid(p^)) && (child == nil || !child_valid(child^)) do return
	d := _require_driver()
	d.hangup(p, child)
}

// try_reap performs a non-blocking reap; once reaped or gone, child^ is zeroed.
try_reap :: proc(child: ^Child) -> (status: Exit_Status, reaped: bool, gone: bool) {
	if child == nil || !child_valid(child^) do return {}, false, true
	return _require_driver().try_reap(child)
}

// child_close releases child's OS handle without signalling; safe to call twice.
child_close :: proc(child: ^Child) {
	if child == nil || !child_valid(child^) do return
	_require_driver().child_close(child)
}
