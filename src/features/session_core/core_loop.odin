package feature_session_core

// One loop round: wait on the Poll_Set (the session Server and the holders'
// ipc.Links) until the nearest deadline, then serve.

import ipc "../../../packages/ipc"
import hl "../../../packages/headless"

// CORE_MAX_POLL: the wake pipe, the Server's listener and its peer slots
// (HELLO spares included), two sources per holder Link, and up to two pipe
// watches per session for in-band OSC 8402 auto-bridge helpers.
CORE_MAX_POLL :: 8 + CORE_MAX_HOLDERS * 2 + CORE_MAX_VIEWERS + CORE_MAX_SESSIONS * 2

@(private)
_core_step :: proc(c: ^Core) {
	ipc.poll_set_wait(&c.set, _due_ns(c))
	_ = ipc.poll_set_woken(&c.set) // a stop request: the run loop reads the flag
	core_round(c)
}

// core_round serves what the wait found and what fell due. It ends with the
// temp allocator empty: nothing put there in a round outlives it.
core_round :: proc(c: ^Core) {
	defer free_all(context.temp_allocator)
	c.clock = core_clock_read()
	core_viewer_events(c)
	for &h, i in c.holders do if h.used do core_holder_events(c, i)
	core_lists_due(c)
	core_settle_due(c, c.clock.mono_ns)
	core_engine_tick(c, c.clock.mono_ns)
	core_sync_flush(c)
	core_exit_attaches_due(c, c.clock.mono_ns)
	core_bridge_reap_due(c, c.clock.mono_ns)
	core_state_save(c)
}

// _due_ns: the nearest deadline (a waiting LIST, a wait, the empty grace),
// else -1.
@(private = "file")
_due_ns :: proc(c: ^Core) -> i64 {
	due := i64(-1)
	for &l in c.lists do if l.used do due = _earliest(due, l.due_ns)
	for &s in c.sessions {
		if !s.used do continue
		if s.settle_due_ns != 0 do due = _earliest(due, s.settle_due_ns)
		if s.exit_close_ns != 0 do due = _earliest(due, s.exit_close_ns)
	}
	if next := hl.engine_next_due(&c.engine); next >= 0 do due = _earliest(due, next)
	if next := core_bridge_next_due(c); next >= 0 do due = _earliest(due, next)
	if c.empty_since > 0 do due = _earliest(due, c.empty_since + c.grace_ns)
	return due
}

@(private = "file")
_earliest :: proc(a, b: i64) -> i64 { return b if a < 0 || b < a else a }
