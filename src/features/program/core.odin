package feature_program

// The program's one link to the session core, opened by its first session
// op and driven by the loop (ipc.client_wait_source): .Core ops are requests in
// flight that their answer or FAIL ends; a LEASE_EVENT notice
// goes to the streams of its session.

import "core:fmt"
import "core:strings"
import "core:sys/posix"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

core_start :: proc(pg: ^Program, kind: u8, body: []u8, push: Push_Value, start := false) -> (Op, string) {
	if e := core_link(pg, start); len(e) > 0 do return {}, e
	tk, err := ipc.client_start(&pg.core, kind, body)
	if err.kind != .None do return {}, fmt.tprintf("session core: %s", ipc.error_message(err))
	return Op{kind = .Core, ticket = tk, push = push}, ""
}

core_link :: proc(pg: ^Program, start := false) -> string {
	if pg.core_open do return ""
	if err := rt.session_open(&pg.core, .Cli, start); err.kind != .None {
		if err.kind == .No_Server do return "no session core is running (termctl new starts one)"
		return fmt.tprintf("cannot reach the session core: %s", ipc.error_message(err))
	}
	if c, has_c := pg.opts.contract.?; has_c {
		buf: [8192]u8
		w := codec.wire_writer(buf[:])
		proto.enc_narrow(&w, {contract = c, remote = false})
		if !w.ok {
			ipc.client_close(&pg.core)
			return "cannot encode self-confinement contract"
		}
		if _, nerr := ipc.client_call(&pg.core, proto.MSG_NARROW, codec.wire_bytes_written(&w)); nerr.kind != .None {
			ipc.client_close(&pg.core)
			return fmt.tprintf("cannot confine program connection: %s", ipc.error_message(nerr))
		}
	}
	pg.core_open = true
	return ""
}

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
		case ipc.Progress:
		case ipc.Notice:      _notice(pg, e)
		case ipc.Stream_Fd:   posix.close(e.fd)
		case ipc.Stream_Data, ipc.Stream_End:
		}
	}
}

@(private = "file")
ON_LINK :: bit_set[Op_Kind]{.Core, .Lease_Events}
@(private = "file")
TICKETED :: bit_set[Op_Kind]{.Core}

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
}

@(private = "file")
_notice :: proc(pg: ^Program, e: ipc.Notice) {
	if e.kind != proto.MSG_LEASE_EVENT do return
	r := codec.wire_reader(e.body)
	ev := proto.dec_lease_event(&r)
	if !r.ok do return
	for op, i in pg.ops do if op.kind == .Lease_Events && op.session == ev.id do ops_emit(pg, i, e.body, push_lease_event)
}
