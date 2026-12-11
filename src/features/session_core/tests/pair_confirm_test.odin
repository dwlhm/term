package feature_session_core_tests

// E-I7 (FM-4): a pairing is confirmed only for the code the owner saw. A second
// guest key aborts the pairing; a stale code never yields keys.

import "core:testing"
import e2e "../../e2e"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"

// _pair_until_code runs START and the guest's first key up to the code notice.
_pair_until_code :: proc(t: ^testing.T, r: ^Rig, i: int, name: string) -> (start: ipc.Ticket, ok: bool) {
	r.s.sess.hooks.write = _capture_write
	_capture = {}
	start = _pair_start(r, i, name)
	for tries := 0; tries < 100 && _capture.n == 0; tries += 1 do rig_pump(r)
	_feed_pair(r, e2e.e2e_keypair_new().public)
	_, ok = _pair_frame(r, i, proto.MSG_PAIR_CODE, 0, 1000)
	testing.expect(t, ok, "first key brought the code notice")
	return
}

@(test)
test_pair_second_guest_key_aborts_pairing :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig") do return
	defer rig_destroy(&r)
	i := rig_attach(&r)
	if !testing.expect(t, i >= 0, "owner connected") do return
	start, ok := _pair_until_code(t, &r, i, "two-keys")
	if !ok do return
	seen := r.s.pair.code

	_feed_pair(&r, e2e.e2e_keypair_new().public)
	f, failed := _pair_frame(&r, i, proto.MSG_FAIL, start, 1000)
	if !testing.expect(t, failed, "the held START failed") do return
	testing.expect_value(t, cli_fail_code(f.payload), proto.Fail_Code.Forbidden)
	testing.expect(t, !r.s.pair.used, "the state is cleared, never replaced")

	ctk := _pair_confirm(&r, i, true, seen)
	cf, answered := _pair_frame(&r, i, proto.MSG_FAIL, ctk, 1000)
	testing.expect(t, answered && cf.kind == proto.MSG_FAIL, "CONFIRM after the abort has no pairing")
	_, keys := _pair_frame(&r, i, proto.MSG_PAIR_RESULT, 0, 20)
	testing.expect(t, !keys, "no keys were returned")
	testing.expect_value(t, audit_count("\"event\":\"pair\"", "\"name\":\"two-keys\"", "\"ok\":false", "the guest key changed during pairing"), 1)
	testing.expect_value(t, audit_count("\"event\":\"pair\"", "\"name\":\"two-keys\"", "\"ok\":true"), 0)
}

@(test)
test_pair_confirm_with_a_stale_code_fails :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig") do return
	defer rig_destroy(&r)
	i := rig_attach(&r)
	if !testing.expect(t, i >= 0, "owner connected") do return
	start, ok := _pair_until_code(t, &r, i, "stale")
	if !ok do return
	stale := r.s.pair.code
	stale[5] = stale[5] == '9' ? '0' : stale[5] + 1

	ctk := _pair_confirm(&r, i, true, stale)
	sf, held := _pair_frame(&r, i, proto.MSG_FAIL, start, 1000) // the held START fails first
	testing.expect(t, held && sf.kind == proto.MSG_FAIL, "the held START failed too")
	cf, answered := _pair_frame(&r, i, proto.MSG_FAIL, ctk, 1000)
	if !testing.expect(t, answered, "CONFIRM with a stale code failed") do return
	testing.expect_value(t, cli_fail_code(cf.payload), proto.Fail_Code.Forbidden)
	_, keys := _pair_frame(&r, i, proto.MSG_PAIR_RESULT, 0, 20)
	testing.expect(t, !keys, "no keys were returned")
	testing.expect(t, !r.s.pair.used, "the state is cleared")
	testing.expect_value(t, audit_count("\"event\":\"pair\"", "\"name\":\"stale\"", "\"ok\":false", "the confirmed code is not the current one"), 1)
	testing.expect_value(t, audit_count("\"event\":\"pair\"", "\"name\":\"stale\"", "\"ok\":true"), 0)
}
