package feature_session_core

// Viewer and CLI peers of the session Server: they join after HELLO (the
// package checks version, role, uid and slots), send requests on channel 0
// and attach-channel input, and leave. Requests: core_viewer_req.odin.

import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import hl "../../../packages/headless"

// Core_Viewer: one peer of the session Server (a window or a CLI), from
// Peer_Joined to Peer_Left. Requests it left open answer nobody.
Core_Viewer :: struct {
	used:       bool,
	peer:       ipc.Peer,
	client:     hl.Client_Id, // who it is to packages/headless (leases)
	role:       proto.Stream_Role,
	contract:   proto.Contract,
	guest_kind: proto.Guest_Kind,
	keep:       proto.Contract_Keep, // contract's guests and targets live here
	local:      bool, // the built-in local transport's contract, until it narrows
	principal:  Principal,
	granted_at: i64,
	active_ns:  i64, // it last sent anything
	used_counts:    [proto.Grant_Class]u32, // its own; while its confinement or named principal lives, that count (core_viewer_uses)
	pid:            i32, // the process that connected; 0 = unknown
	confine:        u32, // the Core_Confine it joined through; 0 = none
	confine_ref:    ^Core_Confine, // that confinement's slot: still it while used with id == confine
	principal_uses: ^Core_Principal_Uses, // shared uses for a connection narrowed to a named principal (nil = per-connection)
	pending_sid:    i32, // joined Pending: placed again once no confined session waits for its spawn
}

// core_viewer_events serves what the Server has after a wait.
core_viewer_events :: proc(c: ^Core) {
	for ev in ipc.server_next(&c.srv) {
		switch e in ev {
		case ipc.Peer_Joined:  _viewer_join(c, e.peer, proto.Stream_Role(e.role), e.pid)
		case ipc.Peer_Left:    _viewer_drop(c, e.peer)
		case ipc.Request:
			req := e
			_viewer_active(c, e.peer)
			core_viewer_request(c, &req)
		case ipc.Stream_Input:
			_viewer_active(c, e.peer)
			core_attach_input(c, e)
		case ipc.Server_Down:  core_request_stop() // nobody can reach this core any more: hand over
		}
	}
}

core_viewer_of :: proc(c: ^Core, peer: ipc.Peer) -> ^Core_Viewer {
	for &v in c.viewers do if v.used && v.peer == peer do return &v
	return nil
}

// _viewer_join: a process of a confined session's POSIX session joins with
// that confinement's contract (core_confine.odin), any other with the local
// one. The Server admits at most CORE_MAX_VIEWERS peers, and Left comes
// before the Joined that reuses a place.
@(private = "file")
_viewer_join :: proc(c: ^Core, peer: ipc.Peer, role: proto.Stream_Role, pid: i32) {
	for &v in c.viewers {
		if v.used do continue
		v = {used = true, peer = peer, role = role, active_ns = c.clock.mono_ns, pid = pid, client = c.next_client}
		c.next_client += 1
		_viewer_place(c, &v)
		return
	}
}

// _viewer_place gives v the local grant, then the one of the confined
// session its process belongs to.
@(private = "file")
_viewer_place :: proc(c: ^Core, v: ^Core_Viewer) {
	v.contract, v.guest_kind, v.local = CORE_CONTRACT_LOCAL, .Local, true
	v.principal, v.granted_at = principal_of(CORE_PRINCIPAL_LOCAL), c.clock.mono_ns
	v.confine, v.confine_ref, v.principal_uses, v.pending_sid = 0, nil, nil, 0
	confines := core_confine_count(&c.confines)
	defer if core_confine_count(&c.confines) != confines do c.state_dirty = true // the join swept some
	if core_confine_join(&c.confines, v) == .Untraceable {
		core_audit(c, {event = "deny", client = core_client_id(v.peer), principal = principal_text(&v.principal), pid = v.pid, reason = "the connecting process is gone: its session cannot be told while confined sessions live"})
	}
}

// core_viewers_place_pending places again every client that joined while a
// confined session's spawn was pending (its SPAWNED came, or it ended).
core_viewers_place_pending :: proc(c: ^Core) {
	for &v in c.viewers do if v.used && v.pending_sid != 0 do _viewer_place(c, &v)
}

// _viewer_drop: its attachments and waits end; its sessions keep running
// (background), unless the session dir is owned and this was the owner's
// last window: the kernel closes it however the owner ended, and nobody else
// can show them.
@(private = "file")
_viewer_drop :: proc(c: ^Core, peer: ipc.Peer) {
	v_idx := core_viewer_index(c, peer)
	v := core_viewer_of(c, peer)
	if v == nil do return
	was_viewer := v.role == .Viewer
	client := v.client
	v^ = {}
	if v_idx >= 0 do core_block_sub_viewer_drop(c, v_idx)
	for &s in c.sessions {
		if !s.used do continue
		for &a in s.attaches do if a.used && a.peer == peer do core_detach(c, &s, &a, false)
	}
	for &l in c.lists do if l.used && l.req.peer == peer do l = {}
	core_engine_client_gone(c, peer, client)
	if c.owned && was_viewer && !_any_viewer(c) do for &s in c.sessions do if s.used do core_session_kill(c, &s)
}

@(private = "file")
_any_viewer :: proc(c: ^Core) -> bool {
	for &v in c.viewers do if v.used && v.role == .Viewer do return true
	return false
}

// core_viewer_fail answers req with FAIL.
core_viewer_fail :: proc(c: ^Core, req: ^ipc.Request, code: proto.Fail_Code, reason: string) {
	ipc.fail(&c.srv, req^, u8(code), reason)
}

@(private = "file")
_viewer_active :: proc(c: ^Core, peer: ipc.Peer) {
	if v := core_viewer_of(c, peer); v != nil do v.active_ns = c.clock.mono_ns
}
