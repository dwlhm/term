package feature_session_core_tests

// Grants outlive a core: after a restart the holder hands its sessions to a
// new core, and that core still knows the confinements of sessions and the
// owner and name each session's grants match it by.

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import core ".."
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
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
_narrow :: proc(conn: ^Cli, k: proto.Contract, principal: string) -> proto.Fail_Code {
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_narrow(&w, {contract = k, principal = principal})
	return _ask(conn, proto.MSG_NARROW, proto.MSG_OK, codec.wire_bytes_written(&w))
}

@(private = "file")
_u32s :: proc(vals: ..u32) -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	for v in vals do append(&b, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
	return b[:]
}

@(private = "file")
_own :: proc() -> proto.Contract {
	own := proto.Entry(proto.Sess_Rule){rule = {sessions = {own = true}, expiry = EXP_U}}
	return {spawn = {rule = {max = {present = true, limit = 4}, expiry = EXP_U}}, observe = own, act = own, kill = own, shape = NONE_S}
}

@(test)
test_confinements_owners_and_names_outlive_a_core_restart :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "owner link") do return
	scratch: proto.Contract_Scratch
	body: [4096]u8
	sock := fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET)
	cli_send(&owner, proto.MSG_CREATE, probe_session_spawn(body[:], sock, tiers.dir, "rs", {confine = true, contract = proto.narrow_contract(false, false, true, nil, 0, false, &scratch), principal = "agent-a"}))
	confined, made := cli_answer(&owner, proto.MSG_ATTACHED, 3000)
	if !testing.expect(t, made && confined.kind == proto.MSG_ATTACHED, "the owner creates a confined session") do return
	a, ok := probe_session_open(tiers.dir, "rs")
	if !testing.expect(t, ok, "its program is a probe") do return
	defer probe_stop(&a)
	cli_close(&owner)

	bob: Cli
	if !testing.expect(t, cli_conn(&bob), "bob's link") do return
	testing.expect_value(t, _narrow(&bob, _own(), "test:bob"), proto.Fail_Code{})
	sb: [256]u8
	w := codec.wire_writer(sb[:])
	spec: proto.Spawn_Msg
	spec.argv[0], spec.argv[1], spec.argc, spec.cols, spec.rows, spec.name = "/bin/sleep", "100", 2, 80, 24, "build"
	proto.enc_spawn(&w, &spec)
	cli_send(&bob, proto.MSG_CREATE, codec.wire_bytes_written(&w))
	f, created := cli_answer(&bob, proto.MSG_ATTACHED, 3000)
	if !testing.expect(t, created && f.kind == proto.MSG_ATTACHED, "bob creates 'build'") do return
	r := codec.wire_reader(f.payload)
	build := codec.wr_u32(&r)
	cli_close(&bob)

	tiers_core_restart_stop(tiers)
	tiers_core_start(tiers)

	b: [64]u8
	testing.expect_value(t, probe_ask(&a, "connect"), "connected")
	testing.expect_value(t, probe_raw(&a, proto.MSG_SEND, probe_send_body(b[:], build)), proto.Fail_Code.Forbidden)

	bob2: Cli
	if !testing.expect(t, cli_conn(&bob2), "bob again") do return
	defer cli_close(&bob2)
	testing.expect_value(t, _narrow(&bob2, _own(), "test:bob"), proto.Fail_Code{})
	testing.expect_value(t, _ask(&bob2, proto.MSG_READ, proto.MSG_TEXT, _u32s(build, 0)), proto.Fail_Code{})

	carol: Cli
	if !testing.expect(t, cli_conn(&carol), "carol") do return
	defer cli_close(&carol)
	tgt := [1]proto.Session_Target{{name = "build"}}
	k := proto.Contract{spawn = {omitted = true}, observe = {rule = {sessions = {targets = tgt[:]}, expiry = EXP_U}}, act = NONE_S, kill = NONE_S, shape = NONE_S}
	testing.expect_value(t, _narrow(&carol, k, "test:carol"), proto.Fail_Code{})
	testing.expect_value(t, _ask(&carol, proto.MSG_READ, proto.MSG_TEXT, _u32s(build, 0)), proto.Fail_Code{})
}

@(test)
test_grant_state_round_trips_and_a_bad_file_is_set_aside :: proc(t: ^testing.T) {
	c := core.core_new()
	defer core.core_destroy(c)
	self := i32(posix.getpid())
	scratch: proto.Contract_Scratch
	k := proto.narrow_contract(true, true, false, {7, 9}, 0, true, &scratch)
	k.guests = {"helper"}
	owner := core.Core_Viewer{guest_kind = .Remote, local = true}
	g, err := core.core_confine_add(&c.confines, 5, "agent", &owner, k, 42)
	if !testing.expect_value(t, err, core.Confine_Add_Error.None) do return
	g.used_counts[.Spawn] = 3
	g.sid, g.holder_pid = 4242, 77
	c.kept[0].used, c.kept[0].id, c.kept[0].owner = true, 7, core.principal_of("test:bob")
	c.kept[0].name_len = copy(c.kept[0].name_buf[:], "build")

	buf := make([]u8, core.CORE_STATE_MAX)
	defer delete(buf)
	data, fits := core.core_state_encode(c, buf)
	if !testing.expect(t, fits, "the state fits") do return
	d := core.core_new()
	defer core.core_destroy(d)
	if !testing.expect(t, core.core_state_decode(d, data), "and reads back") do return
	h := core.core_confine_by_id(&d.confines, g.id)
	if !testing.expect(t, h != nil, "the confinement is back") do return
	testing.expect(t, h.session == 5 && h.sid == 4242 && h.holder_pid == 77 && h.session_live, "with its session, POSIX session, holder and state")
	testing.expect(t, core.principal_text(&h.name) == "agent" && h.kind == .Remote && h.granted_at == 42, "its name, kind and grant time")
	testing.expect_value(t, h.used_counts[.Spawn], 3)
	testing.expect(t, proto.contract_within(h.contract, g.contract, .Remote) && proto.contract_within(g.contract, h.contract, .Remote), "and its contract")
	testing.expect(t, len(h.contract.guests) == 1 && h.contract.guests[0] == "helper", "guest list included")
	testing.expect(t, d.kept[0].used && d.kept[0].id == 7 && core.principal_text(&d.kept[0].owner) == "test:bob" && string(d.kept[0].name_buf[:d.kept[0].name_len]) == "build", "the session's owner and name are kept")

	data[0] ~= 0xff
	testing.expect(t, !core.core_state_decode(d, data), "a foreign file is refused")
	testing.expect(t, core.core_confine_count(&d.confines) == 0 && !d.kept[0].used, "and leaves nothing half-read")
	data[0] ~= 0xff
	testing.expect(t, !core.core_state_decode(d, data[:len(data) - 1]), "a short file is refused")

	dir := fmt.tprintf("/tmp/tgs-%d", self)
	_ = os.make_directory(dir)
	defer os.remove(dir)
	path := fmt.tprintf("%s/%s", dir, core.CORE_STATE_FILE)
	_ = os.write_entire_file(path, transmute([]u8)string("not a state"))
	defer os.remove(fmt.tprintf("%s.bad", path))
	e := core.core_new()
	defer core.core_destroy(e)
	e.dir = dir
	core.core_state_load(e)
	testing.expect(t, !os.exists(path) && os.exists(fmt.tprintf("%s.bad", path)), "a file that cannot be read is moved aside")
	testing.expect_value(t, core.core_confine_count(&e.confines), 0)
}

// A TGS2 file (before guests of process instances were retired) reads back
// its confinements of sessions and drops its guests.
@(test)
test_an_older_grant_state_keeps_its_confinements :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	k := proto.narrow_contract(false, false, true, nil, 0, false, &scratch)
	buf: [4096]u8
	w := codec.wire_writer(buf[:])
	codec.ww_u32(&w, core.CORE_STATE_MAGIC_2)
	codec.ww_u32(&w, 2) // next id
	codec.ww_u32(&w, 2) // entries
	for e in ([]struct{id, session: u32, name: string}{{1, 0, "instance"}, {2, 6, "confined"}}) {
		codec.ww_u32(&w, e.id)
		codec.ww_i32(&w, 4141); codec.ww_i64(&w, 1) // pid, start time
		codec.ww_str(&w, e.name)
		codec.ww_u32(&w, 0); codec.ww_u8(&w, 0); codec.ww_i64(&w, 0) // parent, kind, granted at
		for _ in proto.Grant_Class do codec.ww_u32(&w, 0)
		proto.enc_contract(&w, k)
		codec.ww_u32(&w, e.session); codec.ww_i32(&w, 4343); codec.ww_i32(&w, 77); codec.ww_bool(&w, true)
	}
	codec.ww_u32(&w, 0) // kept sessions
	d := core.core_new()
	defer core.core_destroy(d)
	if !testing.expect(t, core.core_state_decode(d, codec.wire_bytes_written(&w)), "a TGS2 file reads") do return
	testing.expect_value(t, core.core_confine_count(&d.confines), 1)
	g := core.core_confine_of_session(&d.confines, 6)
	testing.expect(t, g != nil && g.sid == 4343 && core.principal_text(&g.name) == "confined", "its confinement is kept, its guest dropped")
}
