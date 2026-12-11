package session_wire

import "core:time"
import codec "../ipc/codec"

CONTRACT_GUESTS_MAX :: 8

// Sess_Slot: a session-scoped class, in wire order; Target_List: which of
// its two session lists. Contract_Scratch holds one list per pair.
Sess_Slot :: enum u8 {
	Observe,
	Act,
	Kill,
	Shape,
}

Target_List :: enum u8 {
	Targets,
	Owned,
}

Contract_Scratch :: struct {
	guests:  [CONTRACT_GUESTS_MAX]string,
	targets: [Sess_Slot][Target_List][NARROW_MAX_SESSIONS]Session_Target,
}

enc_expiry :: proc(w: ^codec.Wire_Writer, e: Expiry_Field) {
	codec.ww_u8(w, u8(e.use_limit))
	codec.ww_i64(w, i64(e.duration))
	codec.ww_bool(w, e.local_only)
}

dec_expiry :: proc(r: ^codec.Wire_Reader) -> (e: Expiry_Field) {
	ul := codec.wr_u8(r)
	if ul > u8(Use_Limit.Unlimited) {
		r.ok = false
		return
	}
	e.use_limit = Use_Limit(ul)
	e.duration = time.Duration(codec.wr_i64(r))
	if e.duration < 0 {
		r.ok = false
		return
	}
	e.local_only = codec.wr_bool(r)
	return
}

enc_sess_rule :: proc(w: ^codec.Wire_Writer, s: Sess_Rule) {
	codec.ww_bool(w, s.sessions.any)
	codec.ww_bool(w, s.sessions.own)
	_enc_targets(w, s.sessions.targets)
	_enc_targets(w, s.sessions.owned_targets)
	enc_expiry(w, s.expiry)
}

@(private = "file")
_enc_targets :: proc(w: ^codec.Wire_Writer, targets: []Session_Target) {
	if len(targets) > NARROW_MAX_SESSIONS {
		w.ok = false
		return
	}
	codec.ww_u32(w, u32(len(targets)))
	for t in targets {
		codec.ww_u32(w, t.id)
		codec.ww_str(w, t.name)
	}
}

dec_sess_rule :: proc(r: ^codec.Wire_Reader, targets, owned: []Session_Target) -> (s: Sess_Rule) {
	s.sessions.any = codec.wr_bool(r)
	s.sessions.own = codec.wr_bool(r)
	s.sessions.targets = _dec_targets(r, targets)
	s.sessions.owned_targets = _dec_targets(r, owned)
	s.expiry = dec_expiry(r)
	return
}

@(private = "file")
_dec_targets :: proc(r: ^codec.Wire_Reader, scratch: []Session_Target) -> []Session_Target {
	n := int(codec.wr_u32(r))
	if n > NARROW_MAX_SESSIONS || n > len(scratch) {
		r.ok = false
		return nil
	}
	for i in 0 ..< n {
		scratch[i].id = codec.wr_u32(r)
		scratch[i].name = codec.wr_str(r)
	}
	return scratch[:n]
}

enc_sess_entry :: proc(w: ^codec.Wire_Writer, e: Entry(Sess_Rule)) {
	codec.ww_bool(w, e.omitted)
	if !e.omitted do enc_sess_rule(w, e.rule)
}

dec_sess_entry :: proc(r: ^codec.Wire_Reader, targets, owned: []Session_Target) -> (e: Entry(Sess_Rule)) {
	e.omitted = codec.wr_bool(r)
	if !e.omitted do e.rule = dec_sess_rule(r, targets, owned)
	return
}

enc_contract :: proc(w: ^codec.Wire_Writer, c: Contract) {
	if len(c.guests) > CONTRACT_GUESTS_MAX {
		w.ok = false
		return
	}
	codec.ww_u8(w, u8(len(c.guests)))
	for g in c.guests do codec.ww_str(w, g)
	codec.ww_bool(w, c.spawn.omitted)
	if !c.spawn.omitted {
		codec.ww_bool(w, c.spawn.rule.max.present)
		codec.ww_u32(w, c.spawn.rule.max.limit)
		enc_expiry(w, c.spawn.rule.expiry)
	}
	enc_sess_entry(w, c.observe)
	enc_sess_entry(w, c.act)
	enc_sess_entry(w, c.kill)
	enc_sess_entry(w, c.shape)
}

dec_contract :: proc(r: ^codec.Wire_Reader, scratch: ^Contract_Scratch) -> (c: Contract) {
	ng := int(codec.wr_u8(r))
	if ng > CONTRACT_GUESTS_MAX {
		r.ok = false
		return
	}
	for i in 0 ..< ng do scratch.guests[i] = codec.wr_str(r)
	c.guests = scratch.guests[:ng]
	c.spawn.omitted = codec.wr_bool(r)
	if !c.spawn.omitted {
		c.spawn.rule.max.present = codec.wr_bool(r)
		c.spawn.rule.max.limit = codec.wr_u32(r)
		c.spawn.rule.expiry = dec_expiry(r)
	}
	c.observe = _dec_slot(r, scratch, .Observe)
	c.act = _dec_slot(r, scratch, .Act)
	c.kill = _dec_slot(r, scratch, .Kill)
	c.shape = _dec_slot(r, scratch, .Shape)
	return
}

@(private = "file")
_dec_slot :: proc(r: ^codec.Wire_Reader, scratch: ^Contract_Scratch, slot: Sess_Slot) -> Entry(Sess_Rule) {
	return dec_sess_entry(r, scratch.targets[slot][.Targets][:], scratch.targets[slot][.Owned][:])
}
