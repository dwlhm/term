package term

// `term` control subcommands (client side; never creates a window).
// Session verbs served by the core live in cli_agent.odin; this file sends
// `term session attach <id>`, `term show` and `term quit` to the GUI.
// Exit codes: 0 ok · 1 error reply / bad usage / unusable session dir ·
// 4 the session has exited. `term quit` when nothing runs is 0.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"
import ctrl_feat "../../features/control"
import api "../../features/session_api"

@(private = "file")
_control_cli_help :: proc(verb: string) -> bool {
	switch verb {
	case "split":
		fmt.println("usage: term split <right|down> [session_id]\n")
		fmt.println("Split the active window pane and optionally attach a session.")
	case "tab":
		fmt.println("usage: term tab [session_id]\n")
		fmt.println("Open a new tab and optionally attach a session.")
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

// app_run_control_cli: handled = false when args[1] is not "session",
// "show", "quit" or "kill" (normal GUI startup continues). Core verbs go to
// app_cli_agent; attach/show/quit/kill go to the control sockets.
app_run_control_cli :: proc(args: []string) -> (handled: bool, exit_code: int) {
	if len(args) < 2 do return false, 0
	line: string
	switch args[1] {
	case "--help", "-h", "help": return true, app_cli_help()
	case "skill":                return true, app_cli_skill(args[2:])
	case "studio", "top":        return true, app_cli_studio(args[2:])
	case "run":                  return true, app_cli_run(args[2:])
	case "program":              return true, app_cli_program(args[2:])
	case "client":               return true, app_cli_client(args[2:])
	case "transport":            return true, app_cli_transport(args[2:])
	case "quit", "kill":         return true, app_cli_quit(args[1:])
	case "show", "split", "tab":
		if len(args) > 2 && (args[2] == "--help" || args[2] == "-h") {
			return true, _control_cli_help(args[1]) ? 0 : 1
		}
		line = strings.join(args[1:], " ", context.temp_allocator)
	case "session":
		if handled, code := app_cli_agent(args[2:]); handled do return true, code
		line = strings.join(args[2:], " ", context.temp_allocator)
	case: return false, 0
	}
	req, perr := ctrl_feat.control_parse_request(line)
	if perr != .None {
		fmt.eprintfln("term: %s", ctrl_feat.control_parse_error_message(perr))
		return true, 1
	}
	if (args[1] == "session") != (req.verb == .Attach) {
		fmt.eprintln(APP_CLI_USAGE)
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
	force = len(args) > 0 && args[0] == "kill"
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
_shutdown_core :: proc(core_client: ^plat_ipc.Client) {
	defer plat_ipc.client_close(core_client)
	_, err := plat_ipc.client_call(core_client, proto.MSG_SHUTDOWN, nil, {timeout = 2000 * time.Millisecond})
	if err.kind != .Failed || err.code != u8(proto.Fail_Code.Forbidden) do return
	rows, lerr := api.api_ls(core_client, context.temp_allocator)
	if lerr.kind != .None do return
	ended := 0
	for row in rows do if api.api_kill(core_client, row.id).kind == .None do ended += 1
	fmt.printfln("term: this link may end only the sessions it started: ended %d of %d", ended, len(rows))
}

// app_cli_quit stops the Term of this session dir. `term quit` asks its
// window (quit dialog, default keep running) and leaves the core alone;
// without a window it asks on the terminal. `term kill` / -f ends every
// window, session and tier.
app_cli_quit :: proc(args: []string) -> int {
	force, show_help := _parse_quit_args(args)
	if show_help do return _quit_help()
	dir_buf, at_buf: [256]u8
	_, derr := proto.session_dir(dir_buf[:])
	at, aerr := proto.control_endpoint(at_buf[:])
	if err := derr if derr.kind != .None else aerr; err.kind != .None {
		fmt.eprintfln("term: cannot use this session dir: %s", plat_ipc.error_message(err) if err.reason == "" else err.reason)
		return 1
	}
	core_client: plat_ipc.Client
	core_running := proto.session_open(&core_client, .Cli, false).kind == .None
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply, rerr := app_control_request(at, "ping", reply_buf[:])
	gui_running := rerr.kind == .None && strings.has_prefix(reply, "ok")
	switch {
	case !core_running && !gui_running:
		fmt.println("term: not running")
	case gui_running && !force:
		if core_running do plat_ipc.client_close(&core_client)
		_, _ = app_control_request(at, "quit", reply_buf[:])
		fmt.println("term: asked the window to quit (it asks before ending running programs).")
	case core_running && !force && !_confirm_quit_with_running_programs(&core_client):
		plat_ipc.client_close(&core_client)
		fmt.println("Cancelled.")
	case:
		if gui_running do _, _ = app_control_request(at, "quit --force", reply_buf[:])
		if core_running do _shutdown_core(&core_client)
		fmt.println("term stopped.")
	}
	return 0
}

@(private = "file")
_quit_help :: proc() -> int {
	fmt.println("usage: term quit [-f|--force]")
	fmt.println("       term kill\n")
	fmt.println("Quit the Term of this session dir ($TERM_SESSION_DIR, else the shared one).")
	fmt.println("With a window open, quit asks it: the window lists running programs, default keep running.")
	fmt.println("Options:")
	fmt.println("  -f, --force, -y    End every window, session and tier without asking (= term kill)")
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
