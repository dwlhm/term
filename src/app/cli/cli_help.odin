package cli

// One table describes every `termctl` session verb: the overview, per-verb
// help and usage errors all print from it.

import "core:fmt"
import "core:strings"

Verb_Help :: struct {
	name:    string,
	args:    string,
	summary: string,
	detail:  string,
}

SESSION_VERBS := [?]Verb_Help{
	{
		"new",
		"[-it] [-d dir] [-s COLSxROWS] [-e K=V]… [--name name] [--clean-env] [--contract c.lua] [--allow spec]… [--as name] [-- prog args…]",
		"Start a background session; prints its id (-it: attach this terminal)",
		"The program keeps running after the CLI exits. " +
			"Its environment has\nTERM_SESSION_ID=<id> " +
			"(and TERM_PROGRAM=term). Markers of the agent session that started\n" +
			"term (CLAUDECODE, CODEX_THREAD_ID, …) are never passed on.\n" +
			"--name must be unique among live sessions (empty names may repeat).\n" +
			"--clean-env passes only HOME, USER, SHELL, PATH, locale, XDG_*,\n" +
			"SSH_AUTH_SOCK and Term's own variables (then -e).\n" +
			"-it shows the new session on this terminal, as `termctl attach` does,\n" +
			"instead of printing its id.\n" +
			"--contract (a term.contract file) and --allow (as termctl guest takes it)\n" +
			"confine the session: every process of its POSIX session, and every session\n" +
			"those start, acts under that contract as --as (default: the program's name),\n" +
			"cut by what you have. A client without the local grant always confines\n" +
			"the sessions it starts to its own grant.",
	},
	{
		"attach",
		"<id|name>",
		"Show a session on this terminal; Enter then ~. detaches",
		"Needs a terminal on stdin; the session follows its size. `~.` typed at the\n" +
			"start of a line detaches (`~~` types one `~`); the session keeps running.\n" +
			"Exits 0 detached · 4 the session ended · 2 no terminal or no core.",
	},
	{
		"kill",
		"<id|name>",
		"End the program and remove the session",
		"",
	},
	{
		"ls",
		"[--json | --output text|json]",
		"List sessions (state, app, msg, pid, cwd, size, held-by, title)",
		"",
	},
	{
		"resize",
		"<id|name> <COLSxROWS>",
		"Resize a session no window shows",
		"",
	},
	{
		"whoami",
		"",
		"Print the id of the session this shell runs in ($TERM_SESSION_ID)",
		"",
	},
	{
		"read",
		"[id|name] [-n lines] [--last] [--block last|<n>|id:<k>] [--clean] [--elements] [--tail] " +
			"[--until <cond>]… [-t|--timeout <d>] [--output text|json]",
		"Read screen text, command output, or interactive UI elements",
		"Never alters session, size, scroll or focus. -n adds history; " +
			"--last reads\nlast command output; --clean strips box drawing; " +
			"--elements lists UI elements;\n--tail streams updates; --until " +
			"<cond> (repeatable, stops on first match):\n" +
			"prompt | running | blocked | idle (agent) | finish | exit | idle:<dur> (quiet) | text:<regex>.\n" +
			"When finish triggers, termctl exits with the command's exit code.\n" +
			"--block reads a finished block from the history tier (1 = last, id:<k> by id);\n" +
			"with --until finish --block last it prints the block that ends next (exit 0;\n" +
			"history down: exit 2; no such block: exit 1).",
	},
	{
		"send",
		"<id|name> [text] [--key K] [--click P] [--raw S]…",
		"Send keystrokes, text, mouse events or raw bytes into session",
		"Batched atomic input into the session's PTY. " +
			"Never alters scroll or focus.",
	},
	{
		"mouse",
		"[id|name] click|scroll <col> <row> [--button left|middle|right] [--up|--down] [--json]",
		"Send a mouse click or wheel event to a session as a real mouse would",
		"1-based <col> <row>. Defaults to $TERM_SESSION_ID, left button for click,\n" +
			"and --down for scroll. click exits 5 when the program does not take the mouse.\n" +
			"scroll goes where the GUI's wheel goes: a wheel report when the program\n" +
			"reports the mouse; else on the alternate screen cursor up/down (DECCKM-aware)\n" +
			"under ?1007 (on by default); exits 5 with the reason when ?1007 l leaves the\n" +
			"wheel nothing to send, or on the main screen, where the wheel scrolls a\n" +
			"viewer's view into history (termctl never moves a view).",
	},
	{
		"lease",
		"[id|name] [--pass] [--json]",
		"Hold exclusive input lease on a session in the foreground",
		"Defaults to $TERM_SESSION_ID. Streams Lease_Event lines (or JSON lines\n" +
			"with --json) until SIGINT/SIGTERM, stdin EOF, or takeover/exit/removal,\n" +
			"then releases the lease (flushing held human input). --pass lets human\n" +
			"typing pass through (handoff mode). Exits 5 if already leased.",
	},
	{
		"snapshot",
		"<id|name> [-n lines] [--json] [--save file]",
		"The parsed screen and its elements (for writing programs)",
		"Never resizes, scrolls or focuses the session. Lists the elements found on it\n" +
			"(marked by the program: OSC 133, OSC 8; inferred: panels, dialogs, buttons,\n" +
			"toggles, inputs, list items, bars) with 1-based [row,col width x height].\n" +
			"-n adds scrollback lines; --save writes the JSON snapshot to a file\n" +
			"(p:screen_load reads it).",
	},
	{
		"signal",
		"<id|name> <INT|TERM|HUP|9…>",
		"Signal the session's foreground process group (like ^C)",
		"",
	},
	{
		"cancel",
		"<id|name> [-t sec]",
		"Interrupt a running command (SIGINT) and wait for the prompt",
		"",
	},
}

APP_CLI_USAGE :: "usage: termctl [--peer <name>] [--session-dir <dir>] <verb> … (termctl --help lists the verbs)"

// app_session_usage prints a verb's usage line from SESSION_VERBS; exit 1.
app_session_usage :: proc(verb: string) -> int {
	for v in SESSION_VERBS {
		if v.name != verb do continue
		fmt.eprintfln("usage: termctl %s %s", v.name, v.args)
		return EXIT_ERROR
	}
	fmt.eprintln(APP_CLI_USAGE)
	return EXIT_ERROR
}

// app_session_verb_names: every termctl verb, comma separated.
app_session_verb_names :: proc() -> string {
	names := make([dynamic]string, context.temp_allocator)
	for v in SESSION_VERBS do append(&names, v.name)
	append(&names, "run", "check", "program", "skill", "studio")
	return strings.join(names[:], ", ", context.temp_allocator)
}

app_cli_termctl_help :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.println("termctl — client CLI for term sessions and programs\n")
		fmt.println("usage: termctl [--peer <name>] [--session-dir <dir>] <verb> …\n")
		fmt.println("GLOBAL OPTIONS (before the verb):")
		fmt.println("  --peer <name>        reach a linked peer at $TERM_SESSION_DIR/peers/<name>.sock")
		fmt.println("                       instead of core.sock (default: $TERM_PEER); never starts a core")
		fmt.println("  --session-dir <dir>  use <dir> instead of $TERM_SESSION_DIR for this run\n")
		fmt.println("SESSION VERBS:")
		for v in SESSION_VERBS do fmt.printfln("  %-8s %s", v.name, v.summary)
		fmt.println("\nPROGRAMS & UI:")
		fmt.println("  run      Run a term program (termctl run <program> --help)")
		fmt.println("  guest    Run a command as a narrowed guest (termctl guest --help)")
		fmt.println("  check    Validate a contract or program (termctl check <file.lua> [--json])")
		fmt.println("  program  List programs in library (termctl program ls [--json])")
		fmt.println("  studio   Native multi-surface GPU compositor TUI cockpit")
		fmt.println("  skill    Manage AI agent skill (termctl skill <setup|status|show|remove>)")
		fmt.println("\nA session ref is an id or an exact live name (termctl new --name; names are unique).")
		fmt.println("Inside a term session, $TERM_SESSION_ID is your own id (termctl whoami).")
		fmt.println("Exit codes: 0 ok · 1 error · 2 bad arguments / no core · 3 timed out · 4 exited · 5 rejected")
		fmt.println("Details: termctl <verb> --help")
		return EXIT_OK
	}
	switch args[0] {
	case "run":     return app_cli_run({"--help"})
	case "guest":   return app_cli_guest({"--help"})
	case "check":   return app_cli_check({"--help"})
	case "program": return app_cli_program({"--help"})
	case "skill":   return app_cli_skill({"--help"})
	case "studio":  return app_cli_studio({"--help"})
	}
	for v in SESSION_VERBS {
		if v.name != args[0] do continue
		fmt.printfln("usage: termctl %s %s\n\n%s", v.name, v.args, v.summary)
		if len(v.detail) > 0 do fmt.printfln("\n%s", v.detail)
		return EXIT_OK
	}
	fmt.eprintfln("termctl: unknown verb %q (termctl --help)", args[0])
	return EXIT_USAGE
}
