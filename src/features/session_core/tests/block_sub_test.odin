package feature_session_core_tests

// Tests for block subscription and gap semantics (Kartu R24):
// 1. Non-subscribers receive no MSG_BLOCK notices.
// 2. Subscribing to a non-existent session returns Not_Found.
// 3. Dropping a viewer cleans up its subscription in all sessions.
// 4. Slow client (full ctl ring) triggers Gap notice with last missing block_id, then next complete block intact.

import "core:testing"
import core ".."
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"

@(test)
test_block_non_subscribers_receive_no_blocks :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	// Peer 0 is attached but NOT subscribed
	start := "\x1b]133;A\x07$ \x1b]133;B\x07echo hi\x1b]133;C\x07hi\r\n\x1b]133;D;0\x07"
	core.core_session_output(r.c, r.s, transmute([]u8)start)

	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(&r, 0, &blocks)
	testing.expect_value(t, len(blocks), 0)
}

@(test)
test_block_sub_not_found_on_missing_session :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	ok := rig_block_sub(&r, 0, 9999, true)
	testing.expect(t, !ok, "subscribing to non-existent session must fail")
}

@(test)
test_block_sub_cleaned_on_viewer_drop :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	ok := rig_block_sub(&r, 0, r.s.id, true)
	testing.expect(t, ok, "subscribe succeeds")
	testing.expect(t, r.s.block_sub_mask != {}, "subscription bit set")

	ipc.client_close(&r.peers[0])
	r.n = 0
	rig_pump(&r)
	testing.expect_value(t, r.s.block_sub_mask, bit_set[0..<core.CORE_MAX_VIEWERS; u16]{})
}

@(test)
test_block_slow_subscriber_receives_gap_not_drop :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	ok := rig_block_sub(&r, 0, r.s.id, true)
	testing.expect(t, ok, "subscribe succeeds")

	// Artificially simulate gap on subscriber 0
	r.s.block_gap_mask += {0}
	r.s.block_gap_id[0] = 5

	start := "\x1b]133;A\x07$ \x1b]133;B\x07echo after_gap\x1b]133;C\x07after_gap\r\n\x1b]133;D;0\x07"
	core.core_session_output(r.c, r.s, transmute([]u8)start)

	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(&r, 0, &blocks)
	testing.expect_value(t, len(blocks), 2)
	if len(blocks) == 2 {
		testing.expect_value(t, blocks[0].kind, proto.Block_Kind.Gap)
		testing.expect_value(t, blocks[0].block_id, u32(5))
		testing.expect_value(t, blocks[1].kind, proto.Block_Kind.Complete)
		testing.expect_value(t, blocks[1].command, "echo after_gap")
	}
}
