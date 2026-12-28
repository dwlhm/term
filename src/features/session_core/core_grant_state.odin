package feature_session_core

// Grants outlive a core (G5): a restart (a handover, a crash) keeps the
// holders and their sessions, so the confinements of sessions, and the owner
// and name each session's grants match it by, outlive it too. They live in
// grants.state in the session dir (0600, written whole, temp + rename, after
// each loop round that changed them) and are read back before the new core
// serves anyone: a confinement nothing of which lives is dropped then, and a
// session's owner and name come back when its holder hands it over. A file
// that cannot be read is moved aside (grants.state.bad), audited, and the
// core starts with none.

import "core:fmt"
import "core:os"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

CORE_STATE_FILE    :: rt.GRANT_STATE_FILE
CORE_STATE_MAGIC   :: rt.GRANT_STATE_MAGIC_4 // "TGS4": confinements + kept sessions + named principal uses
CORE_STATE_MAGIC_3 :: rt.GRANT_STATE_MAGIC_3 // "TGS3": confinements of sessions
CORE_STATE_MAGIC_2 :: rt.GRANT_STATE_MAGIC_2 // "TGS2": guests of process instances too, dropped when read
CORE_STATE_MAGIC_1 :: rt.GRANT_STATE_MAGIC_1 // "TGS1": guests of process instances only, dropped when read
CORE_STATE_MAX     :: 1 << 20
CORE_STATE_ENTRIES_MAX :: 32 // entries an older file may hold (its CORE_MAX_GUESTS)

// Core_Kept_Session: the owner and name of a session a holder has not
// handed to this core yet.
Core_Kept_Session :: struct {
	used:     bool,
	id:       u32,
	owner:    Principal,
	name_buf: [CORE_SESSION_NAME_MAX]u8,
	name_len: int,
}

// core_state_encode writes what grants.state holds into buf; false = it
// does not fit (never with the core's own bounds).
core_state_encode :: proc(c: ^Core, buf: []u8) -> (data: []u8, ok: bool) {
	w := codec.wire_writer(buf)
	codec.ww_u32(&w, CORE_STATE_MAGIC)
	codec.ww_u32(&w, c.confines.next_id)
	codec.ww_u32(&w, u32(core_confine_count(&c.confines)))
	for &g in c.confines.items do if g.used {
		codec.ww_u32(&w, g.id)
		codec.ww_u32(&w, g.session)
		codec.ww_i32(&w, g.sid)
		codec.ww_i32(&w, g.holder_pid)
		codec.ww_bool(&w, g.session_live)
		codec.ww_str(&w, principal_text(&g.name))
		codec.ww_u32(&w, g.parent)
		codec.ww_u8(&w, u8(g.kind))
		codec.ww_i64(&w, g.granted_at)
		for n in g.used_counts do codec.ww_u32(&w, n)
		proto.enc_contract(&w, g.contract)
	}
	n := 0
	for &s in c.sessions do if s.used do n += 1
	for &k in c.kept do if k.used do n += 1
	codec.ww_u32(&w, u32(n))
	for &s in c.sessions do if s.used {
		codec.ww_u32(&w, s.id)
		codec.ww_str(&w, principal_text(&s.owner))
		codec.ww_str(&w, core_session_name(&s))
	}
	for &k in c.kept do if k.used {
		codec.ww_u32(&w, k.id)
		codec.ww_str(&w, principal_text(&k.owner))
		codec.ww_str(&w, string(k.name_buf[:k.name_len]))
	}
	np := 0
	for &p in c.principal_uses do if p.used do np += 1
	codec.ww_u32(&w, u32(np))
	for &p in c.principal_uses do if p.used {
		codec.ww_str(&w, principal_text(&p.name))
		for n in p.used_counts do codec.ww_u32(&w, n)
	}
	return codec.wire_bytes_written(&w), w.ok
}

// core_state_decode fills c's confinements, kept sessions, and named principal
// uses from data; false = it is not a state this core wrote (they are then cleared).
core_state_decode :: proc(c: ^Core, data: []u8) -> bool {
	if !_state_decode(c, data) {
		c.confines, c.kept, c.principal_uses = {}, {}, {}
		return false
	}
	return true
}

@(private = "file")
_state_decode :: proc(c: ^Core, data: []u8) -> bool {
	r := codec.wire_reader(data)
	magic := codec.wr_u32(&r)
	if magic != CORE_STATE_MAGIC && magic != CORE_STATE_MAGIC_3 && magic != CORE_STATE_MAGIC_2 && magic != CORE_STATE_MAGIC_1 do return false
	c.confines.next_id = codec.wr_u32(&r)
	ng := codec.wr_u32(&r)
	if !r.ok || ng > CORE_STATE_ENTRIES_MAX do return false
	kept_n := 0
	for _ in 0 ..< int(ng) {
		g: Core_Confine
		g.id = codec.wr_u32(&r)
		if magic == CORE_STATE_MAGIC || magic == CORE_STATE_MAGIC_3 {
			g.session, g.sid, g.holder_pid, g.session_live = codec.wr_u32(&r), codec.wr_i32(&r), codec.wr_i32(&r), codec.wr_bool(&r)
		} else {
			_, _ = codec.wr_i32(&r), codec.wr_i64(&r) // a process instance: pid, start time
		}
		name := codec.wr_str(&r)
		g.parent = codec.wr_u32(&r)
		kind := codec.wr_u8(&r)
		g.granted_at = codec.wr_i64(&r)
		for &n in g.used_counts do n = codec.wr_u32(&r)
		scratch: proto.Contract_Scratch
		contract := proto.dec_contract(&r, &scratch)
		if magic == CORE_STATE_MAGIC_2 {
			g.session, g.sid, g.holder_pid, g.session_live = codec.wr_u32(&r), codec.wr_i32(&r), codec.wr_i32(&r), codec.wr_bool(&r)
		}
		if !r.ok || g.id == 0 || len(name) == 0 || len(name) > proto.NARROW_PRINCIPAL_MAX || kind > u8(max(proto.Guest_Kind)) do return false
		if g.session == 0 do continue // a guest of a process instance: retired
		if kept_n == CORE_MAX_CONFINES do return false
		slot := &c.confines.items[kept_n]
		slot^ = g
		slot.used, slot.name, slot.kind = true, principal_of(name), proto.Guest_Kind(kind)
		kept, fits := proto.contract_keep(&slot.keep, contract)
		if !fits do return false
		slot.contract = kept
		kept_n += 1
	}
	ns := codec.wr_u32(&r)
	if !r.ok || ns > CORE_MAX_SESSIONS do return false
	for i in 0 ..< int(ns) {
		k := &c.kept[i]
		k.used, k.id = true, codec.wr_u32(&r)
		owner, name := codec.wr_str(&r), codec.wr_str(&r)
		if !r.ok || k.id == 0 || len(owner) > proto.NARROW_PRINCIPAL_MAX || len(name) > CORE_SESSION_NAME_MAX do return false
		k.owner = principal_of(owner)
		k.name_len = copy(k.name_buf[:], name)
	}
	if magic == CORE_STATE_MAGIC {
		np := codec.wr_u32(&r)
		if !r.ok || np > CORE_MAX_PRINCIPALS do return false
		for i in 0 ..< int(np) {
			name := codec.wr_str(&r)
			if !r.ok || len(name) == 0 || len(name) > proto.NARROW_PRINCIPAL_MAX do return false
			p := &c.principal_uses[i]
			p.used, p.name = true, principal_of(name)
			for &n in p.used_counts do n = codec.wr_u32(&r)
			if !r.ok do return false
		}
	}
	return codec.wr_done(&r)
}

// core_state_load reads grants.state back (before the core serves anyone);
// none is a first start.
core_state_load :: proc(c: ^Core) {
	path_buf: [256]u8
	path, ok := rt.session_path(path_buf[:], c.dir, CORE_STATE_FILE)
	if !ok do return
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil do return
	defer delete(data)
	if !core_state_decode(c, data) {
		bad_buf: [256]u8
		_ = os.rename(path, fmt.bprintf(bad_buf[:], "%s.bad", path))
		core_audit(c, {event = "state_lost", reason = "grants.state could not be read: moved to grants.state.bad; no confinements are known"})
	}
	core_confine_sweep(&c.confines)
	c.state_dirty = true
}

// core_state_save writes grants.state when a round changed it.
core_state_save :: proc(c: ^Core) {
	if !c.state_dirty do return
	c.state_dirty = false
	path_buf: [256]u8
	path, ok := rt.session_path(path_buf[:], c.dir, CORE_STATE_FILE)
	if !ok do return
	if c.state_buf == nil do c.state_buf = make([]u8, CORE_STATE_MAX) // once, reused by every save
	if data, fits := core_state_encode(c, c.state_buf); fits do _write_atomic(path, data)
}

// core_state_remove deletes grants.state (a private session dir being removed).
core_state_remove :: proc(c: ^Core) {
	path_buf: [256]u8
	if path, ok := rt.session_path(path_buf[:], c.dir, CORE_STATE_FILE); ok do _ = os.remove(path)
}

// core_state_apply gives an adopted session the owner and name it had.
core_state_apply :: proc(c: ^Core, s: ^Core_Session) {
	for &k in c.kept do if k.used && k.id == s.id {
		s.owner = k.owner
		hl.session_set_name(s.sess, string(k.name_buf[:k.name_len]))
		k = {}
		c.state_dirty = true
		return
	}
}

// core_state_forget drops what was kept for id: a new session took it, or
// no holder handed it over.
core_state_forget :: proc(c: ^Core, id: u32) {
	for &k in c.kept do if k.used && k.id == id {
		k = {}
		c.state_dirty = true
	}
}

// core_state_sweep_kept drops the sessions no holder handed over.
core_state_sweep_kept :: proc(c: ^Core) {
	for &k in c.kept do if k.used && core_session_find(c, k.id) == nil {
		k = {}
		c.state_dirty = true
	}
}
