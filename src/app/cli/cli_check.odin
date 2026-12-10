package cli

import "core:fmt"
import "core:os"
import "core:strings"
import program "../../features/program"

CHECK_USAGE :: "usage: termctl check <file.lua | program> [--json]"

app_cli_check :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(CHECK_USAGE)
		return EXIT_USAGE
	}
	as_json, ok := _parse_check_args(args)
	if !ok do return EXIT_USAGE

	target := ""
	for a in args {
		if a == "--json" do continue
		if a == "-h" || a == "--help" || a == "help" {
			fmt.println(CHECK_USAGE)
			fmt.println("\nLoad and validate a term.contract or term.program file.")
			return EXIT_OK
		}
		if strings.has_prefix(a, "-") {
			fmt.eprintfln("termctl check: unknown option '%s'\n%s", a, CHECK_USAGE)
			return EXIT_USAGE
		}
		target = a
	}
	if len(target) == 0 {
		fmt.eprintln(CHECK_USAGE)
		return EXIT_USAGE
	}
	return _check_file_or_program(target, as_json)
}

@(private = "file")
_parse_check_args :: proc(args: []string) -> (as_json: bool, ok: bool) {
	for a in args {
		if a == "--json" do as_json = true
	}
	return as_json, true
}

app_emit_contract_result :: proc(c_res: program.Contract_Validation_Result, path: string, as_json: bool) {
	if as_json {
		fmt.println(program.contract_format_json(c_res.contract, c_res.warnings[:], path, context.temp_allocator))
	} else {
		fmt.print(program.contract_format_summary(c_res.contract, c_res.warnings[:], path, context.temp_allocator))
	}
}

@(private = "file")
_check_file_or_program :: proc(target: string, as_json: bool) -> int {
	opts := program_run_opts()
	path := target
	if !os.exists(path) {
		resolved, found := program.program_resolve(target, opts)
		if !found || !os.exists(resolved) {
			fmt.eprintfln("termctl check: no such file '%s'", target)
			return EXIT_USAGE
		}
		path = resolved
	}

	c_res := program.contract_load(path, context.temp_allocator)
	if c_res.ok {
		app_emit_contract_result(c_res, path, as_json)
		return EXIT_OK
	}
	if _is_contract_error(c_res.err) {
		_print_check_err(path, c_res.err, as_json)
		return EXIT_ERROR
	}

	desc, perr, pstate := program.program_text(path, opts, false, context.temp_allocator)
	if pstate == .Ok {
		if as_json do fmt.println(desc)
		else do fmt.printfln("%s: ok", path)
		return EXIT_OK
	}
	if pstate == .Failed {
		_print_check_err(path, perr, as_json)
		return EXIT_ERROR
	}

	_print_check_err(path, fmt.tprintf("does not return term.contract{…} or term.program{…} (%s)", c_res.err), as_json)
	return EXIT_ERROR
}

@(private = "file")
_is_contract_error :: proc(err: string) -> bool {
	return strings.contains(err, "class '") ||
		strings.contains(err, "guests must") ||
		strings.contains(err, "pure data") ||
		strings.contains(err, "allow' table") ||
		strings.contains(err, "unknown grant class") ||
		strings.contains(err, "term.contract takes a table")
}

app_cli_check_error :: proc(path, err: string, as_json := false) {
	_print_check_err(path, err, as_json)
}

@(private = "file")
_print_check_err :: proc(path, err: string, as_json: bool) {
	if as_json {
		fmt.eprintfln("{{\"error\": %q}}", err)
	} else {
		fmt.eprintfln("%s: %s", path, err)
	}
}
