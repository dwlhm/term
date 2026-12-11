package feature_program

// The loop's side of adapters (ops_adapter.odin): their control sockets are
// polled with everything else; an OPEN goes to the adapter's stream, a frame
// that breaks the channel's contract stops the adapter, and the stream ends
// with how the process ended.

import "core:fmt"
import "core:sys/posix"
import "core:time"
import proto "../../../packages/session_wire"
import ipc "../../../packages/ipc"
import lua "../../platform/lua"
import codec "../../../packages/ipc/codec"

// adapters_pollfds adds the adapters' control sockets to fds from n on.
adapters_pollfds :: proc(pg: ^Program, fds: []posix.pollfd, n: int) -> int {
	n := n
	for op in pg.ops {
		if op.kind != .Adapter || n == len(fds) do continue
		fds[n] = {fd = op.adapter.conn.fd, events = {.IN}}
		if ipc.stream_wants_write(&op.adapter.conn) do fds[n].events += {.OUT}
		n += 1
	}
	return n
}

// adapters_pump reads and writes every adapter's control socket.
adapters_pump :: proc(pg: ^Program) {
	for i := len(pg.ops) - 1; i >= 0; i -= 1 {
		if pg.ops[i].kind != .Adapter do continue
		a := pg.ops[i].adapter
		_ = ipc.stream_flush(&a.conn)
		_ = ipc.stream_fill(&a.conn)
		broke := ""
		for f in ipc.stream_next(&a.conn) {
			broke = _frame(pg, i, f)
			if broke != "" do break
		}
		if broke == "" && a.conn.err == .Bad_Frame do broke = "a malformed frame"
		if broke == "" && a.conn.err == .Overflow do broke = "it stopped reading its control channel"
		if broke != "" || a.conn.err != .None do _gone(pg, i, broke)
	}
}

// adapter_drop ends adapter a without a word to its stream (the fiber
// let go of it, or the program ends).
adapter_drop :: proc(a: ^Adapter) {
	_, _ = _adapter_end(a.pid)
	ipc.stream_conn_destroy(&a.conn)
	free(a)
}

// adapters_kill: the program stops now (_exit): no adapter outlives it.
adapters_kill :: proc "contextless" (pg: ^Program) {
	for op in pg.ops do if op.kind == .Adapter do posix.killpg(op.adapter.pid, .SIGKILL)
}

// _frame handles one frame from the adapter ("" = fine, else how it broke the channel).
@(private = "file")
_frame :: proc(pg: ^Program, i: int, f: ipc.Stream_Frame) -> string {
	if f.channel != 0 do return "a frame on a channel other than 0"
	if f.kind != proto.TRANSPORT_OPEN do return "" // a kind of a later version
	a := pg.ops[i].adapter
	r := codec.wire_reader(f.payload)
	m := proto.dec_transport_open(&r)
	if !codec.wr_done(&r) do return fmt.tprintf("a malformed OPEN (claims are ≤ %d bytes)", proto.TRANSPORT_CLAIM_MAX)
	for id in a.pending[:a.n] do if id == m.id do return fmt.tprintf("OPEN %d while %d still waits", m.id, m.id)
	if a.n == len(a.pending) {
		_send_refuse(a, m.id, fmt.tprintf("%d parties already wait for an answer", len(a.pending)))
		return ""
	}
	a.pending[a.n] = m.id
	a.n += 1
	ops_emit(pg, i, f.payload, push_adapter_open)
	return ""
}

// _gone: op i's adapter went away or broke the channel; its stream ends
// with how (cleanly when the process exited 0 by itself).
@(private = "file")
_gone :: proc(pg: ^Program, i: int, broke: string) {
	a := pg.ops[i].adapter
	code, sig := _adapter_end(a.pid, going = broke == "")
	ipc.stream_conn_destroy(&a.conn)
	free(a)
	switch {
	case broke != "": ops_fail(pg, i, "failed", fmt.tprintf("the adapter broke its control channel (%s) and was stopped", broke))
	case sig != 0:    ops_fail(pg, i, "failed", fmt.tprintf("the adapter was killed by signal %d", sig))
	case code != 0:   ops_fail(pg, i, "failed", fmt.tprintf("the adapter exited with %d", code))
	case:             ops_finish(pg, i)
	}
}

// _pending: the adapter of {adapter = stream id} at stack index 2 and the
// place of its OPEN {id} that waits.
@(private)
_pending :: proc(pg: ^Program, L: ^lua.State) -> (a: ^Adapter, at: int, err: string) {
	sid, id := u64(field_num(L, 2, "adapter")), u32(field_num(L, 2, "id"))
	for op in pg.ops {
		if op.kind != .Adapter || op.id != sid do continue
		for p, k in op.adapter.pending[:op.adapter.n] do if p == id do return op.adapter, k, ""
		return nil, 0, fmt.tprintf("no OPEN %d of this adapter waits for an answer", id)
	}
	return nil, 0, "not a running adapter (p:adapter gives one)"
}

@(private)
_settle :: proc(a: ^Adapter, at: int) {
	copy(a.pending[at:], a.pending[at + 1:a.n])
	a.n -= 1
}

@(private)
_send_refuse :: proc(a: ^Adapter, id: u32, reason: string) {
	b: [600]u8
	w := codec.wire_writer(b[:])
	proto.enc_transport_refuse(&w, {id = id, reason = reason[:min(len(reason), 512)]})
	_ = ipc.stream_send(&a.conn, proto.TRANSPORT_REFUSE, 0, codec.wire_bytes_written(&w))
}

// _grant_arg: the grant {control, create, sessions, expires} of the table at
// index 2's "grant" as the NARROW that keeps only it, naming principal.
@(private)
_grant_arg :: proc(L: ^lua.State, principal: string, scratch: ^proto.Contract_Scratch) -> (m: proto.Narrow_Request, err: string) {
	lua.getfield(L, 2, "grant")
	defer lua.pop(L, 1)
	if lua.type(L, -1) != .Table do return m, "admit takes a grant {control, create, sessions, expires}"
	g := lua.gettop(L)
	control, create := field_bool(L, g, "control"), field_bool(L, g, "create")
	expires := field_num(L, g, "expires")
	if expires < 0 do return m, "grant.expires takes seconds ≥ 0"
	lua.getfield(L, g, "sessions")
	defer lua.pop(L, 1)
	ids: []u32
	all := lua.type(L, -1) != .Table
	if !all {
		n := int(lua.rawlen(L, -1))
		if n > proto.NARROW_MAX_SESSIONS do return m, fmt.tprintf("grant.sessions holds at most %d", proto.NARROW_MAX_SESSIONS)
		ids = make([]u32, n, context.temp_allocator)
		for k in 0 ..< n {
			lua.rawgeti(L, -1, lua.Integer(k + 1))
			v := lua.tointegerx(L, -1, nil)
			lua.pop(L, 1)
			if v <= 0 || v > 0xFFFF_FFFF do return m, "grant.sessions holds session ids"
			ids[k] = u32(v)
		}
	}
	m.principal = principal
	m.contract = proto.narrow_contract(control, create, all, ids, time.Duration(f64(expires) * f64(time.Second)), principal != "", scratch)
	return
}
