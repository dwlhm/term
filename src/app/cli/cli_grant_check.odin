package cli

// `termctl grant check [--json] [file.lua...]`: validate every named grant and,
// optionally, extra term.define contract files. A bad or expired file exits 1.

import "core:fmt"
import "core:strings"

GRANT_CHECK_USAGE :: "usage: termctl grant check [--json] [file.lua...]"

app_cli_grant_check :: proc(args: []string) -> int {
	as_json := false
	targets := make([dynamic]string, context.temp_allocator)
	for a in args {
		switch {
		case a == "-h" || a == "--help" || a == "help":
			fmt.println(GRANT_CHECK_USAGE)
			fmt.println("\n  Evaluate every *.lua in $XDG_CONFIG_HOME/term/grants (or ~/.config/term/grants).")
			fmt.println("  An absolute expires_at deadline is enforced; extra files are checked too.")
			return EXIT_OK
		case a == "--json": as_json = true
		case strings.has_prefix(a, "-"):
			fmt.eprintfln("termctl grant check: unknown option %q\n%s", a, GRANT_CHECK_USAGE)
			return EXIT_USAGE
		case: append(&targets, a)
		}
	}

	bad := 0
	entries := grant_list()
	for e in entries {
		if _grant_check_stored(e.path, as_json) != 0 do bad += 1
	}
	for target in targets {
		if _grant_check_input(target, as_json) != 0 do bad += 1
	}
	if len(entries) == 0 && len(targets) == 0 {
		if as_json do fmt.println("[]")
		else do fmt.println("no named grants (termctl grant allow <file.lua>)")
	}
	return EXIT_ERROR if bad > 0 else EXIT_OK
}

@(private = "file")
_grant_check_stored :: proc(path: string, as_json: bool) -> int {
	res, _ := grant_load(path)
	if !res.ok {
		app_cli_check_error(path, res.err, as_json)
		return EXIT_ERROR
	}
	app_emit_contract_result(res, path, as_json)
	return EXIT_OK
}

@(private = "file")
_grant_check_input :: proc(path: string, as_json: bool) -> int {
	res, _ := grant_load_input(path)
	if !res.ok {
		app_cli_check_error(path, res.err, as_json)
		return EXIT_ERROR
	}
	app_emit_contract_result(res, path, as_json)
	return EXIT_OK
}
