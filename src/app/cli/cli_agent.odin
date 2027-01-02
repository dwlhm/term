package cli

// Client CLI commands (`termctl`, no GUI needed):
//   Global:  new, ls, status, whoami, peer, grant, daemon, program, docs, help, kill
//   Session: termctl <id|name|.> <attach|read|send|mouse|snapshot|lease|cancel|signal|resize|kill>
// Exit codes: 0 ok · 1 error · 2 bad usage / no session core · 3 timed out · 4 exited · 5 rejected.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import wait "../../../packages/wait"
import "core:time"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"

// 11 reserved global verbs (docs/internal/TERMCTL_SPEC.md §2); forbidden as `new --name`.
RESERVED_GLOBAL_VERBS :: [?]string{
	"new", "ls", "status", "whoami", "peer",
	"grant", "daemon", "program", "docs", "help", "kill",
}

// is_reserved_global_verb reports whether s is one of the 11 top-level verbs.
is_reserved_global_verb :: proc(s: string) -> bool {
	for v in RESERVED_GLOBAL_VERBS {
		if s == v do return true
	}
	return false
}

// TERM_WINDOW_VERBS: the first words of `term` (the GUI's CLI) that are no
// session; `term <session> …` reads every other first word as one. "attach"
// and "pane" are its old forms, refused with the new ones.
TERM_WINDOW_VERBS :: [?]string{"app", "view", "group", "tab", "popup", "help", "client", "attach", "pane"}

// is_reserved_session_name reports whether name cannot be used for `new
// --name`: a verb of termctl or of term would hide the session behind it.
is_reserved_session_name :: proc(name: string) -> bool {
	if len(name) == 0 || strings.has_prefix(name, "-") || name == "." || is_reserved_global_verb(name) do return true
	for v in TERM_WINDOW_VERBS do if name == v do return true
	return false
}

is_help :: proc(s: string) -> bool {
	return s == "--help" || s == "-h" || s == "help"
}

@(private = "file")
_is_session_action :: proc(s: string) -> bool {
	switch s {
	case "attach", "read", "wait", "send", "mouse", "snapshot",
	     "lease", "cancel", "signal", "resize", "kill":
		return true
	}
	return false
}

// app_cli_termctl dispatches every `termctl` command, after global options.
app_cli_termctl :: proc(argv: []string) -> int {
	g, args, ok := termctl_parse_globals(argv)
	if !ok do return EXIT_USAGE
	if code := termctl_apply_globals(g); code != EXIT_OK do return code
	if len(args) == 0 {
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_USAGE
	}
	if is_help(args[0]) do return app_cli_termctl_help(args[1:])
	if args[0] == "-v" || args[0] == "--version" do return print_version()

	// 1. Reserved global verbs
	if is_reserved_global_verb(args[0]) {
		if len(args) >= 2 && is_help(args[1]) {
			return app_cli_termctl_help([]string{args[0]})
		}
		switch args[0] {
		case "new":     return app_cli_agent_new(args[1:], wait.std_stream(.In), wait.std_stream(.Out))
		case "ls":      return app_cli_session_ls(args[1:])
		case "status":
			if rt.session_peer() != "" {
				fmt.eprintln("termctl status: cannot be used with --peer / TERM_PEER (local daemon only)")
				return EXIT_USAGE
			}
			return app_cli_status(args[1:])
		case "whoami":  return _agent_whoami(args[1:])
		case "grant":
			if rt.session_peer() != "" {
				fmt.eprintln("termctl grant: cannot be used with --peer / TERM_PEER (local daemon only)")
				return EXIT_USAGE
			}
			return app_cli_grant(args[1:])
		case "daemon":
			if rt.session_peer() != "" {
				fmt.eprintln("termctl daemon: cannot be used with --peer / TERM_PEER (local daemon only)")
				return EXIT_USAGE
			}
			return app_cli_daemon(args[1:])
		case "program": return app_cli_program(args[1:])
		case "docs":    return app_cli_docs(args[1:])
		case "kill":    return app_cli_kill_exited(args[1:])
		case "peer":
			if rt.session_peer() != "" {
				fmt.eprintln("termctl peer: cannot be used with --peer / TERM_PEER (local owner only)")
				return EXIT_USAGE
			}
			return app_cli_peer(args[1:])
		}
	}

	// 2. Reject unknown global flags (anything starting with '-')
	if strings.has_prefix(args[0], "-") {
		fmt.eprintfln("termctl: unknown option %q", args[0])
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_USAGE
	}

	// 3. Convenience: `termctl <action> --help` shows help for that session action
	if len(args) >= 2 && is_help(args[1]) && _is_session_action(args[0]) {
		return app_cli_termctl_help([]string{args[0]})
	}

	// 4. Per-session dispatch: `termctl <id|name|.> <action> [args...]`
	if len(args) < 2 {
		fmt.eprintfln("termctl: missing action for session %q", args[0])
		fmt.eprintfln("actions: %s", app_session_action_names())
		return EXIT_USAGE
	}
	ref, action, rest := args[0], args[1], args[2:]
	if len(rest) >= 1 && is_help(rest[0]) && _is_session_action(action) {
		return app_cli_termctl_help([]string{action})
	}
	return _dispatch_session_action(ref, action, rest)
}

@(private = "file")
_dispatch_session_action :: proc(ref, action: string, rest: []string) -> int {
	switch action {
	case "attach":   return app_cli_attach(ref, rest, wait.std_stream(.In), wait.std_stream(.Out))
	case "read":     return app_cli_session_read(ref, rest)
	case "wait":     return app_cli_session_wait(ref, rest)
	case "send":     return app_cli_session_send(ref, rest)
	case "mouse":    return app_cli_session_mouse(ref, rest)
	case "snapshot": return app_cli_session_snapshot(ref, rest)
	case "lease":    return app_cli_session_lease(ref, rest)
	case "cancel", "kill", "signal", "resize":
		return _agent_dispatch_target(ref, action, rest)
	}
	fmt.eprintfln("termctl: unknown session action %q", action)
	fmt.eprintfln("actions: %s", app_session_action_names())
	return EXIT_USAGE
}

@(private = "file")
_agent_dispatch_target :: proc(ref, action: string, rest: []string) -> int {
	// Validate argument syntax before contacting core when possible.
	switch action {
	case "kill":
		if len(rest) != 0 do return app_session_usage("kill")
	case "signal":
		if _, ok := app_cli_parse_signal(rest[0] if len(rest) == 1 else ""); !ok {
			fmt.eprintln("unknown signal")
			return EXIT_USAGE
		}
	case "resize":
		if _, ok := app_cli_parse_size(rest[0] if len(rest) == 1 else ""); !ok {
			fmt.eprintln("size is COLSxROWS within 2x1..1000x500")
			return EXIT_USAGE
		}
	case "cancel":
		if _, ok := _cancel_parse_args(rest); !ok do return EXIT_USAGE
	}
	if ref == "." {
		if _, inside := app_agent_self_id(); !inside {
			fmt.eprintln("termctl: '.' requires $TERM_SESSION_ID (not inside a term session)")
			return EXIT_USAGE
		}
	}
	c: plat_ipc.Client
	if code := app_agent_open(&c, false); code != EXIT_OK do return code
	defer plat_ipc.client_close(&c)
	id, err := app_session_ref(&c, ref)
	if err.code != EXIT_OK do return app_session_ref_fail(err)
	switch action {
	case "cancel": return app_cli_session_cancel(id, rest)
	case "kill":   return _agent_kill(id, rest)
	case "signal": return app_cli_agent_signal(id, rest)
	case "resize": return app_cli_agent_resize(id, rest)
	}
	return EXIT_USAGE
}

// app_agent_self_id is the session this process runs in ($TERM_SESSION_ID).
app_agent_self_id :: proc() -> (u32, bool) {
	return api.api_parse_id(os.get_env(rt.SESSION_ID_ENV, context.temp_allocator))
}

@(private = "file")
_agent_verify_session :: proc(id: u32) -> int {
	c: plat_ipc.Client
	if err := rt.session_open(&c, .Cli, false); err.kind != .None {
		if err.kind == .No_Server {
			fmt.eprintln("no term session is running")
			return EXIT_USAGE
		}
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)

	buf: [32]u8
	w := codec.wire_writer(buf[:])
	proto.enc_snapshot_req(&w, {id = id, history = 0, since = -1})
	_, err := plat_ipc.client_call(
		&c, proto.MSG_SNAPSHOT,
		codec.wire_bytes_written(&w), {timeout = 2 * time.Second},
	)
	if err.kind == .Failed && proto.Fail_Code(err.code) == .Not_Found {
		fmt.eprintfln("no session %d", id)
		return EXIT_ERROR
	}
	return EXIT_OK
}

_agent_whoami :: proc(args: []string) -> int {
	if len(args) != 0 {
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_USAGE
	}
	id, inside := app_agent_self_id()
	if !inside {
		fmt.eprintln("not inside a term session")
		return EXIT_ERROR
	}
	if code := _agent_verify_session(id); code != EXIT_OK {
		return code
	}
	fmt.println(id)
	return EXIT_OK
}

@(private = "file")
_agent_kill :: proc(id: u32, args: []string) -> int {
	if len(args) != 0 {
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_ERROR
	}
	c: plat_ipc.Client
	if err := api.api_open(&c, false); err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)
	return app_fail(api.api_kill(&c, id))
}

// app_cli_kill_exited: `termctl kill --exited` removes every exited session
// and prints each removed id; one that fails is reported and the rest still
// go (exit code: the first failure's).
app_cli_kill_exited :: proc(args: []string) -> int {
	if len(args) != 1 || args[0] != "--exited" {
		fmt.eprintln("usage: termctl kill --exited   (one session: termctl <id|name|.> kill)")
		return EXIT_USAGE
	}
	c: plat_ipc.Client
	// No local core is no session to remove; no link to a peer is an error.
	if err := api.api_open(&c, false); err.kind == .No_Server && rt.session_peer() == "" {
		return EXIT_OK
	} else if err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)
	rows, err := api.api_ls(&c, context.temp_allocator)
	if err.kind != .None do return app_fail(err)
	code := EXIT_OK
	for row in rows {
		if row.state != .Exit do continue
		if kerr := api.api_kill(&c, row.id); kerr.kind != .None {
			fmt.eprintfln("termctl kill: session %d: %s", row.id, rt.error_text(kerr))
			if code == EXIT_OK do code = app_fail_code(kerr)
			continue
		}
		fmt.println(row.id)
	}
	return code
}

// app_agent_open connects c to the session core (start: a new session may
// start one). 0, or the exit code with the reason printed.
app_agent_open :: proc(c: ^plat_ipc.Client, start: bool) -> int {
	return app_fail(rt.session_open(c, .Cli, start))
}

// app_agent_call opens a connection, sends one request and closes; the
// answer body is copied to the temp allocator. code is the exit code.
app_agent_call :: proc(
	kind: u8,
	body: []u8,
	opts := plat_ipc.Call_Opts{},
	start := false,
) -> (answer: []u8, code: int) {
	c: plat_ipc.Client
	if code = app_agent_open(&c, start); code != EXIT_OK do return
	defer plat_ipc.client_close(&c)
	return app_agent_call_on(&c, kind, body, opts)
}

app_agent_call_on :: proc(
	c: ^plat_ipc.Client,
	kind: u8,
	body: []u8,
	opts := plat_ipc.Call_Opts{},
) -> (answer: []u8, code: int) {
	a, err := plat_ipc.client_call(c, kind, body, opts)
	if err.kind != .None do return nil, app_fail(err)
	return slice.clone(a.body, context.temp_allocator), EXIT_OK
}

// app_agent_request_ok sends one request answered OK or FAIL.
app_agent_request_ok :: proc(kind: u8, payload: []u8) -> int {
	_, code := app_agent_call(kind, payload)
	return code
}

// app_fail prints why a session link call failed and returns its exit code
// (app_fail_code).
app_fail :: proc(err: plat_ipc.Error) -> int {
	if err.kind != .None && err.kind != .Interrupted do fmt.eprintfln("term: %s", rt.error_text(err))
	return app_fail_code(err)
}

// app_fail_code is the CLI exit code for a session link call's error: 0
// none, 2 no session core, 3 the core answered Timeout (a wait ran out), 5
// refused, 130 interrupted, 1 anything else.
app_fail_code :: proc(err: plat_ipc.Error) -> int {
	#partial switch err.kind {
	case .None:        return EXIT_OK
	case .Interrupted: return EXIT_INTERRUPTED
	case .No_Server:
		return EXIT_USAGE
	case .Busy, .Permission_Denied:
		return EXIT_REJECTED
	case .Failed:
		#partial switch proto.Fail_Code(err.code) {
		case .Timeout:                       return EXIT_TIMEOUT
		case .Name_Taken:                    return EXIT_USAGE
		case .Forbidden, .Busy, .Unsupported: return EXIT_REJECTED // docs/internal/TERMCTL_SPEC.md §5: refused
		}
	}
	return EXIT_ERROR
}
