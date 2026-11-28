package term

// `termctl program ls [--json]` lists the programs `termctl run` finds, with what
// each does; `termctl program check <program | file.lua>` loads one and says
// whether it is a valid term.program.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import program "../../features/program"

PROGRAM_USAGE :: "usage: termctl program <ls [--json] | check <program | file.lua>>"

app_cli_program :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(PROGRAM_USAGE)
		return 2
	}
	switch args[0] {
	case "-h", "--help":
		fmt.println(PROGRAM_USAGE)
		fmt.println("\n  ls       the programs in ./.term/programs and ~/.config/term/programs\n           (a name in both: the project's); --json: one object per program\n  check    load one and report what is wrong with it")
		return 0
	case "ls":
		if len(args) > 2 || (len(args) == 2 && args[1] != "--json") {
			fmt.eprintln("usage: termctl program ls [--json]")
			return 2
		}
		return _program_ls(len(args) == 2)
	case "check":
		if len(args) != 2 {
			fmt.eprintln("usage: termctl program check <program | file.lua>")
			return 2
		}
		return _program_check(args[1])
	}
	fmt.eprintfln("termctl program: unknown verb '%s'\n%s", args[0], PROGRAM_USAGE)
	return 2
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
	return 0
}

@(private = "file")
_ls_line :: proc(name, desc: string) -> string {
	d: struct {
		description: string,
	}
	_ = json.unmarshal_string(desc, &d, allocator = context.temp_allocator)
	return fmt.tprintf("%-16s %s", name, d.description)
}

@(private = "file")
_program_check :: proc(target: string) -> int {
	opts := program_run_opts()
	path, found := program.program_resolve(target, opts)
	if !found {
		fmt.eprintfln("termctl program: no program '%s'", target)
		return 2
	}
	_, err, state := program.program_text(path, opts, false, context.temp_allocator)
	if state != .Ok {
		fmt.eprintfln("%s: %s", path, err)
		return 1
	}
	fmt.printfln("%s: ok", path)
	return 0
}
