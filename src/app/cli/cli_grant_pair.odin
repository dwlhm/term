package cli

// `termd grant pair <nama> --code [--session <id>]` asks the OS, starts a
// pairing on that session, shows the code, and stores the keys after the
// owner's y. Everything the tests need (OS auth, TTY answer, core link) is
// injected; production supplies an ipc.Client transport.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"
import decimal "../../../packages/decimal"
import proto "../../../packages/session_wire"
import osauth "../../platform/osauth"

PAIR_USAGE :: "usage: termd grant pair <nama> --code [--session <id>] [--replace]"
PAIR_TIMEOUT_MS :: 120_000

Pair_Error :: enum { None, Bad_Request, Busy, Timeout, Forbidden, No_Core, Protocol }

Pair_Io :: struct {
	data:    rawptr,
	start:   proc(data: rawptr, session: u32, name: string) -> ([6]u8, Pair_Error),
	confirm: proc(data: rawptr, session: u32, ok: bool, code: [6]u8) -> (proto.Pair_Result, Pair_Error),
	ask:     proc(data: rawptr, code: [6]u8, name: string, tty: posix.FD) -> bool,
	close:   proc(data: rawptr),
}

Pair_Parse :: struct {
	name, session_text: string,
	session:            u32,
	replace, help, has_code: bool,
	code:                int,
}

app_cli_grant_pair :: proc(args: []string) -> int {
	io := pair_ipc_io()
	defer if io.close != nil do io.close(io.data)
	return app_cli_grant_pair_with(args, _pair_os_auth, io, posix.STDIN_FILENO)
}

app_cli_grant_pair_with :: proc(args: []string, ask: Grant_Auth, io: Pair_Io, tty: posix.FD) -> int {
	p := _pair_parse(args)
	if p.help do return _pair_help()
	if p.code != EXIT_OK do return p.code
	if io.start == nil || io.confirm == nil || io.ask == nil do return EXIT_USAGE
	if rc := _pair_allowed(p, ask, io, tty); rc != 0 do return rc

	code, perr := io.start(io.data, p.session, p.name)
	if perr != .None do return _pair_error(perr, "start")
	_pair_show_code(code, p.name)
	if !io.ask(io.data, code, p.name, tty) {
		_, _ = io.confirm(io.data, p.session, false, code)
		fmt.eprintln("termd grant pair: Key_Mismatch (the code was not accepted)")
		return EXIT_REJECTED
	}
	res: proto.Pair_Result
	res, perr = io.confirm(io.data, p.session, true, code)
	if perr != .None do return _pair_error(perr, "confirm")
	if !res.ok {
		fmt.eprintln("termd grant pair: Key_Mismatch")
		return EXIT_REJECTED
	}
	return _pair_store(p, res)
}

// _pair_allowed asks the OS and checks that the named grant exists.
@(private = "file")
_pair_allowed :: proc(p: Pair_Parse, ask: Grant_Auth, io: Pair_Io, tty: posix.FD) -> int {
	reason := fmt.tprintf("termd grant pair %s", p.name)
	_, err := ask(reason, tty, io.data)
	if err != .None {
		fmt.eprintfln("termd grant pair: Auth_Failed (%s)", _pair_auth_text(err))
		return EXIT_REJECTED
	}
	grant, ok := grant_path(p.name)
	if !ok || !os.exists(grant) {
		fmt.eprintfln("termd grant pair: %s: no such grant", p.name)
		return EXIT_ERROR
	}
	return EXIT_OK
}

@(private = "file")
_pair_store :: proc(p: Pair_Parse, res: proto.Pair_Result) -> int {
	if !p.replace && pair_remote_key_changed(p.name, res.remote_public) {
		fmt.eprintfln("termd grant pair: kunci remote berubah for %s (use --replace)", p.name)
		return EXIT_REJECTED
	}
	if !pair_write(p.name, {
		local_public = res.local_public,
		local_private = res.local_private,
		remote_public = res.remote_public,
	}) {
		fmt.eprintln("termd grant pair: cannot write the .pair file")
		return EXIT_ERROR
	}
	path, _ := pair_path(p.name)
	fmt.printfln("%s (%s)", path, pair_remote_key_text(res.remote_public))
	return EXIT_OK
}

app_cli_grant_unpair :: proc(args: []string) -> int {
	if len(args) == 1 && is_help(args[0]) do return _pair_help()
	if len(args) != 1 {
		fmt.println("usage: termd grant unpair <nama>")
		return EXIT_USAGE
	}
	return pair_remove(args[0])
}

pair_confirm_yes :: proc(answer: []u8) -> bool {
	text := strings.trim_space(string(answer))
	return text == "y" || text == "Y"
}

// pair_read_answer reads one line from the owner's TTY, with the pairing
// deadline. A pipe works too, so the seam is a FD and not a terminal check.
pair_read_answer :: proc(tty: posix.FD, buf: []u8, timeout_ms := PAIR_TIMEOUT_MS) -> int {
	n := 0
	deadline := time.tick_now()._nsec + i64(timeout_ms) * 1_000_000
	for n < len(buf) {
		left := (deadline - time.tick_now()._nsec) / 1_000_000
		if left <= 0 do return n
		pfd := posix.pollfd{fd = tty, events = {.IN}}
		if posix.poll(&pfd, 1, i32(left)) <= 0 do return n
		got := posix.read(tty, raw_data(buf[n:n + 1]), 1)
		if got <= 0 do return n
		if buf[n] == '\n' || buf[n] == '\r' do break
		n += 1
	}
	return n
}

@(private = "file")
_pair_show_code :: proc(code: [6]u8, name: string) {
	fmt.printfln(
		"kode: %c%c%c %c%c%c — cocokkan dengan layar %s, ketik y untuk menerima",
		code[0], code[1], code[2], code[3], code[4], code[5], name,
	)
}

@(private = "file")
_pair_parse :: proc(args: []string) -> (p: Pair_Parse) {
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		switch {
		case a == "-h" || a == "--help" || a == "help":
			p.help = true
			return
		case a == "--code": p.has_code = true
		case a == "--replace": p.replace = true
		case a == "--session":
			if i + 1 >= len(args) {
				fmt.eprintln(PAIR_USAGE)
				p.code = EXIT_USAGE
				return
			}
			i += 1
			p.session_text = args[i]
		case strings.has_prefix(a, "-"):
			fmt.eprintfln("termd grant pair: unknown option %q\n%s", a, PAIR_USAGE)
			p.code = EXIT_USAGE
			return
		case len(p.name) == 0: p.name = a
		case:
			fmt.eprintln(PAIR_USAGE)
			p.code = EXIT_USAGE
			return
		}
	}
	if len(p.name) == 0 || !p.has_code {
		fmt.eprintln(PAIR_USAGE)
		p.code, p.help = 2, false
		return
	}
	if problem := grant_name_problem(p.name); problem != "" {
		fmt.eprintfln("termd grant pair: %s", problem)
		p.code = EXIT_USAGE
		return
	}
	p.session = _pair_session(p.session_text, &p.code)
	return
}

@(private = "file")
_pair_session :: proc(given: string, code: ^int) -> u32 {
	text := given
	if len(text) == 0 do text = os.get_env("TERM_SESSION_ID", context.temp_allocator)
	if len(text) == 0 {
		fmt.eprintln("termd grant pair: --session is required outside a term session")
		code^ = EXIT_USAGE
		return 0
	}
	value, ok := decimal.parse_u32(text)
	if !ok || value == 0 {
		fmt.eprintfln("termd grant pair: invalid session id %q", text)
		code^ = EXIT_USAGE
		return 0
	}
	return value
}

@(private = "file")
_pair_error :: proc(err: Pair_Error, what: string) -> int {
	switch err {
	case .Timeout:  fmt.eprintfln("termd grant pair: Timeout while waiting for %s", what); return EXIT_TIMEOUT
	case .Busy, .Forbidden: fmt.eprintfln("termd grant pair: %s refused", what); return EXIT_REJECTED
	case .No_Core:  fmt.eprintfln("termd grant pair: no session core"); return EXIT_USAGE
	case .Bad_Request: fmt.eprintfln("termd grant pair: Bad_Request on %s", what); return EXIT_USAGE
	case .Protocol: fmt.eprintfln("termd grant pair: malformed pairing reply"); return EXIT_USAGE
	case .None: return EXIT_OK
	}
	return EXIT_USAGE
}

@(private = "file")
_pair_auth_text :: proc(err: osauth.Auth_Error) -> string {
	switch err {
	case .Cancelled: return "cancelled"
	case .Unavailable: return "unavailable"
	case .Failed: return "failed"
	case .None: return "none"
	}
	return "none"
}

@(private = "file")
_pair_os_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error) {
	_ = data
	return osauth.osauth_ask(reason, tty)
}

@(private = "file")
_pair_help :: proc() -> int {
	fmt.println(PAIR_USAGE)
	fmt.println("\n  --code                  required: show the six digits and ask for y")
	fmt.println("  --session <id>          session to pair (default: $TERM_SESSION_ID)")
	fmt.println("  --replace               allow a different remote public key")
	fmt.println("\nThe owner is asked for OS auth before the pairing starts.")
	return EXIT_OK
}
