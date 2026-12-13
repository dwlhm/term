package feature_session_api

// Unified programmatic client API for term sessions.
// Single source of truth for both CLI commands and the Lua runtime.
// Pure, synchronous, and non-blocking under the hood using packages/ipc.

import "core:slice"
import "core:time"
import decimal "../../../packages/decimal"
import ipc "../../../packages/ipc"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import codec "../../../packages/ipc/codec"

DEFAULT_TIMEOUT :: 3 * time.Second

// api_parse_id reads a session id: a decimal u32, never 0 (no session has id 0).
api_parse_id :: proc(s: string) -> (id: u32, ok: bool) {
	id, ok = decimal.parse_u32(s)
	return id, ok && id > 0
}

// api_open connects an ipc.Client to the session core.
// If start is true, starts the core if none is running.
api_open :: proc(c: ^ipc.Client, start := false) -> ipc.Error {
	return rt.session_open(c, .Cli, start)
}

// api_ls retrieves all active session rows from the core.
// Clones the reply payload into allocator so decoded strings outlive c.
api_ls :: proc(c: ^ipc.Client, allocator := context.allocator, timeout := DEFAULT_TIMEOUT) -> (rows: []proto.Session_Row, err: ipc.Error) {
	a, call_err := ipc.client_call(c, proto.MSG_LIST, nil, {timeout = timeout})
	if call_err.kind != .None do return nil, call_err

	body := slice.clone(a.body, allocator)
	r := codec.wire_reader(body)
	count := int(codec.wr_u32(&r))
	out := make([]proto.Session_Row, count, allocator)
	for i in 0 ..< count {
		out[i] = proto.dec_row(&r)
	}
	return out, {}
}

// api_new requests the core to spawn a new session nobody attaches yet,
// confined when confine.confine (its contract and principal; the rest of
// confine is unused). Returns the new session ID.
api_new :: proc(c: ^ipc.Client, spec: ^proto.Spawn_Msg, confine := proto.Create_Request{}, timeout := 5 * time.Second) -> (id: u32, err: ipc.Error) {
	buf: [64 * 1024]u8
	w := codec.wire_writer(buf[:])
	proto.enc_spawn(&w, spec)
	if confine.confine do proto.enc_create_tail(&w, {confine = true, contract = confine.contract, principal = confine.principal})
	if !w.ok do return 0, {kind = .Failed, code = u8(proto.Fail_Code.Bad_Request), reason = "spawn message too large"}

	a, call_err := ipc.client_call(c, proto.MSG_CREATE, codec.wire_bytes_written(&w), {timeout = timeout})
	if call_err.kind != .None do return 0, call_err

	r := codec.wire_reader(a.body)
	id = codec.wr_u32(&r)
	return id, {}
}

// api_kill stops and destroys a session by ID.
api_kill :: proc(c: ^ipc.Client, id: u32, timeout := DEFAULT_TIMEOUT) -> ipc.Error {
	buf: [4]u8
	w := codec.wire_writer(buf[:])
	codec.ww_u32(&w, id)
	_, err := ipc.client_call(c, proto.MSG_KILL, codec.wire_bytes_written(&w), {timeout = timeout})
	return err
}

// api_signal delivers a POSIX signal to the session's foreground process.
api_signal :: proc(c: ^ipc.Client, id: u32, sig: i32, timeout := DEFAULT_TIMEOUT) -> ipc.Error {
	buf: [8]u8
	w := codec.wire_writer(buf[:])
	proto.enc_signal_req(&w, {id, sig})
	_, err := ipc.client_call(c, proto.MSG_SESSION_SIGNAL, codec.wire_bytes_written(&w), {timeout = timeout})
	return err
}

// api_resize updates the logical dimensions of a session.
api_resize :: proc(c: ^ipc.Client, id: u32, size: proto.Size_Msg, timeout := DEFAULT_TIMEOUT) -> ipc.Error {
	buf: [12]u8
	w := codec.wire_writer(buf[:])
	proto.enc_size_req(&w, {id, size})
	_, err := ipc.client_call(c, proto.MSG_SESSION_SIZE, codec.wire_bytes_written(&w), {timeout = timeout})
	return err
}

// api_read reads text or scrollback from the session.
api_read :: proc(c: ^ipc.Client, id: u32, history: u32, last: bool, allocator := context.allocator, timeout := 4 * time.Second) -> (text: string, err: ipc.Error) {
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	req := proto.Read_Request{id = id, history = history, last = last}
	proto.enc_read_req(&w, req)
	a, call_err := ipc.client_call(c, proto.MSG_READ, codec.wire_bytes_written(&w), {timeout = timeout})
	if call_err.kind != .None do return "", call_err
	return string(a.body), {}
}

// api_elements inspects parsed and inferred UI elements on the session screen.
api_elements :: proc(c: ^ipc.Client, id: u32, allocator := context.allocator, timeout := DEFAULT_TIMEOUT) -> (elems: []proto.Element_Report, err: ipc.Error) {
	buf: [4]u8
	w := codec.wire_writer(buf[:])
	codec.ww_u32(&w, id)
	a, call_err := ipc.client_call(c, proto.MSG_ELEMENTS, codec.wire_bytes_written(&w), {timeout = timeout})
	if call_err.kind != .None do return nil, call_err

	r := codec.wire_reader(a.body)
	count := int(codec.wr_u32(&r))
	out := make([]proto.Element_Report, count, allocator)
	for i in 0 ..< count {
		out[i] = proto.dec_element_report(&r)
	}
	return out, {}
}

// api_snapshot retrieves a full screen snapshot with cell-level attributes and history.
api_snapshot :: proc(c: ^ipc.Client, id: u32, history: u32, since: i64 = -1, allocator := context.allocator, timeout := DEFAULT_TIMEOUT) -> (snap: proto.Snapshot, err: ipc.Error) {
	buf: [16]u8
	w := codec.wire_writer(buf[:])
	proto.enc_snapshot_req(&w, {id = id, history = history, since = since})
	a, call_err := ipc.client_call(c, proto.MSG_SNAPSHOT, codec.wire_bytes_written(&w), {timeout = timeout})
	if call_err.kind != .None do return {}, call_err

	r := codec.wire_reader(a.body)
	snap = proto.dec_snapshot(&r, allocator)
	return snap, {}
}

// api_settle waits for session screen generation to settle past since with quiet_ms idle time.
api_settle :: proc(c: ^ipc.Client, id: u32, since: u64, quiet_ms, timeout_ms: u32, timeout := 10 * time.Second) -> (res: proto.Settle_Result, err: ipc.Error) {
	buf: [24]u8
	w := codec.wire_writer(buf[:])
	proto.enc_settle_req(&w, {id = id, since = since, quiet_ms = quiet_ms, timeout_ms = timeout_ms})
	a, call_err := ipc.client_call(c, proto.MSG_SETTLE, codec.wire_bytes_written(&w), {timeout = timeout})
	if call_err.kind != .None do return {}, call_err

	r := codec.wire_reader(a.body)
	res = proto.dec_settle_result(&r)
	return res, {}
}

// api_act_batch executes an atomic batch of input actions (keys, text,
// clicks) and returns the screen generation the input went in at. A batch
// that does not fit one request is refused here, never sent cut.
api_act_batch :: proc(c: ^ipc.Client, id: u32, items: []proto.Act_Batch_Item, timeout := DEFAULT_TIMEOUT) -> (gen: u64, err: ipc.Error) {
	buf := make([]u8, ipc.STREAM_MAX_PAYLOAD, context.temp_allocator)
	w := codec.wire_writer(buf)
	proto.enc_act_batch(&w, id, items)
	if !w.ok do return 0, {kind = .Failed, code = u8(proto.Fail_Code.Bad_Request), reason = "the input does not fit one request"}
	a, call_err := ipc.client_call(c, proto.MSG_ACT, codec.wire_bytes_written(&w), {timeout = timeout})
	if call_err.kind != .None do return 0, call_err

	r := codec.wire_reader(a.body) // the core's answer: u32 session, u64 input gen
	_ = codec.wr_u32(&r)
	gen = codec.wr_u64(&r)
	return gen, {}
}

// api_act_mouse sends a single mouse event (press, release, motion, wheel). Returns the screen gen.
api_act_mouse :: proc(c: ^ipc.Client, id: u32, m: proto.Act_Mouse, timeout := DEFAULT_TIMEOUT) -> (gen: u64, err: ipc.Error) {
	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_act_mouse(&w, id, m)
	a, call_err := ipc.client_call(c, proto.MSG_ACT, codec.wire_bytes_written(&w), {timeout = timeout})
	if call_err.kind != .None do return 0, call_err

	r := codec.wire_reader(a.body)
	_ = codec.wr_u32(&r)
	gen = codec.wr_u64(&r)
	return gen, {}
}

// api_lease acquires exclusive automation lease on a session.
api_lease :: proc(c: ^ipc.Client, id: u32, owner: string, timeout := DEFAULT_TIMEOUT) -> ipc.Error {
	buf: [128]u8
	w := codec.wire_writer(buf[:])
	proto.enc_lease_req(&w, {id, owner[:min(len(owner), proto.LEASE_OWNER_MAX)]})
	_, err := ipc.client_call(c, proto.MSG_LEASE, codec.wire_bytes_written(&w), {timeout = timeout})
	return err
}

// api_lease_mode switches whether human input passes through (handoff) on a leased session.
api_lease_mode :: proc(c: ^ipc.Client, id: u32, pass: bool, timeout := DEFAULT_TIMEOUT) -> ipc.Error {
	buf: [8]u8
	w := codec.wire_writer(buf[:])
	proto.enc_lease_flag(&w, {id, pass})
	_, err := ipc.client_call(c, proto.MSG_LEASE_MODE, codec.wire_bytes_written(&w), {timeout = timeout})
	return err
}

// api_lease_release releases an automation lease, optionally flushing held human input.
api_lease_release :: proc(c: ^ipc.Client, id: u32, flush: bool, timeout := DEFAULT_TIMEOUT) -> ipc.Error {
	buf: [8]u8
	w := codec.wire_writer(buf[:])
	proto.enc_lease_flag(&w, {id, flush})
	_, err := ipc.client_call(c, proto.MSG_LEASE_RELEASE, codec.wire_bytes_written(&w), {timeout = timeout})
	return err
}
