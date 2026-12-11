package feature_session_proto

// Contract_Keep: the storage a holder of a contract keeps it in, so its
// guests, targets and names outlive the request body they were decoded from.
CONTRACT_KEEP_BYTES :: 2048

Contract_Keep :: struct {
	using scratch: Contract_Scratch,
	bytes:         [CONTRACT_KEEP_BYTES]u8,
	used:          int,
}

// contract_keep copies c into k and returns the copy; false (k untouched) when
// its guest and target names do not fit CONTRACT_KEEP_BYTES or a target list
// is longer than NARROW_MAX_SESSIONS. A decoded contract always fits the list
// bound; an intersection of two may not (its owned list joins four lists).
contract_keep :: proc(k: ^Contract_Keep, c: Contract) -> (kept: Contract, ok: bool) {
	need := 0
	for g in c.guests do need += len(g)
	entries := [Sess_Slot]Entry(Sess_Rule){.Observe = c.observe, .Act = c.act, .Kill = c.kill, .Shape = c.shape}
	for e in entries {
		s := e.rule.sessions
		if len(s.targets) > NARROW_MAX_SESSIONS || len(s.owned_targets) > NARROW_MAX_SESSIONS do return c, false
		for t in s.targets do need += len(t.name)
		for t in s.owned_targets do need += len(t.name)
	}
	if need > CONTRACT_KEEP_BYTES || len(c.guests) > CONTRACT_GUESTS_MAX do return c, false
	k.used = 0
	kept = c
	for g, i in c.guests do k.guests[i] = _keep_str(k, g)
	kept.guests = k.guests[:len(c.guests)]
	kept.observe = _keep_entry(k, c.observe, .Observe)
	kept.act = _keep_entry(k, c.act, .Act)
	kept.kill = _keep_entry(k, c.kill, .Kill)
	kept.shape = _keep_entry(k, c.shape, .Shape)
	return kept, true
}

@(private = "file")
_keep_entry :: proc(k: ^Contract_Keep, e: Entry(Sess_Rule), at: Sess_Slot) -> (kept: Entry(Sess_Rule)) {
	kept = e
	src := e.rule.sessions.targets
	for t, i in src do k.targets[at][.Targets][i] = {id = t.id, name = _keep_str(k, t.name)}
	kept.rule.sessions.targets = k.targets[at][.Targets][:len(src)]
	owned := e.rule.sessions.owned_targets
	for t, i in owned do k.targets[at][.Owned][i] = {id = t.id, name = _keep_str(k, t.name)}
	kept.rule.sessions.owned_targets = k.targets[at][.Owned][:len(owned)]
	return
}

@(private = "file")
_keep_str :: proc(k: ^Contract_Keep, s: string) -> string {
	n := copy(k.bytes[k.used:], s)
	out := string(k.bytes[k.used:k.used + n])
	k.used += n
	return out
}
