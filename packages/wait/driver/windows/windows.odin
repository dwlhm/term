#+build windows
package wait_windows

// Windows wait driver: one auto-reset Win32 Event per Poll_Set stored in a
// fixed generation-stamped static pool so wake_signal (including from
// SetConsoleCtrlHandler on another thread) is lock-free and destroy() waits
// for any in-flight wake_signal before closing the Event handle.

import "base:runtime"
import "core:sync"
import windows "core:sys/windows"
import wait "../.."

@(private = "file")
_WAKE_POOL_MAX :: 256

@(private = "file")
_Wake_Slot :: struct {
	gen:       u32, // atomic; 0 = closed/inactive
	refs:      u32, // atomic; in-flight wake_signal calls holding event
	woken:     b32, // atomic
	event:     windows.HANDLE,
	last_gen:  u32,
	allocated: bool,
}

@(private = "file")
_pool_mu: sync.Mutex
@(private = "file")
_wake_pool: [_WAKE_POOL_MAX]_Wake_Slot

@(private = "package")
_DRIVER := wait.Driver{
	open  = _open,
	close = _close,
	sleep = _sleep,
	wake  = _wake,
}

register :: proc "contextless" () {
	wait.register(&_DRIVER)
}

@(private = "file")
_open :: proc(capacity: int, allocator: runtime.Allocator) -> (rawptr, wait.Wake_Token, wait.Error) {
	_ = capacity
	_ = allocator
	idx := -1
	new_gen: u32
	sync.mutex_lock(&_pool_mu)
	for &slot, i in _wake_pool {
		if slot.allocated do continue
		slot.allocated = true
		slot.last_gen += 1
		if slot.last_gen == 0 do slot.last_gen = 1
		new_gen = slot.last_gen
		idx = i
		break
	}
	sync.mutex_unlock(&_pool_mu)
	if idx < 0 do return nil, {}, .Busy

	ev := windows.CreateEventW(nil, false, false, nil)
	if ev == nil {
		sync.mutex_lock(&_pool_mu)
		_wake_pool[idx].allocated = false
		sync.mutex_unlock(&_pool_mu)
		return nil, {}, .System
	}

	slot := &_wake_pool[idx]
	slot.event = ev
	sync.atomic_store(&slot.woken, false)
	sync.atomic_store(&slot.gen, new_gen)

	tok := wait.Wake_Token{_raw = (uintptr(new_gen) << 16) | uintptr(idx + 1)}
	return rawptr(uintptr(idx + 1)), tok, .None
}

// _close invalidates the token generation and waits for every in-flight
// _wake() call to leave before closing the Event handle.
@(private = "file")
_close :: proc(state: rawptr) {
	idx := int(uintptr(state)) - 1
	if idx < 0 || idx >= _WAKE_POOL_MAX do return
	slot := &_wake_pool[idx]

	sync.atomic_store(&slot.gen, 0)
	for sync.atomic_load(&slot.refs) > 0 {
		windows.Sleep(0)
	}
	ev := slot.event
	slot.event = nil
	if ev != nil do windows.CloseHandle(ev)

	sync.mutex_lock(&_pool_mu)
	slot.allocated = false
	sync.mutex_unlock(&_pool_mu)
}

@(private = "file")
_sleep :: proc(state: rawptr, items: []wait.Item, timeout_ms: i32) -> (woken: bool) {
	_ = items // Windows sources arm themselves via Source_Ops.arm before sleep.
	idx := int(uintptr(state)) - 1
	if idx < 0 || idx >= _WAKE_POOL_MAX do return false
	slot := &_wake_pool[idx]

	dw_ms := windows.INFINITE if timeout_ms < 0 else windows.DWORD(timeout_ms)
	res := windows.WaitForSingleObject(slot.event, dw_ms)
	w := sync.atomic_exchange(&slot.woken, false)
	return bool(w) || res == windows.WAIT_OBJECT_0
}

// _wake wakes the Poll_Set associated with tok; safe from any thread including
// Win32 console control handlers, never touches freed memory or closed handles.
@(private = "file")
_wake :: proc "contextless" (tok: wait.Wake_Token) {
	raw := tok._raw
	if raw == 0 do return
	idx := int(raw & 0xffff) - 1
	want_gen := u32(raw >> 16)
	if idx < 0 || idx >= _WAKE_POOL_MAX || want_gen == 0 do return

	slot := &_wake_pool[idx]
	sync.atomic_add(&slot.refs, 1)
	if sync.atomic_load(&slot.gen) == want_gen {
		ev := slot.event
		if ev != nil {
			sync.atomic_store(&slot.woken, true)
			windows.SetEvent(ev)
		}
	}
	sync.atomic_sub(&slot.refs, 1)
}
