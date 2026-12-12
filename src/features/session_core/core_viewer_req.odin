package feature_session_core

// Channel 0 requests: each handler reads its body with ipc.request_decode
// (a body that does not decode is answered Bad_Request by the package) and
// answers exactly once, now or later from a record that keeps the Request.

import "core:fmt"
import proto "../../../packages/session_wire"
import ss "../../../packages/state_sync"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

core_viewer_request :: proc(c: ^Core, req: ^ipc.Request) {
	if !core_viewer_allowed(c, req) do return
	if core_engine_request(c, req) do return
	switch req.kind {
	case proto.MSG_LIST:           core_list_request(c, req)
	case proto.MSG_CREATE:         _create(c, req)
	case proto.MSG_ATTACH:         _attach(c, req)
	case proto.MSG_KILL:           core_viewer_kill(c, req)
	case proto.MSG_SHUTDOWN:       core_viewer_shutdown(c, req)
	case proto.MSG_OBSERVE:        core_viewer_observe(c, req)
	case proto.MSG_BLOCK_SUB:      core_viewer_block_sub(c, req)
	case proto.MSG_NARROW:         core_viewer_narrow(c, req)
	case proto.MSG_GUEST_START:    core_viewer_guest_start(c, req)
	case proto.MSG_CLIENTS:        core_viewer_clients(c, req)
	case proto.MSG_CLIENT_KICK:    core_viewer_client_kick(c, req)
	case proto.MSG_CLIENT_DETACH:  core_viewer_client_detach(c, req)
	case proto.MSG_CLIENT_REVOKE:  core_viewer_client_revoke(c, req)
	case: // the package lets only catalog kinds through
	}
}

// _named_session finds a live session with that name. Empty names are labels
// only: many sessions may have one. Names longer than the row buffer are
// compared after the same truncation the row gets.
@(private = "file")
_named_session :: proc(c: ^Core, name: string) -> ^Core_Session {
	if len(name) == 0 do return nil
	key := name[:min(len(name), CORE_SESSION_NAME_MAX)]
	for &s in c.sessions {
		if s.used && !hl.session_exited(s.sess) && core_session_name(&s) == key do return &s
	}
	return nil
}

@(private = "file")
_create :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Create_Request
	if !ipc.request_decode(req, &m, proto.dec_create) do return
	if m.caps != 0 && core_sync_grant(m.caps, false) == {} {
		core_viewer_fail(c, req, .Unsupported, "a viewer asks for state sync or a raw stream")
		return
	}
	if reason := core_sync_model_problem(m.caps, m.model); reason != "" {
		core_viewer_fail(c, req, .Unsupported, reason)
		return
	}
	if taken := _named_session(c, m.spec.name); taken != nil {
		reason := fmt.tprintf("session named %s already exists (id %d)", m.spec.name, taken.id)
		core_viewer_fail(c, req, .Name_Taken, reason)
		return
	}
	v := core_viewer_of(c, req.peer)
	confine := core_confine_ask(c, v, m, req.kind)
	if confine.code != {} {
		core_viewer_fail(c, req, confine.code, confine.reason)
		return
	}
	s := core_session_create(c, m.raw, m.spec.size)
	if s == nil {
		core_viewer_fail(c, req, .Spawn_Failed, "no holder or no free session slot")
		return
	}
	// Registered before any other event is handled: the program cannot have connected yet.
	if confine.confine {
		if code, reason := core_confine(c, v, s, confine); code != {} {
			core_session_kill(c, s)
			core_viewer_fail(c, req, code, reason)
			return
		}
	} else if v != nil {
		s.owner = v.principal
	}
	c.state_dirty = true
	if m.caps == 0 {
		// Created for someone else to attach (`term session new`): no channel.
		b: [20]u8
		w := codec.wire_writer(b[:])
		codec.ww_u32(&w, s.id); codec.ww_u32(&w, 0); codec.ww_u64(&w, 0); codec.ww_u32(&w, ss.model_pack(ss.MODEL_VERSION))
		ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
		return
	}
	if !core_attach(c, s, req, {id = s.id, size = m.spec.size, caps = m.caps, budget_min = m.budget_min, budget_max = m.budget_max, model = m.model}, .Spawn) do core_viewer_fail(c, req, .Busy, "no free attach slot")
}

@(private = "file")
_attach :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Attach_Msg
	if !ipc.request_decode(req, &m, proto.dec_attach) do return
	s := core_session_find(c, m.id)
	switch {
	case s == nil:                   core_viewer_fail(c, req, .Not_Found, "no such session")
	case hl.session_exited(s.sess):                   core_viewer_fail(c, req, .Exited, "session has exited")
	case core_sync_grant(m.caps, false) == {}: core_viewer_fail(c, req, .Unsupported, "a viewer asks for state sync or a raw stream")
	case core_sync_model_problem(m.caps, m.model) != "": core_viewer_fail(c, req, .Unsupported, core_sync_model_problem(m.caps, m.model))
	case !core_attach(c, s, req, m, .Observe): core_viewer_fail(c, req, .Busy, "too many viewers on this session")
	case:                            core_broadcast_row(c, s)
	}
}

@(private)
_ok :: proc(c: ^Core, req: ^ipc.Request) {
	ipc.reply(&c.srv, req^)
}
