package feature_program

// The program's one link to the session core, opened by its first session
// op and driven by the loop (ipc.client_pollfd): a .Core, .Next or .Tell op
// is a request in flight that its answer or FAIL ends (a .Tell hears its
// progress first); a LEASE_EVENT or REQUEST_ENDED notice goes to the streams
// of its session. When the link goes, every op on it fails. A lease, and a
// request the program took, lives exactly as long as this link.

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import proto "../session_proto"
import ipc "../../platform/ipc"

// core_start sends a request for the op being started (its id is
// pg.next_op); start = a core is started when none runs.
core_start :: proc(pg: ^Program, kind: u8, body: []u8, push: Push_Value, start := false) -> (Op, string) {
	if e := core_link(pg, start); len(e) > 0 do return {}, e
	tk, err := ipc.client_start(&pg.core, kind, body)
	if err.kind != .None do return {}, fmt.tprintf("session core: %s", ipc.error_message(err))
	return Op{kind = .Core, ticket = tk, push = push}, ""
}

// core_link opens the link when it is not open ("" = it is).
core_link :: proc(pg: ^Program, start := false) -> string {
	if pg.core_open do return ""
	if err := proto.session_open(&pg.core, .Cli, start); err.kind != .None {
		if err.kind == .No_Server do return "no session core is running (term session new starts one)"
		return fmt.tprintf("cannot reach the session core: %s", ipc.error_message(err))
	}
	pg.core_open = true
	return ""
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
		case ipc.Progress:    _progress(pg, e)
		case ipc.Notice:      _notice(pg, e)
		case ipc.Stream_Fd:   posix.close(e.fd)
		case ipc.Stream_Data, ipc.Stream_End: // a program attaches nothing
		}
	}
}

// ON_LINK: the ops that live on the link; TICKETED: those a request ends.
@(private = "file")
ON_LINK :: bit_set[Op_Kind]{.Core, .Next, .Tell, .Lease_Events, .Request_Ends}
@(private = "file")
TICKETED :: bit_set[Op_Kind]{.Core, .Next, .Tell}

// core_close ends the link; the ops on it fail with why.
core_close :: proc(pg: ^Program, why: string) {
	if !pg.core_open do return
	ipc.client_close(&pg.core)
	pg.core_open = false
	for i := len(pg.ops) - 1; i >= 0; i -= 1 {
		if pg.ops[i].kind in ON_LINK do ops_fail(pg, i, "failed", why)
	}
}

@(private = "file")
_answer :: proc(pg: ^Program, a: ipc.Late_Answer) {
	for op, i in pg.ops {
		if op.kind not_in TICKETED || op.ticket != a.ticket do continue
		switch {
		case op.orphan: // a TELL nobody waits for: it ended before its id came
			ordered_remove(&pg.ops, i)
			return
		case a.err.kind == .None && op.kind == .Tell:
			ops_emit(pg, i, a.answer.body, op.push) // the result, then the stream ends
			ops_finish(pg, i)
			return
		case a.err.kind == .None:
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

// _progress: a TELL's Accepted gives its id (an orphan is cancelled now);
// a progress note goes to its stream.
@(private = "file")
_progress :: proc(pg: ^Program, e: ipc.Progress) {
	for &op, i in pg.ops {
		if op.kind != .Tell || op.ticket != e.ticket do continue
		r := ipc.wire_reader(e.body)
		res := proto.dec_tell_result(&r)
		if !ipc.wr_done(&r) do return
		if res.phase == .Accepted {
			op.request = res.id
			if op.orphan {
				ops_cancel_request(pg, res.id)
				ordered_remove(&pg.ops, i)
			}
		} else if res.phase == .Progress && !op.orphan {
			ops_emit(pg, i, e.body, op.push)
		}
		return
	}
}

@(private = "file")
_notice :: proc(pg: ^Program, e: ipc.Notice) {
	r := ipc.wire_reader(e.body)
	switch e.kind {
	case proto.MSG_LEASE_EVENT:
		ev := proto.dec_lease_event(&r)
		if !r.ok do return
		for op, i in pg.ops do if op.kind == .Lease_Events && op.session == ev.id do ops_emit(pg, i, e.body, push_lease_event)
	case proto.MSG_REQUEST_ENDED:
		ev := proto.dec_request_ended(&r)
		if !r.ok do return
		for op, i in pg.ops do if op.kind == .Request_Ends && op.session == ev.sid do ops_emit(pg, i, e.body, push_request_ended)
	}
}
