package feature_session_proto_tests

import "core:testing"
import "core:time"
import ipc "../../../../packages/ipc"
import proto ".."

@(private = "file")
_guests := [2]string{"guest1", "guest2"}
@(private = "file")
_obs_targets := [2]proto.Session_Target{{id = 10, name = "main"}, {id = 20, name = ""}}
@(private = "file")
_act_targets := [1]proto.Session_Target{{id = 0, name = "worker"}}

@(private = "file")
_full_contract :: proc() -> (c: proto.Contract) {
	c.guests = _guests[:]
	c.spawn.rule = {
		max    = {present = true, limit = 5},
		expiry = {use_limit = .Once, duration = 10 * time.Second},
	}
	c.observe.rule = {
		sessions = {owned_targets = _obs_targets[:]},
		expiry   = {use_limit = .Instance, local_only = true},
	}
	c.act.rule = {
		sessions = {targets = _act_targets[:]},
		expiry   = {use_limit = .Unlimited, duration = 30 * time.Minute},
	}
	c.kill.rule = {sessions = {own = true}, expiry = {use_limit = .Unlimited, local_only = true}}
	c.shape.rule = {sessions = {any = true}, expiry = {use_limit = .Once, duration = 5 * time.Second}}
	c.message.rule = {sessions = {own = true}, expiry = {use_limit = .Unlimited}}
	return
}

@(private = "file")
_all_omitted :: proc() -> (c: proto.Contract) {
	c.spawn.omitted = true
	c.observe.omitted = true
	c.act.omitted = true
	c.kill.omitted = true
	c.shape.omitted = true
	c.message.omitted = true
	return
}

@(private = "file")
_enc :: proc(buf: []u8, c: proto.Contract) -> (payload: []u8, ok: bool) {
	w := ipc.wire_writer(buf)
	proto.enc_contract(&w, c)
	return ipc.wire_bytes_written(&w), w.ok
}

@(private = "file")
_roundtrip :: proc(t: ^testing.T, c: proto.Contract, scratch: ^proto.Contract_Scratch) -> proto.Contract {
	buf: [2048]u8
	payload, ok := _enc(buf[:], c)
	testing.expect(t, ok, "enc ok")
	r := ipc.wire_reader(payload)
	dec := proto.dec_contract(&r, scratch)
	testing.expect(t, ipc.wr_done(&r), "dec consumed the whole body")
	buf2: [2048]u8
	payload2, _ := _enc(buf2[:], dec)
	testing.expect(t, string(payload) == string(payload2), "re-encoding the decoded contract is byte-identical")
	return dec
}

@(test)
test_codec_contract_roundtrip_empty_and_omitted :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	d := _roundtrip(t, {}, &scratch)
	testing.expect(t, len(d.guests) == 0 && !d.spawn.omitted && !d.observe.omitted, "zero contract round-trips")

	d = _roundtrip(t, _all_omitted(), &scratch)
	testing.expect(t, d.spawn.omitted && d.observe.omitted && d.act.omitted, "omitted spawn/observe/act")
	testing.expect(t, d.kill.omitted && d.shape.omitted && d.message.omitted, "omitted kill/shape/message")
}

@(test)
test_codec_contract_roundtrip_full :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	d := _roundtrip(t, _full_contract(), &scratch)
	testing.expect(t, len(d.guests) == 2 && d.guests[0] == "guest1" && d.guests[1] == "guest2", "guests")
	testing.expect(t, d.spawn.rule.max.present && d.spawn.rule.max.limit == 5, "spawn max")
	testing.expect(t, d.spawn.rule.expiry.use_limit == .Once && d.spawn.rule.expiry.duration == 10 * time.Second, "spawn expiry")
	o := d.observe.rule
	testing.expect(t, len(o.sessions.owned_targets) == 2, "observe sessions")
	testing.expect(t, o.sessions.owned_targets[0].id == 10 && o.sessions.owned_targets[0].name == "main", "observe target 0")
	testing.expect(t, o.sessions.owned_targets[1].id == 20 && o.sessions.owned_targets[1].name == "", "observe target 1")
	testing.expect(t, o.expiry.use_limit == .Instance && o.expiry.local_only, "observe expiry")
	testing.expect(t, d.act.rule.sessions.targets[0].name == "worker", "act target")
	testing.expect(t, d.act.rule.expiry.duration == 30 * time.Minute, "act duration")
	testing.expect(t, d.kill.rule.sessions.own, "kill")
	testing.expect(t, d.shape.rule.sessions.any, "shape")
	testing.expect(t, d.message.rule.sessions.own, "message")
}

@(private = "file")
_dec_fails :: proc(w: ^ipc.Wire_Writer) -> bool {
	scratch: proto.Contract_Scratch
	r := ipc.wire_reader(ipc.wire_bytes_written(w))
	_ = proto.dec_contract(&r, &scratch)
	return !r.ok
}

@(test)
test_codec_contract_rejects_invalid :: proc(t: ^testing.T) {
	buf: [128]u8

	w := ipc.wire_writer(buf[:])
	ipc.ww_u8(&w, 9)
	testing.expect(t, _dec_fails(&w), "reject 9 guests")

	w = ipc.wire_writer(buf[:])
	ipc.ww_u8(&w, 0)
	ipc.ww_bool(&w, true)
	ipc.ww_bool(&w, false)
	ipc.ww_bool(&w, false)
	ipc.ww_bool(&w, false)
	ipc.ww_u32(&w, 65)
	testing.expect(t, _dec_fails(&w), "reject n_targets 65")

	w = ipc.wire_writer(buf[:])
	ipc.ww_u8(&w, 0)
	ipc.ww_bool(&w, false)
	ipc.ww_bool(&w, false)
	ipc.ww_u32(&w, 0)
	ipc.ww_u8(&w, 9)
	testing.expect(t, _dec_fails(&w), "reject use_limit 9")

	w = ipc.wire_writer(buf[:])
	ipc.ww_u8(&w, 0)
	ipc.ww_bool(&w, true)
	ipc.ww_bool(&w, false)
	ipc.ww_bool(&w, false)
	ipc.ww_bool(&w, false)
	ipc.ww_u32(&w, 0)
	ipc.ww_u32(&w, 65)
	testing.expect(t, _dec_fails(&w), "reject n_owned_targets 65")
}

@(test)
test_codec_contract_truncated_at_every_length :: proc(t: ^testing.T) {
	buf: [2048]u8
	payload, ok := _enc(buf[:], _full_contract())
	testing.expect(t, ok, "enc ok")
	scratch: proto.Contract_Scratch
	for i in 0 ..< len(payload) {
		r := ipc.wire_reader(payload[:i])
		_ = proto.dec_contract(&r, &scratch)
		testing.expectf(t, !r.ok, "truncated at %d must set r.ok = false", i)
	}
}

@(test)
test_codec_contract_encode_rejects_over_limit :: proc(t: ^testing.T) {
	buf: [1024]u8
	guests: [proto.CONTRACT_GUESTS_MAX + 1]string
	c: proto.Contract
	c.guests = guests[:]
	_, ok := _enc(buf[:], c)
	testing.expect(t, !ok, "enc rejects 9 guests")

	targets: [proto.NARROW_MAX_SESSIONS + 1]proto.Session_Target
	c = {}
	c.observe.rule.sessions = {targets = targets[:]}
	_, ok = _enc(buf[:], c)
	testing.expect(t, !ok, "enc rejects 65 targets")
}

@(private = "file")
_codec_shape :: proc(i: int, plain, owned: []proto.Session_Target) -> proto.Sessions_Field {
	if i == 0 do return {}
	v, n, k := i - 1, 0, 0
	for j in 0 ..< 3 {
		mask := u8(1) << u8(j)
		if (u8(v >> 2) & mask) != 0 {
			plain[n] = {id = u32(j + 1)}
			n += 1
		}
		if (u8(v >> 5) & mask) != 0 {
			owned[k] = {id = u32(j + 1)}
			k += 1
		}
	}
	return {any = (v & 1) != 0, own = (v & 2) != 0, targets = plain[:n], owned_targets = owned[:k]}
}

@(private = "file")
_codec_roundtrip_sessions :: proc(t: ^testing.T, sf: proto.Sessions_Field, scratch: ^proto.Contract_Scratch) {
	buf: [2048]u8
	c := proto.Contract{observe = {rule = {sessions = sf, expiry = {use_limit = .Unlimited}}}}
	payload, ok := _enc(buf[:], c)
	testing.expect(t, ok, "enc ok")
	r := ipc.wire_reader(payload)
	dec := proto.dec_contract(&r, scratch)
	testing.expect(t, ipc.wr_done(&r), "dec consumed the whole body")
	got := dec.observe.rule.sessions
	testing.expect(t, got.any == sf.any && got.own == sf.own, "flags survive the wire")
	testing.expect(t, len(got.targets) == len(sf.targets) && len(got.owned_targets) == len(sf.owned_targets), "list lengths survive the wire")
	for i in 0 ..< len(sf.targets) do testing.expect_value(t, got.targets[i].id, sf.targets[i].id)
	for i in 0 ..< len(sf.owned_targets) do testing.expect_value(t, got.owned_targets[i].id, sf.owned_targets[i].id)
	buf2: [2048]u8
	payload2, ok2 := _enc(buf2[:], dec)
	testing.expect(t, ok2 && string(payload) == string(payload2), "re-encoding is byte-identical")
}

@(test)
test_codec_contract_all_257_session_shapes :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	for i in 0 ..< 257 {
		plain, owned: [3]proto.Session_Target
		_codec_roundtrip_sessions(t, _codec_shape(i, plain[:], owned[:]), &scratch)
	}
}

@(test)
test_codec_contract_lists_at_boundary :: proc(t: ^testing.T) {
	scratch: proto.Contract_Scratch
	plain, owned: [proto.NARROW_MAX_SESSIONS]proto.Session_Target
	for i in 0 ..< proto.NARROW_MAX_SESSIONS {
		plain[i] = {id = u32(i + 1)}
		owned[i] = {id = u32(i + 1001)}
	}
	_codec_roundtrip_sessions(t, {own = true, targets = plain[:], owned_targets = owned[:]}, &scratch)
}
