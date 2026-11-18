package feature_program

// Native ops on requests (session_proto/msg_request.odin): tell, a stream of
// its progress notes and then its result; next_request, one request to a
// session the program takes and holds (it ends when the program does);
// answer and progress on one it took; request_ends, a stream of the requests
// it took that ended without its answer. A fiber that stops waiting does not
// leave work behind: its NEXT is withdrawn (UNLISTEN), its TELL cancelled.

import proto "../session_proto"
import ipc "../../platform/ipc"
import lua "../../platform/lua"

// op_start_tell: {id, body, timeout = s, parent}; from = the program's own
// session (a request it sends while serving one serves that one).
op_start_tell :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "tell takes a session"
	body := field_str(L, 2, "body")
	if len(body) > proto.TELL_BODY_MAX do return {}, "tell: the text is over 16 KiB"
	timeout := field_num(L, 2, "timeout")
	if timeout < 0 do return {}, "tell: timeout is ≥ 0"
	msg := make([]u8, len(body) + 64, context.temp_allocator)
	w := ipc.wire_writer(msg)
	proto.enc_tell_req(&w, {to = id, from = pg.opts.session, timeout_ms = _ms(timeout), parent = u64(field_num(L, 2, "parent")), wait = true, body = body})
	op, err := core_start(pg, proto.MSG_TELL, ipc.wire_bytes_written(&w), push_tell)
	op.kind = .Tell
	return op, err
}

// op_start_next_request: {id, timeout = s}: the next request to the session
// ({id, session, from, parent, body}), nil when none came in time.
op_start_next_request :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "next_request takes a session"
	timeout := field_num(L, 2, "timeout")
	if timeout < 0 do return {}, "next_request: timeout is ≥ 0"
	b: [16]u8
	w := ipc.wire_writer(b[:])
	proto.enc_next_req(&w, {sid = id, timeout_ms = _ms(timeout), hold = true})
	op, err := core_start(pg, proto.MSG_NEXT, ipc.wire_bytes_written(&w), push_next_request)
	op.kind, op.session, op.timed_out = .Next, id, push_nil
	return op, err
}

// op_start_answer / op_start_progress: {session, id, text, failed}.
op_start_answer :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) { return _answer(pg, L, proto.MSG_ANSWER) }
op_start_progress :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) { return _answer(pg, L, proto.MSG_PROGRESS) }

@(private = "file")
_answer :: proc(pg: ^Program, L: ^lua.State, kind: u8) -> (Op, string) {
	sid, id := u32(field_num(L, 2, "session")), u64(field_num(L, 2, "id"))
	if sid == 0 || id == 0 do return {}, "answer and progress take a request ({id, session, …} as next_request gives)"
	text := field_str(L, 2, "text")
	msg := make([]u8, len(text) + 32, context.temp_allocator)
	w := ipc.wire_writer(msg)
	proto.enc_answer(&w, {sid = sid, id = id, failed = field_bool(L, 2, "failed"), text = text})
	return core_start(pg, kind, ipc.wire_bytes_written(&w), push_true)
}

// op_start_request_ends: a stream of {id, session, status} for requests to
// the session the program took that ended without its answer.
op_start_request_ends :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	id := session_arg(L) or_else 0
	if id == 0 do return {}, "request_ends takes a session"
	if err := core_link(pg); len(err) > 0 do return {}, err
	return Op{kind = .Request_Ends, session = id}, ""
}

// ops_cancel drops op i, which its fiber no longer waits for: a NEXT is
// withdrawn; a TELL is cancelled, or once its id is known when it is not yet.
ops_cancel :: proc(pg: ^Program, i: int) {
	op := &pg.ops[i]
	#partial switch op.kind {
	case .Next:
		b: [8]u8
		w := ipc.wire_writer(b[:])
		proto.enc_unlisten(&w, {sid = op.session, req = u32(op.ticket)})
		_send_only(pg, proto.MSG_UNLISTEN, ipc.wire_bytes_written(&w))
	case .Tell:
		if op.request == 0 {
			op.orphan = true // its Accepted comes: cancelled then (core.odin)
			return
		}
		ops_cancel_request(pg, op.request)
	case .Adapter:
		adapter_drop(op.adapter)
	}
	ordered_remove(&pg.ops, i) // a core answer that still comes finds no op
}

// ops_cancel_request cancels request id (a TELL its fiber gave up on).
ops_cancel_request :: proc(pg: ^Program, id: u64) {
	b: [8]u8
	w := ipc.wire_writer(b[:])
	ipc.ww_u64(&w, id)
	_send_only(pg, proto.MSG_CANCEL, ipc.wire_bytes_written(&w))
}

// _send_only sends a request whose answer nobody waits for (it finds no op).
@(private = "file")
_send_only :: proc(pg: ^Program, kind: u8, body: []u8) {
	if pg.core_open do _, _ = ipc.client_start(&pg.core, kind, body)
}
