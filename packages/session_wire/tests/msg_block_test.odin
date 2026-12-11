package session_wire_tests

import "core:testing"
import proto "../"
import codec "../../ipc/codec"

@(test)
test_block_complete_roundtrip :: proc(t: ^testing.T) {
	orig := proto.Block_Event{
		session_id    = 42,
		block_id      = 7,
		kind          = .Complete,
		source        = .Osc133,
		command       = "seq 1 5",
		has_exit_code = true,
		exit_code     = 0,
		status        = .Ok,
		cwd           = "/tmp/demo",
		started_ns    = 100_000_000,
		ended_ns      = 200_000_000,
		alt           = false,
		cont_head     = true,
		lines         = {"1", "2", "3", "4", "5"},
	}
	buf: [1024]u8
	w := codec.wire_writer(buf[:])
	proto.enc_block_event(&w, orig)
	testing.expect(t, w.ok, "wire write ok")

	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got := proto.dec_block_event(&r)
	testing.expect(t, codec.wr_done(&r), "wire reader done")
	testing.expect_value(t, got.session_id, orig.session_id)
	testing.expect_value(t, got.block_id, orig.block_id)
	testing.expect_value(t, got.kind, orig.kind)
	testing.expect_value(t, got.source, orig.source)
	testing.expect_value(t, got.command, orig.command)
	testing.expect_value(t, got.has_exit_code, orig.has_exit_code)
	testing.expect_value(t, got.exit_code, orig.exit_code)
	testing.expect_value(t, got.status, orig.status)
	testing.expect_value(t, got.cwd, orig.cwd)
	testing.expect_value(t, got.started_ns, orig.started_ns)
	testing.expect_value(t, got.ended_ns, orig.ended_ns)
	testing.expect_value(t, got.alt, orig.alt)
	testing.expect_value(t, got.cont_head, orig.cont_head)
	testing.expect_value(t, got.cont_tail, orig.cont_tail)
	testing.expect_value(t, len(got.lines), len(orig.lines))
	for i in 0..<len(orig.lines) {
		testing.expect_value(t, got.lines[i], orig.lines[i])
	}
}

@(test)
test_block_partial_and_clear_and_gap_roundtrip :: proc(t: ^testing.T) {
	part := proto.Block_Event{
		session_id = 1,
		block_id   = 12,
		kind       = .Partial,
		source     = .Pgrp,
		command    = "cat bigfile",
		cont_tail  = true,
		lines      = {"chunk1", "chunk2"},
	}
	buf: [512]u8
	w := codec.wire_writer(buf[:])
	proto.enc_block_event(&w, part)
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got_part := proto.dec_block_event(&r)
	testing.expect(t, codec.wr_done(&r))
	testing.expect_value(t, got_part.kind, proto.Block_Kind.Partial)
	testing.expect_value(t, got_part.cont_tail, true)
	testing.expect_value(t, got_part.cont_head, false)
	testing.expect_value(t, len(got_part.lines), 2)

	clr := proto.Block_Event{
		session_id = 1,
		kind       = .Clear,
	}
	w_clr := codec.wire_writer(buf[:])
	proto.enc_block_event(&w_clr, clr)
	r_clr := codec.wire_reader(codec.wire_bytes_written(&w_clr))
	got_clr := proto.dec_block_event(&r_clr)
	testing.expect(t, codec.wr_done(&r_clr))
	testing.expect_value(t, got_clr.kind, proto.Block_Kind.Clear)
	testing.expect_value(t, len(got_clr.lines), 0)

	gap := proto.Block_Event{
		session_id = 1,
		block_id   = 99,
		kind       = .Gap,
	}
	w_gap := codec.wire_writer(buf[:])
	proto.enc_block_event(&w_gap, gap)
	r_gap := codec.wire_reader(codec.wire_bytes_written(&w_gap))
	got_gap := proto.dec_block_event(&r_gap)
	testing.expect(t, codec.wr_done(&r_gap))
	testing.expect_value(t, got_gap.kind, proto.Block_Kind.Gap)
	testing.expect_value(t, got_gap.block_id, 99)
	testing.expect_value(t, len(got_gap.lines), 0)
}

@(test)
test_block_sub_roundtrip :: proc(t: ^testing.T) {
	req := proto.Block_Sub_Request{
		id     = 42,
		enable = true,
	}
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_block_sub_req(&w, req)
	testing.expect(t, w.ok)

	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got := proto.dec_block_sub_req(&r)
	testing.expect(t, codec.wr_done(&r))
	testing.expect_value(t, got.id, 42)
	testing.expect_value(t, got.enable, true)
}

@(test)
test_block_reject_truncated :: proc(t: ^testing.T) {
	ev := proto.Block_Event{
		session_id = 99,
		block_id   = 1,
		kind       = .Complete,
		command    = "echo test",
		lines      = {"line1"},
	}
	buf: [512]u8
	w := codec.wire_writer(buf[:])
	proto.enc_block_event(&w, ev)
	bytes := codec.wire_bytes_written(&w)
	for cut in 1..<len(bytes) {
		r := codec.wire_reader(bytes[:cut])
		_ = proto.dec_block_event(&r)
		testing.expect(t, !codec.wr_done(&r), "truncated wire reader must not be done")
	}
}
