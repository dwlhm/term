package feature_session_core_tests

// Tests for S2b: Surface_Input with width_px, height_px, scale_pct;
// OSC 8400;9 emission to application; re-emission on px change;
// EC-10 leader arbitration between dual viewers.

import "core:fmt"
import "core:strings"
import "core:testing"
import core ".."
import proto "../../session_proto"
import session "../../session"
import ss "../../../../packages/state_sync"
import wire "../../../../packages/state_sync/wire"
import terminal "../../../core/terminal"
import ipc "../../../platform/ipc"

Test_Link :: struct {
	written: [dynamic]u8,
}

@(private = "file")
_test_link_write :: proc(user: rawptr, data: []u8) {
	tl := (^Test_Link)(user)
	append(&tl.written, ..data)
}

@(private = "file")
_attach_viewer :: proc(r: ^Rig, i: int, active_ns: i64) {
	r.c.viewers[i] = {used = true, peer = {slot = u16(i), gen = 1}, guest_kind = .Local, contract = core.CORE_CONTRACT_LOCAL}
	r.s.attaches[i] = {used = true, observe = false, peer = {slot = u16(i), gen = 1}, active_ns = active_ns, size = {cols = 80, rows = 24}}
	r.s.attaches[i].sync = new(ss.Attach_Sync)
	_ = ss.sync_init(r.s.attaches[i].sync, ss.Caps{.State_Sync, .Semantic_Input}, {1, 10})
}

@(private = "file")
_free_attach :: proc(r: ^Rig, i: int) {
	if r.s.attaches[i].sync == nil do return
	ss.sync_destroy(r.s.attaches[i].sync)
	free(r.s.attaches[i].sync)
	r.s.attaches[i].sync = nil
}

@(private = "file")
_send_surface_input :: proc(r: ^Rig, i: int, inp: ss.Surface_Input) {
	bytes := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(inp, 0, &bytes)
	core.core_sync_input(r.c, r.s, &r.s.attaches[i], {kind = proto.MSG_V_EVENT, body = bytes[:]})
}

// 1. Surface_Input with px/scale -> app receives 8400;9 with 6 parameters (8 fields in OSC)
// 2. px changes with same cols/rows -> 8400;9 sent again
@(test)
test_surface_input_geometry_and_resend :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig make") do return
	defer rig_destroy(&r)

	tl: Test_Link
	r.s.sess.link.write = _test_link_write
	r.s.sess.link.user = &tl
	defer delete(tl.written)

	terminal.terminal_feed_string(&r.s.sess.term, "\x1b]8400;3;5;12;4;0;0;0;5;1;0\x1b\\")
	s5 := terminal.terminal_surface_find(&r.s.sess.term, 5)
	if !testing.expect(t, s5 != nil, "surface 5 exists") do return

	_attach_viewer(&r, 0, 1000)
	defer _free_attach(&r, 0)

	_send_surface_input(&r, 0, {op = .Resize, id = 5, cols = 12, rows = 4, width_px = 640, height_px = 360, scale_pct = 200})
	testing.expect_value(t, s5.width_px, u32(640))
	testing.expect_value(t, s5.height_px, u32(360))
	testing.expect_value(t, s5.scale_pct, u16(200))
	want1 := "\x1b]8400;9;5;12;4;640;360;200\x1b\\"
	testing.expect(t, strings.contains(string(tl.written[:]), want1), "app receives 8400;9 with 6 params")

	clear(&tl.written)
	_send_surface_input(&r, 0, {op = .Resize, id = 5, cols = 12, rows = 4, width_px = 320, height_px = 180, scale_pct = 100})
	testing.expect_value(t, s5.width_px, u32(320))
	testing.expect_value(t, s5.height_px, u32(180))
	testing.expect_value(t, s5.scale_pct, u16(100))
	want2 := "\x1b]8400;9;5;12;4;320;180;100\x1b\\"
	testing.expect(t, strings.contains(string(tl.written[:]), want2), "8400;9 resent when px changes with same cols/rows")
}

// EC-10: Two viewers with different scales. Only the size leader's Surface_Input is applied.
@(test)
test_dual_viewer_surface_leader_ec10 :: proc(t: ^testing.T) {
	r: Rig
	if !testing.expect(t, rig_make(&r), "rig make") do return
	defer rig_destroy(&r)

	tl: Test_Link
	r.s.sess.link.write = _test_link_write
	r.s.sess.link.user = &tl
	defer delete(tl.written)

	terminal.terminal_feed_string(&r.s.sess.term, "\x1b]8400;3;7;10;5;0;0;0;5;1;0\x1b\\")
	s7 := terminal.terminal_surface_find(&r.s.sess.term, 7)
	if !testing.expect(t, s7 != nil, "surface 7 exists") do return

	// attach 0 leads (newest active_ns, 2x); attach 1 does not (1x)
	_attach_viewer(&r, 0, 2000)
	defer _free_attach(&r, 0)
	_attach_viewer(&r, 1, 1000)
	defer _free_attach(&r, 1)

	_send_surface_input(&r, 1, {op = .Resize, id = 7, cols = 10, rows = 5, width_px = 300, height_px = 150, scale_pct = 100})
	testing.expect_value(t, s7.width_px, u32(0))
	testing.expect(t, !strings.contains(string(tl.written[:]), "8400;9"), "non-leader does not trigger 8400;9")

	clear(&tl.written)
	_send_surface_input(&r, 0, {op = .Resize, id = 7, cols = 10, rows = 5, width_px = 600, height_px = 300, scale_pct = 200})
	testing.expect_value(t, s7.width_px, u32(600))
	testing.expect_value(t, s7.scale_pct, u16(200))
	want := "\x1b]8400;9;7;10;5;600;300;200\x1b\\"
	testing.expect(t, strings.contains(string(tl.written[:]), want), "leader triggers 8400;9")
}
