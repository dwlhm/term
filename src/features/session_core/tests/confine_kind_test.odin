package feature_session_core_tests

// A confinement is as remote as the client that created it: a process of a
// session a Remote client starts joins Remote, and a client that confined
// sessions cannot turn Remote afterwards (its confinements would stay
// Local). Processes are real (probe_rig.odin).

import "core:fmt"
import "core:testing"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_narrow_body :: proc(buf: []u8, c: proto.Contract, principal: string, remote: bool) -> []u8 {
	w := codec.wire_writer(buf)
	proto.enc_narrow(&w, {contract = c, principal = principal, remote = remote})
	return codec.wire_bytes_written(&w)
}

// _clients: how many clients CLIENTS shows as principal, and how many of
// those are remote.
@(private = "file")
_clients :: proc(owner: ^Cli, principal: string) -> (n, remote: int) {
	cli_send(owner, proto.MSG_CLIENTS)
	f, ok := cli_answer(owner, proto.MSG_CLIENTS_RESULT, 3000)
	if !ok || f.kind != proto.MSG_CLIENTS_RESULT do return
	r := codec.wire_reader(f.payload)
	count := codec.wr_u32(&r)
	for _ in 0 ..< count {
		row := proto.dec_client_row(&r)
		if row.principal != principal do continue
		n += 1
		if row.remote do remote += 1
	}
	return
}

@(test)
test_a_session_a_remote_client_starts_joins_remote :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "owner link") do return
	defer cli_close(&owner)
	sock := fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET)
	a, ok := probe_start(sock)
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	testing.expect_value(t, probe_ask(&a, "connect"), "connected")
	buf: [4096]u8
	unlimited := proto.Expiry_Field{use_limit = .Unlimited} // no local_only: a Remote grant
	remote := proto.Contract{
		spawn   = {rule = {max = {present = true, limit = 4}, expiry = unlimited}},
		observe = {rule = {sessions = {any = true}, expiry = unlimited}},
		act = {omitted = true}, kill = {omitted = true}, shape = {omitted = true},
	}
	testing.expect_value(t, probe_raw(&a, proto.MSG_NARROW, _narrow_body(buf[:], remote, "ssh:a", true)), proto.Fail_Code{})
	id, code := probe_create(&a, probe_session_spawn(buf[:], sock, tiers.dir, "kb"))
	defer probe_session_unlink(tiers.dir, "kb")
	if !testing.expect(t, id > 0 && code == {}, "the remote client starts a session") do return
	b, opened := probe_session_open(tiers.dir, "kb")
	if !testing.expect(t, opened, "its program is a probe") do return
	defer probe_stop(&b)
	testing.expect_value(t, probe_ask(&b, "connect"), "connected")
	n, remote_n := _clients(&owner, "ssh:a")
	testing.expect(t, n == 2 && remote_n == 2, fmt.tprintf("A and the session's program are both Remote (%d of %d)", remote_n, n))
}

@(test)
test_a_client_with_live_confinements_cannot_turn_remote :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	sock := fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET)
	a, ok := probe_start(sock)
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	testing.expect_value(t, probe_ask(&a, "connect"), "connected")
	scratch, asked: proto.Contract_Scratch
	buf: [4096]u8
	observe := proto.narrow_contract(false, false, true, nil, 0, false, &asked)
	w := codec.wire_writer(buf[:])
	spec := proto.Spawn_Msg{argc = 2, size = {cols = 80, rows = 24}}
	spec.argv[0], spec.argv[1] = "/bin/sleep", "100"
	proto.enc_spawn(&w, &spec)
	proto.enc_create_tail(&w, {confine = true, contract = observe, principal = "agent-b"})
	_, code := probe_create(&a, codec.wire_bytes_written(&w))
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return
	denied := audit_count(`"event":"deny"`, `"kind":116`)
	all := proto.narrow_contract(true, false, true, nil, 0, false, &scratch)
	nb: [4096]u8
	testing.expect_value(t, probe_raw(&a, proto.MSG_NARROW, _narrow_body(nb[:], all, "ssh:a", true)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, audit_count(`"event":"deny"`, `"kind":116`), denied + 1)
}
