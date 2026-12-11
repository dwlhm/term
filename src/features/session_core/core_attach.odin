package feature_session_core

// Viewer attachments: state-sync attaches get frames (core_sync.odin); a
// raw-stream attach (Q4) is read-only and gets the program's bytes as they
// came, until it falls behind and is closed. The size owner is the most
// recently active attachment that is not observing.

import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import terminal "../../../packages/vt"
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
	a := &s.attaches[slot]
	raw := .State_Sync not_in granted
	observing := v == nil || !core_viewer_allows(v, .Act, s, c.clock.mono_ns)
	a^ = {used = true, observe = m.observe || raw || observing, peer = req.peer, channel = channel, size = m.size, active_ns = c.clock.mono_ns}
	if v != nil {
		// req counted one use of admit (core_viewer_allowed): the attach is that use.
		a.admit, a.used_classes = admit, {admit}
		a.used_counts[admit] = max(core_viewer_uses(v)[admit], 1) - 1
	}
	core_apply_leader(c, s)
	if !raw do core_sync_open(a, granted, m) // its first frame goes out with the next flush
	return true
}

core_attach_find :: proc(c: ^Core, peer: ipc.Peer, channel: u32) -> (^Core_Session, ^Core_Attach) {
	for &s in c.sessions {
		if !s.used do continue
		for &a in s.attaches do if a.used && a.peer == peer && a.channel == channel do return &s, &a
	}
	return nil, nil
}

core_detach :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, notify: bool) {
	if notify do ipc.server_stream_close(&c.srv, a.peer, a.channel)
	core_sync_release(a)
	a^ = {}
	core_apply_leader(c, s)
	core_broadcast_row(c, s)
}

// core_attach_push gives a raw-stream attach the program's bytes; one that
// fell too far behind is closed (no repaint: its reader parses on its own).
core_attach_push :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, bytes: []u8) {
	if a.sync != nil || len(bytes) == 0 do return // frames show the screen (core_sync_flush)
	if !core_attach_recheck(c, s, a) do return
	if ipc.server_stream_data(&c.srv, a.peer, a.channel, bytes) do return
	ipc.server_stream_close(&c.srv, a.peer, a.channel, "the reader fell behind the raw stream")
	core_detach(c, s, a, false)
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

// core_attach_touch: typing, resizing or focusing makes an attachment the size owner.
core_attach_touch :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach) {
	if a.observe do return
	a.active_ns = c.clock.mono_ns
	core_apply_leader(c, s)
}

core_size_leader :: proc(s: ^Core_Session) -> ^Core_Attach {
	leader: ^Core_Attach
	for &a in s.attaches {
		if a.used && !a.observe && (leader == nil || a.active_ns > leader.active_ns) do leader = &a
	}
	return leader
}

core_apply_leader :: proc(c: ^Core, s: ^Core_Session) {
	leader := core_size_leader(s)
	core_apply_theme(c, s, leader)
	if leader == nil || leader.size.cols == 0 || leader.size.rows == 0 || leader.size == s.size do return
	// Pixels alone change too (a font size, another display): the core's
	// Terminal answers size and kitty queries with them.
	t := &s.sess.term
	reflow := int(leader.size.cols) != t.cols || int(leader.size.rows) != t.rows
	s.size = leader.size
	core_session_resize(c, s, leader.size)
	core_send_replies(c, s) // an in-band resize report (?2048), after MSG_RESIZE
	if !reflow do return
	s.sess.gen += 1 // the screen reflowed
	_ = terminal.terminal_consume_damage(t)
}

// core_apply_theme gives the session's Terminal the theme its program sees:
// the one the size leader sent (V_THEME), else pal.PALETTE_DEFAULT (no
// controlling attach, or one that sent none). A changed theme can answer a
// program that subscribed to mode 2031: that report goes to the program.
core_apply_theme :: proc(c: ^Core, s: ^Core_Session, leader: ^Core_Attach) {
	theme := pal.PALETTE_DEFAULT
	if leader != nil do theme = leader.theme.? or_else theme
	t := &s.sess.term
	if !terminal.terminal_set_theme(t, theme) do return
	core_send_replies(c, s)
}

// core_send_replies sends the answers the session's Terminal queued outside a
// feed (a theme report, an in-band resize report) to its program.
core_send_replies :: proc(c: ^Core, s: ^Core_Session) {
	buf: [64]u8
	for {
		n := terminal.terminal_drain_response(&s.sess.term, buf[:])
		if n <= 0 do break
		if !hl.session_exited(s.sess) && !s.replaying do core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, buf[:n])
	}
}

// core_attach_repaint starts a new epoch for every state-sync viewer of a
// session whose screen changed without frames (a stitch held them back, a
// tail was adopted).
core_attach_repaint :: proc(c: ^Core, s: ^Core_Session) {
	for &a in s.attaches do if a.used && a.sync != nil do _ = ss.sync_new_epoch(a.sync)
}

// core_attach_input handles a viewer frame on an attach channel (CLOSE = detach).
core_attach_input :: proc(c: ^Core, f: ipc.Stream_Input) {
	s, a := core_attach_find(c, f.peer, f.channel)
	if s == nil || core_sync_input(c, s, a, f) do return
	r := codec.wire_reader(f.body)
	switch f.kind {
	case proto.MSG_V_TAKEOVER:
		if a.observe || !core_attach_allows(c, s, a, .Act) do return
		core_lease_takeover(c, s)
	case proto.MSG_V_RESIZE:
		if !core_attach_allows(c, s, a, .Shape) do return
		size := proto.dec_size(&r)
		if !codec.wr_done(&r) || size.cols == 0 || size.rows == 0 do return
		a.size = size
		core_attach_touch(c, s, a)
	case proto.MSG_V_THEME:
		// Any attach may say what it draws; only the leader's reaches the
		// program, and telling it is not activity (it does not lead).
		theme, ok := proto.dec_theme(&r)
		if !ok do return
		a.theme = pal.Palette{foreground = theme.foreground, background = theme.background, cursor = theme.cursor, palette = theme.palette}
		core_apply_theme(c, s, core_size_leader(s))
	case ipc.STREAM_CLOSE:
		core_detach(c, s, a, false)
	}
}

// core_attach_type delivers what a viewer typed: the typist owns the size
// first (its input is read at its size), an automation lease or a stitch may
// hold it back.
core_attach_type :: proc(c: ^Core, s: ^Core_Session, a: ^Core_Attach, bytes: []u8) {
	core_attach_touch(c, s, a)
	s.sess.input_gen = s.sess.gen
	if core_lease_human_input(c, s, bytes) do return // held for the automation
	if core_stitch_hold(s, bytes) do return // delivered when the stitch ends
	if !hl.session_exited(s.sess) do core_holder_send(c, s.holder, proto.MSG_INPUT, s.id, bytes)
}
