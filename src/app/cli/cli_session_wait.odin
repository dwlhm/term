package cli

// `termctl <t> wait`: block until the session leaves a state (--while) or a
// condition holds (--until). With --since <mark> a state at rest counts only
// when the session came to it after that input, so a turn that ended before
// the wait began is seen and the state from before the send is not.

import "core:fmt"
import "core:strings"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"

Cli_Wait_Options :: struct {
	id:          u32,
	conds:       [MAX_WAIT_CONDS]Wait_Cond,
	cond_count:  int,
	since:       Maybe(Send_Mark),
	timeout_sec: f64,
	as_json:     bool,
	print_rows:  bool, // `read --tail`: print the screen as it grows
	clean:       bool,
	err_msg:     string,
}

app_cli_session_wait :: proc(ref: string, args: []string) -> int {
	opts, ok := app_cli_parse_wait(args)
	if !ok {
		fmt.eprintln(opts.err_msg)
		return EXIT_USAGE
	}
	c: plat_ipc.Client
	if err := rt.session_open(&c, .Cli, false); err.kind != .None do return app_fail(err)
	defer plat_ipc.client_close(&c)
	id, rerr := app_session_ref(&c, ref)
	if rerr.code != EXIT_OK do return app_session_ref_fail(rerr)
	opts.id = id
	return _cli_wait_run(&c, opts)
}

app_cli_parse_wait :: proc(args: []string) -> (opts: Cli_Wait_Options, ok: bool) {
	for i := 0; i < len(args); i += 1 {
		name, val := args[i], ""
		has_val := false
		if eq := strings.index_byte(name, '='); eq > 0 && strings.has_prefix(name, "--") {
			name, val, has_val = name[:eq], name[eq + 1:], true
		}
		if name == "--json" && !has_val {
			opts.as_json = true
			continue
		}
		switch name {
		case "--while", "--until", "--since", "-t", "--timeout", "--output":
		case:
			opts.err_msg = fmt.tprintf("unknown option '%s'", args[i]) if strings.has_prefix(name, "-") else "too many arguments for wait"
			return opts, false
		}
		if !has_val {
			i += 1
			if i < len(args) do val = args[i] // else "": each option below refuses it
		}
		if !_wait_option(&opts, name, val) do return opts, false
	}
	if opts.cond_count == 0 {
		opts.err_msg = "wait for what? --while <state> or --until <condition> (termctl help wait)"
		return opts, false
	}
	return opts, true
}

@(private = "file")
_wait_option :: proc(opts: ^Cli_Wait_Options, name, val: string) -> bool {
	switch name {
	case "--while":
		cond, msg, ok := app_parse_while_cond(val)
		return _add_wait_cond(opts, cond, msg, ok)
	case "--until":
		cond, msg, ok := app_parse_until_cond(val)
		return _add_wait_cond(opts, cond, msg, ok)
	case "--since":
		mark, ok := send_mark_parse(val)
		if !ok {
			opts.err_msg = MARK_HINT
			return false
		}
		opts.since = mark
	case "-t", "--timeout":
		sec, ok := app_parse_timeout(val)
		if !ok {
			opts.err_msg = TIMEOUT_HINT
			return false
		}
		opts.timeout_sec = sec
	case "--output":
		if val != "json" && val != "text" {
			opts.err_msg = "--output takes text or json"
			return false
		}
		opts.as_json = val == "json"
	}
	return true
}

@(private = "file")
_add_wait_cond :: proc(opts: ^Cli_Wait_Options, cond: Wait_Cond, msg: string, ok: bool) -> bool {
	if !ok {
		opts.err_msg = msg
		return false
	}
	if opts.cond_count >= MAX_WAIT_CONDS {
		opts.err_msg = "too many conditions"
		return false
	}
	opts.conds[opts.cond_count] = cond
	opts.cond_count += 1
	return true
}

// _state_since: state was reached after mark. A command or turn that ended
// moves finish_seq; Blocked ends nothing, but its report is stamped with the
// screen generation it came in. No mark: any state counts.
@(private = "package")
_state_since :: proc(state: proto.Session_State, finish_seq: u32, status_gen: u64, since: Maybe(Send_Mark)) -> bool {
	mark, has := since.?
	if !has do return true
	switch state {
	case .Prompt, .Idle:  return finish_seq > mark.finish_seq
	case .Blocked:        return status_gen > mark.gen
	case .Running, .Exit: return true
	}
	return true
}
