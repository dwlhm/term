package feature_session_proto_tests

// narrow_contract builds what a NARROW sender asks for; contract_keep makes a
// decoded contract outlive its body; contract_remaining is what a narrow is
// checked against.

import "core:testing"
import "core:time"
import proto "../"
import ipc "../../../platform/ipc"

@(test)
test_narrow_contract_classes_and_kill_scope :: proc(t: ^testing.T) {
	sc: proto.Contract_Scratch
	ids := [2]u32{4, 7}
	c := proto.narrow_contract(false, false, false, ids[:], 0, false, &sc)
	testing.expect(t, !c.observe.omitted && c.spawn.omitted && c.act.omitted && c.kill.omitted && c.shape.omitted && c.message.omitted, "observe only")
	testing.expect(t, c.observe.rule.sessions.kind == .List && len(c.observe.rule.sessions.targets) == 2 && c.observe.rule.sessions.targets[1].id == 7, "listed")
	c = proto.narrow_contract(true, true, true, nil, 0, false, &sc)
	testing.expect(t, !c.spawn.omitted && !c.act.omitted && c.kill.rule.sessions.kind == .Any, "control, create, all: kill over any")
	c = proto.narrow_contract(true, false, true, nil, 5 * time.Second, true, &sc)
	testing.expect(t, c.kill.rule.sessions.kind == .Own && c.act.rule.sessions.kind == .Any && c.kill.rule.expiry.duration == 5 * time.Second, "named and all: kill own only")
	local := proto.Contract{
		spawn   = {rule = {max = {present = true, limit = max(u32)}, expiry = {use_limit = .Unlimited, local_only = true}}},
		observe = {rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
		act     = {rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
		kill    = {rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
		shape   = {rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
		message = {rule = {sessions = {kind = .Any}, expiry = {use_limit = .Unlimited, local_only = true}}},
	}
	testing.expect(t, proto.contract_within(c, local, .Local), "what the builder makes is within the local contract")
}

@(test)
test_contract_keep_outlives_its_source :: proc(t: ^testing.T) {
	src: [16]u8
	copy(src[:], "worker")
	targets := [1]proto.Session_Target{{id = 3, name = string(src[:6])}}
	guests := [1]string{string(src[:6])}
	c := proto.Contract{guests = guests[:], observe = {rule = {sessions = {kind = .List, targets = targets[:]}, expiry = {use_limit = .Unlimited}}}}
	k: proto.Contract_Keep
	kept, ok := proto.contract_keep(&k, c)
	testing.expect(t, ok, "fits")
	src = {}
	testing.expect(t, kept.guests[0] == "worker" && kept.observe.rule.sessions.targets[0].name == "worker" && kept.observe.rule.sessions.targets[0].id == 3, "names are the keeper's own bytes")
	big: [proto.CONTRACT_KEEP_BYTES + 1]u8
	for &b in big do b = 'x'
	huge := [1]string{string(big[:])}
	_, ok = proto.contract_keep(&k, {guests = huge[:]})
	testing.expect(t, !ok, "a contract over the bound is refused")
	testing.expect(t, kept.guests[0] == "worker", "a refused keep leaves the kept one alone")
}

@(test)
test_contract_remaining_and_negative_duration :: proc(t: ^testing.T) {
	sc: proto.Contract_Scratch
	c := proto.narrow_contract(true, true, true, nil, 10 * time.Second, false, &sc)
	r := proto.contract_remaining(c, 4 * time.Second)
	testing.expect_value(t, r.act.rule.expiry.duration, 6 * time.Second)
	testing.expect_value(t, r.spawn.rule.expiry.duration, 6 * time.Second)
	testing.expect_value(t, proto.contract_remaining(c, 11 * time.Second).kill.rule.expiry.duration, time.Duration(1))
	forever := proto.narrow_contract(true, false, true, nil, 0, false, &sc)
	testing.expect_value(t, proto.contract_remaining(forever, time.Hour).act.rule.expiry.duration, time.Duration(0))
	same := proto.narrow_contract(true, true, true, nil, 10 * time.Second, false, &sc)
	testing.expect(t, !proto.contract_within(same, r, .Local), "the start of the duration is not what is left")
	testing.expect(t, proto.contract_within(proto.narrow_contract(true, true, true, nil, 5 * time.Second, false, &sc), r, .Local), "within what is left")

	neg := proto.narrow_contract(false, false, true, nil, -time.Second, false, &sc)
	b: [256]u8
	w := ipc.wire_writer(b[:])
	proto.enc_narrow(&w, {contract = neg})
	rd := ipc.wire_reader(ipc.wire_bytes_written(&w))
	_ = proto.dec_narrow(&rd)
	testing.expect(t, !rd.ok, "a duration already spent never decodes")
}
