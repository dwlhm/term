package wait_fake

// A wait driver without an OS, for tests: nothing ever sleeps. A test says
// what a Handle has, what happens during a sleep, and reads back the timeout
// the set asked for.

import "base:runtime"
import "core:sync"
import wait "../.."

// Handle: a source the driver waits on. What it has stays until the test
// changes it.
Handle :: struct {
	ready: wait.Want,
	ended: wait.Ended_Reason,
}

// Armed: a source that arms itself, as on Windows.
Armed :: struct {
	using has: Handle,
	err:       wait.Error,
	waker:     wait.Wake_Token, // zero = not armed
	disarms:   int,
}

State :: struct {
	sleeps:     int,
	items:      int, // in the last sleep
	timeout_ms: i32, // of the last sleep
	during:     proc(data: rawptr), // runs in the next sleep, once
	data:       rawptr,
	wakes:      int, // atomic
	allocator:  runtime.Allocator,
}

// fail_open: what the next set gets instead of a state.
fail_open: wait.Error

// Fake_Stream backs deterministic Stream tests without an OS.
Fake_Stream :: struct {
	handle:      Handle,
	read_data:   []u8,
	read_eof:    bool,
	read_block:  bool,
	read_err:    wait.Error,
	write_buf:   [256]u8,
	write_n:     int,
	write_block: bool,
	write_err:   wait.Error,
	nonblocking: bool,
	nb_err:      wait.Error,
	is_tty:      bool,
	is_pipe:     bool,
	closes:      int,
}

std_in, std_out, std_err: Fake_Stream
last_error_text: string

stream_make :: proc(fs: ^Fake_Stream, owned := false) -> wait.Stream {
	if fs == nil do return {}
	return {_raw = uintptr(fs), _owned = owned}
}

@(private = "file")
_DRIVER := wait.Driver{
	open                   = _open,
	close                  = _close,
	sleep                  = _sleep,
	wake                   = _wake,
	wait_one               = _wait_one,
	std_stream             = _std_stream,
	stream_dup             = _stream_dup,
	stream_set_nonblocking = _stream_set_nonblocking,
	stream_is_tty          = _stream_is_tty,
	stream_is_tty_or_pipe  = _stream_is_tty_or_pipe,
	stream_wait_source     = _stream_wait_source,
	stream_read            = _stream_read,
	stream_write           = _stream_write,
	stream_close           = _stream_close,
	last_os_error_text     = _last_os_error_text,
}

@(private = "file")
_HANDLE_OPS := wait.Source_Ops{os_handle = proc "contextless" (raw: uintptr) -> uintptr { return raw }}

@(private = "file")
_ARMED_OPS := wait.Source_Ops{arm = _arm, disarm = _disarm}

register :: proc "contextless" () { wait.register(&_DRIVER) }

handle_source :: proc(h: ^Handle) -> wait.Source { return wait.source_make(&_HANDLE_OPS, uintptr(h)) }

armed_source :: proc(a: ^Armed) -> wait.Source { return wait.source_make(&_ARMED_OPS, uintptr(a)) }

// state is the driver's side of an open set.
state :: proc(set: ^wait.Poll_Set) -> ^State { return (^State)(wait.wake_token(set)._raw) }

@(private = "file")
_open :: proc(capacity: int, allocator: runtime.Allocator) -> (rawptr, wait.Wake_Token, wait.Error) {
	if err := fail_open; err != .None {
		fail_open = .None
		return nil, {}, err
	}
	s := new(State, allocator)
	s.allocator = allocator
	return s, {uintptr(s)}, .None
}

@(private = "file")
_close :: proc(state: rawptr) {
	s := (^State)(state)
	free(s, s.allocator)
}

@(private = "file")
_sleep :: proc(state: rawptr, items: []wait.Item, timeout_ms: i32) -> (woken: bool) {
	s := (^State)(state)
	s.sleeps += 1
	s.items, s.timeout_ms = len(items), timeout_ms
	if during := s.during; during != nil {
		s.during = nil
		during(s.data)
	}
	for &it in items {
		if h := (^Handle)(wait.source_os_handle(it.src)); h != nil do it.ready, it.ended = h.ready, h.ended
	}
	return sync.atomic_exchange(&s.wakes, 0) > 0
}

@(private = "file")
_wake :: proc "contextless" (tok: wait.Wake_Token) {
	sync.atomic_add(&(^State)(tok._raw).wakes, 1)
}

@(private = "file")
_arm :: proc(raw: uintptr, waker: wait.Wake_Token, want: wait.Want) -> (wait.Want, wait.Ended_Reason, wait.Error) {
	a := (^Armed)(raw)
	a.waker = waker
	return a.ready, a.ended, a.err
}

@(private = "file")
_disarm :: proc(raw: uintptr) {
	a := (^Armed)(raw)
	a.waker = {}
	a.disarms += 1
}

@(private = "file")
_wait_one :: proc(src: wait.Source, want: wait.Want, timeout_ms: i32) -> (wait.Want, wait.Ended_Reason, wait.Wait_One_Status) {
	if h := (^Handle)(wait.source_os_handle(src)); h != nil {
		matched := h.ready & want
		if matched != {} || h.ended != .None do return matched, h.ended, .Ready
		return {}, .None, .Timeout
	}
	if src._ops != nil && src._ops.arm != nil {
		ready, ended, err := src._ops.arm(src._raw, {}, want)
		if src._ops.disarm != nil do src._ops.disarm(src._raw)
		if err != .None do return {}, ended, .Error
		if (ready & want) != {} || ended != .None do return ready & want, ended, .Ready
		return {}, .None, .Timeout
	}
	return {}, .Invalid, .Error
}

@(private = "file")
_std_stream :: proc(kind: wait.Std_Stream_Kind) -> wait.Stream {
	switch kind {
	case .In:  return stream_make(&std_in, owned = false)
	case .Out: return stream_make(&std_out, owned = false)
	case .Err: return stream_make(&std_err, owned = false)
	}
	return {}
}

@(private = "file")
_stream_dup :: proc(s: wait.Stream) -> (wait.Stream, wait.Error) {
	return {_raw = s._raw, _owned = true}, .None
}

@(private = "file")
_stream_set_nonblocking :: proc(s: wait.Stream, nb: bool) -> wait.Error {
	fs := (^Fake_Stream)(s._raw)
	if fs.nb_err != .None do return fs.nb_err
	fs.nonblocking = nb
	return .None
}

@(private = "file")
_stream_is_tty :: proc(s: wait.Stream) -> bool {
	return (^Fake_Stream)(s._raw).is_tty
}

@(private = "file")
_stream_is_tty_or_pipe :: proc(s: wait.Stream) -> bool {
	fs := (^Fake_Stream)(s._raw)
	return fs.is_tty || fs.is_pipe
}

@(private = "file")
_stream_wait_source :: proc(s: wait.Stream) -> wait.Source {
	return handle_source(&(^Fake_Stream)(s._raw).handle)
}

@(private = "file")
_stream_read :: proc(s: wait.Stream, buf: []u8) -> (n: int, eof: bool, would_block: bool, err: wait.Error) {
	fs := (^Fake_Stream)(s._raw)
	if fs.read_err != .None do return 0, false, false, fs.read_err
	if len(fs.read_data) > 0 {
		k := copy(buf, fs.read_data)
		fs.read_data = fs.read_data[k:]
		return k, false, false, .None
	}
	return 0, fs.read_eof, fs.read_block, .None
}

@(private = "file")
_stream_write :: proc(s: wait.Stream, data: []u8) -> (n: int, would_block: bool, err: wait.Error) {
	fs := (^Fake_Stream)(s._raw)
	if fs.write_err != .None do return 0, false, fs.write_err
	if fs.write_block do return 0, true, .None
	room := len(fs.write_buf) - fs.write_n
	if room == 0 do return 0, true, .None
	k := min(len(data), room)
	copy(fs.write_buf[fs.write_n:], data[:k])
	fs.write_n += k
	return k, false, .None
}

@(private = "file")
_stream_close :: proc(s: ^wait.Stream) {
	if s._owned && s._raw != 0 {
		(^Fake_Stream)(s._raw).closes += 1
	}
	s^ = {}
}

@(private = "file")
_last_os_error_text :: proc(buf: []u8) -> string {
	k := copy(buf, last_error_text)
	return string(buf[:k])
}
