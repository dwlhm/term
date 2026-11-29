package feature_session_core_tests

// SS31 (local part, D15, D21): a connection narrows its own grant and then
// can do only what is left; it can never widen it again.

import "core:testing"
import "core:time"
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

// A transport's opener names the principal of a connection it narrows for
// an adapter: what that connection creates is its own, what the local
// principal has is not; the name is set once and never "local".
@(test)
test_ss31_a_narrowed_client_acts_as_its_principal :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "echo SESSION_A; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(a, "SESSION_A"), "a local session") do return
	bad: Cli
	if !testing.expect(t, cli_conn(&bad), "connected") do return
	for name in ([]string{"local", "a\x1bb", "bad\u0085", "x0123456789012345678901234567890123456789012345678901234567890123"}) {
		testing.expectf(t, _narrow(&bad, {control = true, all_sessions = true, principal = name}) == .Bad_Request, "principal %q refused", name)
	}
	cli_close(&bad)
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	testing.expect_value(t, _narrow(&conn, {control = true, create = true, all_sessions = true, principal = "test:alice"}), proto.Fail_Code{})
	testing.expect_value(t, _narrow(&conn, {control = true, create = true, all_sessions = true, principal = "test:bob"}), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _ask(&conn, proto.MSG_KILL, proto.MSG_OK, _id_body(a)), proto.Fail_Code.Forbidden)
	spawn: [256]u8
	w := ipc.wire_writer(spawn[:])
	spec: proto.Spawn_Msg
	spec.argv[0], spec.argv[1], spec.argc, spec.cols, spec.rows = "/bin/sleep", "100", 2, 80, 24
	proto.enc_spawn(&w, &spec)
	cli_send(&conn, proto.MSG_CREATE, ipc.wire_bytes_written(&w))
	f, ok := cli_answer(&conn, proto.MSG_ATTACHED, 3000)
	if !testing.expect(t, ok && f.kind == proto.MSG_ATTACHED, "created") do return
	r := ipc.wire_reader(f.payload)
	own := ipc.wr_u32(&r)
	admin: Cli
	if !testing.expect(t, cli_conn(&admin), "local client") do return
	defer cli_close(&admin)
	cli_send(&admin, proto.MSG_CLIENTS)
	g, listed := cli_answer(&admin, proto.MSG_CLIENTS_RESULT, 3000)
	seen := false
	if testing.expect(t, listed && g.kind == proto.MSG_CLIENTS_RESULT, "clients listed") {
		cr := ipc.wire_reader(g.payload)
		n := ipc.wr_u32(&cr) // a range's end is read again on every turn
		for _ in 0 ..< n {
			row := proto.dec_client_row(&cr)
			if row.principal == "test:alice" do seen = !row.local && row.control
		}
	}
	testing.expect(t, seen, "client ls shows the principal, not local")
	testing.expect_value(t, _ask(&conn, proto.MSG_KILL, proto.MSG_OK, _id_body(own)), proto.Fail_Code{})
	testing.expect(t, wait_cli_screen(a, "SESSION_A"), "the local session lives on")
}

@(test)
test_grant_expiry_relative_and_past :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a := view_attached(v, view_sh(v, "echo READY; /bin/sleep 100"))
	if !testing.expect(t, wait_cli_screen(a, "READY"), "session ready") do return

	// Past expires_unix is refused immediately
	past: Cli
	if !testing.expect(t, cli_conn(&past), "connected past") do return
	defer cli_close(&past)
	now_unix := time.to_unix_seconds(time.now())
	testing.expect_value(t, _narrow(&past, {all_sessions = true, expires_unix = now_unix - 10}), proto.Fail_Code.Bad_Request)

	// Expires in 1s: allowed now, forbidden after 1.5s
	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected conn") do return
	defer cli_close(&conn)
	testing.expect_value(t, _narrow(&conn, {all_sessions = true, expires_unix = time.to_unix_seconds(time.now()) + 1}), proto.Fail_Code{})
	testing.expect_value(t, _ask(&conn, proto.MSG_READ, proto.MSG_TEXT, _id_body(a, 0)), proto.Fail_Code{})
	time.sleep(1500 * time.Millisecond)
	testing.expect_value(t, _ask(&conn, proto.MSG_READ, proto.MSG_TEXT, _id_body(a, 0)), proto.Fail_Code.Forbidden)
}
