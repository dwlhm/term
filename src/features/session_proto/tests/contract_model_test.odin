package feature_session_proto_tests

// Oracle written from FM-3 Model.bend (W4-4a0-F), not from production code.
// Domain: 3 list ids + SRest = 4 ids, 2 ownership values = 8 targets;
// 1 empty + 2*2*8*8 = 257 session fields.

import "core:fmt"
import "core:testing"
import "core:time"
import proto ".."

Oracle_Target :: struct { id: u32, own: bool }
Oracle_Field :: struct { any, own: bool, ids, owned: u8 }

ORACLE_IDS := [3]u32{11, 22, 33}
ORACLE_TARGETS :: [8]Oracle_Target{
	{11, false}, {11, true}, {22, false}, {22, true},
	{33, false}, {33, true}, {99, false}, {99, true},
}
LEGACY_IDS :: [2]u32{11, 22}

@(private = "file")
_mask :: proc(j: int) -> u8 { return u8(1) << u8(j) }

@(private = "file")
_field :: proc(i: int) -> Oracle_Field {
	if i == 0 do return {}
	v := i - 1
	return {
		any  = (v & 1) != 0,
		own  = (v & 2) != 0,
		ids  = u8((v >> 2) & 7),
		owned = u8((v >> 5) & 7),
	}
}

@(private = "file")
_bit_of :: proc(t: Oracle_Target) -> int {
	if t.id == ORACLE_IDS[0] do return 0
	if t.id == ORACLE_IDS[1] do return 1
	if t.id == ORACLE_IDS[2] do return 2
	return 3
}

@(private = "file")
_allows :: proc(m: Oracle_Field, t: Oracle_Target) -> bool {
	bit := _bit_of(t)
	in_ids, in_owned := false, false
	if bit < 3 {
		in_ids = (m.ids & _mask(bit)) != 0
		in_owned = (m.owned & _mask(bit)) != 0
	}
	return m.any || (m.own && t.own) || in_ids || (in_owned && t.own)
}

@(private = "file")
_empty :: proc(m: Oracle_Field) -> bool { return !m.any && !m.own && m.ids == 0 && m.owned == 0 }

@(private = "file")
_inter :: proc(a, b: Oracle_Field) -> (r: Oracle_Field) {
	r.any = a.any && b.any
	r.own = (a.any || a.own) && (b.any || b.own)
	for j in 0 ..< 3 {
		mask := _mask(j)
		ai := a.any || (a.ids & mask) != 0
		bi := b.any || (b.ids & mask) != 0
		if ai && bi do r.ids |= mask
		ma := a.any || a.own || (a.ids & mask) != 0 || (a.owned & mask) != 0
		mb := b.any || b.own || (b.ids & mask) != 0 || (b.owned & mask) != 0
		if ma && mb do r.owned |= mask
	}
	return
}

@(private = "file")
_within :: proc(a, b: Oracle_Field) -> bool {
	if _empty(a) do return true
	if _empty(b) do return false
	if a.any && !b.any do return false
	if (a.any || a.own) && !(b.any || b.own) do return false
	for j in 0 ..< 3 {
		mask := _mask(j)
		if (a.any || (a.ids & mask) != 0) && !(b.any || (b.ids & mask) != 0) do return false
		ma := a.any || a.own || (a.ids & mask) != 0 || (a.owned & mask) != 0
		mb := b.any || b.own || (b.ids & mask) != 0 || (b.owned & mask) != 0
		if ma && !mb do return false
	}
	return true
}

@(private = "file")
_enumerated_within :: proc(a, b: Oracle_Field) -> bool {
	for t in ORACLE_TARGETS {
		if _allows(a, t) && !_allows(b, t) do return false
	}
	return true
}

@(private = "file")
_to_proto :: proc(m: Oracle_Field, plain, owned: []proto.Session_Target) -> proto.Sessions_Field {
	n, k := 0, 0
	for j in 0 ..< 3 {
		mask := _mask(j)
		if (m.ids & mask) != 0 {
			plain[n] = {id = ORACLE_IDS[j]}
			n += 1
		}
		if (m.owned & mask) != 0 {
			owned[k] = {id = ORACLE_IDS[j]}
			k += 1
		}
	}
	return {any = m.any, own = m.own, targets = plain[:n], owned_targets = owned[:k]}
}

@(private = "file")
_req :: proc(t: Oracle_Target) -> proto.Guest_Req { return {cls = .Act, target_own = t.own, session_id = t.id} }

@(private = "file")
_report :: proc(label: string, cases: int, start: i64) {
	ms := f64(time.tick_now()._nsec - start) / 1_000_000
	fmt.printf("%s: %d cases, %.2f ms\n", label, cases, ms)
}

@(test)
test_model_session_allows :: proc(t: ^testing.T) {
	start := time.tick_now()._nsec
	cases := 0
	for i in 0 ..< 257 {
		m := _field(i)
		plain, owned: [3]proto.Session_Target
		sf := _to_proto(m, plain[:], owned[:])
		for target in ORACLE_TARGETS {
			want := _allows(m, target)
			got := proto.sess_allows(sf, _req(target))
			testing.expectf(t, got == want, "field %d target %d/%v: got %v want %v", i, target.id, target.own, got, want)
			cases += 1
		}
	}
	_report("L-C1 sess_allows 257x8", cases, start)
}

@(test)
test_model_session_intersect :: proc(t: ^testing.T) {
	start := time.tick_now()._nsec
	cases, empties := 0, 0
	for ai in 0 ..< 257 {
		a := _field(ai)
		pa, oa: [3]proto.Session_Target
		sa := _to_proto(a, pa[:], oa[:])
		for bi in 0 ..< 257 {
			b := _field(bi)
			pb, ob: [3]proto.Session_Target
			sb := _to_proto(b, pb[:], ob[:])
			got_s := proto.sess_inter(sa, sb, context.temp_allocator)
			want_s := _inter(a, b)
			testing.expectf(t, proto.sess_empty(got_s) == _empty(want_s), "inter %d/%d emptiness", ai, bi)
			empties += 1
			for target in ORACLE_TARGETS {
				want := _allows(a, target) && _allows(b, target)
				got := proto.sess_allows(got_s, _req(target))
				testing.expectf(t, got == want, "inter %d/%d target %d/%v: got %v want %v", ai, bi, target.id, target.own, got, want)
				cases += 1
			}
			free_all(context.temp_allocator)
		}
	}
	_report("L-I1 sess_inter 257x257x8", cases, start)
	testing.expect_value(t, empties, 66_049)
}

@(test)
test_model_session_within :: proc(t: ^testing.T) {
	start := time.tick_now()._nsec
	cases := 0
	for ai in 0 ..< 257 {
		a := _field(ai)
		pa, oa: [3]proto.Session_Target
		sa := _to_proto(a, pa[:], oa[:])
		for bi in 0 ..< 257 {
			b := _field(bi)
			pb, ob: [3]proto.Session_Target
			sb := _to_proto(b, pb[:], ob[:])
			want := _within(a, b)
			testing.expectf(t, want == _enumerated_within(a, b), "oracle mismatch %d/%d", ai, bi)
			got := proto.sess_within(sa, sb)
			testing.expectf(t, got == want, "within %d/%d: got %v want %v", ai, bi, got, want)
			cases += 1
		}
	}
	_report("L-W1 sess_within 257x257", cases, start)
}

@(test)
test_model_legacy_and_union_forms :: proc(t: ^testing.T) {
	legacy := [2]proto.Session_Target{{id = LEGACY_IDS[0]}, {id = LEGACY_IDS[1]}}
	bits: u8 = 0b011
	forms := [6]struct {
		name:  string,
		sf:    proto.Sessions_Field,
		model: Oracle_Field,
	}{
		{"missing", {}, {}},
		{"own", {own = true}, {own = true}},
		{"any", {any = true}, {any = true}},
		{"list", {targets = legacy[:]}, {ids = bits}},
		{"owned list", {owned_targets = legacy[:]}, {owned = bits}},
		{"own+list", {own = true, targets = legacy[:]}, {own = true, ids = bits}},
	}
	cases := 0
	for f in forms {
		for target in ORACLE_TARGETS {
			want := _allows(f.model, target)
			got := proto.sess_allows(f.sf, _req(target))
			testing.expectf(t, got == want, "%s target %d/%v: got %v want %v", f.name, target.id, target.own, got, want)
			cases += 1
		}
	}
	_report("legacy+union forms 6x8", cases, time.tick_now()._nsec)
}

@(test)
test_model_grant_law_g7 :: proc(t: ^testing.T) {
	start := time.tick_now()._nsec
	indices := [8]int{0, 1, 2, 3, 4, 5, 6, 255}
	gks := [2]proto.Guest_Kind{.Local, .Remote}
	cases := 0
	for gk in gks {
		for ix, idx in indices {
			m := _field(idx)
			plain, owned: [3]proto.Session_Target
			sf := _to_proto(m, plain[:], owned[:])
			local_only := (ix & 1) == 0
			c := proto.Contract{act = {rule = {sessions = sf, expiry = {use_limit = .Unlimited, duration = time.Hour, local_only = local_only}}}}
			for target in ORACLE_TARGETS {
				want := _allows(m, target) && !(local_only && gk == .Remote)
				got := proto.contract_allows(c, _req(target), gk)
				testing.expectf(t, got == want, "gk %v field %d target %d/%v: got %v want %v", gk, idx, target.id, target.own, got, want)
				cases += 1
			}
		}
	}
	_report("L-G7 contract_allows 2x8x8", cases, start)
}
