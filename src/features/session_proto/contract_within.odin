package feature_session_proto

import "core:time"

// Containment: inner grants nothing outer does not (G-L3, L-W1, FM-3).
// The two flag implications cover every id no list mentions; each listed
// target of inner is then checked against outer's two lists.

// exp_inert: an expiry that grants a Remote guest nothing: absent, or
// local_only (dead_allows refuses it to a Remote). Such an entry is inside
// anything for a Remote; for a Local the flag is structural (FM-3, W4-6c-F).
exp_inert :: proc(e: Expiry_Field) -> bool {
	return e.use_limit == .Missing || e.local_only
}

exp_within :: proc(inner, outer: Expiry_Field, gk: Guest_Kind) -> bool {
	if gk == .Remote do return exp_within_remote(inner, outer)
	if inner.use_limit == .Missing do return false
	if outer.use_limit == .Missing do return false
	if inner.use_limit > outer.use_limit do return false
	if outer.duration > 0 {
		if inner.duration == 0 || inner.duration > outer.duration do return false
	}
	if outer.local_only && !inner.local_only do return false
	return true
}

@(private = "file")
exp_within_remote :: proc(inner, outer: Expiry_Field) -> bool {
	if exp_inert(inner) do return true
	if exp_inert(outer) do return false
	if inner.use_limit > outer.use_limit do return false
	if outer.duration > 0 {
		if inner.duration == 0 || inner.duration > outer.duration do return false
	}
	return true
}

@(private = "file")
max_empty :: proc(m: Max_Field) -> bool { return !m.present || m.limit == 0 }

spawn_within :: proc(inner, outer: Entry(Spawn_Rule), gk: Guest_Kind) -> bool {
	if inner.omitted do return true
	if gk == .Remote && (max_empty(inner.rule.max) || exp_inert(inner.rule.expiry)) do return true
	if outer.omitted do return false
	if inner.rule.max.present {
		if !outer.rule.max.present || inner.rule.max.limit > outer.rule.max.limit do return false
	} else {
		if outer.rule.max.present do return false
	}
	return exp_within(inner.rule.expiry, outer.rule.expiry, gk)
}

@(private = "file")
target_in :: proc(list: []Session_Target, t: Session_Target) -> bool {
	req := Guest_Req{session_id = t.id, session_name = t.name}
	for x in list {
		if target_matches(x, req) do return true
	}
	return false
}

@(private = "file")
target_all :: proc(s: Sessions_Field, t: Session_Target) -> bool {
	return s.any || s.own || target_in(s.targets, t) || target_in(s.owned_targets, t)
}

sess_within :: proc(inner, outer: Sessions_Field) -> bool {
	if sess_empty(inner) do return true
	if sess_empty(outer) do return false
	if inner.any && !outer.any do return false
	if (inner.any || inner.own) && !(outer.any || outer.own) do return false
	for t in inner.targets {
		if !outer.any && !target_in(outer.targets, t) do return false
	}
	for t in inner.targets {
		if !target_all(outer, t) do return false
	}
	for t in inner.owned_targets {
		if !target_all(outer, t) do return false
	}
	return true
}

sess_entry_within :: proc(inner, outer: Entry(Sess_Rule), gk: Guest_Kind) -> bool {
	if inner.omitted do return true
	if gk == .Remote && (sess_empty(inner.rule.sessions) || exp_inert(inner.rule.expiry)) do return true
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
