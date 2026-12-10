package cli

// `termctl program ls [--json]` lists the programs `termctl run` finds, with what
// each does. Programs and contracts are checked via `termctl check <file.lua | program>`.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import program "../../features/program"

PROGRAM_USAGE :: "usage: termctl program ls [--json]"

app_cli_program :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(PROGRAM_USAGE)
		return EXIT_USAGE
	}
	switch args[0] {
	case "-h", "--help":
		fmt.println(PROGRAM_USAGE)
		fmt.println("\n  ls       the programs in ./.term/programs and ~/.config/term/programs\n           (a name in both: the project's); --json: one object per program")
		return EXIT_OK
	case "ls":
		if len(args) > 2 || (len(args) == 2 && args[1] != "--json") {
			fmt.eprintln(PROGRAM_USAGE)
			return EXIT_USAGE
		}
		return _program_ls(len(args) == 2)
	}
	fmt.eprintfln("termctl program: unknown verb '%s'\n%s", args[0], PROGRAM_USAGE)
	return EXIT_USAGE
}

@(private = "file")
_Broken :: struct {
	name, path, error: string,
}

@(private = "file")
_program_ls :: proc(as_json: bool) -> int {
	opts := program_run_opts()
	rows := make([dynamic]string, context.temp_allocator)
	for e in program.program_list(opts) {
		desc, err, state := program.program_text(e.path, opts, false, context.temp_allocator)
		switch state {
		case .Not_Program: continue // a module other programs require
		case .Ok:
			append(&rows, desc if as_json else _ls_line(e.name, desc))
		case .Failed:
			if as_json {
				b, _ := json.marshal(_Broken{e.name, e.path, err}, allocator = context.temp_allocator)
				append(&rows, string(b))
			} else {
				append(&rows, fmt.tprintf("%-16s (does not load: %s)", e.name, err))
			}
		}
	}
	if as_json {
		fmt.printfln("[%s]", strings.join(rows[:], ",", context.temp_allocator))
	} else if len(rows) == 0 {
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
