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

@(private = "file")
_DRIVER := wait.Driver{open = _open, close = _close, sleep = _sleep, wake = _wake}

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
