package term

// `term <verb>`: the commands of the GUI binary (docs/internal/SPEC.md §4).
// Window verbs talk to the running Term.app over ctl.sock; another machine's
// sessions come through termbridge (term --peer <name> …,
// docs/guides/remote-peers.md).
// Exit codes: 0 ok · 1 error · 2 bad usage or no core.

import "core:fmt"
import "core:os"
import "core:strings"
import rt "../../features/session_runtime"

import cli "../cli"

TERM_USAGE :: "usage: term [options] | [--peer <name>] <session> <verb> … | <app|view|group|tab|popup> … (term --help)"

// WINDOW_VERBS: the commands that drive the window of Term.app, for help and
// usage. A session is <id|name|.>; "." is this shell's session, or the
// focused one outside a term session.
WINDOW_VERBS := [?]cli.Verb_Help{
	{"<session>", "attach | focus | zoom | detach | close | swap <session> | split [--dir h|v] [--ratio r] [--no-focus] [--session <s> | -- cmd…]", "Show and arrange a session's pane in Term.app (term --peer <name> … for a linked machine's)", ""},
	{"tab", "new [--group g] [--no-focus] [--session <s> | -- cmd…] | <id|title|.> close | detach | select | rename <n> | rename --auto | move --group g | move <n> | ungroup", "Manage tabs in Term.app (a tab titled \"new\" is reached by its id)", ""},
	{"popup", "new [--title n] [--session <s> | -- cmd…] | ls [--json] | close <id>", "Run a program in a popup over the active tab (<id> is the session's, which new prints; close ends the program)", ""},
	{"group", "new [--name n] | ls [--json] | <id|name|.> rename <n> | close", "Manage tab groups in Term.app (a group named \"new\" or \"ls\" is reached by its id)", ""},
	{"view", "ls [--tree] [--json]", "List tabs and the sessions they show", ""},
	{"app", "reload", "Read config.json5 again", ""},
}

// OLD_VERBS: forms of the previous grammar, refused with the new one.
OLD_VERBS := [?][2]string{
	{"attach", "term attach <s> is now: term <s> attach"},
	{"pane", "term pane … is now: term <session> focus|zoom|detach|close|swap|split …"},
	{"client", "term client is gone: run `termctl <s> attach` over SSH in a pane here (it links the machines), then term --peer <name> <s> attach (docs/guides/remote-peers.md)"},
}

// app_run_control_cli runs a `term <verb>`; handled = false for `term` with
// no verb or with GUI flags (the window starts).
app_run_control_cli :: proc(args: []string) -> (handled: bool, exit_code: int) {
	if len(args) < 2 do return false, cli.EXIT_OK
	args := args
	// --peer <name> (or $TERM_PEER): the linked machine the sessions live on.
	peer, explicit := os.get_env(rt.PEER_ENV, context.temp_allocator), false
	if args[1] == "--peer" {
		if len(args) < 4 {
			fmt.eprintfln("term: --peer <name> <session> <verb> …\n%s", TERM_USAGE)
			return true, cli.EXIT_USAGE
		}
		peer, explicit = args[2], true
		args = args[2:]
	}
	verb, rest := args[1], args[2:]
	switch verb {
	case "--help", "-h", "help": return true, app_cli_help(rest)
	case "app", "view", "group", "tab", "popup":
		if len(rest) > 0 && cli.is_help(rest[0]) do return true, app_cli_help({verb})
		tab_new := verb == "tab" && len(rest) > 0 && rest[0] == "new"
		if explicit && !tab_new {
			fmt.eprintfln("term: --peer names where sessions live; term %s acts on this window only", verb)
			return true, cli.EXIT_USAGE
		}
		if verb == "popup" && peer != "" && len(rest) > 0 && rest[0] == "new" { // $TERM_PEER asks for another machine's
			fmt.eprintfln("term: a popup shows a session of this machine; unset %s first", rt.PEER_ENV)
			return true, cli.EXIT_USAGE
		}
		if !tab_new do return true, app_cli_window(verb, rest)
		if !_aim(peer) do return true, cli.EXIT_USAGE
		return true, app_cli_window(verb, rest, peer)
	}
	if strings.has_prefix(verb, "-") do return false, cli.EXIT_OK
	for old in OLD_VERBS do if verb == old[0] {
		fmt.eprintfln("term: %s", old[1])
		return true, cli.EXIT_USAGE
	}
	if !_aim(peer) do return true, cli.EXIT_USAGE
	return true, app_cli_session(verb, rest, peer)
}

// _aim points this CLI process's session links at peer ("" = this machine),
// so names resolve and `-- cmd…` starts there. Only a command does: the
// window started by `term` keeps its own links.
@(private = "file")
_aim :: proc(peer: string) -> bool {
	if peer == "" do return true
	if err := rt.session_link_peer(peer); err.kind != .None {
		fmt.eprintfln("term: %s", err.reason)
		return false
	}
	return true
}

// app_cli_help: `term --help`, or one command's usage.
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
	fmt.println()
	fmt.println("  term <command> --help             one command's usage")
	fmt.println("  (a session named like a command above, e.g. \"tab\", is reached by its id)\n")
	fmt.println("Session CLI:")
	fmt.println("  termctl --help                     drive sessions, attach this terminal, run programs, grants, peers")
	return cli.EXIT_OK
}
