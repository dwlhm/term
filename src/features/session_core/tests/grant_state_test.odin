package feature_session_core_tests

// Grants outlive a core: after a restart the holder hands its sessions to a
// new core, and that core still knows the guests that confine process trees
// and the owner and name each session's grants match it by.

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import core ".."
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import pi "../../../platform/procinfo"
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
test_guests_owners_and_names_outlive_a_core_restart :: proc(t: ^testing.T) {
	tiers := tiers_start()
	defer testing.expect(t, tiers_stop(tiers), "tiers end")
	owner: Cli
	if !testing.expect(t, cli_conn(&owner), "owner link") do return
	a, ok := probe_start(fmt.tprintf("%s/%s", tiers.dir, rt.CORE_SOCKET))
	if !testing.expect(t, ok, "probe A started") do return
	defer probe_stop(&a)
	scratch: proto.Contract_Scratch
	_, code := guest_start(&owner, a.pid, "agent-a", proto.narrow_contract(false, false, true, nil, 0, false, &scratch))
	testing.expect_value(t, code, proto.Fail_Code{})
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
	_, start_ns, _ := pi.proc_info(self)
	scratch: proto.Contract_Scratch
	k := proto.narrow_contract(true, true, false, {7, 9}, 0, true, &scratch)
	k.guests = {"helper"}
	owner := core.Core_Viewer{guest_kind = .Remote, local = true}
	g, err := core.core_guest_add(&c.guests, {self, start_ns}, "agent", &owner, k, 42)
	if !testing.expect_value(t, err, core.Guest_Add_Error.None) do return
	g.used_counts[.Spawn] = 3
	cs, cerr := core.core_guest_add(&c.guests, {}, "confined", &owner, k, 43)
	if !testing.expect_value(t, cerr, core.Guest_Add_Error.None) do return
	cs.session, cs.sid, cs.holder_pid, cs.session_live = 5, 4242, 77, true
	c.kept[0].used, c.kept[0].id, c.kept[0].owner = true, 7, core.principal_of("test:bob")
	c.kept[0].name_len = copy(c.kept[0].name_buf[:], "build")

	buf := make([]u8, core.CORE_STATE_MAX)
	defer delete(buf)
	data, fits := core.core_state_encode(c, buf)
	if !testing.expect(t, fits, "the state fits") do return
	d := core.core_new()
	defer core.core_destroy(d)
	if !testing.expect(t, core.core_state_decode(d, data), "and reads back") do return
	h := core.core_guest_by_id(&d.guests, g.id)
	if !testing.expect(t, h != nil, "the guest is back") do return
	testing.expect(t, h.proc_id == g.proc_id && core.principal_text(&h.name) == "agent" && h.kind == .Remote && h.granted_at == 42, "with its instance, name, kind and grant time")
	testing.expect_value(t, h.used_counts[.Spawn], 3)
	testing.expect(t, proto.contract_within(h.contract, g.contract, .Remote) && proto.contract_within(g.contract, h.contract, .Remote), "and its contract")
	testing.expect(t, len(h.contract.guests) == 1 && h.contract.guests[0] == "helper", "guest list included")
	hs := core.core_guest_of_session(&d.guests, 5)
	testing.expect(t, hs != nil && hs.sid == 4242 && hs.holder_pid == 77 && hs.session_live && core.principal_text(&hs.name) == "confined", "a confined session's POSIX session, holder and state are kept")
	testing.expect(t, d.kept[0].used && d.kept[0].id == 7 && core.principal_text(&d.kept[0].owner) == "test:bob" && string(d.kept[0].name_buf[:d.kept[0].name_len]) == "build", "the session's owner and name are kept")

	data[0] ~= 0xff
	testing.expect(t, !core.core_state_decode(d, data), "a foreign file is refused")
	testing.expect(t, core.core_guest_count(&d.guests) == 0 && !d.kept[0].used, "and leaves nothing half-read")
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
	testing.expect_value(t, core.core_guest_count(&e.guests), 0)
}
