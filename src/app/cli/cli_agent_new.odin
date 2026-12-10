package cli

// `termctl new [-d dir] [-s COLSxROWS] [-e KEY=VAL]… [--notify id|name|self] [--clean-env] [-- prog args…]`:
// the core creates the session and the CLI prints its id. Without a program
// the session runs $SHELL; -e entries win over the inherited environment, and
// --clean-env inherits only the user, locale, paths and Term's own variables.

import "core:fmt"
import "core:os"
import "core:strings"
import decimal "../../../packages/decimal"
import api "../../features/session_api"
import proto "../../features/session_proto"
import plat_ipc "../../../packages/ipc"

@(private = "file")
NEW_DEFAULT_SIZE :: proto.Size_Msg{cols = 120, rows = 36}

@(private = "file")
NEW_MSG_BYTES :: 64 * 1024

@(private = "file")
_parse_new_dir :: proc(raw: string) -> (dir: string, ok: bool) {
	dir = raw
	if strings.has_prefix(dir, "~/") {
		home := os.get_env("HOME", context.temp_allocator)
		if len(home) > 0 {
			dir = strings.concatenate({home, dir[1:]}, context.temp_allocator)
		}
	}
	if !os.is_dir(dir) {
		fmt.eprintln("no such directory")
		return "", false
	}
	return dir, true
}

@(private = "file")
_add_env :: proc(spec: ^proto.Spawn_Msg, entry: string) -> bool {
	if spec.envc == proto.STREAM_MAX_ENV do return false
	spec.env[spec.envc] = entry
	spec.envc += 1
	return true
}

// _parse_notify reads --notify <id|name|self>. `self` is the calling
// session's own id; the ref is resolved once the core client is open.
@(private = "file")
_parse_notify :: proc(raw: string) -> (ref: string, ok: bool) {
	if raw != "self" do return raw, len(raw) > 0
	ref = os.get_env("TERM_SESSION_ID", context.temp_allocator)
	if len(ref) == 0 {
		fmt.eprintln("--notify self needs TERM_SESSION_ID")
		return "", false
	}
	return ref, true
}

// app_cli_parse_new fills spec from the `new` arguments; false on bad usage.
// notify is set only by `termctl new`; other builders leave it nil.
app_cli_parse_new :: proc(args: []string, spec: ^proto.Spawn_Msg, notify: ^string = nil) -> bool {
	spec^ = {
		cwd = os.get_env("PWD", context.temp_allocator),
		size = NEW_DEFAULT_SIZE,
	}
	rest := args
	for len(rest) > 0 && rest[0] != "--" {
		if rest[0] == "--clean-env" {
			_add_env(spec, proto.SESSION_ENV_CLEAN) or_return
			rest = rest[1:]
			continue
		}
		if len(rest) < 2 do return false
		switch rest[0] {
		case "-d":
			spec.cwd = _parse_new_dir(rest[1]) or_return
		case "-s":
			spec.size = app_cli_parse_size(rest[1]) or_return
		case "-e":
			if strings.index_byte(rest[1], '=') <= 0 {
				fmt.eprintln("-e takes K=V")
				return false
			}
			_add_env(spec, rest[1]) or_return
		case "--name":
			spec.name = rest[1]
		case "--notify":
			if notify == nil do return false
			notify^ = _parse_notify(rest[1]) or_return
		case: return false
		}
		rest = rest[2:]
	}
	if len(rest) > 1 {
		if len(rest) - 1 > proto.STREAM_MAX_ARGV do return false
		spec.argc = len(rest) - 1
		for i in 0..<spec.argc do spec.argv[i] = rest[i + 1]
	} else {
		shell := os.get_env("SHELL", context.temp_allocator)
		spec.argv[0] = shell if len(shell) > 0 else "/bin/sh"
		spec.argv[1] = "-l"
		spec.argc = 2
	}
	return true
}

// app_cli_parse_size parses COLSxROWS within 2x1..1000x500 (spec 4.5, N7, R3).
app_cli_parse_size :: proc(s: string) -> (size: proto.Size_Msg, ok: bool) {
	x := strings.index_byte(s, 'x')
	if x <= 0 do return {}, false
	cols := decimal.parse_u32(s[:x]) or_return
	rows := decimal.parse_u32(s[x + 1:]) or_return
	if cols < 2 || cols > 1000 || rows < 1 || rows > 500 do return {}, false
	return {cols = u16(cols), rows = u16(rows)}, true
}

app_cli_agent_new :: proc(args: []string) -> int {
	if len(args) > 0 && args[0] == "--endpoint" {
		fmt.eprintln(
			"--endpoint was removed: use termctl tell/next on a session",
		)
		return EXIT_ERROR
	}
	spec: proto.Spawn_Msg
	notify_ref: string
	if !app_cli_parse_new(args, &spec, &notify_ref) {
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_ERROR
	}
	c: plat_ipc.Client
	if err := api.api_open(&c, start = true); err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)

	notify: u32
	if len(notify_ref) > 0 {
		ref_err: Session_Ref_Error
		notify, ref_err = app_session_ref(&c, notify_ref)
		if ref_err.code != EXIT_OK do return app_session_ref_fail(ref_err)
	}
	id, err := api.api_new(&c, &spec, notify = notify)
	if err.kind != .None do return app_fail(err)
	fmt.println(id)
	return EXIT_OK
}
