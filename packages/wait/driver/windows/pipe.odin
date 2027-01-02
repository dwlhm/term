#+build windows
package wait_windows

// Overlapped named-pipe wait.Source for Windows using OVERLAPPED ReadFile /
// WriteFile + RegisterWaitForSingleObject(WT_EXECUTEONLYONCE).
//
// Invariants (specs/wait-pty.md):
// - Not permanently bound to one Poll_Set: arm() updates waker, disarm() clears
//   it without cancelling in-flight I/O so buffered or arriving bytes are never
//   lost across unwatch() or moving to another Poll_Set.
// - pipe_close() cancels in-flight I/O with CancelIoEx, drains every registered
//   wait callback with UnregisterWaitEx(..., INVALID_HANDLE_VALUE) outside the
//   mutex, and waits for GetOverlappedResult(..., true) before closing handles
//   so OVERLAPPED structs and buffers can be freed safely right after return.

import "base:runtime"
import "core:fmt"
import "core:sync"
import windows "core:sys/windows"
import "core:unicode/utf16"
import wait "../.."

PIPE_BUF_SIZE :: 64 * 1024

Pipe :: struct {
	handle:        windows.HANDLE,
	mu:            sync.Mutex,
	waker:         wait.Wake_Token,
	read_ov:       windows.OVERLAPPED,
	read_ev:       windows.HANDLE,
	read_wait:     windows.HANDLE,
	read_buf:      [PIPE_BUF_SIZE]u8,
	read_off:      int,
	read_len:      int,
	read_pending:  bool,
	read_done:     bool,
	read_eof:      bool,
	read_err:      bool,
	write_ov:      windows.OVERLAPPED,
	write_ev:      windows.HANDLE,
	write_wait:    windows.HANDLE,
	write_buf:     [PIPE_BUF_SIZE]u8,
	write_pending: bool,
	write_done:    bool,
	write_err:     bool,
	closed:        bool,
}

@(private = "file")
_PIPE_OPS := wait.Source_Ops{
	arm    = _pipe_arm,
	disarm = _pipe_disarm,
}

@(private = "file")
_pipe_seq: u64

// pipe_wrap wraps an already-opened FILE_FLAG_OVERLAPPED handle in a Pipe.
pipe_wrap :: proc(handle: windows.HANDLE, allocator := context.allocator) -> (^Pipe, wait.Error) {
	if handle == nil || handle == windows.INVALID_HANDLE_VALUE do return nil, .Bad_Opts
	rev := windows.CreateEventW(nil, true, false, nil)
	if rev == nil do return nil, .System
	wev := windows.CreateEventW(nil, true, false, nil)
	if wev == nil {
		windows.CloseHandle(rev)
		return nil, .System
	}
	p := new(Pipe, allocator)
	p.handle = handle
	p.read_ev = rev
	p.write_ev = wev
	return p, .None
}

// pipe_pair creates a connected pair of overlapped named-pipe endpoints
// (useful for Windows contract tests and benchmarks).
pipe_pair :: proc(allocator := context.allocator) -> (a, b: ^Pipe, err: wait.Error) {
	seq := sync.atomic_add(&_pipe_seq, 1) + 1
	name_buf: [128]u8
	name_str := fmt.bprintf(name_buf[:], `\\.\pipe\term-wait-%d-%d`, windows.GetCurrentProcessId(), seq)
	wname: [129]u16
	wn := utf16.encode_string(wname[:len(wname) - 1], name_str)
	wname[wn] = 0

	srv := windows.CreateNamedPipeW(
		cstring16(&wname[0]),
		windows.PIPE_ACCESS_DUPLEX | windows.FILE_FLAG_OVERLAPPED | windows.FILE_FLAG_FIRST_PIPE_INSTANCE,
		windows.PIPE_TYPE_BYTE | windows.PIPE_READMODE_BYTE | windows.PIPE_WAIT | windows.PIPE_REJECT_REMOTE_CLIENTS,
		1,
		PIPE_BUF_SIZE,
		PIPE_BUF_SIZE,
		0,
		nil,
	)
	if srv == windows.INVALID_HANDLE_VALUE do return nil, nil, .System

	conn_ev := windows.CreateEventW(nil, true, false, nil)
	if conn_ev == nil {
		windows.CloseHandle(srv)
		return nil, nil, .System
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
			return nil, nil, .System
		}
	}

	cli := windows.CreateFileW(
		cstring16(&wname[0]),
		windows.GENERIC_READ | windows.GENERIC_WRITE,
		0,
		nil,
		windows.OPEN_EXISTING,
		windows.FILE_FLAG_OVERLAPPED,
		nil,
	)
	if cli == windows.INVALID_HANDLE_VALUE {
		if conn_pending {
			windows.CancelIoEx(srv, &conn_ov)
			dummy: windows.DWORD
			_ = windows.GetOverlappedResult(srv, &conn_ov, &dummy, true)
		}
		windows.CloseHandle(srv)
		return nil, nil, .System
	}

	if conn_pending {
		dummy: windows.DWORD
		if !windows.GetOverlappedResult(srv, &conn_ov, &dummy, true) {
			windows.CloseHandle(cli)
			windows.CloseHandle(srv)
			return nil, nil, .System
		}
	}

	pa, ea := pipe_wrap(srv, allocator)
	if ea != .None {
		windows.CloseHandle(cli)
		windows.CloseHandle(srv)
		return nil, nil, ea
	}
	pb, eb := pipe_wrap(cli, allocator)
	if eb != .None {
		pipe_close(pa)
		free(pa, allocator)
		windows.CloseHandle(cli)
		return nil, nil, eb
	}
	return pa, pb, .None
}

pipe_source :: proc "contextless" (p: ^Pipe) -> wait.Source {
	if p == nil do return {}
	return wait.source_make(&_PIPE_OPS, uintptr(p))
}

@(private = "file")
_on_read_done :: proc "system" (ctx: windows.PVOID, _: windows.BOOLEAN) {
	context = runtime.default_context()
	p := (^Pipe)(ctx)
	sync.mutex_lock(&p.mu)
	p.read_done = true
	tok := p.waker
	sync.mutex_unlock(&p.mu)
	wait.wake_signal(tok)
}

@(private = "file")
_on_write_done :: proc "system" (ctx: windows.PVOID, _: windows.BOOLEAN) {
	context = runtime.default_context()
	p := (^Pipe)(ctx)
	sync.mutex_lock(&p.mu)
	p.write_done = true
	tok := p.waker
	sync.mutex_unlock(&p.mu)
	wait.wake_signal(tok)
}

@(private = "package")
_is_pipe_eof_error :: proc "contextless" (e: windows.DWORD) -> bool {
	return e == windows.ERROR_BROKEN_PIPE || e == windows.ERROR_HANDLE_EOF || e == windows.ERROR_NO_DATA
}

// _collect_read_locked finishes a completed overlapped read (caller releases
// returned old_wait handle outside p.mu).
@(private = "file")
_collect_read_locked :: proc(p: ^Pipe) -> (old_wait: windows.HANDLE) {
	if !p.read_pending || !p.read_done do return nil
	old_wait = p.read_wait
	p.read_wait = nil
	n: windows.DWORD
	ok := windows.GetOverlappedResult(p.handle, &p.read_ov, &n, false)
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
		if _is_pipe_eof_error(le) {
			p.read_eof = true
		} else {
			p.read_err = true
		}
	}
	return old_wait
}

@(private = "file")
_collect_write_locked :: proc(p: ^Pipe) -> (old_wait: windows.HANDLE) {
	if !p.write_pending || !p.write_done do return nil
	old_wait = p.write_wait
	p.write_wait = nil
	n: windows.DWORD
	ok := windows.GetOverlappedResult(p.handle, &p.write_ov, &n, false)
	p.write_pending = false
	p.write_done = false
	if !ok do p.write_err = true
	return old_wait
}

@(private = "file")
_pipe_arm :: proc(raw: uintptr, waker: wait.Wake_Token, want: wait.Want) -> (ready: wait.Want, ended: wait.Ended_Reason, err: wait.Error) {
	p := (^Pipe)(raw)
	if p == nil do return {}, .Invalid, .Bad_Opts

	// First pass: collect any completed I/O and release stale wait handles outside mu.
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

	// Read readiness & kick off overlapped ReadFile if needed.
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
		if windows.ReadFile(p.handle, &p.read_buf[0], windows.DWORD(len(p.read_buf)), &n, &p.read_ov) {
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
					_on_read_done,
					p,
					windows.INFINITE,
					windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
				) {
					p.read_err = true
					ended = .Error
				}
			} else if _is_pipe_eof_error(le) {
				p.read_eof = true
				ended = .Hangup
			} else {
				p.read_err = true
				ended = .Error
			}
		}
	}

	// Write readiness.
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
_pipe_disarm :: proc(raw: uintptr) {
	p := (^Pipe)(raw)
	if p == nil do return
	sync.mutex_lock(&p.mu)
	p.waker = {}
	sync.mutex_unlock(&p.mu)
}

// pipe_read copies buffered bytes or collects a finished overlapped read.
pipe_read :: proc(p: ^Pipe, dst: []u8) -> (n: int, eof: bool, would_block: bool, err: wait.Error) {
	if p == nil do return 0, true, false, .None
	if len(dst) == 0 do return 0, false, false, .None

	sync.mutex_lock(&p.mu)
	old_rw := _collect_read_locked(p)
	sync.mutex_unlock(&p.mu)
	if old_rw != nil do _ = windows.UnregisterWaitEx(old_rw, windows.INVALID_HANDLE_VALUE)

	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	if p.closed do return 0, true, false, .None
	if p.read_len > p.read_off {
		k := copy(dst, p.read_buf[p.read_off:p.read_len])
		p.read_off += k
		if p.read_off == p.read_len do p.read_off, p.read_len = 0, 0
		return k, false, false, .None
	}
	if p.read_eof do return 0, true, false, .None
	if p.read_err do return 0, false, false, .System
	if p.read_pending do return 0, false, true, .None

	// No read in flight: start one non-blockingly so direct callers also make progress.
	_ = windows.ResetEvent(p.read_ev)
	p.read_ov = {hEvent = p.read_ev}
	got: windows.DWORD
	if windows.ReadFile(p.handle, &p.read_buf[0], windows.DWORD(len(p.read_buf)), &got, &p.read_ov) {
		if got == 0 {
			p.read_eof = true
			return 0, true, false, .None
		}
		k := copy(dst, p.read_buf[:int(got)])
		if k < int(got) {
			p.read_off = k
			p.read_len = int(got)
		}
		return k, false, false, .None
	}
	le := windows.GetLastError()
	if le == windows.ERROR_IO_PENDING {
		p.read_pending = true
		p.read_done = false
		if !windows.RegisterWaitForSingleObject(
			&p.read_wait,
			p.read_ev,
			_on_read_done,
			p,
			windows.INFINITE,
			windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
		) {
			p.read_err = true
			return 0, false, false, .System
		}
		return 0, false, true, .None
	}
	if _is_pipe_eof_error(le) {
		p.read_eof = true
		return 0, true, false, .None
	}
	p.read_err = true
	return 0, false, false, .System
}

// pipe_write starts an overlapped WriteFile of up to PIPE_BUF_SIZE bytes.
pipe_write :: proc(p: ^Pipe, data: []u8) -> (n: int, would_block: bool, err: wait.Error) {
	if p == nil do return 0, false, .Closed
	if len(data) == 0 do return 0, false, .None

	sync.mutex_lock(&p.mu)
	old_ww := _collect_write_locked(p)
	sync.mutex_unlock(&p.mu)
	if old_ww != nil do _ = windows.UnregisterWaitEx(old_ww, windows.INVALID_HANDLE_VALUE)

	sync.mutex_lock(&p.mu)
	defer sync.mutex_unlock(&p.mu)
	if p.closed do return 0, false, .Closed
	if p.write_err do return 0, false, .System
	if p.write_pending do return 0, true, .None

	k := min(len(data), len(p.write_buf))
	copy(p.write_buf[:k], data[:k])
	_ = windows.ResetEvent(p.write_ev)
	p.write_ov = {hEvent = p.write_ev}
	written: windows.DWORD
	if windows.WriteFile(p.handle, &p.write_buf[0], windows.DWORD(k), &written, &p.write_ov) {
		return int(written), false, .None
	}
	le := windows.GetLastError()
	if le == windows.ERROR_IO_PENDING {
		p.write_pending = true
		p.write_done = false
		if !windows.RegisterWaitForSingleObject(
			&p.write_wait,
			p.write_ev,
			_on_write_done,
			p,
			windows.INFINITE,
			windows.WT_EXECUTEONLYONCE | windows.WT_EXECUTEINWAITTHREAD,
		) {
			p.write_err = true
			return 0, false, .System
		}
		return k, false, .None
	}
	p.write_err = true
	return 0, false, .System
}

// pipe_close cancels all pending I/O, waits for every completion callback and
// OVERLAPPED operation to finish, then closes all Win32 handles (idempotent).
pipe_close :: proc(p: ^Pipe) {
	if p == nil do return
	sync.mutex_lock(&p.mu)
	if p.closed {
		sync.mutex_unlock(&p.mu)
		return
	}
	p.closed = true
	p.waker = {}
	h := p.handle
	sync.mutex_unlock(&p.mu)

	if h != nil && h != windows.INVALID_HANDLE_VALUE {
		_ = windows.CancelIoEx(h, nil)
	}

	sync.mutex_lock(&p.mu)
	rw := p.read_wait
	p.read_wait = nil
	ww := p.write_wait
	p.write_wait = nil
	rp := p.read_pending
	wp := p.write_pending
	sync.mutex_unlock(&p.mu)

	if rw != nil do _ = windows.UnregisterWaitEx(rw, windows.INVALID_HANDLE_VALUE)
	if ww != nil do _ = windows.UnregisterWaitEx(ww, windows.INVALID_HANDLE_VALUE)

	dummy: windows.DWORD
	if rp && h != nil && h != windows.INVALID_HANDLE_VALUE {
		_ = windows.GetOverlappedResult(h, &p.read_ov, &dummy, true)
	}
	if wp && h != nil && h != windows.INVALID_HANDLE_VALUE {
		_ = windows.GetOverlappedResult(h, &p.write_ov, &dummy, true)
	}

	if p.read_ev != nil do windows.CloseHandle(p.read_ev)
	if p.write_ev != nil do windows.CloseHandle(p.write_ev)
	if h != nil && h != windows.INVALID_HANDLE_VALUE do windows.CloseHandle(h)
	p.handle = nil
	p.read_ev = nil
	p.write_ev = nil
	p.read_pending = false
	p.write_pending = false
}
