package feature_session_core_tests

// Requests over a Cli link (msg_request.odin): send TELL, NEXT, ANSWER,
// PROGRESS, CANCEL and RESULT, and read what comes back, decoded (strings
// cloned to the temp allocator, so they outlive the next frame).

import "core:strings"
import "core:time"
import proto "../../session_proto"
import ipc "../../../platform/ipc"

Req_Reply :: struct {
	kind:   u8, // the frame: MSG_TELL_RESULT, MSG_TELL_PROGRESS, MSG_REQUEST, MSG_OK, MSG_REQUEST_ENDED, MSG_FAIL (0 = nothing came)
	code:   proto.Fail_Code,
	reason: string,
	result: proto.Tell_Result,
	taken:  proto.Next_Result,
	ended:  proto.Request_Ended,
}

req_tell :: proc(conn: ^Cli, m: proto.Tell_Request) {
	b: [proto.TELL_BODY_MAX + 64]u8
	w := ipc.wire_writer(b[:])
	proto.enc_tell_req(&w, m)
	cli_send(conn, proto.MSG_TELL, ipc.wire_bytes_written(&w))
}

req_next :: proc(conn: ^Cli, sid: u32, hold := false, timeout_ms: u32 = 0) {
	b: [16]u8
	w := ipc.wire_writer(b[:])
	proto.enc_next_req(&w, {sid = sid, timeout_ms = timeout_ms, hold = hold})
	cli_send(conn, proto.MSG_NEXT, ipc.wire_bytes_written(&w))
}

req_answer :: proc(conn: ^Cli, sid: u32, id: u64, text: string, final := true, failed := false) {
	b: [8192]u8
	w := ipc.wire_writer(b[:])
	proto.enc_answer(&w, {sid = sid, id = id, failed = failed, text = text})
	cli_send(conn, proto.MSG_ANSWER if final else proto.MSG_PROGRESS, ipc.wire_bytes_written(&w))
}

req_cancel :: proc(conn: ^Cli, id: u64) {
	b: [8]u8
	w := ipc.wire_writer(b[:])
	ipc.ww_u64(&w, id)
	cli_send(conn, proto.MSG_CANCEL, ipc.wire_bytes_written(&w))
}

req_result :: proc(conn: ^Cli, ids: []u64, wait := false, follow := false, timeout_ms: u32 = 0) {
	m := proto.Result_Request{wait = wait, follow = follow, timeout_ms = timeout_ms}
	m.n_ids = u32(copy(m.ids[:], ids))
	b: [128]u8
	w := ipc.wire_writer(b[:])
	proto.enc_result_req(&w, m)
	cli_send(conn, proto.MSG_RESULT, ipc.wire_bytes_written(&w))
}

// req_reply reads the next answer, progress or MSG_REQUEST_ENDED on conn
// (row events are skipped).
req_reply :: proc(conn: ^Cli, ms := 3000) -> (out: Req_Reply) {
	for {
		f, ok := cli_frame(conn, ms)
		if !ok do return
		r := ipc.wire_reader(f.payload)
		switch f.kind {
		case proto.MSG_TELL_RESULT, proto.MSG_TELL_PROGRESS:
			out.result = proto.dec_tell_result(&r)
			out.result.progress = strings.clone(out.result.progress, context.temp_allocator)
			out.result.text = strings.clone(out.result.text, context.temp_allocator)
		case proto.MSG_REQUEST:
			out.taken = proto.dec_next_result(&r)
			out.taken.body = strings.clone(out.taken.body, context.temp_allocator)
		case proto.MSG_REQUEST_ENDED:
			out.ended = proto.dec_request_ended(&r)
		case proto.MSG_FAIL:
			out.code = cli_fail_code(f.payload)
			out.reason = strings.clone(cli_fail_reason(f.payload), context.temp_allocator)
		case proto.MSG_OK:
		case:
			continue
		}
		out.kind = f.kind
		return
	}
}

// req_listening waits until n workers of id wait in NEXT (a TELL on another
// connection must not overtake them: with none waiting it is rejected).
req_listening :: proc(id: u32, n: u32) -> bool {
	for _ in 0 ..< 300 {
		rows: [16]proto.Session_Row
		for r in cli_list_rows(rows[:]) do if r.id == id && r.listening == n do return true
		time.sleep(10 * time.Millisecond)
	}
	return false
}

// req_row: session id's row once it shows listening and serving (requests
// on another connection may still be on their way), or as it is after 3 s.
req_row :: proc(id: u32, listening, serving: u32) -> (row: proto.Session_Row) {
	for _ in 0 ..< 300 {
		rows: [16]proto.Session_Row
		for r in cli_list_rows(rows[:]) do if r.id == id do row = r
		if row.listening == listening && row.serving == serving do return
		time.sleep(10 * time.Millisecond)
	}
	return
}

// req_narrow narrows conn's grant (MSG_NARROW); true = it took.
req_narrow :: proc(conn: ^Cli, m: proto.Narrow_Request) -> bool {
	b: [512]u8
	w := ipc.wire_writer(b[:])
	proto.enc_narrow(&w, m)
	cli_send(conn, proto.MSG_NARROW, ipc.wire_bytes_written(&w))
	f, ok := cli_answer(conn, proto.MSG_OK, 3000)
	return ok && f.kind == proto.MSG_OK
}
