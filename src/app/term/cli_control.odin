package term

// `term <verb>`: the commands of the GUI binary (docs/SPEC.md §5). Window
// verbs talk to the running Term.app over ctl.sock; `client` and
// `transport` stay here until termbridge takes them (docs/SPEC.md §6).
// Exit codes: 0 ok · 1 error · 2 bad usage or no core.

import "core:fmt"
import "core:strings"

import cli "../cli"

TERM_USAGE :: "usage: term [options] | attach <id|name> | <view|group|tab|pane> … | client attach|connect … | transport stdio … (term --help)"

// WINDOW_VERBS: the verbs that drive the window of Term.app, for help and usage.
WINDOW_VERBS := [?]cli.Verb_Help{
	{"attach", "<id|name>", "Open a session in a new tab of Term.app", ""},
	{"view", "ls [--tree] [--json]", "List views, tabs and panes in Term.app", ""},
	{"group", "new [--name n] [--view v] | ls [--json] | rename <g> <name> | close <g>", "Manage tab groups (spaces) in Term.app", ""},
	{
		"tab",
		"new [--view v] [--group g] [--session id|name | -- cmd…] | close [id] | rename [id] <name> | --auto | move <tab> --group g | --ungroup",
		"Manage tabs in the running window of Term.app",
		"",
	},
	{"pane", "split [--tab t] [--dir h|v] [--ratio r] [--session id|name | -- cmd…] | close [id] | swap <a> <b>", "Manage panes in the active tab of Term.app", ""},
}

// app_run_control_cli runs a `term <verb>`; handled = false for `term` with
// no verb or with GUI flags (the window starts).
app_run_control_cli :: proc(args: []string) -> (handled: bool, exit_code: int) {
	if len(args) < 2 do return false, cli.EXIT_OK
	verb, rest := args[1], args[2:]
	switch verb {
	case "--help", "-h", "help": return true, app_cli_help(rest)
	case "client":               return true, app_cli_client(rest)
	case "transport":            return true, cli.app_cli_transport(rest)
	case "attach", "view", "group", "tab", "pane":
		if len(rest) > 0 && cli.is_help(rest[0]) do return true, app_cli_help({verb})
	}
	switch verb {
	case "attach": return true, app_cli_attach(rest)
	case "view":   return true, app_cli_view(rest)
	case "group":  return true, app_cli_group(rest)
	case "tab":    return true, app_cli_tab(rest)
	case "pane":   return true, app_cli_pane(rest)
	}
	if strings.has_prefix(verb, "-") do return false, cli.EXIT_OK
	fmt.eprintfln("term: unknown command %q\n%s", verb, TERM_USAGE)
	return true, cli.EXIT_USAGE
}

// app_cli_usage prints a window verb's usage line; the usage exit code.
app_cli_usage :: proc(verb: string) -> int {
	for v in WINDOW_VERBS {
		if v.name != verb do continue
		fmt.eprintfln("usage: term %s %s", v.name, v.args)
		return cli.EXIT_USAGE
	}
	fmt.eprintln(TERM_USAGE)
	return cli.EXIT_USAGE
}

// app_cli_help: `term --help`, or one window verb's usage.
app_cli_help :: proc(args: []string) -> int {
	if len(args) > 0 {
		for v in WINDOW_VERBS {
			if v.name != args[0] do continue
			fmt.printfln("usage: term %s %s\n\n%s", v.name, v.args, v.summary)
			return cli.EXIT_OK
		}
		fmt.eprintfln("term: unknown command %q\n%s", args[0], TERM_USAGE)
		return cli.EXIT_USAGE
	}
	fmt.println("term — GPU terminal emulator with persistent sessions\n")
	fmt.println("  term [options]                     open a window (or focus the running one)")
	for v in WINDOW_VERBS do fmt.printfln("  term %-29s %s", v.name, v.summary)
	fmt.println("  term client attach|connect …       sessions of another machine, in a window or this terminal")
	fmt.println("  term transport stdio …             session link on stdin/stdout (ssh forced command)\n")
	fmt.println("Client & daemon CLIs:")
	fmt.println("  termctl --help                     drive sessions, attach this terminal, run programs, studio, skill")
	fmt.println("  termd --help                       owner daemon control (status, stop, grant, kick)")
	return cli.EXIT_OK
}
