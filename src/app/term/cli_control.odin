package term

// CLI dispatch by basename(os.args[0]):
//   "termctl" -> client verbs (cli_agent.odin)
//   "termd"   -> owner verbs (cli_termd.odin)
//   "term"    -> GUI and deferred verbs (show, split, tab, quit, session attach,
//                client attach|connect, transport stdio).
// Exit codes: 0 ok · 1 error · 2 bad usage or no core · 4 exited.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"
import ctrl_feat "../../features/control"
import api "../../features/session_api"

TERM_DEFERRED_USAGE :: "usage: term [options] | show | split <right|down> [id] | tab [id] | quit | session attach <id> | client attach|connect … | transport stdio …"

@(private = "file")
_control_cli_help :: proc(verb: string) -> bool {
	switch verb {
	case "split":
		fmt.println("usage: term split <right|down> [session_id]\n")
		fmt.println("Split the active window pane and optionally attach a session.")
	case "tab":
		fmt.println("usage: term tab [session_id]\n")
		fmt.println("Open a new tab and optionally attach a session.")
	case "session":
		fmt.println("usage: term session attach <id>\n")
		fmt.println("Show a background session in the running window.")
	case:
		fmt.println("usage: term show\n\nBring the term window to the front.")
	}
	return true
}

@(private)
_control_send_and_report :: proc(req: ctrl_feat.Control_Request) -> (handled: bool, exit_code: int) {
	at_buf: [256]u8
	at, aerr := proto.control_endpoint(at_buf[:])
	if aerr.kind != .None do return true, _cli_fail(aerr)
	req_buf: [64]u8
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply, err := app_control_request(at, ctrl_feat.control_format_request(req, req_buf[:]), reply_buf[:])
	if err.kind != .None do return true, _cli_fail(err)
	ok, code, message, _, well_formed := ctrl_feat.control_split_reply(reply)
	if !well_formed || !ok {
		msg := message if len(message) > 0 else (code if len(code) > 0 else "malformed reply")
		fmt.eprintfln("term: %s", msg)
		if code == "exited" || strings.contains(msg, "has exited") do return true, 4
		return true, 1
	}
	return true, 0
}

@(private = "file")
_cli_prog_name :: proc(args: []string) -> string {
	if len(args) == 0 || len(args[0]) == 0 do return "term"
	return filepath.base(args[0])
}

// app_run_control_cli dispatches by basename(args[0]).
// Returns handled = false only for `term` with no args or GUI flags (starts GUI).
app_run_control_cli :: proc(args: []string) -> (handled: bool, exit_code: int) {
	switch _cli_prog_name(args) {
	case "termctl": return true, app_cli_termctl(args[1:])
	case "termd":   return true, app_cli_termd(args[1:])
	}
	if len(args) < 2 do return false, 0
	switch args[1] {
	case "--help", "-h", "help": return true, app_cli_help()
	case "client":               return true, app_cli_client(args[2:])
	case "transport":            return true, app_cli_transport(args[2:])
	case "quit":                 return true, app_cli_quit(args[1:])
	case "show", "split", "tab": return _dispatch_window_ctrl(args[1:])
	case "session":              return _dispatch_term_session(args[2:])
	}
	if strings.has_prefix(args[1], "-") do return false, 0
	fmt.eprintfln("term: unknown command %q\n%s", args[1], TERM_DEFERRED_USAGE)
	return true, 2
}

@(private = "file")
_dispatch_window_ctrl :: proc(args: []string) -> (bool, int) {
	if len(args) > 1 && _is_help(args[1]) {
		return true, _control_cli_help(args[0]) ? 0 : 1
	}
	line := strings.join(args, " ", context.temp_allocator)
	req, perr := ctrl_feat.control_parse_request(line)
	if perr != .None {
		fmt.eprintfln("term: %s", ctrl_feat.control_parse_error_message(perr))
		return true, 1
	}
	return _control_send_and_report(req)
}

@(private = "file")
_dispatch_term_session :: proc(args: []string) -> (bool, int) {
	if len(args) == 0 {
		fmt.eprintln("usage: term session attach <id>")
		return true, 2
	}
	if _is_help(args[0]) || (args[0] == "attach" && len(args) > 1 && _is_help(args[1])) {
		return true, _control_cli_help("session") ? 0 : 1
	}
	if args[0] != "attach" {
		fmt.eprintfln("term: unknown session verb %q\nusage: term session attach <id>", args[0])
		return true, 2
	}
	line := strings.join(args, " ", context.temp_allocator)
	req, perr := ctrl_feat.control_parse_request(line)
	if perr != .None {
		fmt.eprintfln("term: %s", ctrl_feat.control_parse_error_message(perr))
		return true, 1
	}
	return _control_send_and_report(req)
}

@(private = "file")
_confirm_quit_with_running_programs :: proc(core_client: ^plat_ipc.Client) -> bool {
	a, lerr := plat_ipc.client_call(core_client, proto.MSG_LIST, nil, {timeout = 1000 * time.Millisecond})
	if lerr.kind != .None do return true
	r := plat_ipc.wire_reader(a.body)
	count := int(plat_ipc.wr_u32(&r))
	active_desc := make([dynamic]string, context.temp_allocator)
	for _ in 0..<count {
		row := proto.dec_row(&r)
		if !r.ok do break
		if row.active {
			proc_name := row.process if len(row.process) > 0 else "unknown"
			append(&active_desc, fmt.tprintf("  • [%d] %s (pid %d)", row.id, proc_name, row.pid))
		}
	}
	if len(active_desc) == 0 do return true
	fmt.printfln("Term has %d running program(s):", len(active_desc))
	for line in active_desc do fmt.println(line)
	fmt.print("Quit Term and terminate all? [y/N]: ")
	buf: [64]u8
	n, nerr := os.read(os.stdin, buf[:])
	if nerr != nil || n <= 0 do return false
	ans := strings.to_lower(strings.trim_space(string(buf[:n])))
	return ans == "y" || ans == "yes"
}

@(private = "file")
_parse_quit_args :: proc(args: []string) -> (force, show_help: bool) {
	for a in args {
		switch a {
		case "-h", "--help": return false, true
		case "-f", "--force", "-y", "--all", "-a": force = true
		}
	}
	return force, false
}

// _shutdown_core ends the core and every session in it. A link without the
// local grant (a `term client connect` to another machine) may not: it ends
// only the sessions its principal started (the core refuses the others).
@(private = "file")
_shutdown_core :: proc(core_client: ^plat_ipc.Client, prog: string) {
	defer plat_ipc.client_close(core_client)
	_, err := plat_ipc.client_call(core_client, proto.MSG_SHUTDOWN, nil, {timeout = 2000 * time.Millisecond})
	if err.kind != .Failed || err.code != u8(proto.Fail_Code.Forbidden) do return
	rows, lerr := api.api_ls(core_client, context.temp_allocator)
	if lerr.kind != .None do return
	ended := 0
	for row in rows do if api.api_kill(core_client, row.id).kind == .None do ended += 1
	fmt.printfln("%s: this link may end only the sessions it started: ended %d of %d", prog, ended, len(rows))
}

@(private)
_stop_session_dir :: proc(force: bool, prog: string) -> int {
	dir_buf, at_buf: [256]u8
	_, derr := proto.session_dir(dir_buf[:])
	at, aerr := proto.control_endpoint(at_buf[:])
	if err := derr if derr.kind != .None else aerr; err.kind != .None {
		fmt.eprintfln("%s: cannot use this session dir: %s", prog, plat_ipc.error_message(err) if err.reason == "" else err.reason)
		return 1
	}
	core_client: plat_ipc.Client
	core_running := proto.session_open(&core_client, .Cli, false).kind == .None
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply, rerr := app_control_request(at, "ping", reply_buf[:])
	gui_running := rerr.kind == .None && strings.has_prefix(reply, "ok")
	switch {
	case !core_running && !gui_running:
		fmt.printfln("%s: not running", prog)
	case gui_running && !force:
		if core_running do plat_ipc.client_close(&core_client)
		_, _ = app_control_request(at, "quit", reply_buf[:])
		fmt.println("term: asked the window to quit (it asks before ending running programs).")
	case core_running && !force && !_confirm_quit_with_running_programs(&core_client):
		plat_ipc.client_close(&core_client)
		fmt.println("Cancelled.")
	case:
		if gui_running do _, _ = app_control_request(at, "quit --force", reply_buf[:])
		if core_running do _shutdown_core(&core_client, prog)
		fmt.printfln("%s stopped.", prog)
	}
	return 0
}

// app_cli_quit stops the Term of this session dir (deferred to W1-5/W3-3).
app_cli_quit :: proc(args: []string) -> int {
	force, show_help := _parse_quit_args(args)
	if show_help do return _quit_help()
	return _stop_session_dir(force, "term")
}

@(private = "file")
_quit_help :: proc() -> int {
	fmt.println("usage: term quit [-f|--force]\n")
	fmt.println("Quit the Term of this session dir ($TERM_SESSION_DIR, else the shared one).")
	fmt.println("With a window open, quit asks it: the window lists running programs, default keep running.")
	fmt.println("Options:")
	fmt.println("  -f, --force, -y    End every window, session and tier without asking (= termd stop --all)")
	return 0
}

// app_control_request is ipc.line_call with a short backoff while the .Line
// server sheds load: it answers overload in-band as "err busy\n".
app_control_request :: proc(at: plat_ipc.Endpoint, line: string, out: []u8) -> (reply: string, err: plat_ipc.Error) {
	backoff := 25 * time.Millisecond
	for attempt in 0..<5 {
		reply, err = plat_ipc.line_call(at, line, out)
		if err.kind != .None || reply != "err busy\n" || attempt == 4 do return
		time.sleep(backoff)
		backoff *= 2
	}
	return
}

@(private = "file")
_cli_fail :: proc(err: plat_ipc.Error) -> int {
	if err.kind == .No_Server {
		fmt.eprintln("no window is open: run term")
		return 1
	}
	reason := err.reason if len(err.reason) > 0 else plat_ipc.error_message(err)
	fmt.eprintfln("term: control socket: %s", reason)
	return 1
}
