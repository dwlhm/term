package cli

// `termctl new [-it] [-d dir] [-s COLSxROWS] [-e KEY=VAL]… [--notify id|name|self] [--clean-env] [-- prog args…]`:
// the core creates the session and the CLI prints its id, or with -it shows
// it on this terminal (termctl attach). Without a program the session runs
// $SHELL; -e entries win over the inherited environment, and --clean-env
// inherits only the user, locale, paths and Term's own variables.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import decimal "../../../packages/decimal"
import client_vt "../../features/client_vt"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"

@(private = "file")
NEW_DEFAULT_SIZE :: proto.Size_Msg{cols = 120, rows = 36}

@(private = "file")
NEW_MSG_BYTES :: 64 * 1024

// NEW_INTERACTIVE: `new -it`, as `docker run -it`.
NEW_INTERACTIVE :: "-it"

// New_Only: what `termctl new` takes beyond the spawn; other builders of a
// spawn (term tab new, term pane split) take none of it.
New_Only :: struct {
	notify:      string, // --notify ref, resolved once the core client is open
	interactive: bool,   // -it
}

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
// only is given by `termctl new` alone; other builders leave it nil.
app_cli_parse_new :: proc(args: []string, spec: ^proto.Spawn_Msg, only: ^New_Only = nil) -> bool {
	spec^ = {
		cwd = os.get_env("PWD", context.temp_allocator),
		size = NEW_DEFAULT_SIZE,
	}
	rest := args
	for len(rest) > 0 && rest[0] != "--" {
		if rest[0] == "--clean-env" {
			_add_env(spec, rt.SESSION_ENV_CLEAN) or_return
			rest = rest[1:]
			continue
		}
		if rest[0] == NEW_INTERACTIVE {
			if only == nil do return false
			only.interactive = true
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
			if only == nil do return false
			only.notify = _parse_notify(rest[1]) or_return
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

// app_cli_agent_new: `termctl new`; -it shows the session on the terminal
// in_fd/out_fd, which is checked before the session is made.
app_cli_agent_new :: proc(args: []string, in_fd, out_fd: posix.FD) -> int {
	spec: proto.Spawn_Msg
	only: New_Only
	if !app_cli_parse_new(args, &spec, &only) {
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_ERROR
	}
	if only.interactive && !posix.isatty(in_fd) do return attach_exit(.No_Terminal, {}, 0)
	c: plat_ipc.Client
	if err := api.api_open(&c, start = true); err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)

	notify: u32
	if len(only.notify) > 0 {
		ref_err: Session_Ref_Error
		notify, ref_err = app_session_ref(&c, only.notify)
		if ref_err.code != EXIT_OK do return app_session_ref_fail(ref_err)
	}
	id, err := api.api_new(&c, &spec, notify = notify)
	if err.kind != .None do return app_fail(err)
	if !only.interactive {
		fmt.println(id)
		return EXIT_OK
	}
	plat_ipc.client_close(&c)
	end, aerr := client_vt.client_vt_run(id, in_fd, out_fd)
	return attach_exit(end, aerr, id)
}
