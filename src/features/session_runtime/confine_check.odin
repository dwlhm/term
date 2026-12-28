package feature_session_runtime

// Confinement lookup for local owner-only endpoints (ctl.sock): reads the
// core's grants.state (0600, atomically written by core_state_save) and checks
// whether peer pid belongs to any live confined POSIX session. This keeps
// confined sessions from escaping confinement by talking to Term.app's control
// socket (which holds an unconfined owner link to core.sock).

import "core:os"
import codec "../../../packages/ipc/codec"
import proto "../../../packages/session_wire"
import pi "../../platform/procinfo"

GRANT_STATE_FILE    :: "grants.state"
GRANT_STATE_MAGIC_4 :: u32(0x34534754) // "TGS4": confinements + kept sessions + named principal uses
GRANT_STATE_MAGIC_3 :: u32(0x33534754) // "TGS3": confinements of sessions
GRANT_STATE_MAGIC_2 :: u32(0x32534754) // "TGS2": guests of process instances too
GRANT_STATE_MAGIC_1 :: u32(0x31534754) // "TGS1": guests of process instances only

@(private = "file")
_CONFINE_ENTRIES_MAX :: 32

@(private = "file")
_Confine_Entry :: struct {
	sid:          i32,
	holder_pid:   i32,
	session_live: bool,
}

@(private = "file")
_entry_alive :: proc(e: _Confine_Entry) -> bool {
	if e.sid == 0 {
		if !e.session_live do return false
		if e.holder_pid <= 0 do return true
		_, _, ok := pi.proc_info(e.holder_pid)
		return ok
	}
	return e.session_live || pi.sid_has_members(e.sid)
}

// pid_is_confined reports whether pid belongs to a live confined session in
// dir ("" = the active session dir). Follows the same placement and fail-closed
// rules as core_confine_join:
//   - no grants.state or no live confinements: false
//   - unreadable/corrupt grants.state when present: true (fail closed)
//   - pid <= 0 (unknown peer pid): false
//   - dead/untraceable pid while live confinements exist: true (fail closed)
//   - pid's POSIX sid matches a live confinement, or is a pending spawn of a
//     confined session's holder: true
pid_is_confined :: proc(pid: i32, dir := "") -> bool {
	dir_buf: [256]u8
	sdir := dir
	if sdir == "" {
		var_dir, err := session_dir(dir_buf[:])
		if err.kind != .None do return false
		sdir = var_dir
	}
	path_buf: [256]u8
	path, ok := session_path(path_buf[:], sdir, GRANT_STATE_FILE)
	if !ok || !os.exists(path) do return false
	data, rerr := os.read_entire_file_from_path(path, context.temp_allocator)
	if rerr != nil do return true // file exists but unreadable: fail closed

	entries: [_CONFINE_ENTRIES_MAX]_Confine_Entry
	n, parsed := _decode_confines(data, entries[:])
	if !parsed do return true // corrupt grants.state: fail closed

	any_live := false
	for e in entries[:n] {
		if _entry_alive(e) {
			any_live = true
			break
		}
	}
	if !any_live do return false
	if pid <= 0 do return false

	sid, sid_ok := pi.proc_sid(pid)
	if !sid_ok do return true // untraceable while confinements live: fail closed

	for e in entries[:n] {
		if !_entry_alive(e) do continue
		if e.sid > 0 && e.sid == sid do return true
		if e.sid == 0 && e.session_live && e.holder_pid > 0 {
			if ppid, _, pok := pi.proc_info(sid); pok && ppid == e.holder_pid do return true
		}
	}
	return false
}

@(private = "file")
_decode_confines :: proc(data: []u8, out: []_Confine_Entry) -> (count: int, ok: bool) {
	r := codec.wire_reader(data)
	magic := codec.wr_u32(&r)
	if magic != GRANT_STATE_MAGIC_4 && magic != GRANT_STATE_MAGIC_3 && magic != GRANT_STATE_MAGIC_2 && magic != GRANT_STATE_MAGIC_1 {
		return 0, false
	}
	_ = codec.wr_u32(&r) // next_id
	ng := codec.wr_u32(&r)
	if !r.ok || ng > _CONFINE_ENTRIES_MAX do return 0, false
	for _ in 0 ..< int(ng) {
		id := codec.wr_u32(&r)
		session: u32
		e: _Confine_Entry
		if magic == GRANT_STATE_MAGIC_4 || magic == GRANT_STATE_MAGIC_3 {
			session, e.sid, e.holder_pid, e.session_live = codec.wr_u32(&r), codec.wr_i32(&r), codec.wr_i32(&r), codec.wr_bool(&r)
		} else {
			_, _ = codec.wr_i32(&r), codec.wr_i64(&r)
		}
		name := codec.wr_str(&r)
		_ = codec.wr_u32(&r) // parent
		kind := codec.wr_u8(&r)
		_ = codec.wr_i64(&r) // granted_at
		for _ in proto.Grant_Class do _ = codec.wr_u32(&r)
		scratch: proto.Contract_Scratch
		_ = proto.dec_contract(&r, &scratch)
		if magic == GRANT_STATE_MAGIC_2 {
			session, e.sid, e.holder_pid, e.session_live = codec.wr_u32(&r), codec.wr_i32(&r), codec.wr_i32(&r), codec.wr_bool(&r)
		}
		if !r.ok || id == 0 || len(name) == 0 || len(name) > proto.NARROW_PRINCIPAL_MAX || kind > u8(max(proto.Guest_Kind)) {
			return 0, false
		}
		if session == 0 do continue // retired process-instance guest
		if count >= len(out) do return 0, false
		out[count] = e
		count += 1
	}
	return count, true
}
