package feature_session_core_tests

// A task is cancelled by its sender (its principal) or by a client with
// control of the session, not by anyone with message on it.

import "core:testing"
import proto "../../session_proto"
import ipc "../../../../packages/ipc"

@(private = "file")
EXP_U :: proto.Expiry_Field{use_limit = .Unlimited}

@(private = "file")
NONE_S :: proto.Entry(proto.Sess_Rule){omitted = true}

@(private = "file")
_sessions :: proc(ids: ^[2]proto.Session_Target, a, b: u32, n: int) -> proto.Entry(proto.Sess_Rule) {
	ids[0], ids[1] = {id = a}, {id = b}
	return {rule = {sessions = {targets = ids[:n]}, expiry = EXP_U}}
}

@(private = "file")
_narrowed :: proc(t: ^testing.T, conn: ^Cli, k: proto.Contract, principal: string) -> bool {
	if !testing.expect(t, cli_conn(conn), "connected") do return false
	b: [4096]u8
	w := ipc.wire_writer(b[:])
	proto.enc_narrow(&w, {contract = k, principal = principal})
	cli_send(conn, proto.MSG_NARROW, ipc.wire_bytes_written(&w))
	f, ok := cli_answer(conn, proto.MSG_OK, 3000)
	return testing.expectf(t, ok && f.kind == proto.MSG_OK, "%s narrowed", principal)
}

// _tell: one TELL; its seq, or the FAIL code.
@(private = "file")
_tell :: proc(conn: ^Cli, m: proto.Queue_Tell_Request) -> (seq: u32, code: proto.Fail_Code) {
	b: [512]u8
	w := ipc.wire_writer(b[:])
	proto.enc_queue_tell_req(&w, m)
	cli_send(conn, proto.MSG_TELL, ipc.wire_bytes_written(&w))
	f, ok := cli_answer(conn, proto.MSG_TELL_RESULT, 3000)
	if !ok do return 0, .Timeout
	if f.kind != proto.MSG_TELL_RESULT do return 0, cli_fail_code(f.payload)
	r := ipc.wire_reader(f.payload)
	_ = ipc.wr_u32(&r)
	return ipc.wr_u32(&r), {}
}

@(test)
test_only_the_sender_or_control_cancels_a_task :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	s := view_attached(v, view_sh(v, "echo QUEUE; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(s, "QUEUE"), "a session with a queue") do return
	ids: [2]proto.Session_Target
	msg := _sessions(&ids, s, 0, 1)
	k := proto.Contract{spawn = {omitted = true}, observe = msg, act = NONE_S, kill = NONE_S, shape = NONE_S, message = msg}
	alice, mallory: Cli
	if !_narrowed(t, &alice, k, "test:alice") || !_narrowed(t, &mallory, k, "test:mallory") do return
	defer { cli_close(&alice); cli_close(&mallory) }
	seq, code := _tell(&alice, {session = s, action = .Create, text = "build it"})
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	_, code = _tell(&mallory, {session = s, seq = seq, action = .Cancel})
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
	_, code = _tell(&alice, {session = s, seq = seq, action = .Cancel})
	testing.expect_value(t, code, proto.Fail_Code{})
	seq2, code2 := _tell(&mallory, {session = s, action = .Create, text = "another"})
	if !testing.expect_value(t, code2, proto.Fail_Code{}) do return
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "the local owner") do return
	defer cli_close(&owner)
	_, code = _tell(&owner, {session = s, seq = seq2, action = .Cancel})
	testing.expect_value(t, code, proto.Fail_Code{})
}
