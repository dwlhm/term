package feature_session_core_tests

// A `term session` style link for tier tests: one ipc.Client (role Cli).
// Requests go out with client_start, so a test can have several in flight
// and read what comes back in order, as frames: an answer or progress (body
// without req), a FAIL (laid out as on the wire: u32 req · u8 code · str
// reason), a notice, or stream DATA/CLOSE on an attach channel.

import "core:sys/posix"
import "core:time"
import proto "../../../../packages/session_wire"
import rt "../../session_runtime"
import ss "../../../../packages/state_sync"
import wire "../../../../packages/state_sync/wire"
import ipc "../../../../packages/ipc"
import codec "../../../../packages/ipc/codec"

Cli :: struct {
	c:    ipc.Client,
	fail: [1024]u8, // the last FAIL frame's payload
}

Cli_Frame :: struct {
	kind:    u8,
	channel: u32,
	ticket:  ipc.Ticket, // the request it answers (0: a notice or stream)
	payload: []u8,       // valid until the next cli_* call
}

cli_conn :: proc(conn: ^Cli) -> bool {
	return rt.session_open(&conn.c, .Cli, false).kind == .None
}

cli_close :: proc(conn: ^Cli) { ipc.client_close(&conn.c) }

// cli_send starts one request; its answer comes as a frame.
cli_send :: proc(conn: ^Cli, kind: u8, body: ..[]u8) -> ipc.Ticket {
	buf: [64 * 1024]u8
	n := 0
	for b in body do n += copy(buf[n:], b)
	tk, _ := ipc.client_start(&conn.c, kind, buf[:n])
	return tk
}

// cli_stream sends one frame on an attach channel (CLOSE detaches).
cli_stream :: proc(conn: ^Cli, channel: u32, kind: u8, body: []u8 = nil) {
	_ = ipc.client_stream_send(&conn.c, channel, kind, body)
}

// cli_type sends bytes typed on an attach channel (a Raw_Input event).
cli_type :: proc(conn: ^Cli, channel: u32, bytes: string) {
	msg := make([dynamic]u8, context.temp_allocator)
	wire.encode_input(ss.Raw_Input{bytes = transmute([]u8)bytes}, 0, &msg)
	cli_stream(conn, channel, proto.MSG_V_EVENT, msg[:])
}

cli_ack :: proc(conn: ^Cli, channel: u32, n: int) { ipc.client_stream_ack(&conn.c, channel, n) }

// cli_frame waits up to ms for the next frame.
cli_frame :: proc(conn: ^Cli, ms: int) -> (f: Cli_Frame, ok: bool) {
	ev, err := ipc.client_poll(&conn.c, time.Duration(max(ms, 1)) * time.Millisecond)
	if err.kind != .None do return
	switch e in ev {
	case ipc.Late_Answer:
		if e.err.kind == .None do return {kind = e.answer.kind, ticket = e.ticket, payload = e.answer.body}, true
		w := codec.wire_writer(conn.fail[:])
		codec.ww_u32(&w, u32(e.ticket)); codec.ww_u8(&w, e.err.code); codec.ww_str(&w, e.err.reason[:min(len(e.err.reason), 900)])
		return {kind = proto.MSG_FAIL, ticket = e.ticket, payload = codec.wire_bytes_written(&w)}, true
	case ipc.Progress:    return {kind = e.kind, ticket = e.ticket, payload = e.body}, true
	case ipc.Notice:      return {kind = e.kind, payload = e.body}, true
	case ipc.Stream_Data: return {kind = ipc.STREAM_DATA, channel = e.channel, payload = e.bytes}, true
	case ipc.Stream_End:  return {kind = ipc.STREAM_CLOSE, channel = e.channel, payload = transmute([]u8)e.reason}, true
	case ipc.Stream_Fd:   posix.close(e.fd) // a CLI never opts in to fds
	}
	return
}

cli_answer :: proc(conn: ^Cli, want: u8, ms: int) -> (f: Cli_Frame, ok: bool) {
	for {
		f = cli_frame(conn, ms) or_return
		if f.kind == want || f.kind == proto.MSG_FAIL do return f, true
	}
}

// cli_fail_code reads a FAIL frame's code.
cli_fail_code :: proc(payload: []u8) -> proto.Fail_Code {
	r := codec.wire_reader(payload)
	_ = codec.wr_u32(&r)
	return proto.Fail_Code(codec.wr_u8(&r))
}

// cli_fail_reason reads a FAIL frame's reason text.
cli_fail_reason :: proc(payload: []u8) -> string {
	r := codec.wire_reader(payload)
	_ = codec.wr_u32(&r)
	_ = codec.wr_u8(&r)
	return codec.wr_str(&r)
}

// cli_list returns the SESSIONS payload reader (positioned after the count).
cli_list :: proc(conn: ^Cli) -> (r: codec.Wire_Reader, count: int, ok: bool) {
	cli_send(conn, proto.MSG_LIST)
	for {
		f, got := cli_frame(conn, 3000)
		if !got do return
		if f.kind != proto.MSG_SESSIONS do continue
		r = codec.wire_reader(f.payload)
		count = int(codec.wr_u32(&r))
		return r, count, r.ok
	}
}

cli_list_ids :: proc(out: []u32) -> []u32 {
	conn: Cli
	if !cli_conn(&conn) do return nil
	defer cli_close(&conn)
	r, count, ok := cli_list(&conn)
	n := 0
	for _ in 0..<count {
		if !ok || n == len(out) do break
		out[n] = proto.dec_row(&r).id
		n += 1
	}
	return out[:n]
}

cli_list_rows :: proc(out: []proto.Session_Row) -> []proto.Session_Row {
	conn: Cli
	if !cli_conn(&conn) do return nil
	defer cli_close(&conn)
	r, count, ok := cli_list(&conn)
	n := 0
	for _ in 0..<count {
		if !ok || n == len(out) do break
		out[n] = proto.dec_row(&r)
		n += 1
	}
	return out[:n]
}

// cli_wait_rows waits until a core lists a row: a fresh core has to adopt the
// holder's sessions first, so a single LIST right after it starts can be empty.
cli_wait_rows :: proc(out: []proto.Session_Row, ms := 3000) -> []proto.Session_Row {
	for _ in 0..<ms / 10 {
		if n := cli_list_rows(out); len(n) > 0 do return n
		time.sleep(10 * time.Millisecond)
	}
	return cli_list_rows(out)
}

// cli_kill: true = the core answered OK.
cli_kill :: proc(id: u32) -> bool {
	b: [4]u8
	w := codec.wire_writer(b[:])
	codec.ww_u32(&w, id)
	c: ipc.Client
	if rt.session_open(&c, .Cli, false).kind != .None do return false
	defer ipc.client_close(&c)
	_, err := ipc.client_call(&c, proto.MSG_KILL, b[:], {timeout = 3 * time.Second})
	return err.kind == .None
}

// CLI_SYNC_CAPS: a CLI attach that types (MSG_V_EVENT) and gets frames it never reads.
CLI_SYNC_CAPS :: ss.Caps{.State_Sync, .Semantic_Input}

cli_attach_channel :: proc(conn: ^Cli, id: u32, caps := CLI_SYNC_CAPS, observe := false) -> (u32, bool) {
	b: [64]u8
	w := codec.wire_writer(b[:])
	proto.enc_attach(&w, {id = id, size = {cols = 80, rows = 24}, observe = observe, caps = transmute(u64)caps, model = ss.model_pack(ss.MODEL_VERSION)})
	cli_send(conn, proto.MSG_ATTACH, codec.wire_bytes_written(&w))
	for {
		f, got := cli_frame(conn, 3000)
		if !got do return 0, false
		if f.kind != proto.MSG_ATTACHED do continue
		r := codec.wire_reader(f.payload)
		got_id, ch := codec.wr_u32(&r), codec.wr_u32(&r)
		return ch, got_id == id
	}
}
