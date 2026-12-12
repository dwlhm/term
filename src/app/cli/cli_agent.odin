package cli

// Client CLI commands (`termctl`, no GUI needed):
//   termctl new, attach, kill, ls, resize, whoami, read, send, mouse, lease,
//   snapshot, signal, cancel, run, check, program, skill, studio.
// Exit codes: 0 ok · 1 error · 2 bad usage / no session core · 3 timed out.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:sys/posix"
import "core:time"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import codec "../../../packages/ipc/codec"


is_help :: proc(s: string) -> bool {
	return s == "--help" || s == "-h" || s == "help"
}

@(private = "file")
_deprecated_message :: proc(verb: string) -> (string, bool) {
	switch verb {
	case "observe":
		return "observe was removed: use read (--output json)", true
	case "watch", "wait":
		return fmt.tprintf(
			"%s was removed: use read [--tail] --until prompt|running|blocked|idle|finish|exit|idle:<dur>|text:<regex>",
			verb,
		), true
	}
	return "", false
}

// app_cli_termctl dispatches every `termctl` verb, after the global options.
app_cli_termctl :: proc(argv: []string) -> int {
	g, args, ok := termctl_parse_globals(argv)
	if !ok do return EXIT_USAGE
	if code := termctl_apply_globals(g); code != EXIT_OK do return code
	if len(args) == 0 {
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_USAGE
	}
	if is_help(args[0]) do return app_cli_termctl_help(args[1:])
	if len(args) >= 2 && is_help(args[1]) {
		return app_cli_termctl_help([]string{args[0]})
	}
	if args[0] == "-v" || args[0] == "--version" do return print_version()
	switch args[0] {
	case "run":     return app_cli_run(args[1:])
	case "guest":   return app_cli_guest(args[1:])
	case "check":   return app_cli_check(args[1:])
	case "program": return app_cli_program(args[1:])
	case "skill":   return app_cli_skill(args[1:])
	case "studio":  return app_cli_studio(args[1:])
	}
	if msg, is_dep := _deprecated_message(args[0]); is_dep {
		fmt.eprintln(msg)
		return EXIT_ERROR
	}
	if handled, code := _termctl_session_verb(args); handled do return code
	fmt.eprintfln("termctl: unknown verb %q", args[0])
	fmt.eprintfln("verbs: %s", app_session_verb_names())
	return EXIT_USAGE
}

@(private = "file")
_termctl_session_verb :: proc(args: []string) -> (bool, int) {
	switch args[0] {
	case "ls":       return true, app_cli_session_ls(args[1:])
	case "new":      return true, app_cli_agent_new(args[1:], posix.STDIN_FILENO, posix.STDOUT_FILENO)
	case "attach":   return true, app_cli_attach(args[1:], posix.STDIN_FILENO, posix.STDOUT_FILENO)
	case "whoami":   return true, _agent_whoami(args[1:])
	case "read":     return true, app_cli_session_read(args[1:])
	case "send":     return true, app_cli_session_send(args[1:])
	case "mouse":    return true, app_cli_session_mouse(args[1:])
	case "lease":    return true, app_cli_session_lease(args[1:])
	case "snapshot": return true, app_cli_session_snapshot(args[1:])
	case "cancel", "kill", "signal", "resize":
		return _agent_dispatch_target(args)
	}
	return false, EXIT_OK
}

@(private = "file")
_agent_dispatch_target :: proc(args: []string) -> (bool, int) {
	ref, rest, ok := _agent_target(args)
	if !ok do return true, EXIT_ERROR
	c: plat_ipc.Client
	if code := app_agent_open(&c, false); code != EXIT_OK do return true, code
	defer plat_ipc.client_close(&c)
	id, err := app_session_ref(&c, ref)
	if err.code != EXIT_OK do return true, app_session_ref_fail(err)
	switch args[0] {
	case "cancel": return true, app_cli_session_cancel(id, rest)
	case "kill":   return true, _agent_kill(id, rest)
	case "signal": return true, app_cli_agent_signal(id, rest)
	case "resize": return true, app_cli_agent_resize(id, rest)
	}
	return false, EXIT_OK
}

// _agent_target: the session a verb acts on, as an id or a name. Mutating
// verbs always need one; read has its own parser and defaults to this shell.
_agent_target :: proc(args: []string) -> (ref: string, rest: []string, ok: bool) {
	if len(args) >= 2 {
		return args[1], args[2:], true
	}
	fmt.eprintfln("usage: termctl %s <id|name>", args[0])
	return "", nil, false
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
		return EXIT_ERROR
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
		return EXIT_ERROR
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

// app_fail prints why a session link call failed and returns the CLI exit
// code: 0 none, 2 no session core, 3 the core answered Timeout (a wait ran
// out), 130 interrupted, 1 anything else.
app_fail :: proc(err: plat_ipc.Error) -> int {
	#partial switch err.kind {
	case .None:        return EXIT_OK
	case .Interrupted: return EXIT_INTERRUPTED
	}
	fmt.eprintfln("term: %s", rt.error_text(err))
	#partial switch err.kind {
	case .No_Server:
		return EXIT_USAGE
	case .Failed:
		#partial switch proto.Fail_Code(err.code) {
		case .Timeout:                       return EXIT_TIMEOUT
		case .Name_Taken:                    return EXIT_USAGE
		case .Forbidden, .Busy, .Unsupported: return EXIT_REJECTED // docs/SPEC.md §3.4: refused
		}
	}
	return EXIT_ERROR
}
