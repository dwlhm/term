#+build windows
package pty_windows

// Overlapped named-pipe I/O and ConPTY teardown for Windows PTY masters.
//
// Per Microsoft Learn (CreatePseudoConsole / ReleasePseudoConsole / ClosePseudoConsole):
// - ConPTY's own pipe ends (hInput, hOutput) MUST be synchronous (no FILE_FLAG_OVERLAPPED).
// - Term's ends (out_pipe, in_pipe) use FILE_FLAG_OVERLAPPED so wait.Poll_Set
//   integrates via Source_Ops.arm/disarm + RegisterWaitForSingleObject without
//   blocking reader threads or steady-state allocations.
// - On Windows 11 24H2 / Server 2025 (build 26100+), ReleasePseudoConsole lets
//   ConPTY flush and close hOutput automatically once all client processes exit.
// - On pre-26100 (e.g. windows-2022), a helper thread waits for the Job Object's
//   active process count to reach 0 and invokes ClosePseudoConsole on that helper
//   thread while the caller keeps draining out_pipe, preventing both deadlocks
//   and loss of final output.
// - Closing a master cancels and closes out_pipe/in_pipe BEFORE waiting for
//   ClosePseudoConsole so even a completely full unread output pipe never hangs.

import "base:runtime"
import "core:fmt"
import "core:sync"
import windows "core:sys/windows"
import "core:unicode/utf16"
import wait "../../../wait"
import pty "../.."

@(private = "package")
_PTY_BUF_SIZE :: 64 * 1024

@(private = "package")
_IOCP_KEY_JOB :: windows.ULONG_PTR(1)
@(private = "package")
_IOCP_KEY_SHUTDOWN :: windows.ULONG_PTR(2)

@(private = "file")
_CLOSER_POOL_MAX :: 1024

// _Conpty_Closer lives in a static pool with a 2-owner refcount (master _Win_Pty
// and pre-26100 _conpty_watch_thread) so pty.close() can detach the helper
// thread on pre-26100 Windows without hanging when a live child still holds
// conhost.exe open, and without leaking heap memory or racing with set_size().
@(private = "package")
_Conpty_Closer :: struct {
	hpc:        HPCON,
	hpc_closed: b32, // atomic: ClosePseudoConsole called at most once
	hpc_refs:   u32, // atomic: in-flight ResizePseudoConsole calls
	owners:     u32, // atomic: 1 (26100+) or 2 (master + pre-26100 helper thread)
	job_iocp:   windows.HANDLE,
	job_watch:  windows.HANDLE,
	allocated:  bool,
}

@(private = "file")
_closer_mu: sync.Mutex
@(private = "file")
_closer_pool: [_CLOSER_POOL_MAX]_Conpty_Closer

@(private = "package")
_closer_alloc :: proc(hpc: HPCON, job_iocp, job_watch: windows.HANDLE, owners: u32) -> ^_Conpty_Closer {
	sync.mutex_lock(&_closer_mu)
	defer sync.mutex_unlock(&_closer_mu)
	for &slot in _closer_pool {
		if slot.allocated do continue
		slot = {
			hpc       = hpc,
			owners    = owners,
			job_iocp  = job_iocp,
			job_watch = job_watch,
			allocated = true,
		}
		return &slot
	}
	return nil
}

@(private = "package")
_closer_release :: proc(c: ^_Conpty_Closer) {
	if c == nil do return
	if sync.atomic_sub(&c.owners, 1) != 1 do return
	iocp := c.job_iocp
	watch := c.job_watch
	c.hpc = nil
	c.job_iocp = nil
	c.job_watch = nil
	if iocp != nil do windows.CloseHandle(iocp)
	if watch != nil do windows.CloseHandle(watch)
	sync.mutex_lock(&_closer_mu)
	c.allocated = false
	sync.mutex_unlock(&_closer_mu)
}

@(private = "package")
_Win_Pty :: struct {
	allocator:     runtime.Allocator,
	closer:        ^_Conpty_Closer,
	out_pipe:      windows.HANDLE, // Term reads from ConPTY (overlapped inbound)
	in_pipe:       windows.HANDLE, // Term writes to ConPTY (overlapped outbound)
	close_thread:  windows.HANDLE, // pre-26100 ConPTY close helper thread
	released:      bool,           // true when ReleasePseudoConsole succeeded (26100+)

	mu:            sync.Mutex,
	waker:         wait.Wake_Token,
	read_ov:       windows.OVERLAPPED,
	read_ev:       windows.HANDLE,
	read_wait:     windows.HANDLE,
	read_buf:      [_PTY_BUF_SIZE]u8,
	read_off:      int,
	read_len:      int,
	read_pending:  bool,
	read_done:     bool,
	read_eof:      bool,
	read_err:      bool,

	write_ov:      windows.OVERLAPPED,
	write_ev:      windows.HANDLE,
	write_wait:    windows.HANDLE,
	write_buf:     [_PTY_BUF_SIZE]u8,
	write_pending: bool,
	write_done:    bool,
	write_err:     bool,
	closed:        bool,
}

@(private = "file")
_PTY_OPS := wait.Source_Ops{
	arm    = _pty_arm,
	disarm = _pty_disarm,
}

@(private = "file")
_pty_pipe_seq: u64

@(private = "file")
_is_eof_error :: proc "contextless" (e: windows.DWORD) -> bool {
	return e == windows.ERROR_BROKEN_PIPE || e == windows.ERROR_HANDLE_EOF || e == windows.ERROR_NO_DATA
}

// _make_conpty_pipe creates a unidirectional named pipe pair whose Term end
// uses FILE_FLAG_OVERLAPPED and whose ConPTY end is synchronous.
@(private = "package")
_make_conpty_pipe :: proc(inbound: bool) -> (term_h, conpty_h: windows.HANDLE, ok: bool) {
	seq := sync.atomic_add(&_pty_pipe_seq, 1) + 1
	name_buf: [128]u8
	name_str := fmt.bprintf(name_buf[:], `\\.\pipe\term-pty-%d-%d`, windows.GetCurrentProcessId(), seq)
	wname: [129]u16
	wn := utf16.encode_string(wname[:len(wname) - 1], name_str)
	wname[wn] = 0

	access := (windows.PIPE_ACCESS_INBOUND if inbound else windows.PIPE_ACCESS_OUTBOUND) |
		windows.FILE_FLAG_OVERLAPPED |
		windows.FILE_FLAG_FIRST_PIPE_INSTANCE
	srv := windows.CreateNamedPipeW(
		cstring16(&wname[0]),
		access,
		windows.PIPE_TYPE_BYTE | windows.PIPE_READMODE_BYTE | windows.PIPE_WAIT | windows.PIPE_REJECT_REMOTE_CLIENTS,
		1,
		_PTY_BUF_SIZE,
		_PTY_BUF_SIZE,
		0,
		nil,
	)
	if srv == windows.INVALID_HANDLE_VALUE do return nil, nil, false

	conn_ev := windows.CreateEventW(nil, true, false, nil)
	if conn_ev == nil {
		windows.CloseHandle(srv)
		return nil, nil, false
	}
	defer windows.CloseHandle(conn_ev)

	conn_ov := windows.OVERLAPPED{hEvent = conn_ev}
	conn_pending := false
	if !windows.ConnectNamedPipe(srv, &conn_ov) {
		le := windows.GetLastError()
		if le == windows.ERROR_IO_PENDING {
			conn_pending = true
		} else if le != windows.ERROR_PIPE_CONNECTED {
			windows.CloseHandle(srv)
			return nil, nil, false
		}
	}

	cli_access := windows.DWORD(windows.GENERIC_WRITE) if inbound else windows.DWORD(windows.GENERIC_READ)
	cli := windows.CreateFileW(
		cstring16(&wname[0]),
		cli_access,
		0,
		nil,
		windows.OPEN_EXISTING,
		0, // Synchronous handle required by CreatePseudoConsole.
		nil,
	)
	if cli == windows.INVALID_HANDLE_VALUE {
		if conn_pending {
			_ = windows.CancelIoEx(srv, &conn_ov)
			dummy: windows.DWORD
			_ = windows.GetOverlappedResult(srv, &conn_ov, &dummy, true)
		}
		windows.CloseHandle(srv)
		return nil, nil, false
	}

	if conn_pending {
		dummy: windows.DWORD
		if !windows.GetOverlappedResult(srv, &conn_ov, &dummy, true) {
			windows.CloseHandle(cli)
			windows.CloseHandle(srv)
			return nil, nil, false
		}
	}
	return srv, cli, true
}

@(private = "package")
_close_hpc_once :: proc "contextless" (c: ^_Conpty_Closer) {
	if c == nil || c.hpc == nil do return
	if sync.atomic_exchange(&c.hpc_closed, true) do return
	for sync.atomic_load(&c.hpc_refs) > 0 {
		windows.Sleep(0)
	}
	ClosePseudoConsole(c.hpc)
}

// _conpty_watch_thread runs on pre-26100 Windows to call ClosePseudoConsole
// as soon as every process in the Job Object exits (while out_pipe is still
// being drained by the caller) or immediately on explicit master close.
@(private = "package")
_conpty_watch_thread :: proc "system" (param: rawptr) -> windows.DWORD {
	context = runtime.default_context()
	c := (^_Conpty_Closer)(param)
	if c == nil do return 0

	for {
		msg: windows.DWORD
		key: windows.ULONG_PTR
		ov: ^windows.OVERLAPPED
		ok := windows.GetQueuedCompletionStatus(c.job_iocp, &msg, &key, &ov, 50)
		if ok {
			if key == _IOCP_KEY_SHUTDOWN do break
			if key == _IOCP_KEY_JOB && msg == JOB_OBJECT_MSG_ACTIVE_PROCESS_ZERO do break
		} else {
			le := windows.GetLastError()
			if le != windows.WAIT_TIMEOUT do break
			if c.job_watch != nil {
				acct: JOBOBJECT_BASIC_ACCOUNTING_INFORMATION
				if QueryInformationJobObject(c.job_watch, JobObjectBasicAccountingInformation, &acct, size_of(acct), nil) {
					if acct.TotalProcesses > 0 && acct.ActiveProcesses == 0 do break
				}
			}
		}
	}

	_close_hpc_once(c)
	_closer_release(c)
	return 0
}

@(private = "file")
_on_pty_read_done :: proc "system" (ctx: windows.PVOID, _: windows.BOOLEAN) {
	context = runtime.default_context()
	p := (^_Win_Pty)(ctx)
	sync.mutex_lock(&p.mu)
	p.read_done = true
	tok := p.waker
	sync.mutex_unlock(&p.mu)
	wait.wake_signal(tok)
}

@(private = "file")
_on_pty_write_done :: proc "system" (ctx: windows.PVOID, _: windows.BOOLEAN) {
	context = runtime.default_context()
	p := (^_Win_Pty)(ctx)
	sync.mutex_lock(&p.mu)
	p.write_done = true
	tok := p.waker
	sync.mutex_unlock(&p.mu)
	wait.wake_signal(tok)
}

@(private = "file")
_collect_read_locked :: proc(p: ^_Win_Pty) -> (old_wait: windows.HANDLE) {
	if !p.read_pending || !p.read_done do return nil
	old_wait = p.read_wait
	p.read_wait = nil
	n: windows.DWORD
	ok := windows.GetOverlappedResult(p.out_pipe, &p.read_ov, &n, false)
	p.read_pending = false
	p.read_done = false
	if ok {
		if n > 0 {
			p.read_off = 0
			p.read_len = int(n)
		} else {
			p.read_eof = true
		}
	} else {
		le := windows.GetLastError()
		if _is_eof_error(le) {
			p.read_eof = true
		} else {
			p.read_err = true
		}
	}
	return old_wait
}

@(private = "file")
_collect_write_locked :: proc(p: ^_Win_Pty) -> (old_wait: windows.HANDLE) {
	if !p.write_pending || !p.write_done do return nil
	old_wait = p.write_wait
	p.write_wait = nil
	n: windows.DWORD
	ok := windows.GetOverlappedResult(p.in_pipe, &p.write_ov, &n, false)
	p.write_pending = false
	p.write_done = false
	if !ok do p.write_err = true
	return old_wait
}

@(private = "file")
_pty_arm :: proc(raw: uintptr, waker: wait.Wake_Token, want: wait.Want) -> (ready: wait.Want, ended: wait.Ended_Reason, err: wait.Error) {
	p := (^_Win_Pty)(raw)
	if p == nil do return {}, .Invalid, .Bad_Opts

	sync.mutex_lock(&p.mu)
	if p.closed {
		sync.mutex_unlock(&p.mu)
		return {}, .Invalid, .None
	}
	old_rw := _collect_read_locked(p)
	old_ww := _collect_write_locked(p)
	sync.mutex_unlock(&p.mu)

	if old_rw != nil do _ = windows.UnregisterWaitEx(old_rw, windows.INVALID_HANDLE_VALUE)
	if old_ww != nil do _ = windows.UnregisterWaitEx(old_ww, windows.INVALID_HANDLE_VALUE)

	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	if p.closed do return {}, .Invalid, .None
	p.waker = waker

	if p.read_len > p.read_off {
		if .Readable in want do ready += {.Readable}
	} else if p.read_eof {
		ended = .Hangup
	} else if p.read_err {
		ended = .Error
	} else if .Readable in want && !p.read_pending {
		_ = windows.ResetEvent(p.read_ev)
		p.read_ov = {hEvent = p.read_ev}
		n: windows.DWORD
		if windows.ReadFile(p.out_pipe, &p.read_buf[0], windows.DWORD(len(p.read_buf)), &n, &p.read_ov) {
			if n > 0 {
				p.read_off = 0
				p.read_len = int(n)
				ready += {.Readable}
			} else {
				p.read_eof = true
				ended = .Hangup
			}
		} else {
			le := windows.GetLastError()
			if le == windows.ERROR_IO_PENDING {
				p.read_pending = true
				p.read_done = false
				if !windows.RegisterWaitForSingleObject(
					&p.read_wait,
					p.read_ev,
					_on_pty_read_done,
					p,
					windows.INFINITE,
					windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
				) {
					p.read_err = true
					ended = .Error
				}
			} else if _is_eof_error(le) {
				p.read_eof = true
				ended = .Hangup
			} else {
				p.read_err = true
				ended = .Error
			}
		}
	}

	if .Writable in want {
		if p.write_err {
			if ended == .None do ended = .Hangup
		} else if !p.write_pending {
			ready += {.Writable}
		}
	}

	return ready, ended, .None
}

@(private = "file")
_pty_disarm :: proc(raw: uintptr) {
	p := (^_Win_Pty)(raw)
	if p == nil do return
	sync.mutex_lock(&p.mu)
	p.waker = {}
	sync.mutex_unlock(&p.mu)
}

@(private = "package")
_wait_source :: proc(p: pty.Pty) -> wait.Source {
	wp := _pty_lookup(p)
	if wp == nil do return {}
	return wait.source_make(&_PTY_OPS, uintptr(wp))
}

@(private = "package")
_read :: proc(p: pty.Pty, buf: []u8) -> (n: int, eof: bool, would_block: bool) {
	wp := _pty_lookup(p)
	if wp == nil do return 0, true, false
	if len(buf) == 0 do return 0, false, false

	sync.mutex_lock(&wp.mu)
	old_rw := _collect_read_locked(wp)
	sync.mutex_unlock(&wp.mu)
	if old_rw != nil do _ = windows.UnregisterWaitEx(old_rw, windows.INVALID_HANDLE_VALUE)

	sync.mutex_lock(&wp.mu)
	defer sync.mutex_unlock(&wp.mu)
	if wp.closed do return 0, true, false
	if wp.read_len > wp.read_off {
		k := copy(buf, wp.read_buf[wp.read_off:wp.read_len])
		wp.read_off += k
		if wp.read_off == wp.read_len do wp.read_off, wp.read_len = 0, 0
		return k, false, false
	}
	if wp.read_eof || wp.read_err do return 0, true, false
	if wp.read_pending do return 0, false, true

	_ = windows.ResetEvent(wp.read_ev)
	wp.read_ov = {hEvent = wp.read_ev}
	got: windows.DWORD
	if windows.ReadFile(wp.out_pipe, &wp.read_buf[0], windows.DWORD(len(wp.read_buf)), &got, &wp.read_ov) {
		if got == 0 {
			wp.read_eof = true
			return 0, true, false
		}
		k := copy(buf, wp.read_buf[:int(got)])
		if k < int(got) {
			wp.read_off = k
			wp.read_len = int(got)
		}
		return k, false, false
	}
	le := windows.GetLastError()
	if le == windows.ERROR_IO_PENDING {
		wp.read_pending = true
		wp.read_done = false
		if !windows.RegisterWaitForSingleObject(
			&wp.read_wait,
			wp.read_ev,
			_on_pty_read_done,
			wp,
			windows.INFINITE,
			windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
		) {
			wp.read_err = true
			return 0, true, false
		}
		return 0, false, true
	}
	wp.read_eof = true
	return 0, true, false
}

@(private = "package")
_write :: proc(p: pty.Pty, data: []u8) -> (n: int, would_block: bool, broken: bool) {
	wp := _pty_lookup(p)
	if wp == nil do return 0, false, true
	if len(data) == 0 do return 0, false, false

	sync.mutex_lock(&wp.mu)
	old_ww := _collect_write_locked(wp)
	sync.mutex_unlock(&wp.mu)
	if old_ww != nil do _ = windows.UnregisterWaitEx(old_ww, windows.INVALID_HANDLE_VALUE)

	sync.mutex_lock(&wp.mu)
	defer sync.mutex_unlock(&wp.mu)
	if wp.closed || wp.write_err do return 0, false, true
	if wp.write_pending do return 0, true, false

	k := min(len(data), len(wp.write_buf))
	copy(wp.write_buf[:k], data[:k])
	_ = windows.ResetEvent(wp.write_ev)
	wp.write_ov = {hEvent = wp.write_ev}
	written: windows.DWORD
	if windows.WriteFile(wp.in_pipe, &wp.write_buf[0], windows.DWORD(k), &written, &wp.write_ov) {
		return int(written), false, false
	}
	le := windows.GetLastError()
	if le == windows.ERROR_IO_PENDING {
		wp.write_pending = true
		wp.write_done = false
		if !windows.RegisterWaitForSingleObject(
			&wp.write_wait,
			wp.write_ev,
			_on_pty_write_done,
			wp,
			windows.INFINITE,
			windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
		) {
			wp.write_err = true
			return 0, false, true
		}
		return k, false, false
	}
	wp.write_err = true
	return 0, false, true
}

@(private = "package")
_set_size :: proc(p: pty.Pty, cols, rows, xpixel, ypixel: u16) -> bool {
	_ = xpixel
	_ = ypixel
	wp := _pty_lookup(p)
	if wp == nil || wp.closer == nil || wp.closer.hpc == nil do return false
	c := wp.closer
	sync.atomic_add(&c.hpc_refs, 1)
	defer sync.atomic_sub(&c.hpc_refs, 1)
	if sync.atomic_load(&c.hpc_closed) do return false
	cc := windows.SHORT(clamp(int(cols), 1, int(max(windows.SHORT))))
	rr := windows.SHORT(clamp(int(rows), 1, int(max(windows.SHORT))))
	return ResizePseudoConsole(c.hpc, windows.COORD{X = cc, Y = rr}) >= 0
}

@(private = "package")
_close :: proc(p: ^pty.Pty) {
	if p == nil do return
	wp := _pty_remove(p^)
	p^ = {}
	if wp == nil do return

	sync.mutex_lock(&wp.mu)
	wp.closed = true
	wp.waker = {}
	out_h := wp.out_pipe
	in_h := wp.in_pipe
	sync.mutex_unlock(&wp.mu)

	// Cancel all pending overlapped I/O first.
	if out_h != nil do _ = windows.CancelIoEx(out_h, nil)
	if in_h != nil do _ = windows.CancelIoEx(in_h, nil)

	sync.mutex_lock(&wp.mu)
	rw := wp.read_wait
	wp.read_wait = nil
	ww := wp.write_wait
	wp.write_wait = nil
	rp := wp.read_pending
	wp_pend := wp.write_pending
	sync.mutex_unlock(&wp.mu)

	if rw != nil do _ = windows.UnregisterWaitEx(rw, windows.INVALID_HANDLE_VALUE)
	if ww != nil do _ = windows.UnregisterWaitEx(ww, windows.INVALID_HANDLE_VALUE)

	dummy: windows.DWORD
	if rp && out_h != nil do _ = windows.GetOverlappedResult(out_h, &wp.read_ov, &dummy, true)
	if wp_pend && in_h != nil do _ = windows.GetOverlappedResult(in_h, &wp.write_ov, &dummy, true)

	// Close both pipe ends BEFORE ClosePseudoConsole so conhost.exe cannot block
	// waiting for a full output pipe to be drained (pre-26100 deadlock avoidance).
	if wp.read_ev != nil do windows.CloseHandle(wp.read_ev)
	if wp.write_ev != nil do windows.CloseHandle(wp.write_ev)
	if out_h != nil do windows.CloseHandle(out_h)
	if in_h != nil do windows.CloseHandle(in_h)
	wp.out_pipe = nil
	wp.in_pipe = nil

	closer := wp.closer
	th := wp.close_thread
	free(wp, wp.allocator)

	// On pre-26100 Windows, ClosePseudoConsole blocks until conhost.exe and all
	// attached clients exit. Signal the helper thread and wait briefly; if a
	// live child still holds conhost open, detach the helper thread so close()
	// never hangs, and let the 2-owner refcount free handles once it finishes.
	if th != nil {
		if closer != nil && closer.job_iocp != nil {
			_ = windows.PostQueuedCompletionStatus(closer.job_iocp, 0, _IOCP_KEY_SHUTDOWN, nil)
		}
		_ = windows.WaitForSingleObject(th, 50)
		windows.CloseHandle(th)
		_closer_release(closer)
	} else {
		_close_hpc_once(closer)
		_closer_release(closer)
	}
}
