package term

// CLI implementation of `term view` and `term tab`.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:strings"
import decimal "../../../packages/decimal"

import api "../../features/session_api"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import cli "../cli"

app_cli_view :: proc(args: []string) -> int {
	if len(args) == 0 || args[0] != "ls" {
		fmt.eprintln("usage: term view ls [--tree] [--json]")
		return cli.EXIT_USAGE
	}
	tree := false
	for a in args[1:] {
		if a == "--tree" do tree = true
		else if a != "--json" {
			fmt.eprintfln("term view ls: unknown option %q", a)
			return cli.EXIT_USAGE
		}
	}
	cmd := "view ls --tree" if tree else "view ls"
	reply, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term view: %s", msg)
		return cli.EXIT_ERROR
	}
	fmt.print(reply)
	return cli.EXIT_OK
}

app_cli_tab :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: term tab new|close|rename|move …")
		return cli.EXIT_USAGE
	}
	switch args[0] {
	case "new":    return _tab_new(args[1:])
	case "close":  return _tab_close(args[1:])
	case "rename": return _tab_rename(args[1:])
	case "move":   return _tab_move(args[1:])
	}
	fmt.eprintfln("term tab: unknown subcommand %q", args[0])
	return cli.EXIT_USAGE
}

@(private = "file")
_parse_tab_new_opts :: proc(args: []string) -> (view_id, session_id: u32, session_ref, group_str: string, cmd_start: int, ok: bool) {
	cmd_start = -1
	i := 0
	for i < len(args) {
		if args[i] == "--" { cmd_start = i; break }
		switch args[i] {
		case "--view":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --view"); return 0, 0, "", "", -1, false }
			v, v_ok := decimal.parse_u32(args[i + 1])
			if !v_ok || v == 0 { fmt.eprintln("invalid view id"); return 0, 0, "", "", -1, false }
			view_id = v; i += 2
		case "--group":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --group"); return 0, 0, "", "", -1, false }
			group_str = args[i + 1]; i += 2
		case "--session":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --session"); return 0, 0, "", "", -1, false }
			session_ref = args[i + 1]
			if v, is_id := api.api_parse_id(session_ref); is_id do session_id = v
			i += 2
		case:
			fmt.eprintfln("term tab new: unexpected option %q", args[i])
			return 0, 0, "", "", -1, false
		}
	}
	return view_id, session_id, session_ref, group_str, cmd_start, true
}

@(private = "file")
_tab_new :: proc(args: []string) -> int {
	view_id, session_id, session_ref, group_str, cmd_start, opts_ok := _parse_tab_new_opts(args)
	if !opts_ok do return cli.EXIT_USAGE
	if len(group_str) > 0 && !app_ctl_word(group_str) {
		fmt.eprintln("term tab new: a group is one word (no spaces)")
		return cli.EXIT_USAGE
	}
	if session_id == 0 && len(session_ref) > 0 {
		resolved, code := cli.app_session_ref_cli(session_ref)
		if code != cli.EXIT_OK do return code
		session_id = resolved
	}
	if session_id == 0 {
		spec: proto.Spawn_Msg
		spawn_args := args[cmd_start:] if cmd_start >= 0 else []string{}
		if !cli.app_cli_parse_new(spawn_args, &spec) {
			fmt.eprintln("term tab new: cannot parse spawn arguments")
			return cli.EXIT_ERROR
		}
		c: plat_ipc.Client
		if err := api.api_open(&c, start = true); err.kind != .None do return cli.app_fail(err)
		defer plat_ipc.client_close(&c)
		id, nerr := api.api_new(&c, &spec)
		if nerr.kind != .None do return cli.app_fail(nerr)
		session_id = id
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "tab new")
	if view_id > 0 do fmt.sbprintf(&b, " --view %d", view_id)
	if len(group_str) > 0 do fmt.sbprintf(&b, " --group %s", group_str)
	fmt.sbprintf(&b, " --session %d", session_id)
	_, ok, code, msg := app_send_ctl(strings.to_string(b))
	if !ok {
		fmt.println(session_id)
		fmt.eprintfln("term: %s", msg)
		return app_ctl_exit_code(code)
	}
	fmt.println(session_id)
	return cli.EXIT_OK
}

@(private = "file")
_tab_close :: proc(args: []string) -> int {
	cmd := "tab close"
	if len(args) > 0 {
		v, ok := decimal.parse_u32(args[0])
		if !ok || v == 0 { fmt.eprintln("invalid tab id"); return cli.EXIT_USAGE }
		cmd = fmt.tprintf("tab close %d", v)
	}
	_, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term tab close: %s", msg)
		return cli.EXIT_ERROR
	}
	return cli.EXIT_OK
}

@(private = "file")
_tab_rename :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: term tab rename [id] <name> | --auto")
		return cli.EXIT_USAGE
	}
	cmd := strings.concatenate({"tab rename ", strings.join(args, " ", context.temp_allocator)}, context.temp_allocator)
	_, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term tab rename: %s", msg)
		return cli.EXIT_ERROR
	}
	return cli.EXIT_OK
}

@(private = "file")
_tab_move :: proc(args: []string) -> int {
	if len(args) < 2 {
		fmt.eprintln("usage: term tab move <tab> --group g | --ungroup")
		return cli.EXIT_USAGE
	}
	tab_id, ok1 := decimal.parse_u32(args[0])
	if !ok1 || tab_id == 0 {
		fmt.eprintln("invalid tab id")
		return cli.EXIT_USAGE
	}
	cmd := ""
	if args[1] == "--ungroup" {
		if len(args) > 2 { fmt.eprintln("term tab move: unexpected extra arguments"); return cli.EXIT_USAGE }
		cmd = fmt.tprintf("tab move %d --ungroup", tab_id)
	} else if args[1] == "--group" {
		if len(args) < 3 { fmt.eprintln("missing argument for --group"); return cli.EXIT_USAGE }
		if len(args) > 3 { fmt.eprintln("term tab move: unexpected extra arguments"); return cli.EXIT_USAGE }
		if !app_ctl_word(args[2]) { fmt.eprintln("term tab move: a group is one word (no spaces)"); return cli.EXIT_USAGE }
		cmd = fmt.tprintf("tab move %d --group %s", tab_id, args[2])
	} else {
		idx, ok2 := decimal.parse_int(args[1])
		if !ok2 || idx < 0 {
			fmt.eprintln("usage: term tab move <tab> --group g | --ungroup")
			return cli.EXIT_USAGE
		}
		cmd = fmt.tprintf("tab move %d %d", tab_id, idx)
	}
	_, ok, code, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term tab move: %s", msg)
		return app_ctl_exit_code(code)
	}
	return cli.EXIT_OK
}
