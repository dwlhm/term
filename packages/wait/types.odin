package wait

// wait: one way to sleep until something happens, on every OS. A Poll_Set
// waits for Sources (what another package can read or write), deadlines and
// wakes from other threads. This package knows no OS: a driver
// (packages/wait/driver/<os>) does the sleeping, and the program picks it
// once with register().

import "base:runtime"

Error :: enum u8 {
	None,
	Bad_Opts,
	Closed,      // the set is not open
	Busy,        // every slot is taken
	System,      // the OS refused
	Unsupported, // no driver is registered
}

Event :: enum u8 {
	Readable,
	Writable,
	Ended, // the watch is gone; the reason says why
}

// Want: what a watch waits for now. {} pauses it, and then Ended cannot be
// noticed either. Ended needs no asking: it has no effect here.
Want :: bit_set[Event; u8]

// Ended_Reason: why a watch ended; .None for every other event.
Ended_Reason :: enum u8 {
	None,
	Hangup,  // the other side is gone; input may be left to read
	Error,
	Invalid, // the handle was closed under the set. Its number may already
	         // belong to someone else: do not close it
}

Wait_One_Status :: enum u8 {
	Ready,
	Timeout,
	Error,
}

Std_Stream_Kind :: enum u8 {
	In,
	Out,
	Err,
}

// Stream: opaque byte stream (stdio or pipe). Zero = invalid; Unix stores fd + 1.
Stream :: struct {
	_raw:   uintptr,
	_owned: bool,
}

// Source: something to wait for, made by the package that owns it
// (source_make). Zero = invalid. Its owner closes it, after unwatch or
// destroy.
Source :: struct {
	_ops: ^Source_Ops,
	_raw: uintptr,
}

// Source_Ops: how a set waits for a source. It has an OS handle the driver
// waits on, or it arms itself (arm and disarm, both or neither).
Source_Ops :: struct {
	// os_handle: what the driver understands (Unix: fd + 1); 0 = none.
	os_handle: proc "contextless" (raw: uintptr) -> uintptr,
	// arm runs around every sleep: it starts the IO that want needs, returns
	// what is ready now, and keeps waker to signal the next change. The
	// source must stay cancellable by its owner only: want going away, or
	// disarm, cancels nothing.
	arm:       proc(raw: uintptr, waker: Wake_Token, want: Want) -> (ready: Want, ended: Ended_Reason, err: Error),
	// disarm: once it returns, the source never signals waker again.
	disarm:    proc(raw: uintptr),
}

// Wake_Token: wakes its set from a signal handler or another thread
// (wake_signal). Zero = invalid.
Wake_Token :: struct {
	_raw: uintptr,
}

// Item: one source in one sleep. The driver fills ready and ended for the
// ones with an os_handle and leaves the others alone.
Item :: struct {
	src:   Source,
	want:  Want,
	ready: Want,
	ended: Ended_Reason,
}

// Driver: what an OS provides. sleep returns when an item has something to
// report, tok was signalled (woken, and the signal is used up), or timeout_ms
// passed (-1 = never); returning early with nothing is allowed.
Driver :: struct {
	open:                   proc(capacity: int, allocator: runtime.Allocator) -> (state: rawptr, tok: Wake_Token, err: Error),
	close:                  proc(state: rawptr),
	sleep:                  proc(state: rawptr, items: []Item, timeout_ms: i32) -> (woken: bool),
	wake:                   proc "contextless" (tok: Wake_Token), // async-signal-safe
	wait_one:               proc(src: Source, want: Want, timeout_ms: i32) -> (ready: Want, reason: Ended_Reason, status: Wait_One_Status),
	std_stream:             proc(kind: Std_Stream_Kind) -> Stream,
	stream_dup:             proc(s: Stream) -> (Stream, Error),
	stream_set_nonblocking: proc(s: Stream, nb: bool) -> Error,
	stream_is_tty:          proc(s: Stream) -> bool,
	stream_is_tty_or_pipe:  proc(s: Stream) -> bool,
	stream_wait_source:     proc(s: Stream) -> Source,
	stream_read:            proc(s: Stream, buf: []u8) -> (n: int, eof: bool, would_block: bool, err: Error),
	stream_write:           proc(s: Stream, data: []u8) -> (n: int, would_block: bool, err: Error),
	stream_close:           proc(s: ^Stream),
	last_os_error_text:     proc(buf: []u8) -> string,
}

@(private)
_driver: ^Driver

// register picks the driver for every set opened from now on. Call it once,
// before the first init; driver must live as long as the program.
register :: proc "contextless" (driver: ^Driver) {
	_driver = driver
}

source_make :: proc "contextless" (ops: ^Source_Ops, raw: uintptr) -> Source {
	return {ops, raw}
}

source_valid :: proc "contextless" (s: Source) -> bool {
	return s._ops != nil
}

// source_os_handle is for drivers: 0 = the source has none.
source_os_handle :: proc "contextless" (s: Source) -> uintptr {
	if s._ops == nil || s._ops.os_handle == nil do return 0
	return s._ops.os_handle(s._raw)
}
