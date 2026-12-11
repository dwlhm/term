package term

// `term client`: sessions of another machine, until termbridge takes them
// (docs/SPEC.md §6). A local session opens with `term attach`, or in this
// terminal with `termctl attach`.

import "core:fmt"
import cli "../cli"

APP_CLIENT_USAGE :: "usage: term client attach <scheme>:<target> <id> [--tty] | connect <scheme>:<target> [-- <command…>]"

app_cli_client :: proc(args: []string) -> int {
	if len(args) > 0 && cli.is_help(args[0]) {
		fmt.println(APP_CLIENT_USAGE)
		fmt.println("  attach ssh:host <id>        show session <id> of another machine in a window of its own")
		fmt.println("  attach ssh:host <id> --tty  in this terminal (the default over SSH); Enter then ~. detaches")
		fmt.println("  connect ssh:host [-- <cmd…>]  run cmd (default: $SHELL) with every termctl command reaching that machine")
		fmt.println("                     (runs term-adapter-<scheme> from PATH; see docs/PROTOCOL.md, Remote helpers)")
		return cli.EXIT_OK
	}
	if len(args) > 0 {
		switch args[0] {
		case "attach":  return _client_attach_remote(args[1:])
		case "connect": return _client_connect(args[1:])
		}
	}
	fmt.eprintln(APP_CLIENT_USAGE)
	return cli.EXIT_USAGE
}
