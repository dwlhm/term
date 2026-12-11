package feature_session_core_tests

// A logical line longer than the block budget is split across partial events: the
// joined lines equal the output at BLOCK_CAP_BYTES and one byte past it (W3-4a R19),
// and a worst-case partial still fits the answer buffer.

import "core:strings"
import "core:testing"
import "core:time"
import core ".."
import hl "../../../../packages/headless"
import proto "../../../../packages/session_wire"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"

// drain_blocks reads what the core queued for peer_idx until DRAIN_IDLE_ROUNDS
// rounds in a row bring nothing: a frame of 768 KiB arrives in several reads.
drain_blocks :: proc(r: ^Rig, peer_idx: int, out: ^[dynamic]proto.Block_Event) {
	idle := 0
	for idle < DRAIN_IDLE_ROUNDS {
		rig_pump(r)
		ev, err := ipc.client_poll(&r.peers[peer_idx], 20 * time.Millisecond, r.ready[0])
		if err.kind != .None || ev == nil {
			idle += 1
			continue
		}
		idle = 0
		if d, is_data := ev.(ipc.Stream_Data); is_data {
			ipc.client_stream_ack(&r.peers[peer_idx], d.channel, len(d.bytes))
		}
		if notice, ok := ev.(ipc.Notice); ok && notice.kind == proto.MSG_BLOCK {
			rd := codec.wire_reader(notice.body)
			be := proto.dec_block_event(&rd, context.temp_allocator)
			if codec.wr_done(&rd) do append(out, owned_event(be))
		}
	}
}

DRAIN_IDLE_ROUNDS :: 10

// owned_event copies the strings: a decoded event views the transport's read buffer, which the next frame reuses.
owned_event :: proc(ev: proto.Block_Event) -> proto.Block_Event {
	e := ev
	e.command = strings.clone(ev.command, context.temp_allocator)
	e.lines = make([]string, len(ev.lines), context.temp_allocator)
	for line, i in ev.lines do e.lines[i] = strings.clone(line, context.temp_allocator)
	return e
}

// FEED_CHUNK is read between feeds like a client would: the raw viewer's DATA must not pile up.
FEED_CHUNK :: 16 * 1024

// feed_command runs one command: cmd is its text and body its output. It returns
// the block events the core produced.
feed_command :: proc(r: ^Rig, cmd, body: string) -> [dynamic]proto.Block_Event {
	rig_block_sub(r, 0, r.s.id, true)
	blocks := make([dynamic]proto.Block_Event, context.temp_allocator)
	drain_blocks(r, 0, &blocks)
	clear(&blocks)
	start := strings.concatenate({"\x1b]133;A\x07$ \x1b]133;B\x07", cmd, "\x1b]133;C\x07"}, context.temp_allocator)
	core.core_session_output(r.c, r.s, transmute([]u8)start)
	out := strings.concatenate({body, "\r\n\x1b]133;D;0\x07"}, context.temp_allocator)
	for off := 0; off < len(out); off += FEED_CHUNK {
		core.core_session_output(r.c, r.s, transmute([]u8)out[off:min(off + FEED_CHUNK, len(out))])
		drain_blocks(r, 0, &blocks)
	}
	return blocks
}

// feed_long_line runs a command whose output is one soft-wrapped line of n bytes of ch.
feed_long_line :: proc(r: ^Rig, n: int, ch: byte) -> [dynamic]proto.Block_Event {
	return feed_command(r, "yes", strings.repeat(string([]u8{ch}), n, context.temp_allocator))
}

expect_line_intact :: proc(t: ^testing.T, blocks: []proto.Block_Event, n: int, ch: byte) {
	b := strings.builder_make(context.temp_allocator)
	for ev in blocks {
		for line in ev.lines do strings.write_string(&b, line)
	}
	got := strings.to_string(b)
	testing.expect_value(t, len(got), n)
	testing.expect(t, got == strings.repeat(string([]u8{ch}), n, context.temp_allocator), "joined lines equal the output")
}

// expect_split_flags: each event's cont_head is the previous event's cont_tail, and the
// last event closes its line.
expect_split_flags :: proc(t: ^testing.T, blocks: []proto.Block_Event) {
	for ev, i in blocks {
		testing.expect_value(t, ev.cont_head, i > 0 && blocks[i - 1].cont_tail)
	}
	if len(blocks) > 0 do testing.expect(t, !blocks[len(blocks) - 1].cont_tail, "the last event closes its line")
}

@(test)
test_block_line_exactly_cap_intact :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	blocks := feed_long_line(&r, hl.BLOCK_CAP_BYTES, 'b')
	testing.expect_value(t, len(blocks), 2)
	expect_line_intact(t, blocks[:], hl.BLOCK_CAP_BYTES, 'b')
	expect_split_flags(t, blocks[:])
}

@(test)
test_block_line_cap_plus_one_intact :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	blocks := feed_long_line(&r, hl.BLOCK_CAP_BYTES + 1, 'c')
	testing.expect_value(t, len(blocks), 2)
	if len(blocks) == 2 {
		testing.expect_value(t, blocks[0].kind, proto.Block_Kind.Partial)
		testing.expect_value(t, blocks[1].kind, proto.Block_Kind.Complete)
		testing.expect_value(t, blocks[0].cont_tail, true)
	}
	expect_line_intact(t, blocks[:], hl.BLOCK_CAP_BYTES + 1, 'c')
	expect_split_flags(t, blocks[:])
}

@(test)
test_block_worst_partial_fits_answer :: proc(t: ^testing.T) {
	r: Rig
	testing.expect(t, rig_make(&r) && rig_attach(&r) == 0, "rig")
	defer rig_destroy(&r)

	// With BLOCK_CAP_BYTES = 64 KiB, 4096 lines of 15 bytes triggers the line cap with text near 64 KiB.
	// A 1024-byte command adds the largest header the partial carries.
	cmd := strings.repeat("x", 1024, context.temp_allocator)
	row := strings.concatenate({strings.repeat("y", 15, context.temp_allocator), "\r\n"}, context.temp_allocator)
	body := strings.repeat(row, hl.BLOCK_CAP_LINES, context.temp_allocator)
	blocks := feed_command(&r, cmd, body[:len(body) - 2])
	testing.expect_value(t, len(blocks), 2)
	if len(blocks) == 2 {
		testing.expect_value(t, blocks[0].kind, proto.Block_Kind.Partial)
		testing.expect_value(t, len(blocks[0].lines), hl.BLOCK_CAP_LINES)
		testing.expect_value(t, len(blocks[0].command), 1024)
	}
	expect_split_flags(t, blocks[:])
}
