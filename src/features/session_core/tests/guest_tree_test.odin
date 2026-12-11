package feature_session_core_tests

// G-L3 on the wire: a connection from a process below a registered guest has
// that guest's contract, a guest inside a guest only narrows, and a guest is
// a process the sender owns. Processes are real (guest_rig.odin).

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
@(private = "file")
Fixture :: struct {
	tiers:  ^Tiers,
	view:   ^View,
	session: u32,
	owner:  Cli,
	sock:   string,
}

@(private = "file")
_fixture :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	f.tiers = tiers_start()
	f.view = view_open()
	f.session = view_attached(f.view, view_sh(f.view, "echo GUEST_TARGET; /bin/sleep 100"))
	f.sock = fmt.tprintf("%s/%s", f.tiers.dir, rt.CORE_SOCKET)
	return testing.expect(t, wait_cli_screen(f.session, "GUEST_TARGET") && cli_conn(&f.owner), "a session and an owner link")
}

@(private = "file")
_fixture_end :: proc(t: ^testing.T, f: ^Fixture) {
	cli_close(&f.owner)
	view_close(f.view)
	testing.expect(t, tiers_stop(f.tiers), "tiers end")
}

@(private = "file")
_observe_only :: proc(s: ^proto.Contract_Scratch) -> proto.Contract { return proto.narrow_contract(false, false, true, nil, 0, false, s) }

@(private = "file")
_control :: proc(s: ^proto.Contract_Scratch) -> proto.Contract { return proto.narrow_contract(true, false, true, nil, 0, false, s) }

@(test)
test_guest_process_tree_gets_the_contract_of_its_instance :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	a, ok := probe_start(f.sock)
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch: proto.Contract_Scratch
	denied := audit_count(`"event":"deny"`, `"principal":"agent-a"`, `"kind":67`)
	id, code := guest_start(&f.owner, a.pid, "agent-a", _observe_only(&scratch))
	testing.expect(t, id > 0 && code == {}, "the owner registers its child")
	testing.expect_value(t, probe_ask(&a, "connect"), "connected")
	b: [64]u8
	testing.expect_value(t, probe_raw(&a, proto.MSG_LIST, nil), proto.Fail_Code{})
	testing.expect_value(t, probe_raw(&a, proto.MSG_READ, probe_read_body(b[:], f.session)), proto.Fail_Code{})
	testing.expect_value(t, probe_raw(&a, proto.MSG_SEND, probe_send_body(b[:], f.session)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, audit_count(`"event":"deny"`, `"principal":"agent-a"`, `"kind":67`), denied + 1)
	testing.expect_value(t, audit_count(`"event":"guest"`, `"principal":"agent-a"`, fmt.tprintf(`"pid":%d`, a.pid)), 1)
	testing.expect(t, _parse_pid(probe_ask(&a, "spawn")) > 0, "a grandchild")
	testing.expect_value(t, probe_ask(&a, "child connect"), "connected")
	testing.expect_value(t, probe_raw(&a, proto.MSG_READ, probe_read_body(b[:], f.session), "child "), proto.Fail_Code{})
	testing.expect_value(t, probe_raw(&a, proto.MSG_SEND, probe_send_body(b[:], f.session), "child "), proto.Fail_Code.Forbidden)
	testing.expect_value(t, probe_raw(&a, proto.MSG_CLIENTS, nil, "child "), proto.Fail_Code.Forbidden)
}

@(test)
test_guest_start_records_the_auth_claim_in_audit :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	a, ok := probe_start(f.sock)
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch: proto.Contract_Scratch
	id, code := guest_start(&f.owner, a.pid, "agent-a", _observe_only(&scratch), auth = proto.AUTH_TOUCH_ID)
	testing.expect(t, id > 0 && code == {}, "the owner registers its child")
	testing.expect_value(t,
		audit_count(`"event":"guest"`, `"principal":"agent-a"`, `"auth":"touchid"`), 1)
	testing.expect_value(t,
		audit_count(`"event":"guest"`, `"principal":"agent-a"`, `"auth":"password"`), 0)
}

@(test)
test_guest_inside_a_guest_only_narrows :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	a, ok := probe_start(f.sock)
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch, wide: proto.Contract_Scratch
	parent := _observe_only(&scratch)
	parent.guests = {"agent-b"} // a name A may hand out
	_, code := guest_start(&f.owner, a.pid, "agent-a", parent)
	testing.expect_value(t, code, proto.Fail_Code{})
	probe_ask(&a, "connect")
	pid := _parse_pid(probe_ask(&a, "spawn"))
	testing.expect(t, pid > 0, "B is a child of A")
	buf: [4096]u8
	asked := _control(&wide)
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "agent-b", asked)), proto.Fail_Code{})
	probe_ask(&a, "child connect")
	b: [64]u8
	testing.expect_value(t, probe_raw(&a, proto.MSG_READ, probe_read_body(b[:], f.session), "child "), proto.Fail_Code{})
	testing.expect_value(t, probe_raw(&a, proto.MSG_SEND, probe_send_body(b[:], f.session), "child "), proto.Fail_Code.Forbidden)
}

@(test)
test_guest_must_be_the_senders_own_tree_and_a_live_instance :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	a, ok := probe_start(f.sock)
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch: proto.Contract_Scratch
	parent := i32(posix.getppid())
	_, code := guest_start(&f.owner, parent, "parent", _observe_only(&scratch))
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
	_, code = guest_start(&f.owner, a.pid, "agent-a", _observe_only(&scratch), 12345)
	testing.expect_value(t, code, proto.Fail_Code.Bad_Request)
	_, code = guest_start(&f.owner, max(i32), "nobody", _observe_only(&scratch), 1)
	testing.expect_value(t, code, proto.Fail_Code.Bad_Request)
	_, code = guest_start(&f.owner, a.pid, "", _observe_only(&scratch))
	testing.expect_value(t, code, proto.Fail_Code.Bad_Request)
	_, code = guest_start(&f.owner, a.pid, "local", _observe_only(&scratch))
	testing.expect_value(t, code, proto.Fail_Code.Bad_Request)
	_, code = guest_start(&f.owner, a.pid, "agent-a", _observe_only(&scratch))
	testing.expect_value(t, code, proto.Fail_Code{})
	probe_ask(&a, "connect")
	other, other_ok := probe_start(f.sock)
	if !testing.expect(t, other_ok, "probe C started") do return
	defer probe_stop(&other)
	buf: [4096]u8
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], other.pid, "agent-c", _observe_only(&scratch))), proto.Fail_Code.Forbidden)
}

// A nested guest whose contract, cut by its parent's, names more targets than
// a core keeps is refused; the core lives on. The intersection joins the two
// owned lists, so two lists the decoder accepts can make one it cannot keep.
@(test)
test_guest_inside_a_guest_cannot_name_more_targets_than_a_core_keeps :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	a, ok := probe_start(f.sock)
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch: proto.Contract_Scratch
	_, code := guest_start(&f.owner, a.pid, "agent-a", _observe_only(&scratch))
	testing.expect_value(t, code, proto.Fail_Code{})
	probe_ask(&a, "connect")
	pid := _parse_pid(probe_ask(&a, "spawn"))
	testing.expect(t, pid > 0, "B is a child of A")

	targets, owned: [proto.NARROW_MAX_SESSIONS]proto.Session_Target
	for i in 0 ..< proto.NARROW_MAX_SESSIONS {
		targets[i] = {id = u32(1000 + i)}
		owned[i] = {id = u32(2000 + i)}
	}
	asked := proto.Contract{
		spawn   = {omitted = true},
		observe = {rule = {sessions = {own = true, targets = targets[:], owned_targets = owned[:]}, expiry = {use_limit = .Unlimited, local_only = true}}},
		act     = {omitted = true},
		kill    = {omitted = true},
		shape   = {omitted = true},
	}
	buf: [4096]u8
	testing.expect_value(t, probe_raw(&a, proto.MSG_GUEST_START, guest_start_body(buf[:], pid, "agent-a", asked)), proto.Fail_Code.Bad_Request)
	testing.expect_value(t, probe_raw(&a, proto.MSG_LIST, nil), proto.Fail_Code{})
}

@(private = "file")
_parse_pid :: proc(answer: string) -> i32 {
	pid, _ := strconv.parse_int(strings.trim_prefix(answer, "pid "))
	return i32(pid)
}
