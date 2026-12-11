package feature_session_core_tests

// A guest is as remote as the connection that registered it: a process below
// a guest a Remote connection registered joins Remote, and a connection that
// registered guests cannot turn Remote afterwards (its guests would stay
// Local). Processes are real (guest_rig.odin).

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import codec "../../../../packages/ipc/codec"

@(private = "file")
_pid_of :: proc(answer: string) -> i32 {
	n, _ := strconv.parse_int(strings.trim_prefix(answer, "pid "))
	return i32(n)
}

@(private = "file")
_narrow_body :: proc(buf: []u8, c: proto.Contract, principal: string, remote: bool) -> []u8 {
	w := codec.wire_writer(buf)
	proto.enc_narrow(&w, {contract = c, principal = principal, remote = remote})
	return codec.wire_bytes_written(&w)
}

// _remote_child: whether CLIENTS shows principal's observe-only client (the
// one that joined through the guest; A's own link has the same principal,
// with control) as remote.
@(private = "file")
_remote_child :: proc(owner: ^Cli, principal: string) -> (remote, found: bool) {
	cli_send(owner, proto.MSG_CLIENTS)
	f, ok := cli_answer(owner, proto.MSG_CLIENTS_RESULT, 3000)
	if !ok || f.kind != proto.MSG_CLIENTS_RESULT do return
	r := codec.wire_reader(f.payload)
	n := codec.wr_u32(&r)
	for _ in 0 ..< n {
		row := proto.dec_client_row(&r)
		if row.principal == principal && !row.control do return row.remote, true
	}
	return
}

@(test)
test_guest_of_a_remote_connection_joins_remote :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "owner link") do return
	defer cli_close(&owner)
	a, ok := probe_start(fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET))
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	testing.expect_value(t, probe_ask(&a, "connect"), "connected")
	scratch, asked: proto.Contract_Scratch
	buf: [4096]u8
	all := proto.narrow_contract(true, false, true, nil, 0, false, &scratch)
	testing.expect_value(t, probe_raw(&a, proto.MSG_NARROW, _narrow_body(buf[:], all, "ssh:a", true)), proto.Fail_Code{})
	pid := _pid_of(probe_ask(&a, "spawn"))
	if !testing.expect(t, pid > 0, "B is a child of A") do return
	observe := proto.narrow_contract(false, false, true, nil, 0, false, &asked)
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "ssh:a", observe)), proto.Fail_Code{})
	testing.expect_value(t, probe_ask(&a, "child connect"), "connected")
	remote, found := _remote_child(&owner, "ssh:a")
	testing.expect(t, found && remote, "B joined through a guest a Remote connection registered: it is Remote")
}

@(test)
test_a_connection_with_live_guests_cannot_turn_remote :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "owner link") do return
	defer cli_close(&owner)
	a, ok := probe_start(fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET))
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	testing.expect_value(t, probe_ask(&a, "connect"), "connected")
	pid := _pid_of(probe_ask(&a, "spawn"))
	if !testing.expect(t, pid > 0, "B is a child of A") do return
	scratch, asked: proto.Contract_Scratch
	buf: [4096]u8
	observe := proto.narrow_contract(false, false, true, nil, 0, false, &asked)
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "agent-b", observe)), proto.Fail_Code{})
	denied := audit_count(`"event":"deny"`, `"kind":116`)
	all := proto.narrow_contract(true, false, true, nil, 0, false, &scratch)
	testing.expect_value(t, probe_raw(&a, proto.MSG_NARROW, _narrow_body(buf[:], all, "ssh:a", true)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, audit_count(`"event":"deny"`, `"kind":116`), denied + 1)
}
