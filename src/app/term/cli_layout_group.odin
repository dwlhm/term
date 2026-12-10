package term

// CLI implementation of `term group` (command-catalog.md rows 28-31).
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:strings"
import decimal "../../../packages/decimal"
import cli "../cli"

app_cli_group :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: term group new|ls|rename|close …")
		return cli.EXIT_USAGE
	}
	switch args[0] {
	case "new":    return _group_new(args[1:])
	case "ls":     return _group_ls(args[1:])
	case "rename": return _group_rename(args[1:])
	case "close":  return _group_close(args[1:])
	}
	fmt.eprintfln("term group: unknown subcommand %q", args[0])
	return cli.EXIT_USAGE
}

@(private = "file")
_group_new :: proc(args: []string) -> int {
	name := ""
	view_id: u32 = 0
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--name":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --name"); return cli.EXIT_USAGE }
			name = args[i + 1]
			i += 2
		case "--view":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --view"); return cli.EXIT_USAGE }
			v, ok := decimal.parse_u32(args[i + 1])
			if !ok || v == 0 { fmt.eprintln("invalid view id"); return cli.EXIT_USAGE }
			view_id = v
			i += 2
		case:
			fmt.eprintfln("term group new: unexpected option %q", args[i])
			return cli.EXIT_USAGE
		}
	}
	if len(name) > 0 && !app_ctl_word(name) {
		fmt.eprintln("term group new: a group name is one word (no spaces)")
		return cli.EXIT_USAGE
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "group new")
	if len(name) > 0 do fmt.sbprintf(&b, " --name %s", name)
	if view_id > 0 do fmt.sbprintf(&b, " --view %d", view_id)

	reply, ok, code, msg := app_send_ctl(strings.to_string(b))
	if !ok {
		fmt.eprintfln("term group new: %s", msg)
		return app_ctl_exit_code(code)
	}
	fmt.print(reply)
	return cli.EXIT_OK
}

@(private = "file")
_group_ls :: proc(args: []string) -> int {
	as_json := false
	for a in args {
		if a == "--json" do as_json = true
		else {
			fmt.eprintfln("term group ls: unexpected option %q", a)
			return cli.EXIT_USAGE
		}
	}
	cmd := "group ls --json" if as_json else "group ls"
	reply, ok, code, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term group ls: %s", msg)
		return app_ctl_exit_code(code)
	}
	fmt.print(reply)
	return cli.EXIT_OK
}

@(private = "file")
_group_rename :: proc(args: []string) -> int {
	if len(args) != 2 {
		fmt.eprintln("usage: term group rename <g> <nama>")
		return cli.EXIT_USAGE
	}
	if !app_ctl_word(args[0]) || !app_ctl_word(args[1]) {
		fmt.eprintln("term group rename: group and name are one word each (no spaces)")
		return cli.EXIT_USAGE
	}
	cmd := fmt.tprintf("group rename %s %s", args[0], args[1])
	_, ok, code, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term group rename: %s", msg)
		return app_ctl_exit_code(code)
	}
	return cli.EXIT_OK
}

@(private = "file")
_group_close :: proc(args: []string) -> int {
	if len(args) != 1 || !app_ctl_word(args[0]) {
		fmt.eprintln("usage: term group close <g>")
		return cli.EXIT_USAGE
	}
	cmd := fmt.tprintf("group close %s", args[0])
	_, ok, code, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term group close: %s", msg)
		return app_ctl_exit_code(code)
	}
	return cli.EXIT_OK
}
