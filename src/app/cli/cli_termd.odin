package cli

// `termd`: owner-side frontend (status, stop, grant ls, kick).
// Dispatched when basename(os.args[0]) == "termd"; never launches the GUI.

import "core:encoding/json"
import "core:fmt"
import "core:time"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import vt "../../../packages/vt"
import codec "../../../packages/ipc/codec"

TERMD_USAGE :: "usage: termd <status|stop|grant|kick|bridge-stream> … (termd --help lists the verbs)"
TERMD_GRANT_USAGE :: "usage: termd grant <ls [--json] | allow <nama> [--class k:field=nilai,...] [--for d | --always] [--replace] [--session <id>... | --unlink-session <id>...] | pair <nama> --code [--session <id>] [--replace] | unpair <nama> | check [--json] [file.lua...] | remove <nama> | revoke <client> | log [--json] [-n N]>"

// How long termd waits for the core: a status query, then MSG_SHUTDOWN.
STATUS_TIMEOUT   :: 1 * time.Second
SHUTDOWN_TIMEOUT :: 2 * time.Second

Status_Json :: struct {
	running:      bool,
	version:      string,
	link_version: string,
	socket:       string,
	sessions:     int,
	clients:      int,
}

app_cli_termd :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(TERMD_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help", "help": return _termd_help(args[1:])
	case "-v", "--version": return print_version()
	case "status": return _termd_status(args[1:])
	case "stop":   return _termd_stop(args[1:])
	case "grant":  return _termd_grant(args[1:])
	case "kick":   return _termd_kick(args[1:])
	case "bridge-stream": return app_cli_bridge_stream(args[1:])
	}
	fmt.eprintfln("termd: unknown verb %q\n%s", args[0], TERMD_USAGE)
	return EXIT_USAGE
}

@(private = "file")
_termd_help :: proc(args: []string) -> int {
	if len(args) > 0 {
		switch args[0] {
		case "status":
			fmt.println("usage: termd status [--json]\n\nCheck if the session core is running (never auto-spawns).")
			return EXIT_OK
		case "stop":
			fmt.println("usage: termd stop --all\n\nStop the GUI window, session core, and all sessions in this session dir.")
			return EXIT_OK
		case "grant":
			fmt.println(TERMD_GRANT_USAGE)
			fmt.println("\n  ls      connected clients + named grant files from $XDG_CONFIG_HOME/term/grants")
			fmt.println("  allow   create a named contract file after OS auth (default: 24h); --session links an owner session, --unlink-session removes one")
			fmt.println("  pair    pair a guest after OS auth and a six-digit code confirmation")
			fmt.println("  unpair  forget the stored keys of a named grant")
			fmt.println("  check   evaluate all named grants (and any given file); expired = failure")
			fmt.println("  remove  delete a named grant (no auth: it only narrows)")
			fmt.println("  revoke  revoke a connected client; log reads the audit trail")
			return EXIT_OK
		case "kick":
			fmt.println("usage: termd kick <client>\n\nDisconnect a client (ID from termd grant ls).")
			return EXIT_OK
		case "bridge-stream":
			return app_cli_bridge_stream({"--help"})
		}
		fmt.eprintfln("termd: unknown verb %q\n%s", args[0], TERMD_USAGE)
		return EXIT_USAGE
	}
	fmt.println("termd — owner-side daemon control\n")
	fmt.println("  termd status [--json]      backend status, version, socket (no auto-spawn)")
	fmt.println("  termd stop --all           stop window, core, and all sessions")
	fmt.println("  termd grant <ls|allow|pair|unpair|check|remove|revoke|log> manage owner grants")
	fmt.println("  termd kick <client>        disconnect a client")
	fmt.println("  termd bridge-stream <nama> one inbound stream of a linked peer (run by termbridge)")
	fmt.println("\nExit codes: 0 ok · 1 error · 2 bad arguments or no core · 5 forbidden/auth failed")
	return EXIT_OK
}

@(private = "file")
_termd_status :: proc(args: []string) -> int {
	as_json, ok := _parse_json_flag(args, "usage: termd status [--json]")
	if !ok do return EXIT_USAGE
	if len(args) > 0 && is_help(args[0]) do return _termd_help({"status"})

	dir_buf, sock_buf: [256]u8
	ep, eerr := rt.session_endpoint(dir_buf[:])
	if eerr.kind != .None {
		fmt.eprintfln("termd: cannot use this session dir: %s", plat_ipc.error_message(eerr) if eerr.reason == "" else eerr.reason)
		return EXIT_ERROR
	}
	sock, _ := rt.session_path(sock_buf[:], ep.dir, ep.name)
	v := proto.SESSION_VERSION
	link_ver := fmt.tprintf("%d.%d.%d", v.major, v.minor, v.patch)

	c: plat_ipc.Client
	err := rt.session_open(&c, .Cli, false)
	if err.kind == .No_Server {
		if !_print_status({false, vt.VERSION, link_ver, sock, 0, 0}, as_json) do return EXIT_ERROR
		return EXIT_USAGE
	}
	if err.kind != .None do return app_fail(err)
	defer plat_ipc.client_close(&c)

	sessions, serr := _count_sessions(&c)
	if serr.kind != .None do return app_fail(serr)
	clients, cerr := _count_clients(&c)
	if cerr.kind != .None do return app_fail(cerr)
	if !_print_status({true, vt.VERSION, link_ver, sock, sessions, clients}, as_json) do return EXIT_ERROR
	return EXIT_OK
}

@(private = "package")
_count_sessions :: proc(c: ^plat_ipc.Client) -> (int, plat_ipc.Error) {
	rows, err := api.api_ls(c, context.temp_allocator, STATUS_TIMEOUT)
	if err.kind != .None do return 0, err
	return len(rows), {}
}

@(private = "package")
_count_clients :: proc(c: ^plat_ipc.Client) -> (int, plat_ipc.Error) {
	a, err := plat_ipc.client_call(c, proto.MSG_CLIENTS, nil, {timeout = STATUS_TIMEOUT})
	if err.kind != .None do return 0, err
	r := codec.wire_reader(a.body)
	count := int(codec.wr_u32(&r))
	if !r.ok do return 0, {kind = .Bad_Reply, reason = "malformed clients reply"}
	return count, {}
}

@(private = "package")
_format_status_json :: proc(st: Status_Json, allocator := context.temp_allocator) -> (string, bool) {
	data, err := json.marshal(st, {}, allocator)
	if err != nil do return "", false
	return string(data), true
}

@(private = "package")
_print_status :: proc(st: Status_Json, as_json: bool) -> bool {
	if as_json {
		text, ok := _format_status_json(st, context.temp_allocator)
		if !ok {
			fmt.eprintln("termd: failed to encode status JSON")
			return false
		}
		fmt.println(text)
		return true
	}
	if !st.running {
		fmt.printfln("termd: not running (socket %s)", st.socket)
		return true
	}
	fmt.printfln("running   version %s (link %s)", st.version, st.link_version)
	fmt.printfln("socket    %s", st.socket)
	fmt.printfln("sessions  %d  clients %d", st.sessions, st.clients)
	return true
}

@(private = "file")
_termd_stop :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) do return _termd_help({"stop"})
	if len(args) == 0 {
		fmt.eprintln("termd stop: stopping core without ending sessions is not implemented yet; use 'termd stop --all'")
		return EXIT_USAGE
	}
	if len(args) != 1 || args[0] != "--all" {
		fmt.eprintln("usage: termd stop --all")
		return EXIT_USAGE
	}
	return _stop_session_dir()
}

// _stop_session_dir ends the core of this session dir and every session in it.
@(private = "file")
_stop_session_dir :: proc() -> int {
	dir_buf: [256]u8
	_, derr := rt.session_dir(dir_buf[:])
	if derr.kind != .None {
		fmt.eprintfln("termd: cannot use this session dir: %s", plat_ipc.error_message(derr) if derr.reason == "" else derr.reason)
		return EXIT_ERROR
	}
	core_client: plat_ipc.Client
	if rt.session_open(&core_client, .Cli, false).kind != .None {
		fmt.println("termd: not running")
		return EXIT_OK
	}
	_shutdown_core(&core_client)
	fmt.println("termd stopped.")
	return EXIT_OK
}

// _shutdown_core ends the core and every session in it; a link that may end
// only the sessions it started ends those.
@(private = "file")
_shutdown_core :: proc(core_client: ^plat_ipc.Client) {
	defer plat_ipc.client_close(core_client)
	_, err := plat_ipc.client_call(core_client, proto.MSG_SHUTDOWN, nil, {timeout = SHUTDOWN_TIMEOUT})
	if err.kind != .Failed || err.code != u8(proto.Fail_Code.Forbidden) do return
	rows, lerr := api.api_ls(core_client, context.temp_allocator)
	if lerr.kind != .None do return
	ended := 0
	for row in rows do if api.api_kill(core_client, row.id).kind == .None do ended += 1
	fmt.printfln("termd: this link may end only the sessions it started: ended %d of %d", ended, len(rows))
}

@(private = "file")
_termd_grant :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(TERMD_GRANT_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help", "help": return _termd_help({"grant"})
	case "ls":                   return _client_ls(args[1:])
	case "allow":                return app_cli_grant_allow(args[1:])
	case "pair":                 return app_cli_grant_pair(args[1:])
	case "unpair":               return app_cli_grant_unpair(args[1:])
	case "check":                return app_cli_grant_check(args[1:])
	case "remove":               return _termd_remove(args[1:])
	case "revoke":               return _termd_revoke(args[1:])
	case "log":                  return _client_grant_log(args[1:])
	}
	fmt.eprintfln("termd grant: unknown verb %q\n%s", args[0], TERMD_GRANT_USAGE)
	return EXIT_USAGE
}

@(private = "file")
_termd_remove :: proc(args: []string) -> int {
	if len(args) == 1 && (args[0] == "-h" || args[0] == "--help") do return _termd_help({"grant"})
	return grant_remove(args[0] if len(args) == 1 else "")
}

@(private = "file")
_termd_revoke :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) do return _termd_help({"grant"})
	return _client_revoke(args)
}

@(private = "file")
_termd_kick :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) do return _termd_help({"kick"})
	return _client_kick(args)
}

@(private)
_parse_json_flag :: proc(args: []string, usage: string) -> (as_json: bool, ok: bool) {
	if len(args) == 0 do return false, true
	if is_help(args[0]) do return false, true
	if len(args) == 1 && args[0] == "--json" do return true, true
	if len(args) == 2 && args[0] == "--output" {
		if args[1] == "json" do return true, true
		if args[1] == "text" do return false, true
	}
	fmt.eprintln(usage)
	return false, false
}
