package feature_session_core_tests

// A guest inside a guest acts under a name its parent may hand out: its
// own, or one its grant lists in `guests`. Any other name would be another
// principal's, and an own-scope grant would then reach that principal's
// sessions. The local owner names guests freely.

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
@(private = "file")
_pid_of :: proc(answer: string) -> i32 {
	n, _ := strconv.parse_int(strings.trim_prefix(answer, "pid "))
	return i32(n)
}

// _nested: A registered by the owner as agent-a with contract k, connected,
// and B a child of A. B's pid.
@(private = "file")
_nested :: proc(t: ^testing.T, owner: ^Cli, a: ^Probe, k: proto.Contract) -> i32 {
	_, code := guest_start(owner, a.pid, "agent-a", k)
	if !testing.expect_value(t, code, proto.Fail_Code{}) do return 0
	testing.expect_value(t, probe_ask(a, "connect"), "connected")
	return _pid_of(probe_ask(a, "spawn"))
}

@(test)
test_a_nested_guest_is_named_as_its_parent_allows :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "owner link") do return
	defer cli_close(&owner)
	a, ok := probe_start(fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET))
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch, asked: proto.Contract_Scratch
	k := proto.narrow_contract(true, true, false, nil, 0, true, &scratch)
	k.observe.rule.sessions.own = true
	pid := _nested(t, &owner, &a, k)
	if !testing.expect(t, pid > 0, "B is a child of A") do return
	child := proto.narrow_contract(false, false, false, nil, 0, true, &asked)
	child.observe.rule.sessions.own = true
	buf: [4096]u8
	denied := audit_count(`"event":"deny"`, `"principal":"agent-a"`, `"kind":124`)
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "alice", child)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, audit_count(`"event":"deny"`, `"principal":"agent-a"`, `"kind":124`), denied + 1)
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "agent-a", child)), proto.Fail_Code{})
}

@(test)
test_a_nested_guest_may_take_a_name_its_parents_grant_lists :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "owner link") do return
	defer cli_close(&owner)
	a, ok := probe_start(fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET))
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch, asked: proto.Contract_Scratch
	names := []string{"helper"}
	k := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	k.guests = names
	pid := _nested(t, &owner, &a, k)
	if !testing.expect(t, pid > 0, "B is a child of A") do return
	child := proto.narrow_contract(false, false, true, nil, 0, false, &asked)
	buf: [4096]u8
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "alice", child)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "helper", child)), proto.Fail_Code{})
}
