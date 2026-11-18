package feature_program

// The program's one link to the session core, opened by its first session
// op and driven by the loop (ipc.client_pollfd): a .Core op is a request in
// flight that its answer or FAIL ends; a LEASE_EVENT notice goes to the
// .Lease_Events streams of its session. When the link goes, every op on it
// fails. A lease lives exactly as long as this link.

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import proto "../session_proto"
import ipc "../../platform/ipc"

// core_start sends a request for the op being started (its id is
// pg.next_op); start = a core is started when none runs.
core_start :: proc(pg: ^Program, kind: u8, body: []u8, push: Push_Value, start := false) -> (Op, string) {
	if !pg.core_open {
		if err := proto.session_open(&pg.core, .Cli, start); err.kind != .None {
			if err.kind == .No_Server do return {}, "no session core is running (term session new starts one)"
			return {}, fmt.tprintf("cannot reach the session core: %s", ipc.error_message(err))
		}
		pg.core_open = true
	}
	tk, err := ipc.client_start(&pg.core, kind, body)
	if err.kind != .None do return {}, fmt.tprintf("session core: %s", ipc.error_message(err))
	return Op{kind = .Core, ticket = tk, push = push}, ""
}

// core_pump handles everything the core has sent (after the loop's poll).
core_pump :: proc(pg: ^Program) {
	for pg.core_open {
		ev, err := ipc.client_poll(&pg.core, ipc.NO_WAIT)
		if err.kind == .Timeout do return
		if err.kind != .None {
			core_close(pg, "the session core went away")
			return
		}
		switch e in ev {
		case ipc.Late_Answer: _answer(pg, e)
		case ipc.Notice:      if e.kind == proto.MSG_LEASE_EVENT do _lease_event(pg, e.body)
		case ipc.Stream_Fd:   posix.close(e.fd)
		case ipc.Progress, ipc.Stream_Data, ipc.Stream_End: // a program attaches nothing
		}
	}
}

// core_close ends the link; the ops on it fail with why.
core_close :: proc(pg: ^Program, why: string) {
	if !pg.core_open do return
	ipc.client_close(&pg.core)
	pg.core_open = false
	for i := len(pg.ops) - 1; i >= 0; i -= 1 {
		if pg.ops[i].kind == .Core || pg.ops[i].kind == .Lease_Events do ops_fail(pg, i, "failed", why)
	}
}

@(private = "file")
_answer :: proc(pg: ^Program, a: ipc.Late_Answer) {
	for op, i in pg.ops {
		if op.kind != .Core || op.ticket != a.ticket do continue
		if a.err.kind == .None {
			ops_finish_with(pg, i, a.answer.body, op.push)
			return
		}
		if a.err.kind == .Failed && proto.Fail_Code(a.err.code) == .Timeout && op.timed_out != nil {
			ops_finish_with(pg, i, nil, op.timed_out)
			return
		}
		code := "failed"
		if a.err.kind == .Failed {
			#partial switch proto.Fail_Code(a.err.code) {
			case .Busy, .Forbidden: code = "refused"
			case .Timeout:          code = "timeout"
			}
		}
		reason := a.err.reason if len(a.err.reason) > 0 else ipc.error_message(a.err)
		ops_fail(pg, i, code, strings.concatenate({"session core: ", reason}, context.temp_allocator))
		return
	}
	// an op that was cancelled: its answer has nowhere to go
}

@(private = "file")
_lease_event :: proc(pg: ^Program, body: []u8) {
	r := ipc.wire_reader(body)
	ev := proto.dec_lease_event(&r)
	if !r.ok do return
	for op, i in pg.ops do if op.kind == .Lease_Events && op.session == ev.id do ops_emit(pg, i, body, push_lease_event)
}
