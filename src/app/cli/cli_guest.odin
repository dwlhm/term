package cli

// `termctl guest [--as name] [--contract c.lua] [--allow class:field=value,…] -- cmd…`
// registers a process instance before its program starts, then runs it in place.

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import program "../../features/program"
import proto "../../features/session_proto"
import osauth "../../platform/osauth"

GUEST_USAGE :: "usage: termctl guest [--as nama] [--contract c.lua] [--allow kelas:field=nilai,...] -- <cmd...>"

Guest_Options :: struct {
	name:      string,
	contract:  string,
	allow:     [dynamic]string,
	cmd:       []string,
}

Guest_Parse :: struct {
	opts: Guest_Options,
	code: int,
	help: bool,
}

app_cli_guest :: proc(args: []string) -> int {
	if app_cli_guest_bridge_wanted(args) do return app_cli_guest_bridge(args)
	return app_cli_guest_with_auth(args, _guest_os_auth, nil)
}

app_cli_guest_with_auth :: proc(args: []string, ask: Guest_Auth, data: rawptr) -> int {
	p := app_cli_guest_parse(args)
	if p.help do return _guest_help()
	if p.code != EXIT_OK do return p.code
	res := guest_resolve_contract(p.opts)
	if res.code != EXIT_OK do return res.code
	return _guest_run(p.opts, res.contract, ask, data, _guest_core_register, nil, -1)
}

@(private = "file")
_guest_os_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error) {
	_ = data
	return osauth.osauth_ask(reason, tty)
}

app_cli_guest_parse :: proc(args: []string) -> (p: Guest_Parse) {
	separated := false
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		switch {
		case a == "--help" || a == "-h":
			p.help = true
			return
		case a == "--as" || a == "--contract" || a == "--allow":
			if i + 1 >= len(args) || len(args[i + 1]) == 0 do return _guest_parse_error()
			i += 1
			switch a {
			case "--as":      p.opts.name = args[i]
			case "--contract": p.opts.contract = args[i]
			case "--allow":    append(&p.opts.allow, args[i])
			}
		case a == "--":
			separated = true
			p.opts.cmd = args[i + 1:]
			i = len(args)
		case:
			return _guest_parse_error()
		}
	}
	if !separated || len(p.opts.cmd) == 0 do return _guest_parse_error()
	if len(p.opts.cmd[0]) == 0 do return _guest_parse_error()
	if len(p.opts.name) == 0 do p.opts.name = filepath.base(p.opts.cmd[0])
	if len(p.opts.name) == 0 || p.opts.name == "local" do return _guest_parse_error()
	return
}

@(private = "file")
_guest_parse_error :: proc() -> Guest_Parse {
	fmt.eprintln(GUEST_USAGE)
	return {code = EXIT_USAGE}
}

@(private = "file")
_guest_help :: proc() -> int {
	fmt.println(GUEST_USAGE)
	fmt.println("  --as nama          policy key (default: basename of cmd); a guest can only narrow")
	fmt.println("  --contract c.lua   validate a term.contract file (the same errors as termctl check)")
	fmt.println("  --allow spec       repeatable; class:field=value,field=value, next class,…")
	fmt.println("                     sessions: own | any | id|name joined by +")
	fmt.println("                     expiry: never | once | instance | <duration> (e.g. 8h)")
	fmt.println("  -- cmd…            the program to run after the guest instance is registered")
	fmt.println("Example: termctl guest --as tester --allow observe:sessions=any;expiry=never -- claude")
	fmt.println()
	return app_cli_guest_bridge_help()
}

Guest_Contract :: struct {
	contract: proto.Contract,
	code:     int,
}

_guest_class_summary :: proc(c: proto.Contract) -> string {
	classes := [6]struct { name: string, omitted: bool }{
		{"spawn", c.spawn.omitted}, {"observe", c.observe.omitted},
		{"act", c.act.omitted}, {"kill", c.kill.omitted},
		{"shape", c.shape.omitted}, {"message", c.message.omitted},
	}
	b: strings.Builder
	strings.builder_init(&b)
	count := 0
	for e in classes {
		if e.omitted do continue
		if count > 0 do strings.write_string(&b, "+")
		strings.write_string(&b, e.name)
		count += 1
	}
	if count == 0 do return "no rights"
	return strings.to_string(b)
}

guest_resolve_contract :: proc(opts: Guest_Options) -> (res: Guest_Contract) {
	if len(opts.contract) == 0 && len(opts.allow) == 0 {
		fmt.eprintln("termctl guest: a guest needs --contract or --allow")
		res.code = EXIT_USAGE
		return
	}
	if len(opts.contract) > 0 {
		loaded := program.contract_load(opts.contract)
		if !loaded.ok {
			app_cli_check_error(opts.contract, loaded.err)
			res.code = EXIT_USAGE
			return
		}
		res.contract = loaded.contract
	}
	if len(opts.allow) > 0 {
		allowed := program.contract_eval(guest_allow_source(opts.allow[:]), "@--allow")
		if !allowed.ok {
			app_cli_check_error("--allow", allowed.err)
			res.code = EXIT_USAGE
			return
		}
		if len(opts.contract) == 0 do res.contract = allowed.contract
		else do res.contract = proto.contract_intersect(res.contract, allowed.contract, .Local)
	}
	return
}
