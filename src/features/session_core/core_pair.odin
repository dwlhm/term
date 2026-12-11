package feature_session_core

// One pairing per session (FM-4): START holds its answer, the core sends its
// public key as OSC 8401 into the session's PTY, the guest's OSC key brings a
// six-digit code, and CONFIRM returns the keys to the owner's CLI. No secret
// goes through the PTY and no OSC key is used without a pending START (E-I5).

import "core:crypto"
import "core:time"
import e2e "../../features/e2e"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"
import hl "../../../packages/headless"

PAIR_TIMEOUT_NS :: i64(120) * i64(time.Second)

Core_Pairing :: struct {
	used:     bool,
	peer:     ipc.Peer,
	start:    ipc.Request, // held until the pairing settles
	name_buf: [proto.PAIR_NAME_MAX]u8,
	name_len: int,
	local:    e2e.E2E_Keypair,
	remote:   [32]u8,
	code:     [6]u8,
	due_ns:   i64,
}

core_pair_name :: proc(s: ^Core_Session) -> string {
	return string(s.pair.name_buf[:s.pair.name_len])
}

// core_pair_cancel ends an in-flight pairing when its session exits or dies.
core_pair_cancel :: proc(c: ^Core, s: ^Core_Session) {
	if s.pair.used do _pair_fail(c, s, .Exited, "the session ended")
}

core_pairing_tick :: proc(c: ^Core, now_ns: i64) {
	for &s in c.sessions {
		if !s.used || !s.pair.used || now_ns < s.pair.due_ns do continue
		_pair_fail(c, &s, .Timeout, "pairing timed out")
	}
}

@(private)
core_pair_start :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Pair_Start_Request
	if !ipc.request_decode(req, &m, proto.dec_pair_start_req) do return
	s := core_session_find(c, m.session)
	switch {
	case s == nil:
		core_viewer_fail(c, req, .Not_Found, "no such session")
		return
	case hl.session_exited(s.sess):
		core_viewer_fail(c, req, .Exited, "the session has exited")
		return
	case s.pair.used:
		_pair_busy(c, s, req)
		return
	}
	p := &s.pair
	p^ = {
		used = true, peer = req.peer, start = req^,
		local = e2e.e2e_keypair_new(),
		due_ns = c.clock.mono_ns + PAIR_TIMEOUT_NS,
	}
	p.name_len = copy(p.name_buf[:], m.name)
	buf: [128]u8
	osc := e2e.e2e_pair_osc_encode(p.local.public, buf[:])
	s.sess.hooks.write(s.sess.hooks.user, transmute([]u8)osc) // to the program, as the model writes
}

@(private)
core_pair_confirm :: proc(c: ^Core, req: ^ipc.Request) {
	m: proto.Pair_Confirm_Request
	if !ipc.request_decode(req, &m, proto.dec_pair_confirm_req) do return
	s := core_session_find(c, m.session)
	if s == nil {
		core_viewer_fail(c, req, .Not_Found, "no such session")
		return
	}
	p := &s.pair
	if !p.used || p.peer != req.peer {
		core_viewer_fail(c, req, .Forbidden, "no pairing started by this client")
		return
	}
	if crypto.is_zero_constant_time(p.remote[:]) == 1 {
		core_viewer_fail(c, req, .Bad_Request, "the guest has not sent its key yet")
		return
	}
	if m.ok && crypto.compare_constant_time(m.code[:], p.code[:]) != 1 {
		_pair_fail(c, s, .Forbidden, "the confirmed code is not the current one", req)
		return
	}
	_pair_finish(c, s, req, m.ok)
}

// core_pair_on_key is the OSC 8401 sink. Without a pending START the key is
// ignored: OSC alone never creates state or an effect.
@(private)
core_pair_on_key :: proc(user: rawptr, public: [32]u8) {
	l := (^Core_Link)(user)
	s := core_session_find(l.core, l.id)
	if s == nil || !s.pair.used do return
	p := &s.pair
	if crypto.is_zero_constant_time(p.remote[:]) == 0 {
		_pair_fail(l.core, s, .Forbidden, "the guest key changed during pairing") // E-I7
		return
	}
	p.remote = public
	p.code = e2e.e2e_pair_code(p.local.public, public)
	buf: [128]u8
	w := codec.wire_writer(buf[:])
	proto.enc_pair_code(&w, {session = s.id, name = core_pair_name(s), code = p.code})
	ipc.notify(&l.core.srv, p.peer, proto.MSG_PAIR_CODE, codec.wire_bytes_written(&w))
}

@(private)
_pair_busy :: proc(c: ^Core, s: ^Core_Session, new_req: ^ipc.Request) {
	first, name := s.pair.start, core_pair_name(s)
	_pair_clear(s)
	core_viewer_fail(c, &first, .Busy, "a pairing is already active on this session")
	core_viewer_fail(c, new_req, .Busy, "a pairing is already active on this session")
	core_audit(c, {event = "pair", client = core_client_id(first.peer), principal = _pair_principal(c, first.peer), kind = proto.MSG_PAIR_START, session = s.id, name = name, ok = false})
}

@(private)
_pair_finish :: proc(c: ^Core, s: ^Core_Session, req: ^ipc.Request, ok: bool) {
	name := core_pair_name(s)
	res := proto.Pair_Result{session = s.id, name = name, ok = ok}
	if ok {
		res.remote_public = s.pair.remote
		res.local_public = s.pair.local.public
		res.local_private = s.pair.local.private
	}
	buf: [256]u8
	w := codec.wire_writer(buf[:])
	proto.enc_pair_result(&w, res)
	body := codec.wire_bytes_written(&w)
	peer, start := s.pair.peer, s.pair.start
	core_audit(c, {event = "pair", client = core_client_id(peer), principal = _pair_principal(c, peer), kind = req.kind, session = s.id, name = name, ok = ok})
	_pair_clear(s)
	ipc.reply(&c.srv, req^, body)
	ipc.reply(&c.srv, start, body)
	crypto.zero_explicit(&buf, size_of(buf))
	crypto.zero_explicit(&res.local_private, size_of(res.local_private))
}

@(private)
_pair_fail :: proc(c: ^Core, s: ^Core_Session, code: proto.Fail_Code, reason: string, also: ^ipc.Request = nil) {
	start, peer, name := s.pair.start, s.pair.peer, core_pair_name(s)
	core_audit(c, {event = "pair", client = core_client_id(peer), principal = _pair_principal(c, peer), kind = proto.MSG_PAIR_START, session = s.id, name = name, ok = false, reason = reason})
	_pair_clear(s)
	core_viewer_fail(c, &start, code, reason)
	if also != nil do core_viewer_fail(c, also, code, reason)
}

// _pair_clear wipes the private key explicitly before the state is reset.
@(private)
_pair_clear :: proc(s: ^Core_Session) {
	crypto.zero_explicit(&s.pair.local.private, size_of(s.pair.local.private))
	s.pair = {}
}

@(private)
_pair_principal :: proc(c: ^Core, peer: ipc.Peer) -> string {
	if v := core_viewer_of(c, peer); v != nil do return principal_text(&v.principal)
	return ""
}
