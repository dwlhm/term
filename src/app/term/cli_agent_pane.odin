package term

// CLI implementation of `termctl pane` and shared control socket helper.
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:time"

import api "../../features/session_api"
import ctrl_feat "../../features/control"
import proto "../../features/session_proto"
import plat_ipc "../../platform/ipc"

// app_ctl_exit_code maps a control error code to the exit code of command-catalog.md
// ("Output & Exit Code"): 2 backend unavailable, 3 timeout, 4 exited, 5 forbidden or busy, else 1.
app_ctl_exit_code :: proc(code: string) -> int {
	switch code {
	case "gui_unavailable":           return 2
	case "timeout":                   return 3
	case "exited":                    return 4
	case "forbidden", "busy":         return 5
	}
	return 1
}

// app_ctl_word: the control line is split on spaces, so a value must be one non-empty word.
app_ctl_word :: proc(s: string) -> bool {
	return len(s) > 0 && strings.index_any(s, " \t\r\n") < 0
}

app_send_ctl :: proc(cmd: string) -> (body: string, ok: bool, code: string, message: string) {
	ready, _ := app_ensure_running(5 * time.Second)
	if !ready {
		return "", false, "gui_unavailable", "Term.app is unreachable"
	}
	at_buf: [256]u8
	at, aerr := proto.control_endpoint(at_buf[:])
	if aerr.kind != .None {
		return "", false, "gui_unavailable", "control endpoint error"
	}
	reply_buf: [proto.CONTROL_MAX_REPLY]u8
	reply, err := app_control_request(at, cmd, reply_buf[:])
	if err.kind != .None {
		return "", false, "internal", "control request failed"
	}
	w_ok, r_code, r_msg, r_body, well_formed := ctrl_feat.control_split_reply(reply)
	if !well_formed {
		return "", false, "internal", "malformed reply from Term.app"
	}
	if !w_ok {
		return "", false, r_code, r_msg
	}
	return r_body, true, "", ""
}

app_cli_pane :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln("usage: termctl pane split|close|swap …")
		return 2
	}
	switch args[0] {
	case "split": return _pane_split(args[1:])
	case "close": return _pane_close(args[1:])
	case "swap":  return _pane_swap(args[1:])
	}
	fmt.eprintfln("termctl pane: unknown subcommand %q", args[0])
	return 2
}

@(private = "file")
Pane_Split_Opts :: struct {
	tab_id:      u32,
	session_id:  u32,
	session_ref: string,
	dir_str:     string,
	ratio_str:   string,
	cmd_start:   int,
}

@(private = "file")
_parse_pane_split_opts :: proc(args: []string) -> (opts: Pane_Split_Opts, ok: bool) {
	opts.dir_str = "h"
	opts.cmd_start = -1
	i := 0
	for i < len(args) {
		if args[i] == "--" { opts.cmd_start = i; break }
		switch args[i] {
		case "--tab":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --tab"); return {}, false }
			v, v_ok := strconv.parse_uint(args[i + 1], 10)
			if !v_ok || v == 0 { fmt.eprintln("invalid tab id"); return {}, false }
			opts.tab_id = u32(v); i += 2
		case "--session":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --session"); return {}, false }
			opts.session_ref = args[i + 1]
			if v, is_id := _parse_id(opts.session_ref); is_id do opts.session_id = v
			i += 2
		case "--dir":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --dir"); return {}, false }
			opts.dir_str = args[i + 1]; i += 2
		case "--ratio":
			if i + 1 >= len(args) { fmt.eprintln("missing argument for --ratio"); return {}, false }
			opts.ratio_str = args[i + 1]; i += 2
		case:
			fmt.eprintfln("termctl pane split: unexpected option %q", args[i])
			return {}, false
		}
	}
	return opts, true
}

@(private = "file")
_pane_split :: proc(args: []string) -> int {
	opts, ok := _parse_pane_split_opts(args)
	if !ok do return 2
	session_id := opts.session_id
	if session_id == 0 && len(opts.session_ref) > 0 {
		resolved, code := app_session_ref_cli(opts.session_ref)
		if code != 0 do return code
		session_id = resolved
	}
	if session_id == 0 {
		spec: proto.Spawn_Msg
		spawn_args := args[opts.cmd_start:] if opts.cmd_start >= 0 else []string{}
		if !app_cli_parse_new(spawn_args, &spec) {
			fmt.eprintln("termctl pane split: cannot parse spawn arguments")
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
	strings.write_string(&b, "pane split")
	if opts.tab_id > 0 do fmt.sbprintf(&b, " --tab %d", opts.tab_id)
	fmt.sbprintf(&b, " --dir %s", opts.dir_str)
	if len(opts.ratio_str) > 0 do fmt.sbprintf(&b, " --ratio %s", opts.ratio_str)
	fmt.sbprintf(&b, " --session %d", session_id)
	_, ctl_ok, _, msg := app_send_ctl(strings.to_string(b))
	if !ctl_ok {
		fmt.println(session_id)
		fmt.eprintfln("termctl: %s", msg)
		return 1
	}
	fmt.println(session_id)
	return 0
}

@(private = "file")
_pane_close :: proc(args: []string) -> int {
	cmd := "pane close"
	if len(args) > 0 {
		v, ok := strconv.parse_uint(args[0], 10)
		if !ok || v == 0 { fmt.eprintln("invalid pane id"); return 2 }
		cmd = fmt.tprintf("pane close %d", v)
	}
	_, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("termctl pane close: %s", msg)
		return 1
	}
	return 0
}

@(private = "file")
_pane_swap :: proc(args: []string) -> int {
	if len(args) < 2 {
		fmt.eprintln("usage: termctl pane swap <a> <b>")
		return 2
	}
	a, ok1 := strconv.parse_uint(args[0], 10)
	b, ok2 := strconv.parse_uint(args[1], 10)
	if !ok1 || !ok2 || a == 0 || b == 0 {
		fmt.eprintln("usage: termctl pane swap <a> <b>")
		return 2
	}
	cmd := fmt.tprintf("pane swap %d %d", a, b)
	_, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("termctl pane swap: %s", msg)
		return 1
	}
	return 0
}
