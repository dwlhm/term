package cli

// `termctl grant allow <file.lua> [--replace]`: validate a term.define file in
// the pure Lua sandbox, compute its absolute expires_at deadline, require OS
// authentication, and atomically write $XDG_CONFIG_HOME/term/grants/<name>.lua
// with mode 0600.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import program "../../features/program"
import osauth "../../platform/osauth"

GRANT_ALLOW_USAGE :: "usage: termctl grant allow <file.lua> [--replace]"

Grant_Auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error)

Grant_Allow_Parse :: struct {
	file:    string,
	replace: bool,
	help:    bool,
	code:    int,
}

app_cli_grant_allow :: proc(args: []string) -> int {
	return app_cli_grant_allow_with_auth(args, _grant_os_auth, nil)
}

app_cli_grant_allow_with_auth :: proc(args: []string, ask: Grant_Auth, data: rawptr) -> int {
	p := _grant_allow_parse(args)
	if p.help do return _grant_allow_help()
	if p.code != EXIT_OK do return p.code

	res := program.contract_load(p.file)
	if !res.ok {
		fmt.eprintfln("termctl grant allow: %s", res.err)
		return EXIT_USAGE
	}
	if !res.has_allow || !grant_contract_has_any(res.contract) {
		fmt.eprintfln("termctl grant allow: %s: missing non-empty 'allow' contract", p.file)
		return EXIT_USAGE
	}

	name := res.name
	if len(name) == 0 {
		name = strings.trim_suffix(filepath.base(p.file), ".lua")
	}
	if problem := grant_name_problem(name); problem != "" {
		fmt.eprintfln("termctl grant allow: %s", problem)
		return EXIT_USAGE
	}

	now := time.to_unix_nanoseconds(time.now())
	if res.has_expires_at && now >= res.expires_at {
		fmt.eprintfln("termctl grant allow: %s: contract already expired", p.file)
		return EXIT_USAGE
	}

	deadline := i64(0)
	if max_dur := grant_contract_max_duration(res.contract); max_dur > 0 {
		deadline = now + i64(max_dur)
		if res.has_expires_at && res.expires_at < deadline {
			deadline = res.expires_at
		}
	} else if res.has_expires_at {
		deadline = res.expires_at
	}

	src := grant_canonical_source(name, res.contract, deadline)
	// Verify the canonical serialization round-trips cleanly before OS auth.
	verify := program.contract_eval(src, fmt.tprintf("@termctl grant allow %s", name))
	if !verify.ok {
		fmt.eprintfln("termctl grant allow: internal validation failed: %s", verify.err)
		return EXIT_ERROR
	}

	path, ok := grant_path(name)
	if !ok do return EXIT_USAGE
	if os.exists(path) && !p.replace {
		fmt.eprintfln("termctl grant allow: %s: exists (use --replace)", name)
		return EXIT_ERROR
	}

	reason := fmt.tprintf("termctl grant allow %s", name)
	_, auth_err := ask(reason, posix.STDIN_FILENO, data)
	if auth_err != .None {
		fmt.eprintfln("termctl grant allow: Auth_Failed (%s)", _grant_auth_text(auth_err))
		return EXIT_REJECTED
	}

	if !grant_write(path, src) {
		fmt.eprintfln("termctl grant allow: cannot write %s", path)
		return EXIT_ERROR
	}
	fmt.printfln("%s (%s)", path, _grant_expiry_text(deadline))
	return EXIT_OK
}

@(private = "file")
_grant_allow_parse :: proc(args: []string) -> (p: Grant_Allow_Parse) {
	for a in args {
		switch {
		case a == "-h" || a == "--help" || a == "help":
			p.help = true
			return
		case a == "--replace":
			p.replace = true
		case strings.has_prefix(a, "-"):
			fmt.eprintfln("termctl grant allow: unknown option %q\n%s", a, GRANT_ALLOW_USAGE)
			p.code = EXIT_USAGE
			return
		case len(p.file) == 0:
			p.file = a
		case:
			fmt.eprintln(GRANT_ALLOW_USAGE)
			p.code = EXIT_USAGE
			return
		}
	}
	if len(p.file) == 0 {
		fmt.eprintln(GRANT_ALLOW_USAGE)
		p.code = EXIT_USAGE
	}
	return
}

@(private = "file")
_grant_allow_help :: proc() -> int {
	fmt.println(GRANT_ALLOW_USAGE)
	fmt.println("\n  Validate a term.define{…} Lua file in the pure sandbox (main is never run),")
	fmt.println("  require OS authentication, and write $XDG_CONFIG_HOME/term/grants/<name>.lua (0600).")
	fmt.println("\n  --replace   overwrite an existing named grant")
	return EXIT_OK
}

@(private)
// _grant_expiry_text names a deadline (Unix ns) in local time with its UTC
// offset, so a grant read on another machine is not misread.
_grant_expiry_text :: proc(deadline: i64) -> string {
	if deadline == 0 do return "always"
	secs := posix.time_t(deadline / 1_000_000_000)
	parts: posix.tm
	buf: [64]u8
	if posix.localtime_r(&secs, &parts) != nil {
		n := posix.strftime(raw_data(buf[:]), len(buf), "%Y-%m-%d %H:%M %z", &parts)
		if n > 0 do return fmt.tprintf("until %s", string(buf[:n]))
	}
	return fmt.tprintf("until %d", i64(secs))
}

@(private)
_grant_auth_text :: proc(err: osauth.Auth_Error) -> string {
	switch err {
	case .Cancelled: return "cancelled"
	case .Unavailable: return "unavailable"
	case .Failed: return "failed"
	case .None: return "none"
	}
	return "none"
}

@(private = "file")
_grant_os_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error) {
	_ = data
	return osauth.osauth_ask(reason, tty)
}
