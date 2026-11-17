package feature_session_core_tests

// SS31 (local part, D15, D21): a connection narrows its own grant and then
// can do only what is left; it can never widen it again.

import "core:testing"
import proto "../../session_proto"
import ipc "../../../platform/ipc"

// _ask sends one request and says how it was answered: 0 = want, else the FAIL code.
@(private = "file")
_ask :: proc(conn: ^Cli, kind, want: u8, body: []u8 = nil) -> proto.Fail_Code {
	cli_send(conn, kind, body)
	f, ok := cli_answer(conn, want, 3000)
	if !ok do return .Timeout
	return {} if f.kind == want else cli_fail_code(f.payload)
}

@(private = "file")
_narrow :: proc(conn: ^Cli, m: proto.Narrow_Request) -> proto.Fail_Code {
	b: [512]u8
	w := ipc.wire_writer(b[:])
	proto.enc_narrow(&w, m)
	return _ask(conn, proto.MSG_NARROW, proto.MSG_OK, ipc.wire_bytes_written(&w))
}

@(private = "file")
_id_body :: proc(id: u32, extra: ..u32) -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	for v in ([]u32{id}) do append(&b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
	for v in extra do append(&b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
	return b[:]
}

@(test)
test_ss31_a_narrowed_client_does_only_what_is_left :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "echo SESSION_A; /bin/cat"))
	b := view_attached(v, view_sh(v, "echo SESSION_B; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(a, "SESSION_A") && wait_cli_screen(b, "SESSION_B"), "two sessions") do return
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	scope := [1]u32{a}
	testing.expect_value(t, _narrow(&conn, {control = false, sessions = scope[:]}), proto.Fail_Code{})
	testing.expect_value(t, _narrow(&conn, {control = true, sessions = scope[:]}), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _narrow(&conn, {all_sessions = true}), proto.Fail_Code.Forbidden)
	// what an observer of session A may not do
	testing.expect_value(t, _ask(&conn, proto.MSG_KILL, proto.MSG_OK, _id_body(a)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _ask(&conn, proto.MSG_SHUTDOWN, proto.MSG_OK), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _ask(&conn, proto.MSG_SEND, proto.MSG_OK, _id_body(a)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _ask(&conn, proto.MSG_READ, proto.MSG_TEXT, _id_body(b, 0)), proto.Fail_Code.Forbidden)
	spawn: [256]u8
	w := ipc.wire_writer(spawn[:])
	spec: proto.Spawn_Msg
	spec.argv[0], spec.argc, spec.cols, spec.rows = "/bin/true", 1, 80, 24
	proto.enc_spawn(&w, &spec)
	testing.expect_value(t, _ask(&conn, proto.MSG_CREATE, proto.MSG_ATTACHED, ipc.wire_bytes_written(&w)), proto.Fail_Code.Forbidden)
	// and what it may
	testing.expect_value(t, _ask(&conn, proto.MSG_READ, proto.MSG_TEXT, _id_body(a, 0)), proto.Fail_Code{})
	cli_send(&conn, proto.MSG_LIST)
	f, ok := cli_answer(&conn, proto.MSG_SESSIONS, 3000)
	if testing.expect(t, ok && f.kind == proto.MSG_SESSIONS, "LIST answered") {
		r := ipc.wire_reader(f.payload)
		n := ipc.wr_u32(&r)
		row := proto.dec_row(&r)
		testing.expectf(t, n == 1 && row.id == a, "LIST shows only session A: %d rows, first %d", n, row.id)
	}
	// its attach watches, even when it does not ask to observe
	ch, attached := cli_attach_channel(&conn, a)
	if testing.expect(t, attached, "attached to A") {
		cli_type(&conn, ch, "FROM_OBSERVER\r")
		_ = _ask(&conn, proto.MSG_LIST, proto.MSG_SESSIONS) // behind the typing on one connection
		testing.expect(t, !contains(cli_screen(a), "FROM_OBSERVER"), "an observing grant never types")
	}
}
