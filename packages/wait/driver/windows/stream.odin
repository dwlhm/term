#+build windows
package wait_windows

// Windows Stream (stdio/console/pipe), wait_one, and last_os_error_text.

import windows "core:sys/windows"
import "core:time"
import "core:unicode/utf16"
import wait "../.."

@(private = "package")
_FILE_TYPE_UNKNOWN :: windows.DWORD(0x0000)
@(private = "package")
_MAX_WAIT_OBJECTS :: 64

@(private = "file")
_HANDLE_OPS := wait.Source_Ops{
	os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw },
}

// handle_stream wraps a Win32 HANDLE as a wait.Stream (nil / INVALID_HANDLE_VALUE -> invalid).
handle_stream :: proc "contextless" (h: windows.HANDLE, owned := false) -> wait.Stream {
	if h == nil || h == windows.INVALID_HANDLE_VALUE do return {}
	return {_raw = uintptr(h), _owned = owned}
}

// stream_handle extracts the Win32 HANDLE from s.
stream_handle :: proc "contextless" (s: wait.Stream) -> (h: windows.HANDLE, ok: bool) {
	if s._raw == 0 do return nil, false
	h = windows.HANDLE(s._raw)
	if h == windows.INVALID_HANDLE_VALUE do return nil, false
	return h, true
}

// handle_source wraps a waitable Win32 HANDLE (console input, event, process,
// or synchronous pipe/file) as an os_handle-backed wait.Source.
handle_source :: proc "contextless" (h: windows.HANDLE) -> wait.Source {
	if h == nil || h == windows.INVALID_HANDLE_VALUE do return {}
	return wait.source_make(&_HANDLE_OPS, uintptr(h))
}

@(private = "package")
_probe_handle :: proc(h: windows.HANDLE, want: wait.Want) -> (ready: wait.Want, ended: wait.Ended_Reason, waitable: bool, sync_pipe: bool) {
	if h == nil || h == windows.INVALID_HANDLE_VALUE do return {}, .Invalid, false, false
	windows.SetLastError(0)
	ft := windows.GetFileType(h)
	switch ft {
	case _FILE_TYPE_UNKNOWN:
		if windows.GetLastError() != 0 do return {}, .Invalid, false, false
		// Non-file kernel handle (Event, Process, Semaphore, etc.): directly waitable.
		if .Readable in want do waitable = true
		return ready, .None, waitable, false
	case windows.FILE_TYPE_DISK:
		if .Readable in want do ready += {.Readable}
		if .Writable in want do ready += {.Writable}
		return ready, .None, false, false
	case windows.FILE_TYPE_CHAR:
		if .Writable in want do ready += {.Writable}
		if .Readable in want {
			res := windows.WaitForSingleObject(h, 0)
			switch res {
			case windows.WAIT_OBJECT_0: ready += {.Readable}
			case windows.WAIT_FAILED:   return ready, .Invalid, false, false
			case:                       waitable = true
			}
		}
		return ready, .None, waitable, false
	case windows.FILE_TYPE_PIPE:
		avail: u32
		if windows.PeekNamedPipe(h, nil, 0, nil, &avail, nil) {
			if avail > 0 && .Readable in want do ready += {.Readable}
			if .Writable in want do ready += {.Writable}
			if avail == 0 && .Readable in want do sync_pipe = true
			return ready, .None, false, sync_pipe
		}
		le := windows.GetLastError()
		if _is_pipe_eof_error(le) do return {}, .Hangup, false, false
		if le == windows.ERROR_INVALID_HANDLE do return {}, .Invalid, false, false
		return {}, .Error, false, false
	}
	return {}, .Error, false, false
}

@(private = "package")
_wait_one :: proc(src: wait.Source, want: wait.Want, timeout_ms: i32) -> (ready: wait.Want, reason: wait.Ended_Reason, status: wait.Wait_One_Status) {
	if !wait.source_valid(src) do return {}, .Invalid, .Error
	want_io := want - {.Ended}
	has_due := timeout_ms >= 0
	due_ns := time.tick_now()._nsec + i64(timeout_ms) * 1_000_000 if has_due else i64(0)

	// Armed source (overlapped Pipe, ConPTY master, etc.).
	if src._ops.arm != nil {
		if src._ops.disarm == nil do return {}, .Invalid, .Error
		state, tok, oerr := _open(1, context.allocator)
		if oerr != .None do return {}, .Error, .Error
		defer _close(state)
		defer src._ops.disarm(src._raw)

		for {
			r, ended, err := src._ops.arm(src._raw, tok, want_io)
			if err != .None do return {}, .Error if ended == .None else ended, .Error
			if (r & want_io) != {} || ended != .None do return r & want_io, ended, .Ready

			ms := i32(-1)
			if has_due {
				rem_ns := due_ns - time.tick_now()._nsec
				if rem_ns <= 0 do return {}, .None, .Timeout
				ms = i32(min((rem_ns + 999_999) / 1_000_000, i64(max(i32))))
			}
			_ = _sleep(state, nil, ms)
		}
	}

	// Raw Win32 handle source (console, pipe, disk file, kernel object).
	raw := wait.source_os_handle(src)
	if raw == 0 do return {}, .Invalid, .Error
	h := windows.HANDLE(raw)

	for {
		r, ended, waitable, sync_pipe := _probe_handle(h, want_io)
		if ended == .Invalid do return {}, .Invalid, .Error
		if (r & want_io) != {} || ended != .None do return r & want_io, ended, .Ready

		dw_ms := windows.INFINITE
		if has_due {
			rem_ns := due_ns - time.tick_now()._nsec
			if rem_ns <= 0 do return {}, .None, .Timeout
			dw_ms = windows.DWORD(min((rem_ns + 999_999) / 1_000_000, i64(max(i32))))
		}

		if waitable {
			res := windows.WaitForSingleObject(h, dw_ms)
			switch res {
			case windows.WAIT_OBJECT_0: return {.Readable} & want_io, .None, .Ready
			case windows.WAIT_TIMEOUT:  return {}, .None, .Timeout
			case:                       return {}, .Invalid, .Error
			}
		}
		if sync_pipe {
			step := windows.DWORD(1) if dw_ms == windows.INFINITE else min(dw_ms, windows.DWORD(2))
			windows.Sleep(step)
			continue
		}
		if has_due && dw_ms == 0 do return {}, .None, .Timeout
		windows.Sleep(min(dw_ms, windows.DWORD(5)) if has_due else windows.DWORD(5))
	}
}

@(private = "package")
_std_stream :: proc(kind: wait.Std_Stream_Kind) -> wait.Stream {
	which: windows.DWORD
	switch kind {
	case .In:  which = windows.STD_INPUT_HANDLE
	case .Out: which = windows.STD_OUTPUT_HANDLE
	case .Err: which = windows.STD_ERROR_HANDLE
	}
	return handle_stream(windows.GetStdHandle(which), owned = false)
}

@(private = "package")
_stream_dup :: proc(s: wait.Stream) -> (wait.Stream, wait.Error) {
	h, ok := stream_handle(s)
	if !ok do return {}, .Closed
	cur := windows.GetCurrentProcess()
	dup: windows.HANDLE
	if !windows.DuplicateHandle(cur, h, cur, &dup, 0, false, windows.DUPLICATE_SAME_ACCESS) {
		return {}, .System
	}
	return handle_stream(dup, owned = true), .None
}

@(private = "package")
_stream_set_nonblocking :: proc(s: wait.Stream, nb: bool) -> wait.Error {
	_ = nb
	if _, ok := stream_handle(s); !ok do return .Closed
	return .Unsupported
}

@(private = "package")
_stream_is_tty :: proc(s: wait.Stream) -> bool {
	h, ok := stream_handle(s)
	if !ok do return false
	if windows.GetFileType(h) != windows.FILE_TYPE_CHAR do return false
	mode: windows.DWORD
	return bool(windows.GetConsoleMode(h, &mode))
}

@(private = "package")
_stream_is_tty_or_pipe :: proc(s: wait.Stream) -> bool {
	h, ok := stream_handle(s)
	if !ok do return false
	ft := windows.GetFileType(h)
	if ft == windows.FILE_TYPE_PIPE do return true
	if ft == windows.FILE_TYPE_CHAR {
		mode: windows.DWORD
		return bool(windows.GetConsoleMode(h, &mode))
	}
	return false
}

@(private = "package")
_stream_wait_source :: proc(s: wait.Stream) -> wait.Source {
	h, ok := stream_handle(s)
	if !ok do return {}
	return handle_source(h)
}

@(private = "package")
_stream_read :: proc(s: wait.Stream, buf: []u8) -> (n: int, eof: bool, would_block: bool, err: wait.Error) {
	h, ok := stream_handle(s)
	if !ok do return 0, true, false, .None
	if len(buf) == 0 do return 0, false, false, .None
	got: windows.DWORD
	want := windows.DWORD(min(len(buf), int(max(windows.DWORD))))
	if windows.ReadFile(h, raw_data(buf), want, &got, nil) {
		if got == 0 do return 0, true, false, .None
		return int(got), false, false, .None
	}
	le := windows.GetLastError()
	if _is_pipe_eof_error(le) do return 0, true, false, .None
	return 0, false, false, .System
}

@(private = "package")
_stream_write :: proc(s: wait.Stream, data: []u8) -> (n: int, would_block: bool, err: wait.Error) {
	h, ok := stream_handle(s)
	if !ok do return 0, false, .Closed
	if len(data) == 0 do return 0, false, .None
	written: windows.DWORD
	want := windows.DWORD(min(len(data), int(max(windows.DWORD))))
	if windows.WriteFile(h, raw_data(data), want, &written, nil) {
		return int(written), false, .None
	}
	return 0, false, .System
}

@(private = "package")
_stream_close :: proc(s: ^wait.Stream) {
	if s == nil do return
	if s._owned {
		if h, ok := stream_handle(s^); ok do windows.CloseHandle(h)
	}
	s^ = {}
}

@(private = "package")
_last_os_error_text :: proc(buf: []u8) -> string {
	if len(buf) == 0 do return ""
	e := windows.GetLastError()
	if e == 0 do return ""
	wbuf: [512]u16
	wn := windows.FormatMessageW(
		windows.FORMAT_MESSAGE_FROM_SYSTEM | windows.FORMAT_MESSAGE_IGNORE_INSERTS,
		nil,
		e,
		0,
		&wbuf[0],
		windows.DWORD(len(wbuf)),
		nil,
	)
	if wn == 0 do return ""
	n := utf16.decode_to_utf8(buf, wbuf[:int(wn)])
	for n > 0 && (buf[n - 1] == '\r' || buf[n - 1] == '\n' || buf[n - 1] == ' ') {
		n -= 1
	}
	return string(buf[:n])
}
