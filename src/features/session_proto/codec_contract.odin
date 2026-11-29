package feature_session_proto

import "core:time"
import ipc "../../platform/ipc"

CONTRACT_GUESTS_MAX :: 8

Contract_Scratch :: struct {
	guests:  [CONTRACT_GUESTS_MAX]string,
	targets: [5][NARROW_MAX_SESSIONS]Session_Target,
}

enc_expiry :: proc(w: ^ipc.Wire_Writer, e: Expiry_Field) {
	ipc.ww_u8(w, u8(e.use_limit))
	ipc.ww_i64(w, i64(e.duration))
	ipc.ww_bool(w, e.local_only)
}

dec_expiry :: proc(r: ^ipc.Wire_Reader) -> (e: Expiry_Field) {
	ul := ipc.wr_u8(r)
	if ul > u8(Use_Limit.Unlimited) {
		r.ok = false
		return
	}
	e.use_limit = Use_Limit(ul)
	e.duration = time.Duration(ipc.wr_i64(r))
	if e.duration < 0 {
		r.ok = false
		return
	}
	e.local_only = ipc.wr_bool(r)
	return
}

enc_sess_rule :: proc(w: ^ipc.Wire_Writer, s: Sess_Rule) {
	ipc.ww_u8(w, u8(s.sessions.kind))
	ipc.ww_bool(w, s.sessions.own_only)
	if len(s.sessions.targets) > NARROW_MAX_SESSIONS {
		w.ok = false
		return
	}
	ipc.ww_u32(w, u32(len(s.sessions.targets)))
	for t in s.sessions.targets {
		ipc.ww_u32(w, t.id)
		ipc.ww_str(w, t.name)
	}
	enc_expiry(w, s.expiry)
}

dec_sess_rule :: proc(r: ^ipc.Wire_Reader, scratch: []Session_Target) -> (s: Sess_Rule) {
	sk := ipc.wr_u8(r)
	if sk > u8(Sessions_Kind.List) {
		r.ok = false
		return
	}
	s.sessions.kind = Sessions_Kind(sk)
	s.sessions.own_only = ipc.wr_bool(r)
	n := int(ipc.wr_u32(r))
	if n > NARROW_MAX_SESSIONS {
		r.ok = false
		return
	}
	for i in 0 ..< n {
		scratch[i].id = ipc.wr_u32(r)
		scratch[i].name = ipc.wr_str(r)
	}
	s.sessions.targets = scratch[:n]
	s.expiry = dec_expiry(r)
	return
}

enc_sess_entry :: proc(w: ^ipc.Wire_Writer, e: Entry(Sess_Rule)) {
	ipc.ww_bool(w, e.omitted)
	if !e.omitted do enc_sess_rule(w, e.rule)
}

dec_sess_entry :: proc(r: ^ipc.Wire_Reader, scratch: []Session_Target) -> (e: Entry(Sess_Rule)) {
	e.omitted = ipc.wr_bool(r)
	if !e.omitted do e.rule = dec_sess_rule(r, scratch)
	return
}

enc_contract :: proc(w: ^ipc.Wire_Writer, c: Contract) {
	if len(c.guests) > CONTRACT_GUESTS_MAX {
		w.ok = false
		return
	}
	ipc.ww_u8(w, u8(len(c.guests)))
	for g in c.guests do ipc.ww_str(w, g)
	ipc.ww_bool(w, c.spawn.omitted)
	if !c.spawn.omitted {
		ipc.ww_bool(w, c.spawn.rule.max.present)
		ipc.ww_u32(w, c.spawn.rule.max.limit)
		enc_expiry(w, c.spawn.rule.expiry)
	}
	enc_sess_entry(w, c.observe)
	enc_sess_entry(w, c.act)
	enc_sess_entry(w, c.kill)
	enc_sess_entry(w, c.shape)
	enc_sess_entry(w, c.message)
}

dec_contract :: proc(r: ^ipc.Wire_Reader, scratch: ^Contract_Scratch) -> (c: Contract) {
	ng := int(ipc.wr_u8(r))
	if ng > CONTRACT_GUESTS_MAX {
		r.ok = false
		return
	}
	for i in 0 ..< ng do scratch.guests[i] = ipc.wr_str(r)
	c.guests = scratch.guests[:ng]
	c.spawn.omitted = ipc.wr_bool(r)
	if !c.spawn.omitted {
		c.spawn.rule.max.present = ipc.wr_bool(r)
		c.spawn.rule.max.limit = ipc.wr_u32(r)
		c.spawn.rule.expiry = dec_expiry(r)
	}
	c.observe = dec_sess_entry(r, scratch.targets[0][:])
	c.act = dec_sess_entry(r, scratch.targets[1][:])
	c.kill = dec_sess_entry(r, scratch.targets[2][:])
	c.shape = dec_sess_entry(r, scratch.targets[3][:])
	c.message = dec_sess_entry(r, scratch.targets[4][:])
	return
}
