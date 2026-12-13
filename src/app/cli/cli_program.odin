package cli

// `termctl program <ls | run | check>`:
//   termctl program ls [--json]
//   termctl program run <file.lua|nama> [args...]
//   termctl program check <file.lua|nama> [--json]

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import program "../../features/program"

PROGRAM_USAGE :: "usage: termctl program <ls [--json] | run <file.lua|name> [args...] | check <file.lua|name> [--json]>"

app_cli_program :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(PROGRAM_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help", "help":
		fmt.println(PROGRAM_USAGE)
		fmt.println("\n  ls      list programs in ./.term/programs and $XDG_CONFIG_HOME/term/programs (--json)")
		fmt.println("  run     run a term.define{…} Lua program with optional args")
		fmt.println("  check   validate a term.define{…} Lua file or program without running main")
		return EXIT_OK
	case "ls":
		if len(args) > 2 || (len(args) == 2 && args[1] != "--json") {
			fmt.eprintln("usage: termctl program ls [--json]")
			return EXIT_USAGE
		}
		return _program_ls(len(args) == 2)
	case "run":
		return app_cli_run(args[1:])
	case "check":
		return app_cli_check(args[1:])
	}
	fmt.eprintfln("termctl program: unknown subcommand '%s'\n%s", args[0], PROGRAM_USAGE)
	return EXIT_USAGE
}

@(private = "file")
_Broken :: struct {
	name, path, error: string,
}

@(private = "package")
_program_ls_json_text :: proc() -> string {
	opts := program_run_opts()
	rows := make([dynamic]string, context.temp_allocator)
	for e in program.program_list(opts) {
		desc, err, state := program.program_text(e.path, opts, false, context.temp_allocator)
		switch state {
		case .Not_Program: continue
		case .Ok:
			append(&rows, desc)
		case .Failed:
			b, _ := json.marshal(_Broken{e.name, e.path, err}, allocator = context.temp_allocator)
			append(&rows, string(b))
		}
	}
	return fmt.tprintf("[%s]", strings.join(rows[:], ",", context.temp_allocator))
}

@(private = "package")
_program_ls :: proc(as_json: bool) -> int {
	if as_json {
		fmt.println(_program_ls_json_text())
		return EXIT_OK
	}
	opts := program_run_opts()
	rows := make([dynamic]string, context.temp_allocator)
	for e in program.program_list(opts) {
		desc, err, state := program.program_text(e.path, opts, false, context.temp_allocator)
		switch state {
		case .Not_Program: continue // a module other programs require
		case .Ok:
			append(&rows, _ls_line(e.name, desc))
		case .Failed:
			append(&rows, fmt.tprintf("%-16s (does not load: %s)", e.name, err))
		}
	}
	if len(rows) == 0 {
		fmt.println("no programs (put <name>.lua in ./.term/programs or ~/.config/term/programs)")
	} else {
		for r in rows do fmt.println(r)
	}
	return EXIT_OK
}

@(private = "file")
_ls_line :: proc(name, desc: string) -> string {
	d: struct {
		description: string,
	}
	_ = json.unmarshal_string(desc, &d, allocator = context.temp_allocator)
	return fmt.tprintf("%-16s %s", name, d.description)
}
