package cli

// Owner-side daemon & grant commands on `termctl` (`status`, `daemon`, `grant`),
// plus the minimal internal helper entrypoint for `termd` (`bridge-stream`).

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import vt "../../../packages/vt"
import codec "../../../packages/ipc/codec"

TERMD_HELPER_USAGE :: "usage: termd bridge-stream <name>   (internal helper; use termctl for CLI commands)"
TERMCTL_DAEMON_USAGE :: "usage: termctl daemon <stop --all | kick <client-id>>"
TERMCTL_GRANT_USAGE  :: "usage: termctl grant <ls [--json] | allow <file.lua> [--replace] | revoke <client-id> | check [--json] [file.lua...] | log [--client <id|name>] [-n <N>] [--json]>"

// How long status/daemon waits for the core: a status query, then MSG_SHUTDOWN.
STATUS_TIMEOUT   :: 1 * time.Second
SHUTDOWN_TIMEOUT :: 2 * time.Second

Status_Json :: struct {
	running:      bool,
	version:      string,
	link_version: string,
	socket:       string,
	sessions:     int,
	clients:      int,
	peer_bridges: int,
}

// app_cli_termd is the minimal internal helper entrypoint for `termd`.
// Tier roles (term-core, term-holder, term-history) are dispatched before this.
app_cli_termd :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(TERMD_HELPER_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help", "help":
		fmt.println(TERMD_HELPER_USAGE)
		return EXIT_OK
	case "-v", "--version":
		return print_version()
	case "bridge-stream":
		return app_cli_bridge_stream(args[1:])
	}
	fmt.eprintfln("termd: unknown internal helper verb %q\n%s", args[0], TERMD_HELPER_USAGE)
	return EXIT_USAGE
}

// app_cli_status: `termctl status [--json]` (never auto-spawns core).
app_cli_status :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) do return app_cli_termctl_help([]string{"status"})
	as_json, ok := _parse_json_flag(args, "usage: termctl status [--json]")
	if !ok do return EXIT_USAGE

	dir_buf, sock_buf: [256]u8
	ep, eerr := rt.session_endpoint(dir_buf[:])
	if eerr.kind != .None {
		fmt.eprintfln("termctl status: cannot use this session dir: %s", plat_ipc.error_message(eerr) if eerr.reason == "" else eerr.reason)
		return EXIT_ERROR
	}
	sock, _ := rt.session_path(sock_buf[:], ep.dir, ep.name)
	v := proto.SESSION_VERSION
	link_ver := fmt.tprintf("%d.%d.%d", v.major, v.minor, v.patch)
	bridges := _count_peer_bridges(ep.dir)

	c: plat_ipc.Client
	err := rt.session_open(&c, .Cli, false)
	if err.kind == .No_Server {
		if !_print_status({false, vt.VERSION, link_ver, sock, 0, 0, bridges}, as_json) do return EXIT_ERROR
		return EXIT_USAGE
	}
	if err.kind != .None do return app_fail(err)
	defer plat_ipc.client_close(&c)

	sessions, serr := _count_sessions(&c)
	if serr.kind != .None do return app_fail(serr)
	clients, cerr := _count_clients(&c)
	if cerr.kind != .None do return app_fail(cerr)
	if !_print_status({true, vt.VERSION, link_ver, sock, sessions, clients, bridges}, as_json) do return EXIT_ERROR
	return EXIT_OK
}

// app_cli_daemon: `termctl daemon <stop --all | kick <client-id>>`.
app_cli_daemon :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(TERMCTL_DAEMON_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help", "help": return app_cli_termctl_help([]string{"daemon"})
	case "stop":                 return _daemon_stop(args[1:])
	case "kick":                 return _daemon_kick(args[1:])
	}
	fmt.eprintfln("termctl daemon: unknown verb %q\n%s", args[0], TERMCTL_DAEMON_USAGE)
	return EXIT_USAGE
}

// app_cli_grant: `termctl grant <ls | allow | revoke | check | log>`.
app_cli_grant :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(TERMCTL_GRANT_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help", "help": return app_cli_termctl_help([]string{"grant"})
	case "ls":                   return _client_ls(args[1:])
	case "allow":                return app_cli_grant_allow(args[1:])
	case "revoke":               return _grant_revoke(args[1:])
	case "check":                return app_cli_grant_check(args[1:])
	case "log":                  return _client_grant_log(args[1:])
	}
	fmt.eprintfln("termctl grant: unknown verb %q\n%s", args[0], TERMCTL_GRANT_USAGE)
	return EXIT_USAGE
}

@(private = "package")
_count_peer_bridges :: proc(session_dir: string) -> int {
	peers_dir, jerr := filepath.join({session_dir, "peers"}, context.temp_allocator)
	if jerr != nil || !os.exists(peers_dir) do return 0
	entries, err := os.read_all_directory_by_path(peers_dir, context.temp_allocator)
	if err != nil do return 0
	count := 0
	for e in entries {
		if e.type != .Directory && strings.has_suffix(e.name, ".sock") {
			count += 1
		}
	}
	return count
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
			fmt.eprintln("termctl status: failed to encode status JSON")
			return false
		}
		fmt.println(text)
		return true
	}
	if !st.running {
		fmt.printfln("termctl: daemon not running (socket %s, bridges %d)", st.socket, st.peer_bridges)
		return true
	}
	fmt.printfln("running   version %s (link %s)", st.version, st.link_version)
	fmt.printfln("socket    %s", st.socket)
	fmt.printfln("sessions  %d  clients %d  bridges %d", st.sessions, st.clients, st.peer_bridges)
	return true
}

@(private = "file")
_daemon_stop :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl daemon stop --all\n\nStop the session core and all sessions in this session dir.")
		return EXIT_OK
	}
	if len(args) == 0 {
		fmt.eprintln("termctl daemon stop: stopping core without ending sessions is not implemented yet; use 'termctl daemon stop --all'")
		return EXIT_USAGE
	}
	if len(args) != 1 || args[0] != "--all" {
		fmt.eprintln("usage: termctl daemon stop --all")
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
		fmt.eprintfln("termctl daemon stop: cannot use this session dir: %s", plat_ipc.error_message(derr) if derr.reason == "" else derr.reason)
		return EXIT_ERROR
	}
	core_client: plat_ipc.Client
	if rt.session_open(&core_client, .Cli, false).kind != .None {
		fmt.println("termctl daemon: not running")
		return EXIT_OK
	}
	_shutdown_core(&core_client)
	fmt.println("termctl daemon stopped.")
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
	fmt.printfln("termctl daemon: this link may end only the sessions it started: ended %d of %d", ended, len(rows))
}

@(private = "file")
_grant_revoke :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl grant revoke <client-id>\n\nRevoke an active client's grant immediately (no OS auth).")
		return EXIT_OK
	}
	return _client_revoke(args)
}

@(private = "file")
_daemon_kick :: proc(args: []string) -> int {
	if len(args) > 0 && is_help(args[0]) {
		fmt.println("usage: termctl daemon kick <client-id>\n\nDisconnect a client (ID from termctl grant ls).")
		return EXIT_OK
	}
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
