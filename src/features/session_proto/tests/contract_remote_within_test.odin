package feature_session_proto_tests

// W4-6c: within() for a Remote guest, against an oracle written from the
// cwithin/free_ride/exp_within/max_within definitions of Model.bend (W4-6c-F),
// not from production code. Domain: 8 session fields x 13 expiry shapes + omitted
// = 105 act entries (105^2 pairs); 4 max shapes x 13 + omitted = 53 spawn entries.

import "core:fmt"
import "core:testing"
import "core:time"
import proto ".."

Dead :: enum { None, Until, Never }

Oracle_Exp :: struct { missing: bool, use: int, dead: Dead, n: int }

DEAD_SHAPES :: [4]struct { dead: Dead, n: int }{{.None, 0}, {.Until, 5}, {.Until, 9}, {.Never, 0}}
FIELD_INDEXES :: [8]int{0, 1, 2, 3, 5, 9, 13, 255}

@(private = "file")
_exps :: proc() -> (out: [13]Oracle_Exp) {
	out[0] = {missing = true}
	i := 1
	for use in 0 ..< 3 {
		for d in DEAD_SHAPES {
			out[i] = {use = use, dead = d.dead, n = d.n}
			i += 1
		}
	}
	return
}

@(private = "file")
_inert :: proc(e: Oracle_Exp) -> bool { return e.missing || e.dead == .Never }

@(private = "file")
_dead_within :: proc(a, b: Oracle_Exp) -> bool {
	switch a.dead {
	case .Never: return true
	case .None:  return b.dead == .None
	case .Until:
		if b.dead == .Never do return false
		if b.dead == .None do return true
		return b.n >= a.n
	}
	return false
}

@(private = "file")
_exp_within :: proc(a, b: Oracle_Exp) -> bool {
	if a.missing do return true
	if b.missing do return a.dead == .Never
	return a.use <= b.use && _dead_within(a, b)
}

Oracle_Entry :: struct { omitted: bool, field: Oracle_Field, max: int, exp: Oracle_Exp }

// max: -1 = Missing, else the cap.
@(private = "file")
_rule_within :: proc(fa_empty, f_in: bool, ea, eb: Oracle_Exp) -> bool {
	return fa_empty || _inert(ea) || (f_in && _exp_within(ea, eb))
}

@(private = "file")
_sess_entry :: proc(a, b: Oracle_Entry) -> bool {
	if a.omitted do return true
	if b.omitted do return _rule_within(_empty(a.field), _empty(a.field), a.exp, {missing = true})
	return _rule_within(_empty(a.field), _enumerated_within(a.field, b.field), a.exp, b.exp)
}

@(private = "file")
_max_within :: proc(a, b: int) -> bool {
	if a == -1 do return true
	if b == -1 do return a == 0
	return b >= a
}

@(private = "file")
_spawn_entry :: proc(a, b: Oracle_Entry) -> bool {
	if a.omitted do return true
	a_empty := a.max <= 0
	if b.omitted do return _rule_within(a_empty, a_empty, a.exp, {missing = true})
	return _rule_within(a_empty, _max_within(a.max, b.max), a.exp, b.exp)
}

@(private = "file")
_proto_exp :: proc(e: Oracle_Exp) -> proto.Expiry_Field {
	if e.missing do return {}
	return {use_limit = proto.Use_Limit(e.use + 1), duration = time.Duration(e.n) * time.Second, local_only = e.dead == .Never}
}

@(private = "file")
_all_omitted :: proc() -> (c: proto.Contract) {
	c.spawn.omitted, c.observe.omitted, c.act.omitted = true, true, true
	c.kill.omitted, c.shape.omitted, c.message.omitted = true, true, true
	return
}

@(test)
test_model_remote_act_within :: proc(t: ^testing.T) {
	start := time.tick_now()._nsec
	entries := make([dynamic]Oracle_Entry, context.temp_allocator)
	append(&entries, Oracle_Entry{omitted = true})
	for fi in FIELD_INDEXES {
		for e in _exps() do append(&entries, Oracle_Entry{field = _field(fi), exp = e})
	}
	cases, accepted := 0, 0
	for a in entries {
		pa, oa: [3]proto.Session_Target
		ca := _all_omitted()
		ca.act = {omitted = a.omitted, rule = {sessions = _to_proto(a.field, pa[:], oa[:]), expiry = _proto_exp(a.exp)}}
		for b in entries {
			pb, ob: [3]proto.Session_Target
			cb := _all_omitted()
			cb.act = {omitted = b.omitted, rule = {sessions = _to_proto(b.field, pb[:], ob[:]), expiry = _proto_exp(b.exp)}}
			want := _sess_entry(a, b)
			got := proto.contract_within(ca, cb, .Remote)
			testing.expectf(t, got == want, "act %v within %v: got %v want %v", a, b, got, want)
			cases += 1
			if want do accepted += 1
		}
	}
	testing.expect_value(t, cases, 105 * 105)
	testing.expect(t, accepted > 0 && accepted < cases, "the domain has both accepted and refused pairs")
	_report("W4-6c Remote act within 105x105", cases, start)
}

@(test)
test_model_remote_spawn_within :: proc(t: ^testing.T) {
	start := time.tick_now()._nsec
	entries := make([dynamic]Oracle_Entry, context.temp_allocator)
	append(&entries, Oracle_Entry{omitted = true})
	for m in ([4]int{-1, 0, 1, 5}) {
		for e in _exps() do append(&entries, Oracle_Entry{max = m, exp = e})
	}
	cases := 0
	for a in entries {
		ca := _all_omitted()
		ca.spawn = {omitted = a.omitted, rule = {max = {present = a.max >= 0, limit = u32(max(a.max, 0))}, expiry = _proto_exp(a.exp)}}
		for b in entries {
			cb := _all_omitted()
			cb.spawn = {omitted = b.omitted, rule = {max = {present = b.max >= 0, limit = u32(max(b.max, 0))}, expiry = _proto_exp(b.exp)}}
			want := _spawn_entry(a, b)
			got := proto.contract_within(ca, cb, .Remote)
			testing.expectf(t, got == want, "spawn %v within %v: got %v want %v", a, b, got, want)
			cases += 1
		}
	}
	testing.expect_value(t, cases, 53 * 53)
	_report("W4-6c Remote spawn within 53x53", cases, start)
}

@(test)
test_remote_within_duration_with_local_only :: proc(t: ^testing.T) {
	ids := [1]proto.Session_Target{{id = 11}}
	sf := proto.Sessions_Field{targets = ids[:]}
	mk :: proc(sf: proto.Sessions_Field, e: proto.Expiry_Field) -> (c: proto.Contract) {
		c = _all_omitted()
		c.act = {rule = {sessions = sf, expiry = e}}
		return
	}
	both := mk(sf, {use_limit = .Unlimited, duration = time.Hour, local_only = true})
	live := mk(sf, {use_limit = .Unlimited, duration = time.Minute})
	rights := mk(sf, {use_limit = .Unlimited})
	elapsed := 10 * time.Minute
	left := proto.contract_remaining(both, elapsed)
	testing.expect_value(t, left.act.rule.expiry.duration, 50 * time.Minute)
	testing.expect(t, left.act.rule.expiry.local_only, "the flag stays through contract_remaining")
	testing.expect(t, proto.contract_within(both, left, .Remote), "an inert entry is inside a spent one")
	testing.expect(t, !proto.contract_within(live, left, .Remote), "a Remote gets no rights from a local_only entry")
	testing.expect(t, proto.contract_within(both, rights, .Remote), "local_only + duration inside a plain grant")
	testing.expect(t, !proto.contract_within(both, live, .Local), "a Local still compares durations")
	testing.expect(t, !proto.contract_within(rights, both, .Local), "a Local cannot drop the local_only flag")
	late := proto.contract_remaining(live, 2 * time.Minute)
	testing.expect_value(t, late.act.rule.expiry.duration, time.Duration(1))
	testing.expect(t, !proto.contract_within(live, late, .Remote), "a spent duration cannot be asked again")
}
