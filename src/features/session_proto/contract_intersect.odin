package feature_session_proto

import "base:runtime"
import "core:strings"
import "core:time"

max_allows :: proc(m: Max_Field, used: u32) -> bool {
	if !m.present || m.limit == 0 do return false
	return used < m.limit
}

max_inter :: proc(a, b: Max_Field) -> Max_Field {
	if !a.present || !b.present do return {present = false}
	return {present = true, limit = min(a.limit, b.limit)}
}

use_allows :: proc(u: Use_Limit, req: Use_Req) -> bool {
	switch u {
	case .Missing:
		return false
	case .Once:
		return req == .First
	case .Instance:
		return req == .First || req == .Subsequent
	case .Unlimited:
		return true
	}
	return false
}

dead_allows :: proc(e: Expiry_Field, gk: Guest_Kind, now: time.Duration) -> bool {
	if e.local_only && gk != .Local do return false
	if e.duration > 0 && now >= e.duration do return false
	return true
}

exp_allows :: proc(e: Expiry_Field, gk: Guest_Kind, now: time.Duration, use: Use_Req = .First) -> bool {
	if e.use_limit == .Missing do return false
	return use_allows(e.use_limit, use) && dead_allows(e, gk, now)
}

exp_inter :: proc(a, b: Expiry_Field, gk: Guest_Kind) -> Expiry_Field {
	if a.use_limit == .Missing || b.use_limit == .Missing do return {}
	loc := a.local_only || b.local_only
	if loc && gk != .Local do return {}
	u := min(a.use_limit, b.use_limit)
	dur: time.Duration
	if a.duration > 0 && b.duration > 0 {
		dur = min(a.duration, b.duration)
	} else if a.duration > 0 {
		dur = a.duration
	} else if b.duration > 0 {
		dur = b.duration
	}
	return {use_limit = u, duration = dur, local_only = loc}
}

target_matches :: proc(t: Session_Target, req: Guest_Req) -> bool {
	if t.id > 0 {
		if req.session_id == 0 || req.session_id != t.id do return false
	}
	if len(t.name) > 0 {
		if len(req.session_name) == 0 || req.session_name != t.name do return false
	}
	return true
}

sess_allows :: proc(s: Sessions_Field, req: Guest_Req) -> bool {
	#partial switch s.kind {
	case .Missing:
		return false
	case .Any:
		return true
	case .Own:
		return req.target_own
	case .List:
		if s.own_only && !req.target_own do return false
		for t in s.targets {
			if target_matches(t, req) do return true
		}
		return false
	}
	return false
}

sess_inter :: proc(a, b: Sessions_Field, allocator := context.allocator) -> Sessions_Field {
	if a.kind == .Missing || b.kind == .Missing do return {kind = .Missing}
	if a.kind == .Any do return contract_clone_sessions(b, allocator)
	if b.kind == .Any do return contract_clone_sessions(a, allocator)
	if a.kind == .Own && b.kind == .Own do return {kind = .Own}
	if a.kind == .List && b.kind == .List {
		return _sess_list_inter(a, b, allocator)
	}
	if a.kind == .Own && b.kind == .List {
		res := contract_clone_sessions(b, allocator)
		res.own_only = true
		return res
	}
	if a.kind == .List && b.kind == .Own {
		res := contract_clone_sessions(a, allocator)
		res.own_only = true
		return res
	}
	return {kind = .Missing}
}

@(private = "file")
_target_inter :: proc(at, bt: Session_Target, allocator: runtime.Allocator) -> (res: Session_Target, ok: bool) {
	if at.id > 0 && bt.id > 0 {
		if at.id != bt.id do return {}, false
		res.id = at.id
	} else if at.id > 0 {
		res.id = at.id
	} else if bt.id > 0 {
		res.id = bt.id
	}

	if len(at.name) > 0 && len(bt.name) > 0 {
		if at.name != bt.name do return {}, false
		res.name = strings.clone(at.name, allocator)
	} else if len(at.name) > 0 {
		res.name = strings.clone(at.name, allocator)
	} else if len(bt.name) > 0 {
		res.name = strings.clone(bt.name, allocator)
	}

	if res.id == 0 && len(res.name) == 0 do return {}, false
	return res, true
}

@(private = "file")
_sess_list_inter :: proc(a, b: Sessions_Field, allocator: runtime.Allocator) -> Sessions_Field {
	matched := make([dynamic]Session_Target, allocator)
	for at in a.targets {
		for bt in b.targets {
			t, ok := _target_inter(at, bt, allocator)
			if !ok do continue
			dup := false
			for m in matched {
				if m.id == t.id && m.name == t.name {
					dup = true
					break
				}
			}
			if !dup do append(&matched, t)
		}
	}
	if len(matched) == 0 do return {kind = .Missing}
	return {kind = .List, own_only = (a.own_only || b.own_only), targets = matched[:]}
}

spawn_inter :: proc(gk: Guest_Kind, a, b: Entry(Spawn_Rule)) -> Entry(Spawn_Rule) {
	if a.omitted || b.omitted do return {omitted = true}
	m := max_inter(a.rule.max, b.rule.max)
	ex := exp_inter(a.rule.expiry, b.rule.expiry, gk)
	if !m.present || ex.use_limit == .Missing do return {omitted = true}
	return {omitted = false, rule = {max = m, expiry = ex}}
}

sess_entry_inter :: proc(gk: Guest_Kind, a, b: Entry(Sess_Rule), allocator := context.allocator) -> Entry(Sess_Rule) {
	if a.omitted || b.omitted do return {omitted = true}
	s := sess_inter(a.rule.sessions, b.rule.sessions, allocator)
	ex := exp_inter(a.rule.expiry, b.rule.expiry, gk)
	if s.kind == .Missing || ex.use_limit == .Missing do return {omitted = true}
	return {omitted = false, rule = {sessions = s, expiry = ex}}
}

contract_intersect :: proc(parent, child: Contract, guest_kind: Guest_Kind = .Local, allocator := context.allocator) -> Contract {
	res: Contract
	res.spawn = spawn_inter(guest_kind, parent.spawn, child.spawn)
	res.observe = sess_entry_inter(guest_kind, parent.observe, child.observe, allocator)
	res.act = sess_entry_inter(guest_kind, parent.act, child.act, allocator)
	res.kill = sess_entry_inter(guest_kind, parent.kill, child.kill, allocator)
	res.shape = sess_entry_inter(guest_kind, parent.shape, child.shape, allocator)
	res.message = sess_entry_inter(guest_kind, parent.message, child.message, allocator)
	res.guests = _intersect_guests(parent.guests, child.guests, allocator)
	return res
}

@(private = "file")
_intersect_guests :: proc(pg, cg: []string, allocator: runtime.Allocator) -> []string {
	if len(pg) == 0 && len(cg) == 0 do return nil
	if len(pg) == 0 {
		out := make([]string, len(cg), allocator)
		for g, i in cg do out[i] = strings.clone(g, allocator)
		return out
	}
	if len(cg) == 0 {
		out := make([]string, len(pg), allocator)
		for g, i in pg do out[i] = strings.clone(g, allocator)
		return out
	}
	matched := make([dynamic]string, allocator)
	for p in pg {
		for c in cg {
			if p == c {
				append(&matched, strings.clone(p, allocator))
				break
			}
		}
	}
	return matched[:]
}

contract_allows :: proc(c: Contract, req: Guest_Req, gk: Guest_Kind = .Local) -> bool {
	#partial switch req.cls {
	case .Spawn:
		if c.spawn.omitted do return false
		return max_allows(c.spawn.rule.max, req.used) && exp_allows(c.spawn.rule.expiry, gk, req.now, req.use)
	case .Observe:
		if c.observe.omitted do return false
		return sess_allows(c.observe.rule.sessions, req) && exp_allows(c.observe.rule.expiry, gk, req.now, req.use)
	case .Act:
		if c.act.omitted do return false
		return sess_allows(c.act.rule.sessions, req) && exp_allows(c.act.rule.expiry, gk, req.now, req.use)
	case .Kill:
		if c.kill.omitted do return false
		return sess_allows(c.kill.rule.sessions, req) && exp_allows(c.kill.rule.expiry, gk, req.now, req.use)
	case .Shape:
		if c.shape.omitted do return false
		return sess_allows(c.shape.rule.sessions, req) && exp_allows(c.shape.rule.expiry, gk, req.now, req.use)
	case .Message:
		if c.message.omitted do return false
		return sess_allows(c.message.rule.sessions, req) && exp_allows(c.message.rule.expiry, gk, req.now, req.use)
	}
	return false
}
