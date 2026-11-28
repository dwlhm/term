package feature_session_core_tests

// Queue test helpers over a Cli link (role Cli): send tell, claim, show, wait,
// release, set, and list, and decode incoming frames.

import "core:strings"
import "core:time"
import proto "../../session_proto"
import ipc "../../../platform/ipc"

cli_queue_tell :: proc(conn: ^Cli, m: proto.Queue_Tell_Request) -> (res: proto.Queue_Tell_Result, code: proto.Fail_Code, ok: bool) {
	b: [proto.QUEUE_TEXT_MAX + 64]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_tell_req(&w, m)
	cli_send(conn, proto.MSG_TELL, ipc.wire_bytes_written(&w))
	f, got := cli_answer(conn, proto.MSG_TELL_RESULT, 5000)
	if !got do return {}, .Timeout, false
	if f.kind == proto.MSG_FAIL do return {}, cli_fail_code(f.payload), false
	r := ipc.wire_reader(f.payload)
	res = proto.dec_queue_tell_res(&r)
	return res, {}, ipc.wr_done(&r)
}

cli_queue_claim :: proc(conn: ^Cli, m: proto.Queue_Claim_Request) -> (res: proto.Queue_Claim_Result, code: proto.Fail_Code, ok: bool) {
	b: [64]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_claim_req(&w, m)
	cli_send(conn, proto.MSG_QUEUE_CLAIM, ipc.wire_bytes_written(&w))
	f, got := cli_answer(conn, proto.MSG_QUEUE_CLAIM_RESULT, 5000)
	if !got do return {}, .Timeout, false
	if f.kind == proto.MSG_FAIL do return {}, cli_fail_code(f.payload), false
	r := ipc.wire_reader(f.payload)
	res = proto.dec_queue_claim_res(&r, context.temp_allocator)
	return res, {}, ipc.wr_done(&r)
}

cli_queue_show :: proc(conn: ^Cli, m: proto.Queue_Show_Request) -> (res: proto.Queue_Show_Result, code: proto.Fail_Code, ok: bool) {
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_show_req(&w, m)
	cli_send(conn, proto.MSG_QUEUE_SHOW, ipc.wire_bytes_written(&w))
	f, got := cli_answer(conn, proto.MSG_QUEUE_SHOW_RESULT, 5000)
	if !got do return {}, .Timeout, false
	if f.kind == proto.MSG_FAIL do return {}, cli_fail_code(f.payload), false
	r := ipc.wire_reader(f.payload)
	res = proto.dec_queue_show_res(&r, context.temp_allocator)
	return res, {}, ipc.wr_done(&r)
}

cli_queue_wait :: proc(conn: ^Cli, m: proto.Queue_Wait_Request) -> (res: proto.Queue_Wait_Result, code: proto.Fail_Code, ok: bool) {
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_wait_req(&w, m)
	cli_send(conn, proto.MSG_QUEUE_WAIT, ipc.wire_bytes_written(&w))
	f, got := cli_answer(conn, proto.MSG_QUEUE_WAIT_RESULT, 5000)
	if !got do return {}, .Timeout, false
	if f.kind == proto.MSG_FAIL do return {}, cli_fail_code(f.payload), false
	r := ipc.wire_reader(f.payload)
	res = proto.dec_queue_wait_res(&r)
	return res, {}, ipc.wr_done(&r)
}

cli_queue_release :: proc(conn: ^Cli, m: proto.Queue_Release_Request) -> (code: proto.Fail_Code, ok: bool) {
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_release_req(&w, m)
	cli_send(conn, proto.MSG_QUEUE_RELEASE, ipc.wire_bytes_written(&w))
	f, got := cli_answer(conn, proto.MSG_OK, 5000)
	if !got do return .Timeout, false
	if f.kind == proto.MSG_FAIL do return cli_fail_code(f.payload), false
	return {}, f.kind == proto.MSG_OK
}

cli_queue_set :: proc(conn: ^Cli, m: proto.Queue_Set_Request) -> (code: proto.Fail_Code, ok: bool) {
	b: [32]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_set_req(&w, m)
	cli_send(conn, proto.MSG_QUEUE_SET, ipc.wire_bytes_written(&w))
	f, got := cli_answer(conn, proto.MSG_OK, 5000)
	if !got do return .Timeout, false
	if f.kind == proto.MSG_FAIL do return cli_fail_code(f.payload), false
	return {}, f.kind == proto.MSG_OK
}

cli_queue_counts :: proc(sid: u32) -> (pending, claimed: u32, ok: bool) {
	rows: [16]proto.Session_Row
	for r in cli_list_rows(rows[:]) {
		if r.id == sid do return r.queue_pending, r.queue_claimed, true
	}
	return 0, 0, false
}
