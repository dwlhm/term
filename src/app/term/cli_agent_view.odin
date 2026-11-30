package term

// CLI implementation of `termctl view` and `termctl tab`.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:strconv"
import "core:strings"

import api "../../features/session_api"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

app_cli_view :: proc(args: []string) -> int {
	if len(args) == 0 || args[0] != "ls" {
		fmt.eprintln("usage: termctl view ls [--tree] [--json]")
		return 2
	}
	tree := false
	for a in args[1:] {
		if a == "--tree" do tree = true
		else if a != "--json" {
			fmt.eprintfln("termctl view ls: unknown option %q", a)
			return 2
		}
	}
	cmd := "view ls --tree" if tree else "view ls"
	reply, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("termctl view: %s", msg)
		return 1
	}
	fmt.print(reply)
	return 0
}

app_cli_tab :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: termctl tab new|close|rename|move …")
		return 2
	}
	switch args[0] {
	case "new":    return _tab_new(args[1:])
	case "close":  return _tab_close(args[1:])
	case "rename": return _tab_rename(args[1:])
	case "move":   return _tab_move(args[1:])
	}
	fmt.eprintfln("termctl tab: unknown subcommand %q", args[0])
	return 2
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
			v, v_ok := strconv.parse_uint(args[i + 1], 10)
			if !v_ok || v == 0 { fmt.eprintln("invalid view id"); return 0, 0, "", "", -1, false }
			view_id = u32(v); i += 2
		case "--group":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --group"); return 0, 0, "", "", -1, false }
			group_str = args[i + 1]; i += 2
		case "--session":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --session"); return 0, 0, "", "", -1, false }
			session_ref = args[i + 1]
			if v, is_id := _parse_id(session_ref); is_id do session_id = v
			i += 2
		case:
			fmt.eprintfln("termctl tab new: unexpected option %q", args[i])
			return 0, 0, "", "", -1, false
		}
	}
	return view_id, session_id, session_ref, group_str, cmd_start, true
}

@(private = "file")
_tab_new :: proc(args: []string) -> int {
	view_id, session_id, session_ref, group_str, cmd_start, opts_ok := _parse_tab_new_opts(args)
	if !opts_ok do return 2
	if len(group_str) > 0 && !app_ctl_word(group_str) {
		fmt.eprintln("termctl tab new: a group is one word (no spaces)")
		return 2
	}
	if session_id == 0 && len(session_ref) > 0 {
		resolved, code := app_session_ref_cli(session_ref)
		if code != 0 do return code
		session_id = resolved
	}
	if session_id == 0 {
		spec: proto.Spawn_Msg
		spawn_args := args[cmd_start:] if cmd_start >= 0 else []string{}
		if !app_cli_parse_new(spawn_args, &spec) {
			fmt.eprintln("termctl tab new: cannot parse spawn arguments")
			return 1
		}
		c: plat_ipc.Client
		if err := api.api_open(&c, start = true); err.kind != .None do return app_fail(err)
		defer plat_ipc.client_close(&c)
		id, nerr := api.api_new(&c, &spec)
		if nerr.kind != .None do return app_fail(nerr)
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
		fmt.eprintfln("termctl: %s", msg)
		return app_ctl_exit_code(code)
	}
	fmt.println(session_id)
	return 0
}

@(private = "file")
_tab_close :: proc(args: []string) -> int {
	cmd := "tab close"
	if len(args) > 0 {
		v, ok := strconv.parse_uint(args[0], 10)
		if !ok || v == 0 { fmt.eprintln("invalid tab id"); return 2 }
		cmd = fmt.tprintf("tab close %d", v)
	}
	_, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("termctl tab close: %s", msg)
		return 1
	}
	return 0
}

@(private = "file")
_tab_rename :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: termctl tab rename [id] <name> | --auto")
		return 2
	}
	cmd := strings.concatenate({"tab rename ", strings.join(args, " ", context.temp_allocator)}, context.temp_allocator)
	_, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("termctl tab rename: %s", msg)
		return 1
	}
	return 0
}

@(private = "file")
_tab_move :: proc(args: []string) -> int {
	if len(args) < 2 {
		fmt.eprintln("usage: termctl tab move <tab> --group g | --ungroup")
		return 2
	}
	tab_id, ok1 := strconv.parse_uint(args[0], 10)
	if !ok1 || tab_id == 0 {
		fmt.eprintln("invalid tab id")
		return 2
	}
	cmd := ""
	if args[1] == "--ungroup" {
		if len(args) > 2 { fmt.eprintln("termctl tab move: unexpected extra arguments"); return 2 }
		cmd = fmt.tprintf("tab move %d --ungroup", tab_id)
	} else if args[1] == "--group" {
		if len(args) < 3 { fmt.eprintln("missing argument for --group"); return 2 }
		if len(args) > 3 { fmt.eprintln("termctl tab move: unexpected extra arguments"); return 2 }
		if !app_ctl_word(args[2]) { fmt.eprintln("termctl tab move: a group is one word (no spaces)"); return 2 }
		cmd = fmt.tprintf("tab move %d --group %s", tab_id, args[2])
	} else {
		idx, ok2 := strconv.parse_int(args[1], 10)
		if !ok2 || idx < 0 {
			fmt.eprintln("usage: termctl tab move <tab> --group g | --ungroup")
			return 2
		}
		cmd = fmt.tprintf("tab move %d %d", tab_id, idx)
	}
	_, ok, code, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("termctl tab move: %s", msg)
		return app_ctl_exit_code(code)
	}
	return 0
}
