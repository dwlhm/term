package feature_session_core_tests

// Law H4 at the core: the core judges the waits that are due before it
// applies a session's output (core_waits_before_input). Applying the output
// first let a shell edge that came after a WATCH's deadline answer it, and
// let new output hide that a SETTLE had settled before its deadline.

import "core:testing"
import "core:time"
import core ".."
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"
import hl "../../../../packages/headless"

@(private = "file")
WAIT_TIMEOUT_MS :: 1000

@(private = "file")
QUIET_MS :: 10

@(private = "file")
PUMP_MAX :: 100

@(private = "file")
COMMAND_STARTS :: "\x1b]133;C\x07"

@(test)
test_an_edge_past_the_deadline_does_not_answer_a_watch :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig make") do return
	defer rig_destroy(&r)
	buf: [64]u8
	w := codec.wire_writer(buf[:])
	proto.enc_watch_req(&w, {id = r.s.id, events = {.Executing}, timeout_ms = WAIT_TIMEOUT_MS})
	i, tk, due, ok := _open_wait(t, &r, proto.MSG_WATCH, codec.wire_bytes_written(&w))
	if !ok do return

	// One round past the deadline brings a command's start, then the round's
	// own pass over the waits.
	r.c.clock.mono_ns = due + 1
	core.core_session_output(r.c, r.s, transmute([]u8)string(COMMAND_STARTS))
	core.core_waits_due(r.c, r.c.clock.mono_ns)

	la, answered := _answer(&r, i, tk)
	if !testing.expect(t, answered, "the watch was answered") do return
	testing.expect_value(t, la.err.kind, ipc.Error_Kind.Failed)
	testing.expect_value(t, proto.Fail_Code(la.err.code), proto.Fail_Code.Timeout)
}

@(test)
test_output_past_the_deadline_does_not_hide_a_settle :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig make") do return
	defer rig_destroy(&r)
	buf: [64]u8
	w := codec.wire_writer(buf[:])
	proto.enc_settle_req(&w, {id = r.s.id, since = r.s.sess.gen, quiet_ms = QUIET_MS, timeout_ms = WAIT_TIMEOUT_MS})
	i, tk, due, ok := _open_wait(t, &r, proto.MSG_SETTLE, codec.wire_bytes_written(&w))
	if !ok do return

	// Output moves the screen, then nothing for longer than quiet: it settled
	// before the deadline. The loop only wakes past the deadline, with more
	// output in that round.
	r.c.clock.mono_ns += 1
	core.core_session_output(r.c, r.s, transmute([]u8)string("a"))
	settled_gen := r.s.sess.gen
	r.c.clock.mono_ns = due + 1
	core.core_session_output(r.c, r.s, transmute([]u8)string("b"))
	core.core_waits_due(r.c, r.c.clock.mono_ns)

	la, answered := _answer(&r, i, tk)
	if !testing.expect(t, answered, "the settle was answered") do return
	if !testing.expectf(t, la.err.kind == .None, "settled (got %v)", la.err) do return
	rd := codec.wire_reader(la.answer.body)
	res := proto.dec_settle_result(&rd)
	testing.expect_value(t, res.gen, settled_gen)
}

// _open_wait sends a wait request from a new viewer and runs rounds until the
// core holds it open: the viewer, its ticket and the wait's deadline.
@(private = "file")
_open_wait :: proc(t: ^testing.T, r: ^Rig, kind: u8, body: []u8) -> (i: int, tk: ipc.Ticket, due: i64, ok: bool) {
	v: ^core.Core_Viewer
	i, v = rig_open(r)
	if !testing.expect(t, v != nil, "viewer open") do return
	err: ipc.Error
	tk, err = ipc.client_start(&r.peers[i], kind, body)
	if !testing.expect(t, err.kind == .None, "wait sent") do return
	for _ in 0 ..< PUMP_MAX {
		rig_pump(r)
		for &slot in r.c.engine.waits.slots do if slot.ticket != hl.NO_TICKET do return i, tk, slot.due_ns, true
	}
	testing.expect(t, false, "the core holds the wait open")
	return
}

// _answer runs rounds until viewer i gets the answer to tk.
@(private = "file")
_answer :: proc(r: ^Rig, i: int, tk: ipc.Ticket) -> (ipc.Late_Answer, bool) {
	for _ in 0 ..< PUMP_MAX {
		rig_pump(r)
		ev, perr := ipc.client_poll(&r.peers[i], 50 * time.Millisecond)
		if la, ok := ev.(ipc.Late_Answer); ok && la.ticket == tk do return la, true
		if perr.kind != .None && perr.kind != .Timeout do break
	}
	return {}, false
}
