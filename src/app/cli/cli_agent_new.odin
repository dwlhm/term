package cli

// `termctl new [-a | --attach] [--name <nama>] [-d <dir>] [-s <COLSxROWS>]
// [-e K=V]… [--clean-env] [--contract <file.lua>] [--as <nama>] [-- <cmd...>]`:
// the core creates the session and the CLI prints its id, or with -a/--attach
// attaches this terminal. Without a program the session runs $SHELL -l;
// -e entries win over the inherited environment, and --clean-env inherits
// only the user, locale, paths and Term's own variables. --contract confines
// the session using the `allow` block of a `term.define{…}` file as --as
// (default: `name` in the file, or the program's basename).

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import decimal "../../../packages/decimal"
import client_vt "../../features/client_vt"
import api "../../features/session_api"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import wait "../../../packages/wait"

@(private = "file")
NEW_DEFAULT_SIZE :: proto.Size_Msg{cols = 120, rows = 36}

// New_Only: what `termctl new` takes beyond the spawn; other builders of a
// spawn (term tab new, term <session> split) take none of it.
New_Only :: struct {
	attach:   bool,   // -a / --attach
	contract: string, // --contract: a term.define file confining the session
	as_name:  string, // --as: the confined session's principal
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
		if rest[0] == "-a" || rest[0] == "--attach" {
			if only == nil do return false
			only.attach = true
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
			if is_reserved_session_name(rest[1]) {
				fmt.eprintfln("termctl new: %q is a reserved name and cannot be used with --name", rest[1])
				return false
			}
			spec.name = rest[1]
		case "--contract", "--as":
			if only == nil do return false
			switch rest[0] {
			case "--contract": only.contract = rest[1]
			case "--as":       only.as_name = rest[1]
			}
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

// app_cli_agent_new: `termctl new`; -a/--attach shows the session on the
// terminal in_fd/out_fd, which is checked before the session is made.
app_cli_agent_new :: proc(args: []string, in_fd, out_fd: posix.FD) -> int {
	spec: proto.Spawn_Msg
	only: New_Only
	if !app_cli_parse_new(args, &spec, &only) {
		fmt.eprintln(APP_CLI_USAGE)
		return EXIT_USAGE
	}
	confine: proto.Create_Request
	if len(only.contract) > 0 {
		contract_name: string
		code: int
		confine.contract, contract_name, code = confine_resolve("new", only.contract)
		if code != EXIT_OK do return code
		confine.confine = true
		if len(only.as_name) > 0 {
			confine.principal = only.as_name
		} else if len(contract_name) > 0 {
			confine.principal = contract_name
		} else {
			confine.principal = filepath.base(spec.argv[0])
		}
	} else if len(only.as_name) > 0 {
		fmt.eprintln("termctl new: --as requires --contract <file.lua>")
		return EXIT_USAGE
	}
	if only.attach && !posix.isatty(in_fd) do return attach_exit(.No_Terminal, {}, 0)
	c: plat_ipc.Client
	if err := api.api_open(&c, start = true); err.kind != .None {
		return app_fail(err)
	}
	defer plat_ipc.client_close(&c)

	id, err := api.api_new(&c, &spec, confine)
	if err.kind != .None do return app_fail(err)
	if !only.attach {
		fmt.println(id)
		return EXIT_OK
	}
	plat_ipc.client_close(&c)
	in_s := wait.Stream{_raw = uintptr(in_fd) + 1} if in_fd >= 0 else {}
	out_s := wait.Stream{_raw = uintptr(out_fd) + 1} if out_fd >= 0 else {}
	end, aerr := client_vt.client_vt_run(id, in_s, out_s)
	return attach_exit(end, aerr, id)
}
