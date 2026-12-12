package feature_session_core

// Viewer attachments: state-sync attaches get frames (core_sync.odin); a
// raw-stream attach (Q4) is read-only and gets the program's bytes as they
// came, until it falls behind and is closed. The engine (hl.Attach) keeps
// what an attach means for the session, size leadership included; the
// core keeps its connection and checks its grant on every use.

import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import ss "../../../packages/state_sync"
import pal "../../../packages/vt/palette"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

CORE_GRANT_LOST :: "the grant no longer covers this session"

// core_attach opens an attach channel to req's peer and answers ATTACHED;
// the caller checked that the caps it asks for are not refused, and req
// passed the grant check for admit (ATTACH: observe, CREATE: spawn). false =
// no free attach slot.
core_attach :: proc(c: ^Core, s: ^Core_Session, req: ^ipc.Request, m: proto.Attach_Msg, admit: proto.Grant_Class) -> bool {
	slot := -1
	for &a, i in s.attaches do if !a.used { slot = i; break }
	if slot < 0 do return false
	channel, ok := ipc.server_stream_open(&c.srv, req.peer, true)
	if !ok do return false
	v := core_viewer_of(c, req.peer)
	granted := core_sync_grant(m.caps, v != nil && v.role == .Viewer)
	b: [20]u8
	w := codec.wire_writer(b[:])
	codec.ww_u32(&w, s.id); codec.ww_u32(&w, channel); codec.ww_u64(&w, transmute(u64)granted)
	codec.ww_u32(&w, ss.model_pack(ss.MODEL_VERSION))
	ipc.reply(&c.srv, req^, codec.wire_bytes_written(&w))
	observing := v == nil || !core_viewer_allows(v, .Act, s, c.clock.mono_ns)
	id := hl.engine_attach(&c.engine, s.id, {
		from    = v.client if v != nil else hl.NO_CLIENT,
		observe = m.observe || .State_Sync not_in granted || observing,
		caps    = granted,
		budget  = {m.budget_min, m.budget_max},
		size    = m.size,
	}, c.clock.mono_ns)
	assert(id != hl.NO_ATTACH, "CORE_MAX_ATTACH is the engine's ATTACH_MAX")
	a := &s.attaches[slot]
	a^ = {used = true, id = id, peer = req.peer, channel = channel}
	if v != nil {
		// req counted one use of admit (core_viewer_allowed): the attach is that use.
		a.admit, a.used_classes = admit, {admit}
		a.used_counts[admit] = max(core_viewer_uses(v)[admit], 1) - 1
	}
	core_engine_flush(c) // a new leader's size and theme
	return true
}

// core_attach_engine: what the engine keeps of a (its sync state, size, theme).
core_attach_engine :: proc(c: ^Core, a: ^Core_Attach) -> ^hl.Attach {
	_, ea := hl.engine_attach_of(&c.engine, a.id)
	return ea
}

// core_attach_observes: a reads only (never leads, never types).
core_attach_observes :: proc(c: ^Core, a: ^Core_Attach) -> bool {
	ea := core_attach_engine(c, a)
	return ea == nil || ea.observe
}

core_attach_find :: proc(c: ^Core, peer: ipc.Peer, channel: u32) -> (^Core_Session, ^Core_Attach) {
	for &s in c.sessions {
		if !s.used do continue
		for &a in s.attaches do if a.used && a.peer == peer && a.channel == channel do return &s, &a
	}
	return nil, nil
}

// core_attach_by_id: the attach an engine output is for.
core_attach_by_id :: proc(c: ^Core, id: hl.Attach_Id) -> (^Core_Session, ^Core_Attach) {
	for &s in c.sessions {
		if !s.used do continue
		for &a in s.attaches do if a.used && a.id == id do return &s, &a
	}
	return nil, nil
}

core_detach :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, notify: bool) {
	if notify do ipc.server_stream_close(&c.srv, a.peer, a.channel)
	hl.engine_detach(&c.engine, a.id)
	delete(a.px_wait)
	a^ = {}
	core_engine_flush(c) // the next leader's size and theme
	core_broadcast_row(c, s)
}

// core_attach_raw gives a raw-stream attach the program's bytes; one that
// fell too far behind is closed (no repaint: its reader parses on its own).
core_attach_raw :: proc(c: ^Core, r: hl.Raw) {
	s, a := core_attach_by_id(c, r.attach)
	if a == nil || !core_attach_recheck(c, s, a) do return
	if ipc.server_stream_data(&c.srv, a.peer, a.channel, r.bytes) do return
	ipc.server_stream_close(&c.srv, a.peer, a.channel, "the reader fell behind the raw stream")
	core_detach(c, s, a, false)
}

// core_attach_frame sends a state-sync frame; one that does not fit behind
// the backlog has the backlog dropped, so the viewer misses frames: the next
// one starts a new epoch.
core_attach_frame :: proc(c: ^Core, f: hl.Frame) {
	_, a := core_attach_by_id(c, f.attach)
	if a == nil do return
	if !ipc.server_stream_data(&c.srv, a.peer, a.channel, f.bytes) do hl.engine_frame_lost(&c.engine, a.id)
}

// core_attach_recheck: a's grant still covers s, checked as the use that
// admitted it (a narrow, a revoke or an expiry ends it); else a is closed,
// with the reason, and false.
core_attach_recheck :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach) -> bool {
	if core_attach_allows(c, s, a, a.admit) do return true
	v := core_viewer_of(c, a.peer)
	core_audit(c, {event = "detach", client = core_client_id(a.peer), principal = principal_text(&v.principal) if v != nil else "", session = s.id, reason = CORE_GRANT_LOST})
	ipc.server_stream_close(&c.srv, a.peer, a.channel, CORE_GRANT_LOST)
	core_detach(c, s, a, false)
	return false
}

// core_viewer_recheck_attaches checks again every attach of peer.
core_viewer_recheck_attaches :: proc(c: ^Core, peer: ipc.Peer) {
	for &s in c.sessions do if s.used {
		for &a in s.attaches do if a.used && a.peer == peer do _ = core_attach_recheck(c, &s, &a)
	}
}

// core_attach_input handles a viewer frame on an attach channel (CLOSE =
// detach): the grant is checked here, what it means for the session is the
// engine's.
core_attach_input :: proc(c: ^Core, f: ipc.Stream_Input) {
	s, a := core_attach_find(c, f.peer, f.channel)
	if s == nil || core_sync_input(c, s, a, f) do return
	r := codec.wire_reader(f.body)
	input: hl.Attach_Input
	switch f.kind {
	case proto.MSG_V_TAKEOVER:
		if !core_attach_allows(c, s, a, .Act) do return
		input = hl.Viewer_Takeover{}
	case proto.MSG_V_RESIZE:
		if !core_attach_allows(c, s, a, .Shape) do return
		size := proto.dec_size(&r)
		if !codec.wr_done(&r) do return
		input = hl.Viewer_Size(size)
	case proto.MSG_V_THEME:
		theme, ok := proto.dec_theme(&r)
		if !ok do return
		input = hl.Viewer_Theme(pal.Palette{foreground = theme.foreground, background = theme.background, cursor = theme.cursor, palette = theme.palette})
	case ipc.STREAM_CLOSE:
		core_detach(c, s, a, false)
		return
	case:
		return
	}
	core_engine_input_room(c, s.id)
	hl.engine_attach_input(&c.engine, a.id, input, c.clock.mono_ns)
	core_engine_flush(c)
}
