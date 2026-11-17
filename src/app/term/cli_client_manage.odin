package term

// `term client ls | kick | detach` (D21): the clients connected to the
// session core, seen and managed from this machine.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

Client_Json_Attach :: struct {
	session: u32,
	observe: bool,
	frames:  bool,
}

Client_Json_Row :: struct {
	id:        u32,
	role:      string,
	mode:      string,
	principal: string,
	idle_s:    u32,
	attaches:  []Client_Json_Attach,
}

@(private)
_client_ls :: proc(args: []string) -> int {
	as_json := len(args) == 2 && args[0] == "--output" && args[1] == "json"
	if len(args) > 0 && !as_json {
		fmt.eprintln("usage: term client ls [--output json]")
		return 1
	}
	c: plat_ipc.Client
	if code := app_agent_open(&c, false); code != 0 do return code
	defer plat_ipc.client_close(&c)
	a, err := plat_ipc.client_call(&c, proto.MSG_CLIENTS, nil)
	if err.kind != .None do return app_fail(err)
	r := plat_ipc.wire_reader(a.body)
	rows := make([]proto.Client_Row, int(plat_ipc.wr_u32(&r)), context.temp_allocator)
	for &row in rows do row = proto.dec_client_row(&r)
	if as_json do _client_json(rows)
	else do _client_table(rows)
	return 0
}

@(private = "file")
_client_table :: proc(rows: []proto.Client_Row) {
	fmt.printfln("%-10s %-7s %-8s %-12s %6s  %s", "ID", "ROLE", "MODE", "PRINCIPAL", "IDLE", "ATTACHED")
	for row in rows {
		att := strings.builder_make(context.temp_allocator)
		for a, i in row.attaches {
			if i > 0 do strings.write_string(&att, " ")
			fmt.sbprintf(&att, "%d(%s%s)", a.session, "frames" if a.frames else "raw", ",observe" if a.observe else "")
		}
		// numbers as text: %-Nd pads integers with zeros
		fmt.printfln("%-10s %-7s %-8s %-12s %6s  %s", fmt.tprint(row.id), _role_name(row.role), _mode_name(row), row.principal, fmt.tprintf("%ds", row.idle_s), strings.to_string(att))
	}
}

@(private = "file")
_client_json :: proc(rows: []proto.Client_Row) {
	out := make([]Client_Json_Row, len(rows), context.temp_allocator)
	for row, i in rows {
		att := make([]Client_Json_Attach, len(row.attaches), context.temp_allocator)
		for a, j in row.attaches do att[j] = {a.session, a.observe, a.frames}
		out[i] = {id = row.id, role = _role_name(row.role), mode = _mode_name(row), principal = row.principal, idle_s = row.idle_s, attaches = att}
	}
	data, _ := json.marshal(out, {pretty = true}, context.temp_allocator)
	fmt.println(string(data))
}

@(private = "file")
_role_name :: proc(r: proto.Stream_Role) -> string {
	#partial switch r {
	case .Viewer: return "window"
	case .Cli:    return "cli"
	}
	return "other"
}

@(private = "file")
_mode_name :: proc(row: proto.Client_Row) -> string {
	if row.local do return "local"
	return "control" if row.control else "observe"
}

// _client_kick: term client kick <client>.
@(private)
_client_kick :: proc(args: []string) -> int {
	id: u32
	ok := false
	if len(args) == 1 do id, ok = _parse_id(args[0])
	if !ok {
		fmt.eprintln("usage: term client kick <client> (an ID from term client ls)")
		return 1
	}
	b := [4]u8{u8(id), u8(id >> 8), u8(id >> 16), u8(id >> 24)}
	return _client_call(proto.MSG_CLIENT_KICK, b[:])
}

// _client_detach: term client detach <client> [<session>].
@(private)
_client_detach :: proc(args: []string) -> int {
	id: u32
	ok := false
	if len(args) == 1 || len(args) == 2 do id, ok = _parse_id(args[0])
	session: u32
	if ok && len(args) == 2 do session, ok = _parse_id(args[1])
	if !ok {
		fmt.eprintln("usage: term client detach <client> [<session>]")
		return 1
	}
	b: [8]u8
	w := plat_ipc.wire_writer(b[:])
	proto.enc_client_detach(&w, {client = id, session = session})
	return _client_call(proto.MSG_CLIENT_DETACH, plat_ipc.wire_bytes_written(&w))
}

@(private = "file")
_client_call :: proc(kind: u8, body: []u8) -> int {
	c: plat_ipc.Client
	if code := app_agent_open(&c, false); code != 0 do return code
	defer plat_ipc.client_close(&c)
	if _, err := plat_ipc.client_call(&c, kind, body); err.kind != .None do return app_fail(err)
	return 0
}
