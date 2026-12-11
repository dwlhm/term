package session_wire_tests

import "core:testing"
import proto ".."
import codec "../../ipc/codec"

@(test)
test_history_meta_roundtrip :: proc(t: ^testing.T) {
	meta := proto.History_Meta{
		id            = 42,
		source        = .Osc133,
		command       = "echo hello",
		has_exit_code = true,
		exit_code     = 0,
		status        = .Ok,
		cwd           = "/home/test",
		started_ns    = 1000,
		ended_ns      = 2000,
		lines         = 10,
		gap           = false,
		alt           = false,
		truncated     = false,
	}
	buf: [512]u8
	w := codec.wire_writer(buf[:])
	proto.enc_history_meta(&w, meta)
	testing.expect(t, w.ok, "enc_history_meta ok")

	r := codec.wire_reader(codec.wire_bytes_written(&w))
	dec := proto.dec_history_meta(&r)
	testing.expect(t, r.ok, "dec_history_meta ok")
	testing.expect_value(t, dec.id, meta.id)
	testing.expect_value(t, dec.source, meta.source)
	testing.expect_value(t, dec.command, meta.command)
	testing.expect_value(t, dec.has_exit_code, meta.has_exit_code)
	testing.expect_value(t, dec.exit_code, meta.exit_code)
	testing.expect_value(t, dec.status, meta.status)
	testing.expect_value(t, dec.cwd, meta.cwd)
	testing.expect_value(t, dec.started_ns, meta.started_ns)
	testing.expect_value(t, dec.ended_ns, meta.ended_ns)
	testing.expect_value(t, dec.lines, meta.lines)
}

@(test)
test_history_list_roundtrip :: proc(t: ^testing.T) {
	req := proto.History_List_Req{session = 7}
	buf: [64]u8
	w := codec.wire_writer(buf[:])
	proto.enc_history_list_req(&w, req)
	testing.expect(t, w.ok, "enc_history_list_req ok")
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	dec_req := proto.dec_history_list_req(&r)
	testing.expect(t, r.ok, "dec_history_list_req ok")
	testing.expect_value(t, dec_req.session, req.session)

	items := [2]proto.History_Meta{
		{id = 1, command = "cmd 1", lines = 5},
		{id = 2, command = "cmd 2", lines = 10},
	}
	res := proto.History_List_Result{items = items[:]}
	res_buf: [512]u8
	rw := codec.wire_writer(res_buf[:])
	proto.enc_history_list_result(&rw, res)
	testing.expect(t, rw.ok, "enc_history_list_result ok")
	rr := codec.wire_reader(codec.wire_bytes_written(&rw))
	dec_res := proto.dec_history_list_result(&rr)
	testing.expect(t, rr.ok, "dec_history_list_result ok")
	testing.expect_value(t, len(dec_res.items), 2)
	testing.expect_value(t, dec_res.items[0].id, u32(1))
	testing.expect_value(t, dec_res.items[1].command, "cmd 2")
}

@(private = "file")
_verify_block_res_roundtrip :: proc(t: ^testing.T) {
	lines := [3]string{"line 1", "line 2", "line 3"}
	block_res := proto.History_Block_Result{
		meta        = {id = 10, command = "test"},
		total_lines = 100,
		from_line   = 20,
		lines       = lines[:],
	}
	res_buf: [512]u8
	rw := codec.wire_writer(res_buf[:])
	proto.enc_history_block_result(&rw, block_res)
	testing.expect(t, rw.ok, "enc_history_block_result ok")
	rr := codec.wire_reader(codec.wire_bytes_written(&rw))
	dec_res := proto.dec_history_block_result(&rr)
	testing.expect(t, rr.ok, "dec_history_block_result ok")
	testing.expect_value(t, dec_res.meta.id, u32(10))
	testing.expect_value(t, dec_res.total_lines, u32(100))
	testing.expect_value(t, dec_res.from_line, u32(20))
	testing.expect_value(t, len(dec_res.lines), 3)
	testing.expect_value(t, dec_res.lines[0], "line 1")
}

@(test)
test_history_read_roundtrip :: proc(t: ^testing.T) {
	req := proto.History_Read_Req{
		session   = 1,
		sel       = .Nth,
		arg       = 3,
		from_line = 10,
		max_lines = 50,
	}
	buf: [64]u8
	w := codec.wire_writer(buf[:])
	proto.enc_history_read_req(&w, req)
	testing.expect(t, w.ok, "enc_history_read_req ok")
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	dec_req := proto.dec_history_read_req(&r)
	testing.expect(t, r.ok, "dec_history_read_req ok")
	testing.expect_value(t, dec_req.session, req.session)
	testing.expect_value(t, dec_req.sel, req.sel)
	testing.expect_value(t, dec_req.arg, req.arg)
	testing.expect_value(t, dec_req.from_line, req.from_line)
	testing.expect_value(t, dec_req.max_lines, req.max_lines)

	_verify_block_res_roundtrip(t)
}
