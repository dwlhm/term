package feature_program

// Native ops of a transport (packages/session_wire/msg_transport.odin): adapter, a
// stream that runs an adapter process and gives each OPEN it sends ({id,
// claim}), ending when the process does (closing it ends the process and
// its group, and with them every channel they hold); admit, which opens a
// session link narrowed to a grant and acting as a principal and hands it
// to the adapter (CHANNEL with the fd); refuse, which says no (REFUSE).

import "core:c"
import "core:fmt"
import "core:sys/posix"
import "core:time"
import proto "../../../packages/session_wire"
import rt "../session_runtime"
import ipc "../../../packages/ipc"
import lua "../../platform/lua"
import codec "../../../packages/ipc/codec"

ADAPTERS_MAX :: 8 // running at once in one program

Adapter :: struct {
	pid:     posix.pid_t,
	conn:    ipc.Stream_Conn, // the control socket
	pending: [proto.TRANSPORT_OPENS_MAX]u32, // OPEN ids waiting for admit or refuse
	n:       int,
}

// op_start_adapter: {argv, cwd}; the stream of the OPENs it sends.
op_start_adapter :: proc(pg: ^Program, L: ^lua.State) -> (Op, string) {
	running := 0
	for op in pg.ops do if op.kind == .Adapter do running += 1
	if running >= ADAPTERS_MAX do return {}, fmt.tprintf("adapter: at most %d run at once", ADAPTERS_MAX)
	cwd := field_str(L, 2, "cwd")
	pid, fd, err := _adapter_spawn(field_list(L, 2, "argv"), cwd if cwd != "" else pg.opts.cwd, pg.opts.stderr)
	if err != "" do return {}, fmt.tprintf("adapter: %s", err)
	a := new(Adapter)
	a.pid = pid
	ipc.stream_conn_reserve(&a.conn, 64 * 1024, context.allocator, proto.TRANSPORT_FRAME_MAX)
	ipc.stream_conn_attach(&a.conn, fd)
	b: [8]u8
	w := codec.wire_writer(b[:])
	proto.enc_transport_hello(&w, {version = proto.TRANSPORT_VERSION, link = ipc.version_u32(proto.SESSION_VERSION)})
	ipc.stream_send(&a.conn, proto.TRANSPORT_HELLO, 0, codec.wire_bytes_written(&w))
	return Op{kind = .Adapter, adapter = a}, ""
}

// op_admit: {adapter, id, principal, grant = {control, create, sessions
// (nil = all), expires = s}}: OPEN id gets its channel.
op_admit :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	a, at, err := _pending(pg, L)
	if err != "" do return 0, err
	principal := field_str(L, 2, "principal")
	if principal == "" do return 0, "admit takes a principal (who the party is)"
	scratch: proto.Contract_Scratch
	m, gerr := _grant_arg(L, principal, &scratch)
	if gerr != "" do return 0, gerr
	fd, oerr := _narrowed_link(m)
	if oerr != "" do return 0, oerr
	defer posix.close(fd)
	b: [16]u8
	w := codec.wire_writer(b[:])
	proto.enc_transport_channel(&w, {id = a.pending[at], control = !m.contract.act.omitted, create = !m.contract.spawn.omitted})
	if !ipc.stream_send_fd(&a.conn, proto.TRANSPORT_CHANNEL, 0, fd, codec.wire_bytes_written(&w)) do return 0, "admit: the adapter is not reading its control channel"
	_settle(a, at)
	return 0, ""
}

// op_refuse: {adapter, id, reason}.
op_refuse :: proc(pg: ^Program, L: ^lua.State) -> (c.int, string) {
	a, at, err := _pending(pg, L)
	if err != "" do return 0, err
	_send_refuse(a, a.pending[at], field_str(L, 2, "reason"))
	_settle(a, at)
	return 0, ""
}

push_adapter_open :: proc(L: ^lua.State, payload: []u8) -> bool {
	r := codec.wire_reader(payload)
	m := proto.dec_transport_open(&r)
	if !codec.wr_done(&r) do return false
	lua.createtable(L, 0, 2)
	set_int(L, "id", int(m.id))
	set_str(L, "claim", m.claim)
	return true
}

// _narrowed_link: a session link past HELLO, narrowed to m, as an fd.
@(private = "file")
_narrowed_link :: proc(m: proto.Narrow_Request) -> (posix.FD, string) {
	c: ipc.Client
	if err := rt.session_open(&c, .Cli, true); err.kind != .None do return -1, fmt.tprintf("admit: %s", rt.error_text(err))
	b: [4096]u8
	w := codec.wire_writer(b[:])
	proto.enc_narrow(&w, m)
	if _, err := ipc.client_call(&c, proto.MSG_NARROW, codec.wire_bytes_written(&w), {timeout = 3 * time.Second}); err.kind != .None {
		ipc.client_close(&c)
		return -1, fmt.tprintf("admit: the core refused the grant: %s", rt.error_text(err))
	}
	fd, err := ipc.client_release(&c)
	if err.kind != .None {
		ipc.client_close(&c)
		return -1, fmt.tprintf("admit: %s", ipc.error_message(err))
	}
	return fd, ""
}
