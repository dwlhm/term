package session_wire_tests

import "core:testing"
import proto "../"
import codec "../../ipc/codec"

@(test)
test_msg_spawn_roundtrip :: proc(t: ^testing.T) {
	m: proto.Spawn_Msg
	m.argv[0], m.argv[1], m.argc = "/bin/zsh", "-l", 2
	m.env[0], m.envc = "TERM=xterm-256color", 1
	m.cwd, m.cols, m.rows, m.xpixel, m.ypixel = "/tmp", 80, 24, 800, 480
	buf: [1024]u8
	w := codec.wire_writer(buf[:])
	proto.enc_spawn(&w, &m)
	testing.expect(t, w.ok)
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got: proto.Spawn_Msg
	proto.dec_spawn(&r, &got)
	testing.expect(t, codec.wr_done(&r))
	testing.expect(t, got.argc == 2 && got.argv[1] == "-l" && got.env[0] == "TERM=xterm-256color")
	testing.expect(t, got.cwd == "/tmp" && got.size == m.size)
}

@(test)
test_msg_decoders_reject_truncated_and_hostile :: proc(t: ^testing.T) {
	buf: [256]u8
	w := codec.wire_writer(buf[:])
	proto.enc_row(&w, {id = 3, state = .Running, source = .Pgrp, process = "vim", cwd = "/x", title = "t", status = "s"})
	full := codec.wire_bytes_written(&w)
	for cut in 0..<len(full) {
		r := codec.wire_reader(full[:cut])
		_ = proto.dec_row(&r)
		testing.expect(t, !codec.wr_done(&r), "a truncated row never decodes")
	}
	// A string length far past the payload must not be trusted.
	hostile := [8]u8{0xff, 0xff, 0xff, 0x7f, 'a', 'b', 'c', 'd'}
	r := codec.wire_reader(hostile[:])
	testing.expect(t, codec.wr_str(&r) == "" && !r.ok)
	// argc outside the bounds is rejected before any string is read.
	ww := codec.wire_writer(buf[:])
	codec.ww_u32(&ww, proto.STREAM_MAX_ARGV + 1)
	rr := codec.wire_reader(codec.wire_bytes_written(&ww))
	sp: proto.Spawn_Msg
	proto.dec_spawn(&rr, &sp)
	testing.expect(t, !rr.ok)
}

@(test)
test_msg_hello_roundtrip :: proc(t: ^testing.T) {
	buf: [128]u8
	encode :: proc(buf: []u8, m: proto.Hello_Msg) -> []u8 {
		w := codec.wire_writer(buf)
		proto.enc_hello(&w, m)
		return codec.wire_bytes_written(&w)
	}
	r := codec.wire_reader(encode(buf[:], {version = proto.STREAM_PROTO_VERSION, role = .Viewer, build = "b1"}))
	m := proto.dec_hello(&r)
	testing.expect(t, codec.wr_done(&r) && m.role == .Viewer && m.build == "b1")
	bad := encode(buf[:], {version = proto.STREAM_PROTO_VERSION, role = .Viewer})
	bad[4] = 0 // no such role
	r = codec.wire_reader(bad)
	_ = proto.dec_hello(&r)
	testing.expect(t, !r.ok)
}

@(test)
test_msg_held_roundtrip :: proc(t: ^testing.T) {
	orig := proto.Held_Session{
		id           = 42,
		pid          = 12345,
		started_unix = 1700000000,
		size         = {cols = 80, rows = 24, xpixel = 640, ypixel = 480},
		exited       = true,
		exit         = {code = 0, signal = 0, signaled = false},
	}
	buf: [256]u8
	w := codec.wire_writer(buf[:])
	proto.enc_held(&w, orig)
	testing.expect(t, w.ok, "enc_held ok")
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got := proto.dec_held(&r)
	testing.expect(t, codec.wr_done(&r), "dec_held wr_done")
	testing.expect(t, got.id == orig.id, "id matches")
	testing.expect(t, got.pid == orig.pid, "pid matches")
	testing.expect(t, got.started_unix == orig.started_unix, "started_unix matches")
	testing.expect(t, got.size == orig.size, "size matches")
	testing.expect(t, got.exited == orig.exited, "exited matches")
	testing.expect(t, got.exit == orig.exit, "exit matches")
}

@(test)
test_msg_observe_roundtrip :: proc(t: ^testing.T) {
	orig := proto.Observe_Result{
		row = {
			id              = 7,
			state           = .Running,
			source          = .Osc133,
			suspect         = true,
			active          = true,
			attached        = false,
			pid             = 9876,
			elapsed_s       = 42,
			exit_code       = 0,
			quiet_s         = 7,
			cmd_seq         = 5,
			last_cmd_exit   = 0,
			has_cmd_exit    = true,
			finish_seq      = 2,
			finish_status   = .Ok,
			has_finish_code = true,
			finish_code     = 0,
			name            = "test-session",
			process         = "zsh",
			cwd             = "/home/dev",
			title           = "Terminal",
			status          = "working",
		},
		cols          = 120,
		rows          = 30,
		is_alt        = true,
		prompt_state  = .Executing,
		has_cmd_exit  = true,
		cmd_exit_code = 0,
		cmd_seq       = 17,
		text          = "Hello terminal world\nSecond line",
	}
	buf: [1024]u8
	w := codec.wire_writer(buf[:])
	proto.enc_observe_result(&w, orig)
	testing.expect(t, w.ok, "enc_observe_result ok")
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got := proto.dec_observe_result(&r)
	testing.expect(t, codec.wr_done(&r), "dec_observe_result wr_done")
	testing.expect(t, got.row.id == orig.row.id, "id matches")
	testing.expect(t, got.row.state == orig.row.state && got.row.source == orig.row.source && got.row.suspect == orig.row.suspect, "state/source/suspect match")
	testing.expect(t, got.row.finish_seq == 2 && got.row.finish_status == .Ok && got.row.has_finish_code && got.row.finish_code == 0, "finish fields match")
	testing.expect(t, got.row.name == orig.row.name && got.row.quiet_s == 7, "name and quiet_s match")
	testing.expect(t, got.row.cmd_seq == orig.row.cmd_seq, "row cmd_seq matches")
	testing.expect(t, got.row.process == orig.row.process, "process matches")
	testing.expect(t, got.cols == orig.cols && got.rows == orig.rows, "dimensions match")
	testing.expect(t, got.is_alt == orig.is_alt, "is_alt matches")
	testing.expect(t, got.prompt_state == orig.prompt_state, "prompt_state matches")
	testing.expect(t, got.has_cmd_exit == orig.has_cmd_exit && got.cmd_exit_code == orig.cmd_exit_code, "cmd_exit matches")
	testing.expect(t, got.cmd_seq == orig.cmd_seq, "cmd_seq matches")
	testing.expect(t, got.text == orig.text, "text matches")
}

@(test)
test_msg_watch_roundtrip :: proc(t: ^testing.T) {
	req := proto.Watch_Request{
		id             = 42,
		events         = {.Prompt, .Exit},
		timeout_ms     = 5000,
		has_since      = true,
		since          = 7,
	}
	buf: [64]u8
	w := codec.wire_writer(buf[:])
	proto.enc_watch_req(&w, req)
	testing.expect(t, w.ok, "enc_watch_req ok")
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got_req := proto.dec_watch_req(&r)
	testing.expect(t, codec.wr_done(&r), "dec_watch_req wr_done")
	testing.expect(t, got_req.id == req.id, "req id matches")
	testing.expect(t, got_req.events == req.events, "req events match")
	testing.expect(t, got_req.timeout_ms == req.timeout_ms, "req timeout_ms matches")
	testing.expect(t, got_req.has_since && got_req.since == req.since, "req since matches")

	res := proto.Watch_Result{
		id           = 42,
		event        = .Prompt,
		exit_code    = 0,
		prompt_state = .Prompt,
		cmd_seq      = 8,
	}
	w2 := codec.wire_writer(buf[:])
	proto.enc_watch_result(&w2, res)
	testing.expect(t, w2.ok, "enc_watch_result ok")
	r2 := codec.wire_reader(codec.wire_bytes_written(&w2))
	got_res := proto.dec_watch_result(&r2)
	testing.expect(t, codec.wr_done(&r2), "dec_watch_result wr_done")
	testing.expect(t, got_res.id == res.id, "res id matches")
	testing.expect(t, got_res.event == res.event, "res event matches")
	testing.expect(t, got_res.exit_code == res.exit_code, "res exit_code matches")
	testing.expect(t, got_res.prompt_state == res.prompt_state, "res prompt_state matches")
	testing.expect(t, got_res.cmd_seq == res.cmd_seq, "res cmd_seq matches")
}

@(test)
test_msg_finish_event_roundtrip_and_validation :: proc(t: ^testing.T) {
	buf: [64]u8
	w := codec.wire_writer(buf[:])
	orig := proto.Finish_Event{id = 9, seq = 3, has_code = true, exit_code = 42, status = .Ok}
	proto.enc_finish_event(&w, orig)
	testing.expect(t, w.ok)
	r := codec.wire_reader(codec.wire_bytes_written(&w))
	got := proto.dec_finish_event(&r)
	testing.expect(t, codec.wr_done(&r) && got == orig)

	// Finish_Status.None is invalid on a wire Finish_Event.
	w2 := codec.wire_writer(buf[:])
	proto.enc_finish_event(&w2, {id = 9, seq = 4, status = .None})
	r2 := codec.wire_reader(codec.wire_bytes_written(&w2))
	_ = proto.dec_finish_event(&r2)
	testing.expect(t, !r2.ok, "rejects Finish_Status.None on MSG_FINISH")

	// ROW_CLOCK_OFF / ROW_CLOCK_END match the exact byte positions of elapsed_s and quiet_s.
	r1, r2_buf: [256]u8
	w_a, w_b := codec.wire_writer(r1[:]), codec.wire_writer(r2_buf[:])
	base := proto.Session_Row{id = 1, state = .Prompt, source = .Osc133, pid = 55, elapsed_s = 1, quiet_s = 2}
	diff := base
	diff.elapsed_s, diff.quiet_s = 999, 888
	proto.enc_row(&w_a, base)
	proto.enc_row(&w_b, diff)
	ba, bb := codec.wire_bytes_written(&w_a), codec.wire_bytes_written(&w_b)
	testing.expect(t, string(ba[:proto.ROW_CLOCK_OFF]) == string(bb[:proto.ROW_CLOCK_OFF]))
	testing.expect(t, string(ba[proto.ROW_CLOCK_END:]) == string(bb[proto.ROW_CLOCK_END:]))
	testing.expect(t, string(ba[proto.ROW_CLOCK_OFF:proto.ROW_CLOCK_END]) != string(bb[proto.ROW_CLOCK_OFF:proto.ROW_CLOCK_END]))
}
