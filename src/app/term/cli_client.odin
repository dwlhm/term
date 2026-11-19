package term

// `term client`: what shows a session (spec 2, D21). `attach` opens it in a
// window of Term, or with --tty in the terminal this runs in (over SSH, in a
// tmux pane), where Enter then `~.` detaches.

import "core:fmt"
import "core:os"
import posix "core:sys/posix"
import client_vt "../../features/client_vt"
import ctrl_feat "../../features/control"

APP_CLIENT_USAGE :: "usage: term client attach <id> [--tty] | attach <scheme>:<target> <id> | connect <scheme>:<target> [-- <command…>] | ls [--output json] | kick <client> | detach <client> [<session>]"

app_cli_client :: proc(args: []string) -> int {
	if len(args) > 0 && (args[0] == "--help" || args[0] == "-h") {
		fmt.println(APP_CLIENT_USAGE)
		fmt.println("  attach <id>        show session <id> in a window of Term")
		fmt.println("  attach <id> --tty  show it in this terminal (the default over SSH); Enter then ~. detaches")
		fmt.println("  attach ssh:host <id>          show session <id> of another machine in this terminal")
		fmt.println("  connect ssh:host [-- <cmd…>]  run cmd (default: $SHELL) with every term command reaching that machine")
		fmt.println("                     (runs term-adapter-<scheme> from PATH; see docs/PROTOCOL.md, Remote helpers)")
		fmt.println("  ls                 the clients connected to the session core")
		fmt.println("  kick <client>      disconnect a client")
		fmt.println("  detach <client> [<session>]  end a client's attaches (to one session, or all)")
		return 0
	}
	if len(args) > 0 {
		switch args[0] {
		case "attach":  return _client_attach(args[1:])
		case "connect": return _client_connect(args[1:])
		case "ls":     return _client_ls(args[1:])
		case "kick":   return _client_kick(args[1:])
		case "detach": return _client_detach(args[1:])
		}
	}
	fmt.eprintln(APP_CLIENT_USAGE)
	return 1
}

@(private = "file")
_client_attach :: proc(args: []string) -> int {
	if len(args) > 0 {
		if scheme, target, remote := remote_target(args[0]); remote {
			if len(args) != 2 {
				fmt.eprintln(APP_CLIENT_USAGE)
				return 1
			}
			if _, is_id := _parse_id(args[1]); !is_id {
				fmt.eprintln(APP_CLIENT_USAGE)
				return 1
			}
			exe, _ := os.get_executable_path(context.temp_allocator)
			return remote_run(scheme, target, {exe, "client", "attach", args[1], "--tty"})
		}
	}
	id: u32
	have, tty := false, false
	for a in args {
		if a == "--tty" {
			tty = true
		} else if v, is_id := _parse_id(a); is_id && !have {
			id, have = v, true
		} else {
			fmt.eprintln(APP_CLIENT_USAGE)
			return 1
		}
	}
	if !have {
		fmt.eprintln(APP_CLIENT_USAGE)
		return 1
	}
	// Over SSH there is no window to open here: this terminal is the client.
	buf: [256]u8
	if !tty && os.get_env(buf[:], "SSH_TTY") != "" && posix.isatty(0) do tty = true
	if tty do return client_vt.client_vt_run(id, 0, 1)
	req, perr := ctrl_feat.control_parse_request(fmt.tprintf("attach %d", id))
	if perr != .None {
		fmt.eprintfln("term: %s", ctrl_feat.control_parse_error_message(perr))
		return 1
	}
	_, code := _control_send_and_report(req)
	return code
}
