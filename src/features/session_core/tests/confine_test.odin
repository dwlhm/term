package feature_session_core_tests

// Confined sessions on the wire (formal/session/Confine.tla C1, sess_sid):
// every process of a confined session's POSIX session acts under its
// contract, also once init adopted it after the session ended, and a session
// a confined process starts is confined to that grant. Processes are real:
// each probe here is a session's program (probe_rig.odin).

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import codec "../../../../packages/ipc/codec"

@(private = "file")
Fixture :: struct {
	tiers:   ^Tiers,
	view:    ^View,
	session: u32, // the owner's own session
	owner:   Cli,
	sock:    string,
}

@(private = "file")
_fixture :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	testing.set_fail_timeout(t, 60 * time.Second)
	f.tiers = tiers_start()
	f.view = view_open()
	f.session = view_attached(f.view, view_sh(f.view, "echo CONFINE_TARGET; /bin/sleep 100"))
	f.sock = fmt.tprintf("%s/%s", f.tiers.dir, rt.CORE_SOCKET)
	return testing.expect(t, wait_cli_screen(f.session, "CONFINE_TARGET") && cli_conn(&f.owner), "a session and an owner link")
}

@(private = "file")
_fixture_end :: proc(t: ^testing.T, f: ^Fixture) {
	cli_close(&f.owner)
	view_close(f.view)
	testing.expect(t, tiers_stop(f.tiers), "tiers end")
}

// _confined: the owner creates a session confined to k as name, its program
// a probe; that probe, connected.
@(private = "file")
_confined :: proc(t: ^testing.T, f: ^Fixture, tag, name: string, k: proto.Contract) -> (p: Probe, id: u32, ok: bool) {
	buf: [4096]u8
	cli_send(&f.owner, proto.MSG_CREATE, probe_session_spawn(buf[:], f.sock, f.tiers.dir, tag, {confine = true, contract = k, principal = name}))
	a, answered := cli_answer(&f.owner, proto.MSG_ATTACHED, 3000)
	if !testing.expect(t, answered && a.kind == proto.MSG_ATTACHED, "the owner creates a confined session") do return
	r := codec.wire_reader(a.payload)
	id = codec.wr_u32(&r)
	p, ok = probe_session_open(f.tiers.dir, tag)
	if !testing.expect(t, ok, "the session's program is a probe") do return
	ok = testing.expect_value(t, probe_ask(&p, "connect"), "connected")
	return
}

// _agent: observe any session, start sessions, act on its own (contracts/agent.lua, less kill).
@(private = "file")
_agent :: proc(s: ^proto.Contract_Scratch) -> (k: proto.Contract) {
	k = proto.narrow_contract(true, true, true, nil, 0, false, s)
	k.act.rule.sessions = {own = true}
	k.shape.rule.sessions = {own = true}
	k.kill = {omitted = true}
	return
}

@(test)
test_a_confined_sessions_program_has_its_contract :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	scratch: proto.Contract_Scratch
	confined := audit_count(`"event":"confine"`, `"principal":"agent-a"`)
	p, _, ok := _confined(t, &f, "a", "agent-a", proto.narrow_contract(false, false, true, nil, 0, false, &scratch))
	if !ok do return
	defer probe_stop(&p)
	testing.expect_value(t, audit_count(`"event":"confine"`, `"principal":"agent-a"`), confined + 1)
	b: [64]u8
	testing.expect_value(t, probe_raw(&p, proto.MSG_READ, probe_read_body(b[:], f.session)), proto.Fail_Code{})
	testing.expect_value(t, probe_raw(&p, proto.MSG_SEND, probe_send_body(b[:], f.session)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, probe_raw(&p, proto.MSG_CLIENTS, nil), proto.Fail_Code.Forbidden)
}

// Confine.tla's guest_retired route: a fork whose parent ends is adopted by
// init. Here the parent is the session's program, so the session ends too.
@(test)
test_a_confined_sessions_orphan_keeps_the_contract_after_the_session_ended :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	scratch: proto.Contract_Scratch
	p, id, ok := _confined(t, &f, "o", "agent-o", proto.narrow_contract(false, false, true, nil, 0, false, &scratch))
	if !ok do return
	defer probe_stop(&p)
	orphan := _pid_of(probe_ask(&p, "orphan"))
	if !testing.expect(t, orphan > 0 && orphan != p.pid, "the program forked and ended; init adopted the fork") do return
	testing.expect(t, _wait_exited(id), "the confined session ended with its program")
	testing.expect_value(t, probe_ask(&p, "connect"), "connected")
	b: [64]u8
	testing.expect_value(t, probe_raw(&p, proto.MSG_READ, probe_read_body(b[:], f.session)), proto.Fail_Code{})
	testing.expect_value(t, probe_raw(&p, proto.MSG_SEND, probe_send_body(b[:], f.session)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, probe_raw(&p, proto.MSG_CLIENTS, nil), proto.Fail_Code.Forbidden)
}

// Confine.tla's guest_retired_noexit route: the shell of a session a confined
// process starts is no process of its own POSIX session, yet confined too.
@(test)
test_a_session_a_confined_process_starts_is_confined :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	scratch: proto.Contract_Scratch
	a, _, ok := _confined(t, &f, "pa", "agent-p", _agent(&scratch))
	if !ok do return
	defer probe_stop(&a)
	buf: [4096]u8
	confined := audit_count(`"event":"confine"`, `"principal":"agent-p"`)
	child, code := probe_create(&a, probe_session_spawn(buf[:], f.sock, f.tiers.dir, "pb"))
	if !testing.expect(t, child > 0 && code == {}, "the confined probe starts a session") do return
	testing.expect_value(t, audit_count(`"event":"confine"`, `"principal":"agent-p"`), confined + 1)
	testing.expect(t, audit_count(`"event":"confine"`, `"principal":"agent-p"`, fmt.tprintf(`"session":%d`, child)) > 0, "confined as its creator, asked or not")
	b, opened := probe_session_open(f.tiers.dir, "pb")
	if !testing.expect(t, opened, "that session's program is a probe") do return
	defer probe_stop(&b)
	testing.expect_value(t, probe_ask(&b, "connect"), "connected")
	sb: [64]u8
	testing.expect_value(t, probe_raw(&b, proto.MSG_READ, probe_read_body(sb[:], f.session)), proto.Fail_Code{})
	testing.expect_value(t, probe_raw(&b, proto.MSG_SEND, probe_send_body(sb[:], f.session)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, probe_raw(&b, proto.MSG_KILL, _id_body(sb[:], f.session)), proto.Fail_Code.Forbidden)
	testing.expect_value(t, probe_raw(&a, proto.MSG_SEND, probe_send_body(sb[:], child)), proto.Fail_Code{})
}

// A confined process names the sessions it starts after itself or a name
// its grant lists, never another principal.
@(test)
test_a_confined_process_cannot_name_a_session_after_another_principal :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	scratch, other: proto.Contract_Scratch
	a, _, ok := _confined(t, &f, "na", "agent-n", _agent(&scratch))
	if !ok do return
	defer probe_stop(&a)
	buf: [4096]u8
	_, code := probe_create(&a, probe_session_spawn(buf[:], f.sock, f.tiers.dir, "nb", {confine = true, contract = _agent(&other), principal = "alice"}))
	probe_session_unlink(f.tiers.dir, "nb")
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
}

// A name its grant lists in guests is one it may hand out.
@(test)
test_a_confined_process_may_name_a_session_as_its_grant_lists :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	scratch, other: proto.Contract_Scratch
	k := _agent(&scratch)
	k.guests = {"helper"}
	a, _, ok := _confined(t, &f, "ga", "agent-g", k)
	if !ok do return
	defer probe_stop(&a)
	confined := audit_count(`"event":"confine"`, `"principal":"helper"`)
	buf: [4096]u8
	_, code := probe_create(&a, probe_session_spawn(buf[:], f.sock, f.tiers.dir, "gb", {confine = true, contract = _agent(&other), principal = "helper"}))
	probe_session_unlink(f.tiers.dir, "gb")
	testing.expect_value(t, code, proto.Fail_Code{})
	testing.expect_value(t, audit_count(`"event":"confine"`, `"principal":"helper"`), confined + 1)
}

@(private = "file")
_pid_of :: proc(answer: string) -> i32 {
	pid, _ := strconv.parse_int(strings.trim_prefix(answer, "pid "))
	return i32(pid)
}

// _wait_exited: session id took no input because its program ended.
@(private = "file")
_wait_exited :: proc(id: u32, ms := 5000) -> bool {
	for _ in 0 ..< ms / 20 {
		if _, code := cli_ctl(proto.MSG_SEND, id, transmute([]u8)string("x")); code == .Exited do return true
		time.sleep(20 * time.Millisecond)
	}
	return false
}

@(private = "file")
_id_body :: proc(buf: []u8, id: u32) -> []u8 {
	w := codec.wire_writer(buf)
	codec.ww_u32(&w, id)
	return codec.wire_bytes_written(&w)
}

// The sessions a confined agent starts, and the ones those start, spend its
// own spawn max (formal/session/Quota.tla Q1): with max 2, the agent's one
// session and that session's one leave no third spawn anywhere in the tree.
@(test)
test_a_confined_tree_shares_its_spawn_max :: proc(t: ^testing.T) {
	f: Fixture
	if !_fixture(t, &f) do return
	defer _fixture_end(t, &f)
	scratch: proto.Contract_Scratch
	k := _agent(&scratch)
	k.spawn.rule.max = {present = true, limit = 2}
	a, _, ok := _confined(t, &f, "qa", "agent-q", k)
	if !ok do return
	defer probe_stop(&a)
	buf: [4096]u8
	child, code := probe_create(&a, probe_session_spawn(buf[:], f.sock, f.tiers.dir, "qb"))
	if !testing.expect(t, child > 0 && code == {}, "the agent's first spawn: a session whose program is a probe") do return
	b, opened := probe_session_open(f.tiers.dir, "qb")
	if !testing.expect(t, opened, "that session's probe") do return
	defer probe_stop(&b)
	testing.expect_value(t, probe_ask(&b, "connect"), "connected")
	sleep_body :: proc(buf: []u8) -> []u8 {
		w := codec.wire_writer(buf)
		spec := proto.Spawn_Msg{argc = 2, size = {cols = 80, rows = 24}}
		spec.argv[0], spec.argv[1] = "/bin/sleep", "100"
		proto.enc_spawn(&w, &spec)
		return codec.wire_bytes_written(&w)
	}
	_, code = probe_create(&b, sleep_body(buf[:]))
	testing.expect_value(t, code, proto.Fail_Code{}) // the tree's second
	_, code = probe_create(&b, sleep_body(buf[:]))
	testing.expect_value(t, code, proto.Fail_Code.Forbidden) // B has room of its own, the agent has none
	_, code = probe_create(&a, sleep_body(buf[:]))
	testing.expect_value(t, code, proto.Fail_Code.Forbidden)
}
