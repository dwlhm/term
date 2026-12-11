package feature_session_core_tests

// A grant names sessions by id, by name, or as the principal's own. Every
// path that checks a grant against a session (a request, LIST, a row event,
// REMOVED) matches all three, so a session a client may READ is one it can
// also see listed and hear about.

import "core:testing"
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

@(private = "file")
EXP_U :: proto.Expiry_Field{use_limit = .Unlimited}

@(private = "file")
NONE_S :: proto.Entry(proto.Sess_Rule){omitted = true}

@(private = "file")
_ask :: proc(conn: ^Cli, kind, want: u8, body: []u8 = nil) -> proto.Fail_Code {
	cli_send(conn, kind, body)
	f, ok := cli_answer(conn, want, 3000)
	if !ok do return .Timeout
	return {} if f.kind == want else cli_fail_code(f.payload)
}

@(private = "file")
_narrow :: proc(conn: ^Cli, k: proto.Contract, principal := "") -> proto.Fail_Code {
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_narrow(&w, {contract = k, principal = principal})
	return _ask(conn, proto.MSG_NARROW, proto.MSG_OK, codec.wire_bytes_written(&w))
}

@(private = "file")
_create :: proc(conn: ^Cli, name := "") -> (id: u32, ok: bool) {
	b: [256]u8
	w := codec.wire_writer(b[:])
	spec: proto.Spawn_Msg
	spec.argv[0], spec.argv[1], spec.argc, spec.cols, spec.rows, spec.name = "/bin/sleep", "100", 2, 80, 24, name
	proto.enc_spawn(&w, &spec)
	cli_send(conn, proto.MSG_CREATE, codec.wire_bytes_written(&w))
	f := cli_answer(conn, proto.MSG_ATTACHED, 3000) or_return
	if f.kind != proto.MSG_ATTACHED do return 0, false
	r := codec.wire_reader(f.payload)
	return codec.wr_u32(&r), true
}

@(private = "file")
_u32s :: proc(vals: ..u32) -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	for v in vals do append(&b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
	return b[:]
}

// _listed: the ids LIST answers.
@(private = "file")
_listed :: proc(conn: ^Cli) -> (ids: [dynamic]u32, ok: bool) {
	ids = make([dynamic]u32, context.temp_allocator)
	cli_send(conn, proto.MSG_LIST)
	f := cli_answer(conn, proto.MSG_SESSIONS, 3000) or_return
	if f.kind != proto.MSG_SESSIONS do return ids, false
	r := codec.wire_reader(f.payload)
	n := codec.wr_u32(&r)
	for _ in 0 ..< n do append(&ids, proto.dec_row(&r).id)
	return ids, true
}

@(test)
test_grant_by_name_covers_the_named_session :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	admin: Cli
	if !testing.expect(t, cli_conn(&admin), "local client") do return
	defer cli_close(&admin)
	build, ok1 := _create(&admin, "build")
	other, ok2 := _create(&admin, "other")
	if !testing.expect(t, ok1 && ok2, "two named sessions") do return

	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	tgt := [1]proto.Session_Target{{name = "build"}}
	k := proto.Contract{spawn = {omitted = true}, observe = {rule = {sessions = {targets = tgt[:]}, expiry = EXP_U}}, act = NONE_S, kill = NONE_S, shape = NONE_S}
	testing.expect_value(t, _narrow(&conn, k), proto.Fail_Code{})
	testing.expect_value(t, _ask(&conn, proto.MSG_READ, proto.MSG_TEXT, _u32s(build, 0)), proto.Fail_Code{})
	testing.expect_value(t, _ask(&conn, proto.MSG_READ, proto.MSG_TEXT, _u32s(other, 0)), proto.Fail_Code.Forbidden)
	ids, listed := _listed(&conn)
	testing.expectf(t, listed && len(ids) == 1 && ids[0] == build, "LIST shows only 'build': %v", ids[:])
}

@(test)
test_own_scope_lists_and_hears_about_its_sessions :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	admin: Cli
	if !testing.expect(t, cli_conn(&admin), "local client") do return
	defer cli_close(&admin)
	_, theirs := _create(&admin)
	if !testing.expect(t, theirs, "a session of the local principal") do return

	conn: Cli
	if !testing.expect(t, cli_conn(&conn), "connected") do return
	defer cli_close(&conn)
	own := proto.Entry(proto.Sess_Rule){rule = {sessions = {own = true}, expiry = EXP_U}}
	k := proto.Contract{spawn = {rule = {max = {present = true, limit = 4}, expiry = EXP_U}}, observe = own, act = own, kill = own, shape = NONE_S}
	testing.expect_value(t, _narrow(&conn, k, "test:bob"), proto.Fail_Code{})
	mine, created := _create(&conn)
	if !testing.expect(t, created, "bob creates a session") do return
	testing.expect_value(t, _ask(&conn, proto.MSG_READ, proto.MSG_TEXT, _u32s(mine, 0)), proto.Fail_Code{})
	ids, listed := _listed(&conn)
	testing.expectf(t, listed && len(ids) == 1 && ids[0] == mine, "LIST shows bob's own session %d only: %v", mine, ids[:])

	cli_send(&conn, proto.MSG_KILL, _u32s(mine))
	killed, removed := false, false
	for !(killed && removed) {
		f, ok := cli_frame(&conn, 3000)
		if !ok do break
		if f.kind == proto.MSG_OK do killed = true
		if f.kind == proto.MSG_REMOVED do removed = true
		if f.kind == proto.MSG_FAIL do break
	}
	testing.expect(t, killed, "bob kills his own session")
	testing.expect(t, removed, "and hears it was removed")
}
