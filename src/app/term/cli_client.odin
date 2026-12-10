package term

// `term client`: what shows a session (spec 2, D21). `attach` opens it in a
// window of Term, or with --tty in the terminal this runs in (over SSH, in a
// tmux pane), where Enter then `~.` detaches.

import "core:fmt"
import "core:os"
import posix "core:sys/posix"
import client_vt "../../features/client_vt"
import api "../../features/session_api"
import cli "../cli"

APP_CLIENT_USAGE :: "usage: term client attach [<scheme>:<target>] <id> [--tty] | connect <scheme>:<target> [-- <command…>]"

app_cli_client :: proc(args: []string) -> int {
	if len(args) > 0 && (args[0] == "--help" || args[0] == "-h") {
		fmt.println(APP_CLIENT_USAGE)
		fmt.println("  attach <id>        show session <id> in a window of Term")
		fmt.println("  attach <id> --tty  show it in this terminal (the default over SSH); Enter then ~. detaches")
		fmt.println("  attach ssh:host <id> [--tty]  the same for session <id> of another machine")
		fmt.println("  connect ssh:host [-- <cmd…>]  run cmd (default: $SHELL) with every termctl command reaching that machine")
		fmt.println("                     (runs term-adapter-<scheme> from PATH; see docs/PROTOCOL.md, Remote helpers)")
		return cli.EXIT_OK
	}
	if len(args) > 0 {
		switch args[0] {
		case "attach":  return _client_attach(args[1:])
		case "connect": return _client_connect(args[1:])
		}
	}
	fmt.eprintln(APP_CLIENT_USAGE)
	return cli.EXIT_USAGE
}

@(private = "file")
_client_attach :: proc(args: []string) -> int {
	if len(args) > 0 {
		if scheme, target, remote := remote_target(args[0]); remote do return _client_attach_remote(scheme, target, args[1:])
	}
	id: u32
	have, tty := false, false
	for a in args {
		if a == "--tty" {
			tty = true
		} else if v, is_id := api.api_parse_id(a); is_id && !have {
			id, have = v, true
		} else {
			fmt.eprintln(APP_CLIENT_USAGE)
			return cli.EXIT_ERROR
		}
	}
	if !have {
		fmt.eprintln(APP_CLIENT_USAGE)
		return cli.EXIT_ERROR
	}
	// Over SSH there is no window to open here: this terminal is the client.
	buf: [256]u8
	if !tty && os.get_env(buf[:], "SSH_TTY") != "" && posix.isatty(0) do tty = true
	if tty do return client_vt.client_vt_run(id, 0, 1)
	cmd := fmt.tprintf("tab new --session %d", id)
	_, ok, _, msg := app_send_ctl(cmd)
	if !ok {
		fmt.eprintfln("term client attach: %s", msg)
		return cli.EXIT_ERROR
	}
	return cli.EXIT_OK
}
