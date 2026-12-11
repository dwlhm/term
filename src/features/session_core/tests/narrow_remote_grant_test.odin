package feature_session_core_tests

// W4-6c: a Remote connection gets exactly the rights of its grant. The owner
// root has no local_only, so a NARROW with remote=true to a grant without
// local_only is accepted (P1); a local_only entry gives a Remote nothing (N1);
// Remote never returns to Local (N2); a grant never widens (N3); a spent part
// of a duration is gone (N4). model: formal/grants Model.bend narrow.

import "core:testing"
import "core:time"
import proto "../../../../packages/session_wire"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_grant :: proc(targets: []proto.Session_Target, exp: proto.Expiry_Field, inert_kill := false) -> (c: proto.Contract) {
	c.spawn.omitted, c.shape.omitted, c.kill.omitted = true, true, true
	c.observe = {rule = {sessions = {targets = targets}, expiry = exp}}
	c.act = {rule = {sessions = {targets = targets}, expiry = exp}}
	if inert_kill do c.kill = {} // a class without rights: a Remote holds it inside any grant
	return
}

@(private = "file")
_UNLIMITED :: proto.Expiry_Field{use_limit = .Unlimited}

@(private = "file")
_send :: proc(conn: ^Cli, id: u32, text: string) -> proto.Fail_Code {
	b: [128]u8
	w := codec.wire_writer(b[:])
	proto.enc_send_req(&w, {id = id, bytes = transmute([]u8)text})
	cli_send(conn, proto.MSG_SEND, codec.wire_bytes_written(&w))
	f, ok := cli_answer(conn, proto.MSG_OK, 3000)
	if !ok do return .Timeout
	if f.kind == proto.MSG_OK do return {}
	return cli_fail_code(f.payload)
}

@(private = "file")
_read :: proc(conn: ^Cli, id: u32) -> proto.Fail_Code {
	body := _read_body(id)
	cli_send(conn, proto.MSG_READ, body[:])
	f, ok := cli_answer(conn, proto.MSG_TEXT, 3000)
	if !ok do return .Timeout
	if f.kind == proto.MSG_TEXT do return {}
	return cli_fail_code(f.payload)
}

@(private = "file")
_two_sessions :: proc(v: ^View) -> (a, b: u32) {
	script := "echo READY; read x; echo GOT_$x; /bin/sleep 100"
	a = view_attached(v, view_sh(v, script))
	b = view_attached(v, view_sh(v, script))
	return
}

@(test)
test_remote_gets_exactly_its_grant :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a, b := _two_sessions(v)
	if !testing.expect(t, wait_cli_screen(a, "READY") && wait_cli_screen(b, "READY"), "sessions ready") do return
	guest: Cli
	if !testing.expect(t, cli_conn(&guest), "connected") do return
	defer cli_close(&guest)
	ts := [1]proto.Session_Target{{id = a}}
	code, _ := _narrow_remote(&guest, _grant(ts[:], _UNLIMITED, true), "ssh:p1", true)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	testing.expect_value(t, _read(&guest, a), proto.Fail_Code{})
	testing.expect_value(t, _send(&guest, a, "hi\n"), proto.Fail_Code{})
	testing.expect(t, wait_cli_screen(a, "GOT_hi"), "the guest's text reached the session")
	testing.expect_value(t, _send(&guest, b, "no\n"), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _read(&guest, b), proto.Fail_Code.Forbidden)
	code, _ = _narrow_remote(&guest, _grant(ts[:], _UNLIMITED), "", false)
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
}

@(test)
test_remote_local_only_grant_gives_nothing :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a, _ := _two_sessions(v)
	if !testing.expect(t, wait_cli_screen(a, "READY"), "session ready") do return
	guest: Cli
	if !testing.expect(t, cli_conn(&guest), "connected") do return
	defer cli_close(&guest)
	ts := [1]proto.Session_Target{{id = a}}
	code, _ := _narrow_remote(&guest, _grant(ts[:], {use_limit = .Unlimited, local_only = true}), "ssh:n1", true)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	testing.expect_value(t, _read(&guest, a), proto.Fail_Code.Forbidden)
	testing.expect_value(t, _send(&guest, a, "x\n"), proto.Fail_Code.Forbidden)
	rights := _grant(ts[:], _UNLIMITED)
	code, _ = _narrow_remote(&guest, rights, "", true)
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
	code, _ = _narrow_remote(&guest, _grant(ts[:], {use_limit = .Unlimited, local_only = true}), "", true)
	testing.expect_value(t, code, proto.Fail_Code{})
}

@(test)
test_a_grant_never_widens_for_either_kind :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a, b := _two_sessions(v)
	narrow := [1]proto.Session_Target{{id = a}}
	wide := [2]proto.Session_Target{{id = a}, {id = b}}
	for remote in ([2]bool{false, true}) {
		guest: Cli
		if !testing.expect(t, cli_conn(&guest), "connected") do return
		defer cli_close(&guest)
		code, _ := _narrow_remote(&guest, _grant(narrow[:], _UNLIMITED), "ssh:n3", remote)
		if !testing.expect_value(t, code, proto.Fail_Code{}) do return
		code, _ = _narrow_remote(&guest, _grant(wide[:], _UNLIMITED), "", remote)
		testing.expectf(t, code == .Forbidden, "remote=%v: a wider grant is refused (got %v)", remote, code)
	}
}

@(test)
test_remote_duration_with_local_only_cannot_be_extended :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	v := view_open()
	defer view_close(v)
	a, _ := _two_sessions(v)
	guest: Cli
	if !testing.expect(t, cli_conn(&guest), "connected") do return
	defer cli_close(&guest)
	ts := [1]proto.Session_Target{{id = a}}
	long := proto.Expiry_Field{use_limit = .Unlimited, duration = 3 * time.Second}
	code, _ := _narrow_remote(&guest, _grant(ts[:], long), "ssh:n4", true)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	time.sleep(300 * time.Millisecond)
	code, _ = _narrow_remote(&guest, _grant(ts[:], long), "", true)
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
	code, _ = _narrow_remote(&guest, _grant(ts[:], _UNLIMITED), "", true)
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
	code, _ = _narrow_remote(&guest, _grant(ts[:], {use_limit = .Unlimited, duration = 2 * time.Second}), "", true)
	testing.expect_value(t, code, proto.Fail_Code{})
	code, _ = _narrow_remote(&guest, _grant(ts[:], {use_limit = .Unlimited, duration = 2500 * time.Millisecond}), "", true)
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
	both := proto.Expiry_Field{use_limit = .Unlimited, duration = 10 * time.Second, local_only = true}
	code, _ = _narrow_remote(&guest, _grant(ts[:], both), "", true)
	testing.expect_value(t, code, proto.Fail_Code{})
	code, _ = _narrow_remote(&guest, _grant(ts[:], {use_limit = .Unlimited, duration = time.Second}), "", true)
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
}
