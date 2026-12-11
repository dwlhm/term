package feature_session_core_tests

// Unit tests for live command block stitching in core (W3-4a):
// 1. Soft-wrap rows joined into a single logical line
// 2. Buffer cap exceeded -> partial flush event followed by complete event
// 3. Alt-screen program (nvim/htop) -> marker block with empty lines and alt = true
// 4. CSI 3 J (clear scrollback) -> Clear block event
// 5. Hostile OSC 133 C while child in foreground -> no second block opened

import "core:mem"
import "core:strings"
import "core:testing"
import core ".."
import proto "../../../../packages/session_wire"
import hl "../../../../packages/headless"
@(test)
test_block_soft_wrap_joined_logical_line :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(&r, 0, &blocks)
	clear(&blocks)

	// Command start: prompt B, echo, C
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;A\x07$ \x1b]133;B\x07printf\x1b]133;C\x07"))

	// 300 '0' characters wrap across 80-col rows into 1 logical line
	b := strings.builder_make(context.temp_allocator)
	for _ in 0..<300 do strings.write_byte(&b, '0')
	strings.write_string(&b, "\r\n\x1b]133;D;0\x07")
	core.core_session_output(r.c, r.s, transmute([]u8)strings.to_string(b))

	drain_blocks(&r, 0, &blocks)
	testing.expect_value(t, len(blocks), 1)
	if len(blocks) == 1 {
		testing.expect_value(t, blocks[0].kind, proto.Block_Kind.Complete)
		testing.expect_value(t, blocks[0].command, "printf")
		testing.expect_value(t, blocks[0].exit_code, i32(0))
		testing.expect_value(t, blocks[0].status, proto.Finish_Status.Ok)
		testing.expect_value(t, blocks[0].alt, false)
		testing.expect_value(t, len(blocks[0].lines), 1)
		if len(blocks[0].lines) == 1 {
			testing.expect_value(t, len(blocks[0].lines[0]), 300)
		}
	}
}

@(test)
test_block_cap_exceeded_partial :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(&r, 0, &blocks)
	clear(&blocks)

	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;A\x07$ \x1b]133;B\x07flood\x1b]133;C\x07"))

	// Feed 4100 lines (exceeds BLOCK_CAP_LINES = 4096)
	b := strings.builder_make(context.temp_allocator)
	for _ in 0..<4100 do strings.write_string(&b, "x\r\n")
	strings.write_string(&b, "\x1b]133;D;0\x07")
	core.core_session_output(r.c, r.s, transmute([]u8)strings.to_string(b))

	drain_blocks(&r, 0, &blocks)
	testing.expect_value(t, len(blocks), 2)
	if len(blocks) >= 2 {
		testing.expect_value(t, blocks[0].kind, proto.Block_Kind.Partial)
		testing.expect_value(t, blocks[0].block_id, blocks[1].block_id)
		testing.expect_value(t, len(blocks[0].lines), 4096)
		testing.expect_value(t, blocks[1].kind, proto.Block_Kind.Complete)
		testing.expect_value(t, len(blocks[1].lines), 4)
	}
}

@(test)
test_block_alt_screen_marker :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(&r, 0, &blocks)
	clear(&blocks)

	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;A\x07$ \x1b]133;B\x07nvim\x1b]133;C\x07"))
	// Enter alt-screen, write text, exit alt-screen, command finish
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b[?1049heditor content\x1b[?1049l\x1b]133;D;0\x07"))

	drain_blocks(&r, 0, &blocks)
	testing.expect_value(t, len(blocks), 1)
	if len(blocks) == 1 {
		testing.expect_value(t, blocks[0].kind, proto.Block_Kind.Complete)
		testing.expect_value(t, blocks[0].alt, true)
		testing.expect_value(t, len(blocks[0].lines), 0)
		testing.expect_value(t, blocks[0].command, "nvim")
	}
}

@(test)
test_block_csi_3_j_clear :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(&r, 0, &blocks)
	clear(&blocks)

	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b[3J"))

	drain_blocks(&r, 0, &blocks)
	testing.expect_value(t, len(blocks), 1)
	if len(blocks) == 1 {
		testing.expect_value(t, blocks[0].kind, proto.Block_Kind.Clear)
		testing.expect_value(t, blocks[0].session_id, r.s.id)
	}
}

@(test)
test_block_fake_133_during_child :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	r.s.sess.info.pid = 100
	core.core_session_proc_info(r.c, r.s, {pgid = 200, name = "worker"})
	testing.expect_value(t, r.s.sm.state, hl.Session_State.Running)
	init_block_id := r.s.block.id

	// Child tries hostile injection of 133 B and 133 C
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;B\x07fakecmd\x1b]133;C\x07"))

	// Block ID must NOT have changed
	testing.expect_value(t, r.s.block.id, init_block_id)
	testing.expect_value(t, r.s.block.source, proto.Block_Source.Pgrp)
}

@(test)
test_block_1_5mb_soft_wrapped_line_intact :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	blocks := feed_long_line(&r, 1_500_000, 'a')
	expect_line_intact(t, blocks[:], 1_500_000, 'a')
	expect_split_flags(t, blocks[:])
	testing.expect(t, len(blocks) > 1 && blocks[0].cont_tail, "the line was split")
}

@(test)
test_block_buffer_shrinks_after_large_command :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	testing.expect_value(t, cap(r.s.block.text), core.BLOCK_INIT_TEXT_CAP)
	testing.expect_value(t, cap(r.s.block.spans), core.BLOCK_INIT_SPANS_CAP)
	testing.expect_value(t, cap(r.s.block.curr_line), core.BLOCK_INIT_LINE_CAP)

	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;A\x07$ \x1b]133;B\x07bigcmd\x1b]133;C\x07"))

	// Feed 1000 lines (more than BLOCK_INIT_SPANS_CAP = 512)
	b := strings.builder_make(context.temp_allocator)
	for _ in 0..<1000 do strings.write_string(&b, "test-output-line\r\n")
	core.core_session_output(r.c, r.s, transmute([]u8)strings.to_string(b))

	// While accumulating, spans capacity grew beyond baseline
	testing.expect(t, cap(r.s.block.spans) > core.BLOCK_INIT_SPANS_CAP, "spans cap grew")

	// Finish command
	core.core_session_output(r.c, r.s, transmute([]u8)string("\x1b]133;D;0\x07"))

	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(&r, 0, &blocks)
	testing.expect_value(t, len(blocks), 1)

	// After block completes, buffers must have shrunk back to initial baseline
	testing.expect_value(t, cap(r.s.block.text), core.BLOCK_INIT_TEXT_CAP)
	testing.expect_value(t, cap(r.s.block.spans), core.BLOCK_INIT_SPANS_CAP)
	testing.expect_value(t, cap(r.s.block.curr_line), core.BLOCK_INIT_LINE_CAP)
}

@(test)
test_block_no_leak_on_repeated_partials :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0 && rig_block_sub(&r, 0, r.s.id, true), "rig")
	defer rig_destroy(&r)

	core.core_block_start(r.c, r.s, .Osc133)
	for _ in 0..<core.BLOCK_CAP_LINES {
		append(&r.s.block.curr_line, 'x')
		core.core_block_commit_line(r.c, r.s)
	}

	track, temp_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	mem.tracking_allocator_init(&temp_track, context.temp_allocator)
	defer mem.tracking_allocator_destroy(&track)
	defer mem.tracking_allocator_destroy(&temp_track)
	saved_alloc := r.s.block.allocator
	r.s.block.allocator = mem.tracking_allocator(&track)
	defer { r.s.block.allocator = saved_alloc }
	{
		context.allocator = mem.tracking_allocator(&track)
		context.temp_allocator = mem.tracking_allocator(&temp_track)
		for _ in 0..<49 {
			for _ in 0..<core.BLOCK_CAP_LINES {
				append(&r.s.block.curr_line, 'x')
				core.core_block_commit_line(r.c, r.s)
			}
		}
	}
	testing.expect_value(t, len(temp_track.allocation_map), 0)
	testing.expect_value(t, temp_track.total_allocation_count, temp_track.total_free_count)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.total_allocation_count, track.total_free_count)
}
