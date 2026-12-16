package cli

// `termctl grant ls`, `termctl grant revoke <client>`, and `termctl daemon kick <client>`:
// the clients connected to the session core, seen and managed by the local owner.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import api "../../features/session_api"
import codec "../../../packages/ipc/codec"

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
	remote:    bool,
}

Grant_Json_Row :: struct {
	name:       string,
	classes:    []string,
	linked:     []string,
	expiry:     string,
	expires_at: i64, // Unix seconds; 0 = no deadline
	path:       string,
	error:      string,
}

Ls_Json :: struct {
	clients: []Client_Json_Row,
	grants:  []Grant_Json_Row,
}

@(private)
_client_ls :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl grant ls [--json]")
		return EXIT_OK
	}
	as_json, ok := _parse_json_flag(args, "usage: termctl grant ls [--json]")
	if !ok do return EXIT_USAGE

	grants := grant_list()
	rows := make([]proto.Client_Row, 0, context.temp_allocator)
	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind == .None {
		defer plat_ipc.client_close(&c)
		a, cerr := plat_ipc.client_call(&c, proto.MSG_CLIENTS, nil)
		if cerr.kind != .None {
			return app_fail(cerr)
		}
		r := codec.wire_reader(a.body)
		n := int(codec.wr_u32(&r))
		if !r.ok || n < 0 || n > len(a.body) {
			return app_fail({kind = .Bad_Reply, reason = "malformed clients reply"})
		}
		rows = make([]proto.Client_Row, n, context.temp_allocator)
		for &row in rows do row = proto.dec_client_row(&r)
		if !r.ok {
			return app_fail({kind = .Bad_Reply, reason = "malformed clients reply"})
		}
	} else if err.kind != .No_Server {
		return app_fail(err)
	}
	if as_json do _client_ls_json(rows, grants)
	else {
		_client_table(rows)
		_grant_table(grants)
	}
	return EXIT_OK
}

@(private = "package")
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
_client_ls_json :: proc(rows: []proto.Client_Row, grants: []Grant_Entry) {
	fmt.println(_grant_ls_json_text(rows, grants))
}

_grant_ls_json_text :: proc(rows: []proto.Client_Row, grants: []Grant_Entry) -> string {
	clients := make([]Client_Json_Row, len(rows), context.temp_allocator)
	for row, i in rows {
		att := make([]Client_Json_Attach, len(row.attaches), context.temp_allocator)
		for a, j in row.attaches do att[j] = {a.session, a.observe, a.frames}
		clients[i] = {id = row.id, role = _role_name(row.role), mode = _mode_name(row), principal = row.principal, idle_s = row.idle_s, attaches = att, remote = row.remote}
	}
	out := make([]Grant_Json_Row, len(grants), context.temp_allocator)
	for g, i in grants do out[i] = {g.name, g.classes, g.linked, g.expiry, g.expires_at / 1_000_000_000, g.path, g.err}
	data, _ := json.marshal(Ls_Json{clients, out}, {pretty = true}, context.temp_allocator)
	return string(data)
}

@(private = "package")
_grant_table :: proc(grants: []Grant_Entry) {
	fmt.println()
	fmt.printfln("%-16s %-24s %-12s %-20s %s", "GRANT", "CLASSES", "LINKED", "EXPIRY", "PATH")
	for g in grants {
		err_suffix := ""
		if g.err != "" do err_suffix = fmt.tprintf("  %s", g.err)
		fmt.printfln("%-16s %-24s %-12s %-20s %s%s", g.name, strings.join(g.classes, ",", context.temp_allocator), strings.join(g.linked, ",", context.temp_allocator), g.expiry, g.path, err_suffix)
	}
}

@(private = "file")
_role_name :: proc(r: proto.Stream_Role) -> string {
	#partial switch r {
	case .Viewer:  return "viewer"
	case .Cli:     return "cli"
	case .Derived: return "derived"
	}
	return "other"
}

@(private = "file")
_mode_name :: proc(row: proto.Client_Row) -> string {
	if row.remote do return "remote"
	if row.local do return "local"
	return "control" if row.control else "observe"
}

// _client_kick: termctl daemon kick <client>.
@(private)
_client_kick :: proc(args: []string) -> int {
	id: u32
	ok := false
	if len(args) == 1 do id, ok = api.api_parse_id(args[0])
	if !ok {
		fmt.eprintln("usage: termctl daemon kick <client-id> (an ID from termctl grant ls)")
		return EXIT_USAGE
	}
	b := [4]u8{u8(id), u8(id >> 8), u8(id >> 16), u8(id >> 24)}
	return _client_call(proto.MSG_CLIENT_KICK, b[:])
}

// _client_revoke: termctl grant revoke <client>.
@(private)
_client_revoke :: proc(args: []string) -> int {
	id: u32
	ok := false
	if len(args) == 1 do id, ok = api.api_parse_id(args[0])
	if !ok {
		fmt.eprintln("usage: termctl grant revoke <client-id> (an ID from termctl grant ls)")
		return EXIT_USAGE
	}
	b := [4]u8{u8(id), u8(id >> 8), u8(id >> 16), u8(id >> 24)}
	return _client_call(proto.MSG_CLIENT_REVOKE, b[:])
}

@(private = "file")
_client_call :: proc(kind: u8, body: []u8) -> int {
	c: plat_ipc.Client
	if code := app_agent_open(&c, false); code != EXIT_OK do return code
	defer plat_ipc.client_close(&c)
	if _, err := plat_ipc.client_call(&c, kind, body); err.kind != .None do return app_fail(err)
	return EXIT_OK
}
