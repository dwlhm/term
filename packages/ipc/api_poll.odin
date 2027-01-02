package ipc

// Poll_Set: the one way to wait. It owns the poll backend (kqueue on Darwin,
// poll on Linux), a wake pipe and the deadlines of the Servers and Links
// registered on it. NVAL/ERR/HUP end a resource; EMFILE gets a backoff.
// State: poll_impl.odin.

import "core:sys/posix"

Poll_Set :: struct {
	_impl: rawptr,
}

Fd_Event :: enum u8 {
	Readable,
	Writable,
	Ended, // NVAL/ERR/HUP: the fd is no longer watched afterwards
}

// Ended_Reason: why a watch ended; .None for every other event. When several
// hold at once the first of Invalid, Error, Hangup is given.
Ended_Reason :: enum u8 {
	None,
	Hangup,  // HUP: the other side is gone; input may be left to read
	Error,   // ERR
	Invalid, // NVAL: the fd was closed under the set. Its number may already
	         // belong to someone else: do not close it
}

Watch_Proc :: #type proc(data: rawptr, ev: Fd_Event, reason: Ended_Reason)
Due_Proc :: #type proc(data: rawptr)

Fd_Watch :: distinct u32

// Fd_Want: what a watch waits for now; {} pauses it (and then Ended cannot
// be noticed either, since the fd is not waited on).
Fd_Want :: bit_set[Fd_Event; u8]

@(private = "file")
_POLL_SET_MAX :: 4096 // capacity bound

// poll_set_init allocates everything the set will need: capacity sources
// (watched fds, Server and Link sockets) besides its own wake pipe.
poll_set_init :: proc(set: ^Poll_Set, capacity: int) -> Error {
	if set._impl != nil do return {kind = .Bad_Opts, reason = "poll set is already open"}
	if capacity < 1 || capacity > _POLL_SET_MAX do return {kind = .Bad_Opts, reason = "poll set capacity out of range"}
	p := new(_Poll)
	p.allocator = context.allocator
	p.wake = {-1, -1}
	if !_backend_init(&p.backend, capacity + 1) || posix.pipe(&p.wake) != .OK {
		_poll_free(p)
		return {kind = .Start_Failed, reason = "cannot create the poll backend"}
	}
	for fd in p.wake do _set_nonblocking_cloexec(fd)
	p.sources = make([]_Source, capacity + 1)
	p.pfds = make([]posix.pollfd, capacity + 1)
	p.refs = make([]_Ref, capacity + 1)
	p.sources[0] = {fd = p.wake[0], want = {.IN}, on = _wake_ready, data = p, used = true}
	p.top = 1
	set._impl = p
	return {}
}

poll_set_destroy :: proc(set: ^Poll_Set) {
	if p := _poll(set); p != nil do _poll_free(p)
	set^ = {}
}

@(private = "file")
_poll_free :: proc(p: ^_Poll) {
	context.allocator = p.allocator
	_backend_destroy(&p.backend)
	// Close the write end before the read end so both ends are reclaimed
	// (no fd leak across destroy) and no stale write sees a closed read end.
	if p.wake[1] >= 0 do posix.close(p.wake[1])
	if p.wake[0] >= 0 do posix.close(p.wake[0])
	delete(p.sources)
	delete(p.pfds)
	delete(p.refs)
	free(p)
}

// poll_set_wait blocks until an event, a poke, or the nearest deadline: the
// caller's due_ns (time.tick_now()._nsec; -1 = none) or one of a registered
// Server/Link.
poll_set_wait :: proc(set: ^Poll_Set, due_ns: i64) {
	if p := _poll(set); p != nil do _poll_round(p, due_ns)
}

// poll_set_poke wakes poll_set_wait from another thread synchronized with the
// set's lifetime. Do NOT call from a signal handler that can race with
// poll_set_destroy: dereferencing set._impl after destroy is a use-after-free.
// Signal handlers must use poll_set_wake_fd + poll_set_poke_fd instead.
poll_set_poke :: proc "contextless" (set: ^Poll_Set) {
	poll_set_poke_fd(poll_set_wake_fd(set))
}

// poll_set_wake_fd returns the non-blocking write end of the set's wake pipe,
// or -1 if the set is nil or closed.
//
// Signal-handler wake contract (POSIX.1-2024 / Issue 8, §2.4.3 "Signal Actions",
// https://pubs.opengroup.org/onlinepubs/9799919799/functions/V2_chap02.html#tag_16_04_03):
//   - write() is in the async-signal-safe table; lock-free atomic operations
//     (<stdatomic.h>) are async-signal-safe; handlers must save and restore
//     errno around poll_set_poke_fd.
//   - Setup: store poll_set_wake_fd(&set) into a lock-free atomic posix.FD
//     (initialized to -1) before installing the signal handler.
//   - Handler: load the atomic fd and call poll_set_poke_fd(fd); never touch
//     ^Poll_Set or any owning struct.
//   - Teardown (strictly before poll_set_destroy(&set), which closes both
//     wake[1] and wake[0] so no fds leak):
//       1. Block the handled signal(s) on the owner thread (pthread_sigmask).
//       2. Store posix.FD(-1) into the atomic wake fd.
//       3. Restore the previous signal disposition (sigaction).
//       4. Unblock the handled signal(s) (pthread_sigmask).
//       5. Call poll_set_destroy(&set).
//   - Guarantee:
//       * Memory safety (no UAF) holds unconditionally, since the handler
//         never dereferences ^Poll_Set or any heap/struct memory.
//       * No write to a reused fd number holds whenever the signal is only
//         delivered to the owner thread (every single-threaded process, and
//         any multi-threaded process that blocks the handled signal on
//         non-owner threads per POSIX multi-threaded signal discipline).
//         Multi-threaded callers that leave the signal unblocked on other
//         threads must coordinate in-flight handlers before poll_set_destroy.
poll_set_wake_fd :: proc "contextless" (set: ^Poll_Set) -> posix.FD {
	p := _poll(set)
	if p == nil do return -1
	return p.wake[1]
}

// poll_set_poke_fd wakes a Poll_Set via its wake pipe write fd. Async-signal-safe
// (calls only write(2); no-op when fd < 0). Signal handlers must save and
// restore errno around this call.
poll_set_poke_fd :: proc "contextless" (fd: posix.FD) {
	if fd < 0 do return
	b := u8(1)
	posix.write(fd, &b, 1) // a full non-blocking pipe already wakes the set
}

// poll_set_woken is true once per poke (the wake is drained).
poll_set_woken :: proc(set: ^Poll_Set) -> bool {
	p := _poll(set)
	if p == nil || !p.woken do return false
	p.woken = false
	return true
}

// poll_set_watch adds a non-IPC fd (a PTY master, stdin). The caller keeps
// owning fd; on_ready runs from poll_set_wait with Readable, Writable (as
// want asks) and, once the fd hangs up or breaks, Ended with its reason: the
// watch is gone after that. on_due runs once when due_ns
// (time.tick_now()._nsec; 0 = none) passes, also while the watch is paused,
// and leaves the watch in place; poll_set_due sets the next one.
poll_set_watch :: proc(set: ^Poll_Set, fd: posix.FD, on_ready: Watch_Proc, data: rawptr, want := Fd_Want{.Readable}, due_ns: i64 = 0, on_due: Due_Proc = nil) -> (Fd_Watch, Error) {
	p := _poll(set)
	if p == nil do return 0, {kind = .Closed, reason = "poll set is not open"}
	if fd < 0 || on_ready == nil do return 0, {kind = .Bad_Opts, reason = "nothing to watch"}
	if due_ns > 0 && on_due == nil do return 0, {kind = .Bad_Opts, reason = "a deadline needs on_due"}
	id, ok := _poll_add(p, {fd = fd, want = _want_events(want), watch = on_ready, data = data, due = due_ns, on_due = on_due})
	if !ok do return 0, {kind = .Busy, reason = "poll set is full"}
	return Fd_Watch(id), {}
}

// poll_set_due moves a watch's deadline (0 = none). Only a watch made with
// on_due has one.
poll_set_due :: proc(set: ^Poll_Set, id: Fd_Watch, due_ns: i64) {
	if s := _poll_source(_poll(set), u32(id)); s != nil && s.watch != nil && s.on_due != nil do s.due = due_ns
}

// poll_set_want changes what a watch waits for.
poll_set_want :: proc(set: ^Poll_Set, id: Fd_Watch, want: Fd_Want) {
	if s := _poll_source(_poll(set), u32(id)); s != nil && s.watch != nil do s.want = _want_events(want)
}

@(private = "file")
_want_events :: proc(want: Fd_Want) -> (ev: posix.Poll_Event) {
	if .Readable in want do ev += {.IN}
	if .Writable in want do ev += {.OUT}
	return
}

poll_set_unwatch :: proc(set: ^Poll_Set, id: Fd_Watch) {
	_poll_remove(_poll(set), u32(id))
}
