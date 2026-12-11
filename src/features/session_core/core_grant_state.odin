package feature_session_core

// Grants outlive a core (G5): a restart (a handover, a crash) keeps the
// holders and their sessions, so the guests that confine process trees, and
// the owner and name each session's grants match it by, outlive it too.
// They live in grants.state in the session dir (0600, written whole, temp +
// rename, after each loop round that changed them) and are read back before
// the new core serves anyone: a guest whose process is gone is dropped then,
// and a session's owner and name come back when its holder hands it over.
// A file that cannot be read is moved aside (grants.state.bad), audited, and
// the core starts with none.

import "core:fmt"
import "core:os"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"

CORE_STATE_FILE  :: "grants.state"
CORE_STATE_MAGIC :: u32(0x31534754) // "TGS1"
CORE_STATE_MAX   :: 1 << 20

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
	w := ipc.wire_writer(buf)
	ipc.ww_u32(&w, CORE_STATE_MAGIC)
	ipc.ww_u32(&w, c.guests.next_id)
	ipc.ww_u32(&w, u32(core_guest_count(&c.guests)))
	for &g in c.guests.items do if g.used {
		ipc.ww_u32(&w, g.id)
		ipc.ww_i32(&w, g.proc_id.pid)
		ipc.ww_i64(&w, g.proc_id.start_ns)
		ipc.ww_str(&w, principal_text(&g.name))
		ipc.ww_u32(&w, g.parent)
		ipc.ww_u8(&w, u8(g.kind))
		ipc.ww_i64(&w, g.granted_at)
		for n in g.used_counts do ipc.ww_u32(&w, n)
		proto.enc_contract(&w, g.contract)
	}
	n := 0
	for &s in c.sessions do if s.used do n += 1
	for &k in c.kept do if k.used do n += 1
	ipc.ww_u32(&w, u32(n))
	for &s in c.sessions do if s.used {
		ipc.ww_u32(&w, s.id)
		ipc.ww_str(&w, principal_text(&s.owner))
		ipc.ww_str(&w, core_session_name(&s))
	}
	for &k in c.kept do if k.used {
		ipc.ww_u32(&w, k.id)
		ipc.ww_str(&w, principal_text(&k.owner))
		ipc.ww_str(&w, string(k.name_buf[:k.name_len]))
	}
	return ipc.wire_bytes_written(&w), w.ok
}

// core_state_decode fills c's guests and kept sessions from data; false =
// it is not a state this core wrote (c's guests and kept sessions are then
// cleared).
core_state_decode :: proc(c: ^Core, data: []u8) -> bool {
	if !_state_decode(c, data) {
		c.guests, c.kept = {}, {}
		return false
	}
	return true
}

@(private = "file")
_state_decode :: proc(c: ^Core, data: []u8) -> bool {
	r := ipc.wire_reader(data)
	if ipc.wr_u32(&r) != CORE_STATE_MAGIC do return false
	c.guests.next_id = ipc.wr_u32(&r)
	ng := ipc.wr_u32(&r)
	if !r.ok || ng > CORE_MAX_GUESTS do return false
	for i in 0 ..< int(ng) {
		g := &c.guests.items[i]
		g.used, g.id = true, ipc.wr_u32(&r)
		g.proc_id = {pid = ipc.wr_i32(&r), start_ns = ipc.wr_i64(&r)}
		name := ipc.wr_str(&r)
		g.parent = ipc.wr_u32(&r)
		kind := ipc.wr_u8(&r)
		g.granted_at = ipc.wr_i64(&r)
		for &n in g.used_counts do n = ipc.wr_u32(&r)
		scratch: proto.Contract_Scratch
		contract := proto.dec_contract(&r, &scratch)
		if !r.ok || g.id == 0 || len(name) == 0 || len(name) > proto.NARROW_PRINCIPAL_MAX || kind > u8(max(proto.Guest_Kind)) do return false
		g.name, g.kind = principal_of(name), proto.Guest_Kind(kind)
		kept, fits := proto.contract_keep(&g.keep, contract)
		if !fits do return false
		g.contract = kept
	}
	ns := ipc.wr_u32(&r)
	if !r.ok || ns > CORE_MAX_SESSIONS do return false
	for i in 0 ..< int(ns) {
		k := &c.kept[i]
		k.used, k.id = true, ipc.wr_u32(&r)
		owner, name := ipc.wr_str(&r), ipc.wr_str(&r)
		if !r.ok || k.id == 0 || len(owner) > proto.NARROW_PRINCIPAL_MAX || len(name) > CORE_SESSION_NAME_MAX do return false
		k.owner = principal_of(owner)
		k.name_len = copy(k.name_buf[:], name)
	}
	return ipc.wr_done(&r)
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
		core_audit(c, {event = "state_lost", reason = "grants.state could not be read: moved to grants.state.bad; no guests are known"})
	}
	core_guest_sweep(&c.guests)
	c.state_dirty = true
}

// core_state_save writes grants.state when a round changed it.
core_state_save :: proc(c: ^Core) {
	if !c.state_dirty do return
	c.state_dirty = false
	path_buf: [256]u8
	path, ok := rt.session_path(path_buf[:], c.dir, CORE_STATE_FILE)
	if !ok do return
	if c.state_buf == nil do c.state_buf = make([]u8, CORE_STATE_MAX) // once: the loop never frees its temp allocator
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
		s.name_len = copy(s.name_buf[:], k.name_buf[:k.name_len])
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
