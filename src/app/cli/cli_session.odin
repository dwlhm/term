package cli

// `termctl ls [--peer | --grant | --program | --all] [--json]`:
// lists sessions (default, or on global --peer <name>), peers, grants, programs, or all.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

@(private = "package")
CLI_COLUMNS :: 11

@(private = "file")
CLI_MSG_MAX :: 48

// New columns go at the end: a script that reads an older column position
// keeps working (SIZE stays the 6th cell).
@(private = "file")
LS_HEADER :: [CLI_COLUMNS]string{"ID", "STATE", "PID", "PROCESS", "CWD", "SIZE", "HELD-BY", "TITLE", "NAME", "APP", "MSG"}

Finish_Json :: struct {
	seq:       u32,
	exit_code: Maybe(i32),
	status:    string,
}

Ls_Json_Row :: struct {
	id:        u32,
	name:      string,
	state:     string,
	source:    string,
	suspect:   bool,
	finish:    Maybe(Finish_Json),
	exit_code: i32,
	pid:       u32,
	process:   string,
	command:   string,
	cwd:       string,
	cols:      u16,
	rows:      u16,
	attached:  bool,
	held_by:   string,
	title:     string,
	app:       string,
	kind:      string,
	msg:       string,
}

cli_finish_json :: proc(seq: u32, status: proto.Finish_Status, has_code: bool, code: i32) -> Maybe(Finish_Json) {
	if seq == 0 || status == .None do return nil
	return Finish_Json{
		seq       = seq,
		exit_code = code if has_code else nil,
		status    = proto.finish_status_name(status),
	}
}

Ls_Filter :: enum {
	Sessions,
	Peer,
	Grant,
	Program,
	All,
}

Peer_Ls_Row :: struct {
	name:   string,
	key:    string,
	bridge: string,
	grant:  string,
}

app_cli_session_ls :: proc(args: []string) -> int {
	filter, as_json, ok := _ls_parse_args(args)
	if !ok do return EXIT_USAGE

	switch filter {
	case .Sessions: return _ls_sessions(as_json)
	case .Peer:     return _ls_peers(as_json)
	case .Grant:    return _ls_grants(as_json)
	case .Program:  return _program_ls(as_json)
	case .All:      return _ls_all(as_json)
	}
	return EXIT_USAGE
}

@(private = "file")
_ls_sessions :: proc(as_json: bool) -> int {
	rows, code := _ls_fetch_sessions()
	if code != EXIT_OK do return code
	if as_json do fmt.println(_sessions_json_text(rows))
	else if len(rows) == 0 do _print_empty_header()
	else do _cli_print_sessions(rows)
	return EXIT_OK
}

@(private = "file")
_ls_fetch_sessions :: proc() -> ([]proto.Session_Row, int) {
	c: plat_ipc.Client
	// No local core is no session; no link to a peer says nothing of its sessions.
	if err := api.api_open(&c, false); err.kind == .No_Server && rt.session_peer() == "" {
		return nil, EXIT_OK
	} else if err.kind != .None {
		return nil, app_fail(err)
	}
	defer plat_ipc.client_close(&c)

	rows, err := api.api_ls(&c, context.temp_allocator)
	if err.kind != .None do return nil, app_fail(err)
	return rows, EXIT_OK
}

@(private = "file")
_ls_fetch_clients :: proc() -> []proto.Client_Row {
	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None {
		return nil
	}
	defer plat_ipc.client_close(&c)
	a, err := plat_ipc.client_call(&c, proto.MSG_CLIENTS, nil)
	if err.kind != .None do return nil
	r := codec.wire_reader(a.body)
	n := int(codec.wr_u32(&r))
	rows := make([]proto.Client_Row, n, context.temp_allocator)
	for &row in rows do row = proto.dec_client_row(&r)
	return rows
}

@(private = "file")
_ls_grants :: proc(as_json: bool) -> int {
	grants := grant_list()
	clients := _ls_fetch_clients()
	if as_json {
		fmt.println(_grant_ls_json_text(clients, grants))
	} else {
		_client_table(clients)
		_grant_table(grants)
	}
	return EXIT_OK
}

@(private = "file")
_peer_pins_dir :: proc() -> string {
	base := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	if len(base) == 0 {
		home := os.get_env("HOME", context.temp_allocator)
		if len(home) == 0 do return ""
		base = filepath.join({home, ".config"}, context.temp_allocator) or_else ""
	}
	if len(base) == 0 do return ""
	return filepath.join({base, "term", "bridge", "peers"}, context.temp_allocator) or_else ""
}

@(private = "package")
_ls_collect_peers :: proc(grants: []Grant_Entry) -> []Peer_Ls_Row {
	dir := _peer_pins_dir()
	if len(dir) == 0 || !os.exists(dir) do return nil
	entries, rerr := os.read_all_directory_by_path(dir, context.temp_allocator)
	if rerr != nil do return nil

	dir_buf: [256]u8
	ep, ep_err := rt.session_endpoint(dir_buf[:])
	now := time.to_unix_nanoseconds(time.now())

	rows := make([dynamic]Peer_Ls_Row, context.temp_allocator)
	for e in entries {
		if !strings.has_suffix(e.name, ".pub") do continue
		name := e.name[:len(e.name) - len(".pub")]
		if len(name) == 0 do continue
		raw, _ := os.read_entire_file(e.fullpath, context.temp_allocator)
		key := strings.trim_space(string(raw))

		bridge := "inactive"
		if ep_err.kind == .None {
			sock_path, jerr := filepath.join({ep.dir, "peers", fmt.tprintf("%s.sock", name)}, context.temp_allocator)
			if jerr == nil && os.exists(sock_path) do bridge = "active"
		}

		gstatus := "deny-all"
		for g in grants {
			if g.name != name do continue
			if len(g.err) > 0 {
				gstatus = "error"
			} else if g.expires_at > 0 && g.expires_at <= now {
				gstatus = "expired"
			} else {
				gstatus = "active"
			}
			break
		}
		append(&rows, Peer_Ls_Row{name = name, key = key, bridge = bridge, grant = gstatus})
	}
	slice.sort_by(rows[:], proc(a, b: Peer_Ls_Row) -> bool { return a.name < b.name })
	return rows[:]
}

@(private = "file")
_ls_peers :: proc(as_json: bool) -> int {
	grants := grant_list()
	peers := _ls_collect_peers(grants)
	if as_json {
		fmt.println(_peers_json_text(peers))
	} else {
		_print_peers_table(peers)
	}
	return EXIT_OK
}

@(private = "package")
_peers_json_text :: proc(peers: []Peer_Ls_Row) -> string {
	if len(peers) == 0 do return "[]"
	bytes, err := json.marshal(peers, {pretty = false}, context.temp_allocator)
	if err != nil do return "[]"
	return string(bytes)
}

@(private = "file")
_print_peers_table :: proc(peers: []Peer_Ls_Row) {
	fmt.printfln("%-16s %-10s %-10s %s", "PEER", "BRIDGE", "GRANT", "KEY")
	for p in peers {
		fmt.printfln("%-16s %-10s %-10s %s", p.name, p.bridge, p.grant, p.key)
	}
}

@(private = "file")
_ls_all :: proc(as_json: bool) -> int {
	sessions, code := _ls_fetch_sessions()
	if code != EXIT_OK do return code
	grants := grant_list()
	clients := _ls_fetch_clients()
	peers := _ls_collect_peers(grants)
	if as_json {
		fmt.printfln(
			"{{\"sessions\":%s,\"peers\":%s,\"grants\":%s,\"programs\":%s}}",
			_sessions_json_text(sessions),
			_peers_json_text(peers),
			_grant_ls_json_text(clients, grants),
			_program_ls_json_text(),
		)
		return EXIT_OK
	}
	fmt.println("SESSIONS:")
	if len(sessions) == 0 do _print_empty_header()
	else do _cli_print_sessions(sessions)
	fmt.println("\nPEERS:")
	_print_peers_table(peers)
	fmt.println("\nGRANTS:")
	_client_table(clients)
	_grant_table(grants)
	fmt.println("\nPROGRAMS:")
	_ = _program_ls(false)
	return EXIT_OK
}

@(private = "file")
_ls_parse_args :: proc(args: []string) -> (filter: Ls_Filter, as_json: bool, ok: bool) {
	has_filter := false
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		switch arg {
		case "--peer":
			if has_filter {
				fmt.eprintln("termctl ls: specify at most one filter (--peer, --grant, --program, --all)")
				return .Sessions, false, false
			}
			filter, has_filter = .Peer, true
		case "--grant":
			if has_filter {
				fmt.eprintln("termctl ls: specify at most one filter (--peer, --grant, --program, --all)")
				return .Sessions, false, false
			}
			filter, has_filter = .Grant, true
		case "--program":
			if has_filter {
				fmt.eprintln("termctl ls: specify at most one filter (--peer, --grant, --program, --all)")
				return .Sessions, false, false
			}
			filter, has_filter = .Program, true
		case "--all":
			if has_filter {
				fmt.eprintln("termctl ls: specify at most one filter (--peer, --grant, --program, --all)")
				return .Sessions, false, false
			}
			filter, has_filter = .All, true
		case "--json":
			as_json = true
		case "--output":
			if i + 1 >= len(args) {
				fmt.eprintln("--output is text or json")
				return .Sessions, false, false
			}
			val := args[i + 1]
			i += 1
			switch val {
			case "json": as_json = true
			case "text": as_json = false
			case:
				fmt.eprintln("--output is text or json")
				return .Sessions, false, false
			}
		case:
			fmt.eprintfln("unknown option: %s", arg)
			return .Sessions, false, false
		}
	}
	return filter, as_json, true
}

@(private = "file")
_print_empty_header :: proc() {
	header := LS_HEADER
	b := strings.builder_make(context.temp_allocator)
	for h, i in header {
		strings.write_string(&b, h)
		if i < CLI_COLUMNS - 1 do strings.write_string(&b, "  ")
	}
	fmt.println(strings.to_string(b))
}

@(private = "file")
_sessions_json_text :: proc(rows: []proto.Session_Row) -> string {
	if len(rows) == 0 do return "[]"
	json_rows := make([dynamic]Ls_Json_Row, context.temp_allocator)
	for row in rows {
		append(&json_rows, Ls_Json_Row{
			id        = row.id,
			name      = row.name,
			state     = proto.session_state_name(row.state),
			source    = proto.state_source_name(row.source),
			suspect   = row.suspect,
			finish    = cli_finish_json(row.finish_seq, row.finish_status, row.has_finish_code, row.finish_code),
			exit_code = row.exit_code,
			pid       = row.pid,
			process   = row.process,
			command   = row.command,
			cwd       = row.cwd,
			cols      = row.cols,
			rows      = row.rows,
			attached  = row.attached,
			held_by   = row.controller,
			title     = row.title,
			app       = row.app,
			kind      = row.kind,
			msg       = row.status,
		})
	}
	bytes, err := json.marshal(json_rows[:], {pretty = false}, context.temp_allocator)
	if err == nil do return string(bytes)
	return "[]"
}

@(private = "file")
_cli_print_sessions :: proc(rows: []proto.Session_Row) {
	table := make([dynamic][CLI_COLUMNS]string, context.temp_allocator)
	append(&table, LS_HEADER)
	for row in rows {
		append(&table, _cli_cells(row))
	}
	widths: [CLI_COLUMNS]int
	for cells in table {
		for cell, c in cells do widths[c] = max(widths[c], len(cell))
	}
	for cells in table {
		b := strings.builder_make(context.temp_allocator)
		for cell, c in cells {
			strings.write_string(&b, cell)
			if c < CLI_COLUMNS - 1 {
				for _ in 0..<widths[c] - len(cell) + 2 do strings.write_byte(&b, ' ')
			}
		}
		fmt.println(strings.to_string(b))
	}
}

@(private = "package")
_cli_cells :: proc(r: proto.Session_Row) -> [CLI_COLUMNS]string {
	state_str := proto.session_state_name(r.state)
	if r.state == .Exit do state_str = fmt.tprintf("exit %d", r.exit_code)
	if r.state == .Blocked && len(r.kind) > 0 do state_str = fmt.tprintf("blocked (%s)", r.kind)
	size_str := "-"
	if r.cols > 0 && r.rows > 0 {
		size_str = fmt.tprintf("%dx%d", r.cols, r.rows)
	}
	held_str := r.controller if len(r.controller) > 0 else "-"
	return {
		fmt.tprintf("%d", r.id),
		state_str,
		fmt.tprintf("%d", r.pid),
		_cli_clean(r.process),
		_cli_home_relative(_cli_clean(r.cwd)),
		size_str,
		_cli_clean(held_str),
		_cli_clean(r.title),
		_cli_clean(r.name) if len(r.name) > 0 else "-",
		_cli_clean(r.app) if len(r.app) > 0 else "-",
		_cli_short_msg(r.status),
	}
}

@(private = "file")
_cli_short_msg :: proc(s: string) -> string {
	clean := _cli_clean(s)
	if len(clean) == 0 do return "-"
	if len(clean) <= CLI_MSG_MAX do return clean
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, clean[:CLI_MSG_MAX])
	strings.write_string(&b, "…")
	return strings.to_string(b)
}

_cli_clean :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for ch in s {
		if ch == '\n' || ch == '\r' || ch == '\t' {
			strings.write_byte(&b, ' ')
		} else if ch >= ' ' && ch != 0x7f {
			strings.write_rune(&b, ch)
		}
	}
	return strings.to_string(b)
}

@(private = "file")
_cli_home_relative :: proc(cwd: string) -> string {
	home := os.get_env("HOME", context.temp_allocator)
	if len(home) == 0 || !strings.has_prefix(cwd, home) do return cwd
	rest := cwd[len(home):]
	if len(rest) == 0 do return "~"
	return fmt.tprintf("~%s", rest) if rest[0] == '/' else cwd
}
