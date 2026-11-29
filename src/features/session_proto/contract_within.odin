package feature_session_proto

import "core:time"

// Containment: inner grants nothing outer does not (G-L3, FM-3).
// own_only is effective only for Own and List, as in sess_allows; an
// Own/List-own_only inner is therefore within an Own outer, which
// contract_intersect(Own, List) relies on.

exp_within :: proc(inner, outer: Expiry_Field, gk: Guest_Kind) -> bool {
	if inner.use_limit == .Missing do return false
	if outer.use_limit == .Missing do return false
	if inner.use_limit > outer.use_limit do return false
	if outer.duration > 0 {
		if inner.duration == 0 || inner.duration > outer.duration do return false
	}
	if outer.local_only && !inner.local_only do return false
	if (outer.local_only || inner.local_only) && gk != .Local do return false
	return true
}

spawn_within :: proc(inner, outer: Entry(Spawn_Rule), gk: Guest_Kind) -> bool {
	if inner.omitted do return true
	if outer.omitted do return false
	if inner.rule.max.present {
		if !outer.rule.max.present || inner.rule.max.limit > outer.rule.max.limit do return false
	} else {
		if outer.rule.max.present do return false
	}
	return exp_within(inner.rule.expiry, outer.rule.expiry, gk)
}

target_within :: proc(it: Session_Target, ot: Session_Target) -> bool {
	if ot.id > 0 && it.id != ot.id do return false
	if len(ot.name) > 0 && it.name != ot.name do return false
	return true
}

own_effective :: proc(s: Sessions_Field) -> bool {
	return s.kind == .Own || (s.kind == .List && s.own_only)
}

targets_covered :: proc(inner, outer: []Session_Target) -> bool {
	for it in inner {
		covered := false
		for ot in outer {
			if target_within(it, ot) {
				covered = true
				break
			}
		}
		if !covered do return false
	}
	return true
}

sess_within :: proc(inner, outer: Sessions_Field) -> bool {
	if inner.kind == .Missing || outer.kind == .Missing do return false
	if own_effective(outer) && !own_effective(inner) do return false
	switch outer.kind {
	case .Missing:
		return false
	case .Any:
		return true
	case .Own:
		return true
	case .List:
		return inner.kind == .List && targets_covered(inner.targets, outer.targets)
	}
	return false
}

sess_entry_within :: proc(inner, outer: Entry(Sess_Rule), gk: Guest_Kind) -> bool {
	if inner.omitted do return true
	if outer.omitted do return false
	if !sess_within(inner.rule.sessions, outer.rule.sessions) do return false
	return exp_within(inner.rule.expiry, outer.rule.expiry, gk)
}

guests_within :: proc(inner, outer: []string) -> bool {
	if len(outer) == 0 do return true
	for ig in inner {
		found := false
		for og in outer {
			if ig == og {
				found = true
				break
			}
		}
		if !found do return false
	}
	return true
}

contract_within :: proc(inner, outer: Contract, gk: Guest_Kind = .Local) -> bool {
	if !guests_within(inner.guests, outer.guests) do return false
	if !spawn_within(inner.spawn, outer.spawn, gk) do return false
	if !sess_entry_within(inner.observe, outer.observe, gk) do return false
	if !sess_entry_within(inner.act, outer.act, gk) do return false
	if !sess_entry_within(inner.kill, outer.kill, gk) do return false
	if !sess_entry_within(inner.shape, outer.shape, gk) do return false
	if !sess_entry_within(inner.message, outer.message, gk) do return false
	return true
}

// contract_remaining: c as it stands `elapsed` after it was granted: a
// relative duration is what is left of it (a spent one keeps 1ns, never
// "unlimited"), so a narrow checked against it cannot outlive the original.
contract_remaining :: proc(c: Contract, elapsed: time.Duration) -> (r: Contract) {
	r = c
	r.spawn.rule.expiry = _exp_remaining(c.spawn.rule.expiry, elapsed)
	r.observe.rule.expiry = _exp_remaining(c.observe.rule.expiry, elapsed)
	r.act.rule.expiry = _exp_remaining(c.act.rule.expiry, elapsed)
	r.kill.rule.expiry = _exp_remaining(c.kill.rule.expiry, elapsed)
	r.shape.rule.expiry = _exp_remaining(c.shape.rule.expiry, elapsed)
	r.message.rule.expiry = _exp_remaining(c.message.rule.expiry, elapsed)
	return
}

@(private = "file")
_exp_remaining :: proc(e: Expiry_Field, elapsed: time.Duration) -> (r: Expiry_Field) {
	r = e
	if e.duration > 0 do r.duration = max(e.duration - elapsed, 1)
	return
}
