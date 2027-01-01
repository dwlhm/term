package term

// `term` window commands: thing, target, action (one pattern with termctl).
//
//   term app reload
//   term view ls [--tree] [--json]
//   term group new [--name n] | ls [--json] | <id|name|.> rename <n> | close
//   term tab new [--group g] [--no-focus] [--session <s> | -- cmd…]
//   term tab <id|title|.> close | detach | select | rename <n> | rename --auto
//            | move --group g | move <n> | ungroup
//   term <session> attach | focus | zoom | detach | close | swap <session>
//            | split [--dir h|v] [--ratio r] [--no-focus] [--session <s> | -- cmd…]
//   term popup new [--title n] [--session <s> | -- cmd…] | ls [--json] | close <id>
//
// The CLI has no grammar of its own: its arguments become one control line
// (control_args_line) that control_parse_request checks before it is sent,
// the same parser Term.app runs. What the CLI does itself: resolve a session
// name through the core, start `-- cmd…` as a new session, print the result.
// A command that shows a session prints that session's id when it succeeds.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import ctrl_feat "../../features/control"
import rt "../../features/session_runtime"
import cli "../cli"

// app_cli_window runs `term <thing> …` (thing = app, view, group, tab or
// popup); peer is where `tab new`'s session lives ("" = this machine).
app_cli_window :: proc(thing: string, args: []string, peer := "") -> int {
	if len(args) > 0 && args[0] == "new" {
		switch thing {
		case "tab":   return _show_session(thing, args, peer)
		case "popup": return _show_session(thing, popup_new_titled(args), peer)
		}
	}
	line := ctrl_feat.control_args_line(_prefixed(thing, args))
	return _run(thing, line, print_body = true)
}

// app_cli_session runs `term <session> <verb> …`; peer is the linked
// machine the session lives on ("" = this one).
app_cli_session :: proc(ref: string, args: []string, peer := "") -> int {
	if len(args) == 0 {
		fmt.eprintfln("term: what should %s do? attach, focus, zoom, detach, close, swap or split (term --help)", ref)
		return cli.EXIT_USAGE
	}
	if cli.is_help(args[0]) do return app_cli_help({"<session>"})
	// Bad usage is refused before any name is looked up, so the answer does not depend on which
	// sessions run. Ids stand in for the names; _show_session checks split's own line.
	if args[0] != "split" {
		probe := []string{"swap", "1"} if args[0] == "swap" && len(args) == 2 else args
		if !_line_ok("session", ctrl_feat.control_args_line(_joined({"session", "."}, probe))) do return cli.EXIT_USAGE
	}
	id, code := _session_ref(ref, peer)
	if code != cli.EXIT_OK do return code
	target := fmt.tprintf("%d", id) if id > 0 else "."
	if args[0] == "split" do return _show_session("session", _prefixed(target, args), peer)
	words := args
	if args[0] == "swap" && len(args) == 2 {
		other, ocode := _session_ref(args[1], peer)
		if ocode != cli.EXIT_OK do return ocode
		words = []string{"swap", fmt.tprintf("%d", other)}
	}
	print := args[0] == "attach"
	head := []string{"session", target} if peer == "" else []string{"session", target, "--peer", peer}
	rc := _run("session", ctrl_feat.control_args_line(_joined(head, words)), print_body = false)
	if rc == cli.EXIT_OK && print && id > 0 do fmt.println(id)
	return rc
}

// popup_new_titled names a popup after its command (`new -- /bin/htop`: htop) when args, those of
// `popup new`, give it no --title.
popup_new_titled :: proc(args: []string) -> []string {
	for a, i in args {
		if a == "--title" do return args
		if a != "--" do continue
		if i + 1 >= len(args) do return args
		name := filepath.base(args[i + 1])
		return _joined({args[0], "--title", name}, args[1:])
	}
	return args
}

// _show_session runs `tab new …`, `popup new …` or `session <s> split …`: the session it
// shows is --session's (resolved), else `-- cmd…` (or a shell) started now;
// its id is printed.
@(private = "file")
_show_session :: proc(thing: string, args: []string, peer: string) -> int {
	cmd_at := -1
	for a, i in args do if a == "--" { cmd_at = i; break }
	opts := args[:cmd_at] if cmd_at >= 0 else args
	words := make([dynamic]string, context.temp_allocator)
	sid: u32
	for i := 0; i < len(opts); i += 1 {
		if opts[i] != "--session" || i + 1 >= len(opts) {
			append(&words, opts[i])
			continue
		}
		code: int
		if sid, code = _session_ref(opts[i + 1], peer); code != cli.EXIT_OK do return code
		if sid == 0 {
			why := "names no session of a peer (it is this machine's)" if peer != "" else "needs to run inside a term session"
			fmt.eprintfln("term %s: --session . %s", thing, why)
			return cli.EXIT_USAGE
		}
		i += 1
	}
	if sid > 0 && cmd_at >= 0 {
		fmt.eprintfln("term %s: --session and -- cmd… cannot both be given", thing)
		return cli.EXIT_USAGE
	}
	// Check the line before a program is started for it.
	probe := ctrl_feat.control_args_line(_prefixed(thing, words[:]))
	if _, perr := ctrl_feat.control_parse_request(probe); perr != .None {
		fmt.eprintfln("term %s: %s", thing, ctrl_feat.control_parse_error_message(perr))
		return cli.EXIT_USAGE
	}
	started := sid == 0
	// Check the GUI before starting a program so nothing is left running in
	// the background when Term.app is unavailable.
	if ready, _ := app_ensure_running(); !ready {
		if started {
			fmt.eprintfln("term %s: Term.app is unreachable (use 'termctl new' for a background session)", thing)
		} else {
			fmt.eprintfln("term %s: Term.app is unreachable", thing)
		}
		return cli.EXIT_USAGE
	}
	if started {
		spec: proto.Spawn_Msg
		spawn_args := args[cmd_at:] if cmd_at >= 0 else []string{}
		if !cli.app_cli_parse_new(spawn_args, &spec) {
			fmt.eprintfln("term %s: cannot parse the command after --", thing)
			return cli.EXIT_USAGE
		}
		c: plat_ipc.Client
		if err := api.api_open(&c, start = true); err.kind != .None do return cli.app_fail(err)
		defer plat_ipc.client_close(&c)
		id, nerr := api.api_new(&c, &spec)
		if nerr.kind != .None do return cli.app_fail(nerr)
		sid = id
	}
	append(&words, "--session", fmt.tprintf("%d", sid))
	if peer != "" {
		if thing == "session" do inject_at(&words, 1, "--peer", peer) // session <s> --peer p split …
		else do append(&words, "--peer", peer)
	}
	rc := _run(thing, ctrl_feat.control_args_line(_prefixed(thing, words[:])), print_body = false)
	if rc == cli.EXIT_OK do fmt.println(sid)
	else if started do fmt.eprintfln("term %s: session %d was started and keeps running (termctl %d kill ends it)", thing, sid, sid)
	return rc
}

// _session_ref: a session's id from its id or name through the core (the
// peer's, which app_cli_peer aimed this process at); "." is this shell's
// session ($TERM_SESSION_ID), or 0 (the focused pane's) outside one or with a
// peer (the shell's id is this machine's).
@(private = "file")
_session_ref :: proc(ref, peer: string) -> (id: u32, code: int) {
	if ref == "." {
		self_id, inside := cli.app_agent_self_id()
		return self_id if inside && peer == "" else 0, cli.EXIT_OK
	}
	return cli.app_session_ref_cli(ref)
}

@(private = "file")
_joined :: proc(a, b: []string) -> []string {
	out := make([]string, len(a) + len(b), context.temp_allocator)
	copy(out, a)
	copy(out[len(a):], b)
	return out
}

// _line_ok checks line with the protocol's parser and prints why it is refused.
@(private = "file")
_line_ok :: proc(what, line: string) -> bool {
	_, perr := ctrl_feat.control_parse_request(line)
	if perr != .None do fmt.eprintfln("term %s: %s (term --help)", what, ctrl_feat.control_parse_error_message(perr))
	return perr == .None
}

// _run checks line, sends it, prints the answer's body when asked, and maps a
// refusal to the exit code termctl uses.
@(private = "file")
_run :: proc(what, line: string, print_body: bool) -> int {
	if !_line_ok(what, line) do return cli.EXIT_USAGE
	body, ok, code, msg := app_send_ctl(line)
	if !ok {
		fmt.eprintfln("term %s: %s", what, msg)
		return app_ctl_exit_code(code)
	}
	if print_body do fmt.print(body)
	return cli.EXIT_OK
}

@(private = "file")
_prefixed :: proc(head: string, rest: []string) -> []string {
	out := make([]string, len(rest) + 1, context.temp_allocator)
	out[0] = head
	copy(out[1:], rest)
	return out
}

// app_ctl_exit_code: a refusal from Term.app as termctl's exit codes: 1 the
// target is not there or it failed, 2 an ambiguous or refused request (or no
// Term.app), 3 timeout, 4 the session ended.
app_ctl_exit_code :: proc(code: ctrl_feat.Control_Err_Code) -> int {
	switch code {
	case .Bad_Request, .GUI_Unavailable: return cli.EXIT_USAGE
	case .Not_Found, .Internal:          return cli.EXIT_ERROR
	case .Timeout:                       return cli.EXIT_TIMEOUT
	case .Exited:                        return cli.EXIT_EXITED
	}
	return cli.EXIT_ERROR
}

// app_send_ctl sends one request to the running Term.app (starting it when
// none runs); code is set when ok is false.
app_send_ctl :: proc(cmd: string) -> (body: string, ok: bool, code: ctrl_feat.Control_Err_Code, message: string) {
	ready, _ := app_ensure_running()
	if !ready do return "", false, .GUI_Unavailable, "Term.app is unreachable"
	at_buf: [256]u8
	at, aerr := rt.control_endpoint(at_buf[:])
	if aerr.kind != .None do return "", false, .GUI_Unavailable, "control endpoint error"
	reply_buf: [rt.CONTROL_MAX_REPLY]u8
	reply, err := ctrl_feat.control_request(at, cmd, reply_buf[:])
	if err.kind != .None do return "", false, .Internal, "control request failed"
	w_ok, r_code, r_msg, r_body, well_formed := ctrl_feat.control_split_reply(reply)
	if !well_formed do return "", false, .Internal, "malformed reply from Term.app"
	// The reply lives in reply_buf, this frame's: copy what is returned.
	if !w_ok {
		parsed, known := ctrl_feat.control_err_code_parse(r_code)
		return "", false, parsed if known else .Internal, strings.clone(r_msg, context.temp_allocator)
	}
	return strings.clone(r_body, context.temp_allocator), true, {}, ""
}
