package feature_session_proto

import "core:time"

// narrow_contract: the contract of a NARROW that keeps control (act, shape,
// message, kill) or observe only, spawn when create, over every session or
// the listed ones (≤ NARROW_MAX_SESSIONS: callers check), for `expires` from
// the moment it is accepted (0 = never). named: the connection also names its
// principal, so its kill over all sessions covers only its own. Every class
// not granted is omitted. sessions is copied into scratch.
narrow_contract :: proc(control, create, all_sessions: bool, sessions: []u32, expires: time.Duration, named: bool, scratch: ^Contract_Scratch) -> (c: Contract) {
	n := 0 if all_sessions else min(len(sessions), NARROW_MAX_SESSIONS)
	targets := scratch.targets[0][:n]
	for id, i in sessions[:n] do targets[i] = {id = id}
	sf := Sessions_Field{kind = .Any if all_sessions else .List, targets = targets}
	sf_kill := sf
	if all_sessions && named do sf_kill.kind = .Own
	exp := Expiry_Field{use_limit = .Unlimited, duration = expires, local_only = true}
	c.spawn.omitted, c.act.omitted, c.kill.omitted, c.shape.omitted, c.message.omitted = true, true, true, true, true
	if create do c.spawn = {rule = {max = {present = true, limit = max(u32)}, expiry = exp}}
	c.observe = {rule = {sessions = sf, expiry = exp}}
	if control {
		c.act = {rule = {sessions = sf, expiry = exp}}
		c.shape = {rule = {sessions = sf, expiry = exp}}
		c.message = {rule = {sessions = sf, expiry = exp}}
		c.kill = {rule = {sessions = sf_kill, expiry = exp}}
	}
	return
}
