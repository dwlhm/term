package feature_session_core_tests

// FM-4 pairing through the in-process rig: START writes OSC 8401 to the
// session's input, an OSC key brings the code notice, CONFIRM hands the keys
// to the owner. No holder or PTY is needed to exercise the core contract.

import "core:crypto"
import "core:os"
import "core:testing"
import "core:time"
import core ".."
import e2e "../../e2e"
import terminal "../../../../packages/vt"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"

_Pair_Capture :: struct { buf: [128]u8, n: int }
_capture: _Pair_Capture

_capture_write :: proc(user: rawptr, data: []u8) {
	_ = user
	_capture.n = copy(_capture.buf[:], data)
}

@(test)
test_pair_start_key_code_and_confirm :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig") do return
	defer rig_destroy(&r)
	_ = os.make_directory(r.dir, {.Read_User, .Write_User, .Execute_User})
	i := rig_attach(&r)
	if !testing.expect(t, i >= 0, "owner connected") do return
	r.s.sess.hooks.write = _capture_write
	_capture = {}

	remote := e2e.e2e_keypair_new().public
	start_tk := _pair_start(&r, i, "laptop-b")
	for tries := 0; tries < 100 && _capture.n == 0; tries += 1 do rig_pump(&r)
	if !testing.expect(t, _capture.n > 0, "START wrote bytes to the session input") do return
	osc := string(_capture.buf[:_capture.n])
	payload := osc[len(e2e.OSC_HEADER) : len(osc) - len(e2e.OSC_SUFFIX)]
	from_core, decoded := e2e.e2e_pair_osc_decode(payload)
	testing.expect(t, decoded && from_core == r.s.pair.local.public, "OSC carries the core's public key")

	_feed_pair(&r, remote)
	notice, got := _pair_frame(&r, i, proto.MSG_PAIR_CODE, 0, 1000)
	if !testing.expect(t, got, "code notice reached the requester") do return
	nr := codec.wire_reader(notice.payload)
	n := proto.dec_pair_code(&nr)
	want := e2e.e2e_pair_code(r.s.pair.local.public, remote)
	testing.expect(t, n.session == 1 && n.name == "laptop-b" && n.code == want, "six digits derive from both keys")

	local_public := r.s.pair.local.public
	confirm_tk := _pair_confirm(&r, i, true, want)
	f, answered := _pair_frame(&r, i, proto.MSG_PAIR_RESULT, confirm_tk, 1000)
	if !testing.expect(t, answered, "CONFIRM answered") do return
	rr := codec.wire_reader(f.payload)
	res := proto.dec_pair_result(&rr)
	testing.expect(t, res.ok && res.name == "laptop-b" && res.session == 1, "result names the grant")
	testing.expect(t, res.remote_public == remote && res.local_public == local_public, "result carries both keys")
	testing.expect(t, crypto.is_zero_constant_time(res.local_private[:]) == 0, "result carries the local private key")
	testing.expect(t, !r.s.pair.used, "pairing state is cleared")
	_, late := _pair_frame(&r, i, proto.MSG_PAIR_RESULT, start_tk, 1000)
	testing.expect(t, late, "the held START is answered too")
	testing.expect(t, audit_count("\"event\":\"pair\"", "\"name\":\"laptop-b\"", "\"ok\":true") == 1, "one successful pair audit")
}

@(test)
test_pair_confirm_false_and_timeout :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig") do return
	defer rig_destroy(&r)
	i := rig_attach(&r)
	if !testing.expect(t, i >= 0, "owner connected") do return
	r.s.sess.hooks.write = _capture_write
	_capture = {}

	tk := _pair_start(&r, i, "no-accept")
	for _capture.n == 0 do rig_pump(&r)
	_feed_pair(&r, e2e.e2e_keypair_new().public)
	_, got := _pair_frame(&r, i, proto.MSG_PAIR_CODE, 0, 1000)
	if !testing.expect(t, got, "code seen") do return
	ctk := _pair_confirm(&r, i, false, r.s.pair.code)
	f, answered := _pair_frame(&r, i, proto.MSG_PAIR_RESULT, ctk, 1000)
	if !testing.expect(t, answered, "CONFIRM false answered") do return
	rr := codec.wire_reader(f.payload)
	res := proto.dec_pair_result(&rr)
	testing.expect(t, !res.ok && crypto.is_zero_constant_time(res.remote_public[:]) == 1 && crypto.is_zero_constant_time(res.local_private[:]) == 1, "no keys on refusal")
	testing.expect(t, !r.s.pair.used, "refusal clears the state")
	_, _ = _pair_frame(&r, i, proto.MSG_PAIR_RESULT, tk, 1000)

	_capture = {}
	tk = _pair_start(&r, i, "timed-out")
	for _capture.n == 0 do rig_pump(&r)
	r.s.pair.due_ns = 1
	core.core_pairing_tick(r.c, 2)
	rig_pump(&r)
	f, answered = _pair_frame(&r, i, proto.MSG_FAIL, tk, 1000)
	if !testing.expect(t, answered && f.kind == proto.MSG_FAIL, "timeout answered START") do return
	testing.expect_value(t, cli_fail_code(f.payload), proto.Fail_Code.Timeout)
	testing.expect(t, !r.s.pair.used, "timeout clears the state")
}

@(test)
test_pair_busy_and_guest_forbidden :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig") do return
	defer rig_destroy(&r)
	i := rig_attach(&r)
	if !testing.expect(t, i >= 0, "owner connected") do return
	r.s.sess.hooks.write = _capture_write
	a, b := _pair_start(&r, i, "first"), _pair_start(&r, i, "second")
	fa, oka := _pair_frame(&r, i, proto.MSG_FAIL, a, 1000)
	fb, okb := _pair_frame(&r, i, proto.MSG_FAIL, b, 1000)
	testing.expect(t, oka && okb && fa.kind == proto.MSG_FAIL && fb.kind == proto.MSG_FAIL, "both STARTs refused")
	testing.expect(t, cli_fail_code(fa.payload) == .Busy && cli_fail_code(fb.payload) == .Busy, "both are Busy")
	testing.expect(t, !r.s.pair.used, "double start clears the state")

	nb: [2048]u8
	scope := [1]u32{1}
	ntk, nerr := ipc.client_start(&r.peers[i], proto.MSG_NARROW, narrow_body(nb[:], true, false, false, scope[:], 0, "guest-b"))
	if !testing.expect(t, nerr.kind == .None, "narrow sent") do return
	_, narrowed := _pair_frame(&r, i, proto.MSG_OK, ntk, 1000)
	if !testing.expect(t, narrowed, "client narrowed to a guest") do return
	tk := _pair_start(&r, i, "guest-try")
	f, answered := _pair_frame(&r, i, proto.MSG_FAIL, tk, 1000)
	testing.expect(t, answered && f.kind == proto.MSG_FAIL, "guest START refused")
	testing.expect_value(t, cli_fail_code(f.payload), proto.Fail_Code.Forbidden)
}

@(test)
test_pair_osc_without_start_has_no_effect :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig") do return
	defer rig_destroy(&r)
	i := rig_attach(&r)
	if !testing.expect(t, i >= 0, "owner connected") do return
	key := e2e.e2e_keypair_new().public
	_feed_pair(&r, key)
	rig_pump(&r)
	_, notice := _pair_frame(&r, i, proto.MSG_PAIR_CODE, 0, 20)
	testing.expect(t, !notice, "no code notice without a START")
	testing.expect(t, !r.s.pair.used && crypto.is_zero_constant_time(r.s.pair.remote[:]) == 1, "OSC alone creates no pairing state")
}

_pair_start :: proc(r: ^Rig, i: int, name: string) -> ipc.Ticket {
	b: [128]u8
	w := codec.wire_writer(b[:])
	proto.enc_pair_start_req(&w, {session = r.s.id, name = name})
	tk, _ := ipc.client_start(&r.peers[i], proto.MSG_PAIR_START, codec.wire_bytes_written(&w))
	return tk
}

_pair_confirm :: proc(r: ^Rig, i: int, ok: bool, code: [6]u8) -> ipc.Ticket {
	b: [32]u8
	w := codec.wire_writer(b[:])
	proto.enc_pair_confirm_req(&w, {session = r.s.id, ok = ok, code = code})
	tk, _ := ipc.client_start(&r.peers[i], proto.MSG_PAIR_CONFIRM, codec.wire_bytes_written(&w))
	return tk
}

_feed_pair :: proc(r: ^Rig, public: [32]u8) {
	buf: [128]u8
	osc := e2e.e2e_pair_osc_encode(public, buf[:])
	terminal.terminal_feed_bytes(&r.s.sess.term, transmute([]u8)osc)
}

_pair_frame :: proc(r: ^Rig, i: int, kind: u8, ticket: ipc.Ticket, ms: int) -> (f: Cli_Frame, ok: bool) {
	for elapsed := 0; elapsed < ms; elapsed += 5 {
		f, ok = _pair_frame_any(r, i, 5)
		if !ok do continue
		if f.kind == kind && (ticket == 0 || f.ticket == ticket) do return f, true
	}
	return {}, false
}

_pair_frame_any :: proc(r: ^Rig, i: int, ms: int) -> (f: Cli_Frame, ok: bool) {
	rig_pump(r)
	ev, err := ipc.client_poll(&r.peers[i], time.Duration(max(ms, 1)) * time.Millisecond)
	if err.kind != .None do return
	#partial switch e in ev {
	case ipc.Late_Answer:
		if e.err.kind == .None do return {kind = e.answer.kind, ticket = e.ticket, payload = e.answer.body}, true
		buf: [256]u8
		w := codec.wire_writer(buf[:])
		codec.ww_u32(&w, u32(e.ticket)); codec.ww_u8(&w, e.err.code); codec.ww_str(&w, e.err.reason[:min(len(e.err.reason), 200)])
		return {kind = proto.MSG_FAIL, ticket = e.ticket, payload = codec.wire_bytes_written(&w)}, true
	case ipc.Notice:
		return {kind = e.kind, payload = e.body}, true
	}
	return {}, false
}

