package term

// `termd grant allow <nama>`: build a contract from --class, ask the owner,
// then write it as the owner's named grant file. Auth comes before the write.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import program "../../features/program"
import proto "../../features/session_proto"
import osauth "../../platform/osauth"

Grant_Auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error)

Grant_Allow_Parse :: struct {
	name:            string,
	classes:         []string,
	for_d:           string,
	always:          bool,
	replace:         bool,
	sessions:        []u32,
	unlink_sessions: []u32,
	help:            bool,
	code:            int,
}

app_cli_grant_allow :: proc(args: []string) -> int {
	return app_cli_grant_allow_with_auth(args, _grant_os_auth, nil)
}

app_cli_grant_allow_with_auth :: proc(args: []string, ask: Grant_Auth, data: rawptr) -> int {
	return app_cli_grant_allow_with_io(args, ask, data, _grant_core_sessions, nil)
}

app_cli_grant_allow_with_io :: proc(args: []string, ask: Grant_Auth, ask_data: rawptr, list: Grant_Session_List, list_data: rawptr) -> int {
	p := _grant_allow_parse(args)
	if p.help do return _grant_allow_help()
	if p.code != 0 do return p.code
	if problem := grant_name_problem(p.name); problem != "" {
		fmt.eprintfln("termd grant allow: %s", problem)
		return 2
	}
	if len(p.sessions) > 0 || len(p.unlink_sessions) > 0 {
		if p.for_d != "" || p.always || p.replace || len(p.classes) > 0 {
			fmt.eprintln("termd grant allow: --session/--unlink-session cannot be combined with --class, --for, --always, or --replace")
			return 2
		}
		return app_cli_grant_link(p, ask, ask_data, list, list_data)
	}
	return _grant_allow_create(p, ask, ask_data)
}

@(private = "file")
_grant_allow_create :: proc(p: Grant_Allow_Parse, ask: Grant_Auth, data: rawptr) -> int {
	if p.for_d != "" && p.always {
		fmt.eprintln("termd grant allow: --for and --always cannot be combined")
		return 2
	}
	duration := time.Duration(24 * time.Hour)
	if !p.always && p.for_d != "" {
		ok := false
		duration, ok = proto.parse_duration(p.for_d)
		if !ok {
			fmt.eprintfln("termd grant allow: invalid duration %q", p.for_d)
			return 2
		}
	}
	expiry := proto.format_duration(duration)
	if p.always do expiry = "never"; else if p.for_d == "" do expiry = "24h"
	deadline := i64(0)
	if !p.always do deadline = time.to_unix_nanoseconds(time.now()) + i64(duration)
	classes := p.classes
	if len(classes) == 0 do classes = []string{"observe:sessions=any"}
	src := grant_source(classes, expiry, deadline, p.always)
	res := program.contract_eval(src, fmt.tprintf("@termd grant allow %s", p.name))
	if !res.ok {
		fmt.eprintfln("termctl check: %s", res.err)
		return 2
	}
	return _grant_allow_finish(p.name, src, p.replace, deadline, ask, data)
}

@(private = "file")
_grant_allow_finish :: proc(name, src: string, replace: bool, deadline: i64, ask: Grant_Auth, data: rawptr) -> int {
	path, ok := grant_path(name)
	if !ok do return 2
	if os.exists(path) && !replace {
		fmt.eprintfln("termd grant allow: %s: exists (use --replace)", name)
		return 1
	}
	reason := fmt.tprintf("termd grant allow %s", name)
	_, auth_err := ask(reason, posix.STDIN_FILENO, data)
	if auth_err != .None {
		fmt.eprintfln("termd grant allow: Auth_Failed (%s)", _grant_auth_text(auth_err))
		return 5
	}
	if !grant_write(path, src) {
		fmt.eprintfln("termd grant allow: cannot write %s", path)
		return 1
	}
	fmt.printfln("%s (%s)", path, _grant_expiry_text(deadline))
	return 0
}

@(private = "file")
_grant_allow_parse :: proc(args: []string) -> (p: Grant_Allow_Parse) {
	classes := make([dynamic]string, context.temp_allocator)
	sessions := make([dynamic]u32, context.temp_allocator)
	unlink := make([dynamic]u32, context.temp_allocator)
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		switch {
		case a == "-h" || a == "--help" || a == "help":
			p.help = true
			return
		case a == "--class" || a == "--for" || a == "--session" || a == "--unlink-session":
			if i + 1 >= len(args) || !_grant_parse_option(a, args[i + 1], &p, &classes, &sessions, &unlink) {
				fmt.eprintln(GRANT_USAGE)
				p.code = 2
				return
			}
			i += 1
		case a == "--always": p.always = true
		case a == "--replace": p.replace = true
		case strings.has_prefix(a, "-"):
			fmt.eprintfln("termd grant allow: unknown option %q\n%s", a, GRANT_USAGE)
			p.code = 2
			return
		case len(p.name) == 0: p.name = a
		case:
			fmt.eprintln(GRANT_USAGE)
			p.code = 2
			return
		}
	}
	p.classes, p.sessions, p.unlink_sessions = classes[:], sessions[:], unlink[:]
	if len(p.name) == 0 {
		fmt.eprintln(GRANT_USAGE)
		p.code = 2
	}
	return
}

@(private = "file")
_grant_parse_option :: proc(flag, value: string, p: ^Grant_Allow_Parse, classes: ^[dynamic]string, sessions, unlink: ^[dynamic]u32) -> bool {
	switch flag {
	case "--class": append(classes, value)
	case "--for": p.for_d = value
	case "--session", "--unlink-session":
		id, ok := _grant_parse_id(value)
		if !ok do return false
		append(flag == "--session" ? sessions : unlink, id)
	}
	return true
}

@(private = "file")
_grant_parse_id :: proc(s: string) -> (id: u32, ok: bool) {
	if len(s) == 0 do return 0, false
	for c in s do if c < '0' || c > '9' do return 0, false
	v, parsed := strconv.parse_u64(s)
	if !parsed || v == 0 || v > 0xffffffff do return 0, false
	return u32(v), true
}

@(private = "file")
_grant_allow_help :: proc() -> int {
	fmt.println(GRANT_USAGE)
	fmt.println("\n  --class k:field=nilai,...  one grant class (repeatable, also comma-separated)")
	fmt.println("  --for d                     absolute deadline from now (10m, 2h, 7d); default 24h")
	fmt.println("  --always                    no deadline (writes expiry = \"never\")")
	fmt.println("  --replace                   overwrite an existing named grant")
	fmt.println("  --session <id>              link an existing owner session to this guest (repeatable; OS auth)")
	fmt.println("  --unlink-session <id>       remove a linked session (narrowing, no OS auth)")
	fmt.println("\n--session edits an existing grant; create one first with --class. The owner is asked for OS auth before a contract file is written.")
	return 0
}

@(private)
_grant_expiry_text :: proc(deadline: i64) -> string {
	if deadline == 0 do return "always"
	return fmt.tprintf("until %d", deadline / 1_000_000_000)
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
