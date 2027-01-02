#+build windows
package pty_windows

// Windows child process lifecycle: live handle registries (preventing UAF or
// dereferencing malformed handles), children_notify via RegisterWaitForSingleObject,
// Job Object termination, 32-bit exit codes via GetExitCodeProcess, and hangup.

import "base:runtime"
import "core:sync"
import windows "core:sys/windows"
import wait "../../../wait"
import pty "../.."

@(private = "package")
_Win_Child :: struct {
	allocator: runtime.Allocator,
	hProcess:  windows.HANDLE,
	hJob:      windows.HANDLE,
	pid:       u32,
	exit_wait: windows.HANDLE,
}

@(private = "file")
_MAX_LIVE :: 1024

@(private = "file")
_wait_drain_mu: sync.Mutex // outer lock: serializes UnregisterWaitEx vs CloseHandle(hProcess)
@(private = "file")
_reg_mu: sync.Mutex // inner lock: guards _live_ptys, _live_children, _notify_active
@(private = "file")
_live_ptys: [_MAX_LIVE]^_Win_Pty
@(private = "file")
_live_pty_n: int
@(private = "file")
_live_children: [_MAX_LIVE]^_Win_Child
@(private = "file")
_live_child_n: int
@(private = "file")
_notify_tok: uintptr // atomic Wake_Token._raw
@(private = "file")
_notify_active: bool

@(private = "package")
_pty_and_child_register :: proc(wp: ^_Win_Pty, wc: ^_Win_Child) -> bool {
	sync.mutex_lock(&_reg_mu)
	defer sync.mutex_unlock(&_reg_mu)
	if _live_pty_n >= _MAX_LIVE || _live_child_n >= _MAX_LIVE do return false
	_live_ptys[_live_pty_n] = wp
	_live_pty_n += 1
	_live_children[_live_child_n] = wc
	_live_child_n += 1
	if _notify_active && wc.hProcess != nil && wc.exit_wait == nil {
		_ = windows.RegisterWaitForSingleObject(
			&wc.exit_wait,
			wc.hProcess,
			_on_child_exit,
			nil,
			windows.INFINITE,
			windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
		)
	}
	return true
}

@(private = "package")
_pty_lookup :: proc(p: pty.Pty) -> ^_Win_Pty {
	if p._raw == 0 do return nil
	want := (^_Win_Pty)(p._raw)
	sync.mutex_lock(&_reg_mu)
	defer sync.mutex_unlock(&_reg_mu)
	for i in 0 ..< _live_pty_n {
		if _live_ptys[i] == want do return want
	}
	return nil
}

@(private = "package")
_pty_remove :: proc(p: pty.Pty) -> ^_Win_Pty {
	if p._raw == 0 do return nil
	want := (^_Win_Pty)(p._raw)
	sync.mutex_lock(&_reg_mu)
	defer sync.mutex_unlock(&_reg_mu)
	for i in 0 ..< _live_pty_n {
		if _live_ptys[i] == want {
			_live_pty_n -= 1
			_live_ptys[i] = _live_ptys[_live_pty_n]
			_live_ptys[_live_pty_n] = nil
			return want
		}
	}
	return nil
}

@(private = "file")
_on_child_exit :: proc "system" (_: windows.PVOID, _: windows.BOOLEAN) {
	context = runtime.default_context()
	tok := wait.Wake_Token{_raw = sync.atomic_load(&_notify_tok)}
	wait.wake_signal(tok)
}

@(private = "file")
_child_lookup :: proc(c: pty.Child) -> ^_Win_Child {
	if c._raw == 0 || c.pid == 0 do return nil
	want := (^_Win_Child)(c._raw)
	sync.mutex_lock(&_reg_mu)
	defer sync.mutex_unlock(&_reg_mu)
	for i in 0 ..< _live_child_n {
		cur := _live_children[i]
		if cur == want && cur.pid == c.pid do return cur
	}
	return nil
}

@(private = "file")
_child_remove :: proc(c: pty.Child) -> ^_Win_Child {
	if c._raw == 0 || c.pid == 0 do return nil
	want := (^_Win_Child)(c._raw)
	sync.mutex_lock(&_reg_mu)
	defer sync.mutex_unlock(&_reg_mu)
	for i in 0 ..< _live_child_n {
		cur := _live_children[i]
		if cur == want && cur.pid == c.pid {
			_live_child_n -= 1
			_live_children[i] = _live_children[_live_child_n]
			_live_children[_live_child_n] = nil
			return cur
		}
	}
	return nil
}

@(private = "file")
_child_destroy :: proc(wc: ^_Win_Child, disarm_kill_on_close := false) {
	if wc == nil do return
	sync.mutex_lock(&_wait_drain_mu)
	if wc.exit_wait != nil {
		_ = windows.UnregisterWaitEx(wc.exit_wait, windows.INVALID_HANDLE_VALUE)
		wc.exit_wait = nil
	}
	if wc.hProcess != nil {
		windows.CloseHandle(wc.hProcess)
		wc.hProcess = nil
	}
	sync.mutex_unlock(&_wait_drain_mu)
	if wc.hJob != nil {
		if disarm_kill_on_close {
			limits: JOBOBJECT_EXTENDED_LIMIT_INFORMATION
			if QueryInformationJobObject(wc.hJob, JobObjectExtendedLimitInformation, &limits, size_of(limits), nil) {
				limits.BasicLimitInformation.LimitFlags &= ~JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
				_ = SetInformationJobObject(wc.hJob, JobObjectExtendedLimitInformation, &limits, size_of(limits))
			}
		}
		windows.CloseHandle(wc.hJob)
		wc.hJob = nil
	}
	free(wc, wc.allocator)
}

@(private = "package")
_children_notify :: proc(tok: wait.Wake_Token) -> bool {
	if tok == {} do return false
	sync.mutex_lock(&_reg_mu)
	defer sync.mutex_unlock(&_reg_mu)
	if _notify_active do return false
	sync.atomic_store(&_notify_tok, tok._raw)
	_notify_active = true
	for i in 0 ..< _live_child_n {
		wc := _live_children[i]
		if wc.hProcess != nil && wc.exit_wait == nil {
			_ = windows.RegisterWaitForSingleObject(
				&wc.exit_wait,
				wc.hProcess,
				_on_child_exit,
				nil,
				windows.INFINITE,
				windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
			)
		}
	}
	return true
}

@(private = "package")
_children_notify_stop :: proc() {
	sync.atomic_store(&_notify_tok, 0)
	waits: [_MAX_LIVE]windows.HANDLE
	wn := 0
	sync.mutex_lock(&_wait_drain_mu)
	defer sync.mutex_unlock(&_wait_drain_mu)
	sync.mutex_lock(&_reg_mu)
	_notify_active = false
	for i in 0 ..< _live_child_n {
		wc := _live_children[i]
		if wc.exit_wait != nil {
			if wn < _MAX_LIVE {
				waits[wn] = wc.exit_wait
				wn += 1
			}
			wc.exit_wait = nil
		}
	}
	sync.mutex_unlock(&_reg_mu)
	for i in 0 ..< wn {
		_ = windows.UnregisterWaitEx(waits[i], windows.INVALID_HANDLE_VALUE)
	}
}

@(private = "package")
_signal :: proc(p: pty.Pty, child: ^pty.Child, sig: pty.Signal) -> (ok: bool, supported: bool) {
	supported = sig in CAPS.supported_signals
	if !supported do return false, false
	if child == nil do return false, true
	wc := _child_lookup(child^)
	if wc == nil do return false, true

	switch sig {
	case .Int:
		if pty.pty_valid(p) {
			ctrl_c := [1]u8{0x03}
			n, _, broken := _write(p, ctrl_c[:])
			return n == 1 && !broken, true
		}
		return false, true
	case .Term, .Hup, .Kill:
		if wc.hJob != nil {
			return bool(TerminateJobObject(wc.hJob, 1)), true
		}
		if wc.hProcess != nil {
			return bool(windows.TerminateProcess(wc.hProcess, 1)), true
		}
		return false, true
	case .Cont, .Stop, .Quit, .Winch:
		return false, false
	}
	return false, false
}

@(private = "package")
_signal_raw :: proc(p: pty.Pty, child: ^pty.Child, raw_sig: i32) -> (ok: bool, supported: bool) {
	_ = p
	_ = child
	_ = raw_sig
	return false, false
}

@(private = "package")
_foreground_pgid :: proc(p: pty.Pty) -> u32 {
	_ = p
	return 0
}

@(private = "package")
_foreground_info :: proc(p: pty.Pty, name_buf, cwd_buf: []u8) -> (pgid: u32, name: string, cwd: string) {
	_ = p
	_ = name_buf
	_ = cwd_buf
	return 0, "", ""
}

@(private = "package")
_hangup :: proc(p: ^pty.Pty, child: ^pty.Child) {
	// Terminate the Job Object first (if child is still live/unreaped) so every
	// descendant exits immediately and cannot hold ConPTY open.
	if child != nil {
		if wc := _child_lookup(child^); wc != nil {
			if wc.hJob != nil {
				_ = TerminateJobObject(wc.hJob, 1)
			} else if wc.hProcess != nil {
				_ = windows.TerminateProcess(wc.hProcess, 1)
			}
		}
	}
	if p != nil do _close(p)
	if child != nil {
		_, _, _ = _try_reap(child)
	}
}

@(private = "package")
_try_reap :: proc(child: ^pty.Child) -> (status: pty.Exit_Status, reaped: bool, gone: bool) {
	if child == nil do return {}, false, true
	wc := _child_lookup(child^)
	if wc == nil {
		child^ = {}
		return {}, false, true
	}
	if wc.hProcess == nil {
		removed := _child_remove(child^)
		child^ = {}
		_child_destroy(removed)
		return {}, false, true
	}

	res := windows.WaitForSingleObject(wc.hProcess, 0)
	if res == windows.WAIT_TIMEOUT do return {}, false, false
	if res != windows.WAIT_OBJECT_0 {
		removed := _child_remove(child^)
		child^ = {}
		_child_destroy(removed)
		return {}, false, true
	}

	code: windows.DWORD
	if !windows.GetExitCodeProcess(wc.hProcess, &code) {
		code = 0
	}
	removed := _child_remove(child^)
	child^ = {}
	_child_destroy(removed)
	return {kind = .Exited, code = transmute(i32)code, raw_signal = 0}, true, false
}

@(private = "package")
_child_close :: proc(child: ^pty.Child) {
	if child == nil do return
	wc := _child_remove(child^)
	child^ = {}
	// Contract: child_close releases OS handles without signalling a live child.
	_child_destroy(wc, disarm_kill_on_close = true)
}
