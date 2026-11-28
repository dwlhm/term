package term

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
		"[-d dir] [-s COLSxROWS] [-e K=V]… [--name name] [--clean-env] [-- prog args…]",
		"Start a background session; prints its id",
		"The program keeps running after the CLI exits. " +
			"Its environment has\nTERM_SESSION_ID=<id> " +
			"(and TERM_PROGRAM=term). Markers of the agent session that started\n" +
			"term (CLAUDECODE, CODEX_THREAD_ID, …) are never passed on.\n" +
			"--clean-env passes only HOME, USER, SHELL, PATH, locale, XDG_*,\n" +
			"SSH_AUTH_SOCK and Term's own variables (then -e).",
	},
	{
		"kill",
		"<id>",
		"End the program and remove the session",
		"",
	},
	{
		"ls",
		"[--json | --output text|json]",
		"List sessions (state, pid, cwd, size, held-by, requests, title)",
		"",
	},
	{
		"resize",
		"<id> <COLSxROWS>",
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
		"[id] [-n lines] [--last] [--clean] [--elements] [--tail] " +
			"[--until <cond>]… [-t|--timeout <d>] [--output text|json]",
		"Read screen text, command output, or interactive UI elements",
		"Never alters session, size, scroll or focus. -n adds history; " +
			"--last reads\nlast command output; --clean strips box drawing; " +
			"--elements lists UI elements;\n--tail streams updates; --until " +
			"<cond> (repeatable, stops on first match):\n" +
			"prompt | running | blocked | finish | exit | idle:<dur> | text:<regex>.\n" +
			"When finish triggers, termctl exits with the command's exit code.",
	},
	{
		"send",
		"<id> [text] [--key K] [--click P] [--raw S]…",
		"Send keystrokes, text, mouse events or raw bytes into session",
		"Batched atomic input into the session's PTY. " +
			"Never alters scroll or focus.",
	},
	{
		"mouse",
		"[id] click|scroll <col> <row> [--button left|middle|right] [--up|--down] [--json]",
		"Send a mouse click or wheel event to a session with mouse mode enabled",
		"1-based <col> <row>. Defaults to $TERM_SESSION_ID, left button for click,\n" +
			"and --down for scroll. Exits 5 when the program does not take the mouse.",
	},
	{
		"lease",
		"[id] [--pass] [--json]",
		"Hold exclusive input lease on a session in the foreground",
		"Defaults to $TERM_SESSION_ID. Streams Lease_Event lines (or JSON lines\n" +
			"with --json) until SIGINT/SIGTERM, stdin EOF, or takeover/exit/removal,\n" +
			"then releases the lease (flushing held human input). --pass lets human\n" +
			"typing pass through (handoff mode). Exits 5 if already leased.",
	},
	{
		"snapshot",
		"<id> [-n lines] [--json] [--save file]",
		"The parsed screen and its elements (for writing programs)",
		"Never resizes, scrolls or focuses the session. Lists the elements found on it\n" +
			"(marked by the program: OSC 133, OSC 8; inferred: panels, dialogs, buttons,\n" +
			"toggles, inputs, list items, bars) with 1-based [row,col width x height].\n" +
			"-n adds scrollback lines; --save writes the JSON snapshot to a file\n" +
			"(p:screen_load reads it).",
	},
	{
		"tell",
		"<id> <text|-> [--async] [-t seconds] [--parent request] [--json]",
		"Ask a session to do something and wait for its answer",
		"A worker of the session (waiting in `termctl next`) takes the request.\n" +
			"With none waiting it is rejected at once (exit 5): there is no queue.\n" +
			"Progress notes go to stderr, the answer to stdout. --async prints the\n" +
			"request id and returns (read it later: termctl result <id>).\n" +
			"-t: give up after that many seconds (default 1800). From inside a\n" +
			"session the request comes from it; a request it sends while serving one\n" +
			"serves that one (--parent names which): when that one ends, so does this.",
	},
	{
		"result",
		"<request>… [--wait|--follow] [-t seconds] [--json] | <request> --cancel",
		"Read, wait for or cancel a request you sent",
		"Without --wait: how it is now. --wait: until one of the requests ends\n" +
			"(-t, default 600 s); --follow: one request, its progress notes too.\n" +
			"Reading a finished result takes it; one nobody reads is kept 10 minutes.",
	},
	{
		"next",
		"[id] [-t seconds] [--json]",
		"Wait for the next request to a session (default: your own)",
		"Prints `request <n> from …` and the request; answer it with\n" +
			"termctl answer <n> <text>. -t: give up after that many seconds\n" +
			"(exit 3). Any client that may give the session input can answer it.",
	},
	{
		"answer",
		"<request> <text|-> [--failed] [--session id]",
		"Answer a request your session took (ends it)",
		"--failed: the answer is a failure (its sender exits 1). --session: the\n" +
			"session it went to, when you are not inside it.",
	},
	{
		"progress",
		"<request> <text|-> [--session id]",
		"Tell the sender how a request goes (replaces the last note)",
		"",
	},
	{
		"signal",
		"<id> <INT|TERM|HUP|9…>",
		"Signal the session's foreground process group (like ^C)",
		"",
	},
	{
		"cancel",
		"<id> [-t sec]",
		"Interrupt a running command (SIGINT) and wait for the prompt",
		"",
	},
}

APP_CLI_USAGE :: "usage: termctl <verb> … (termctl --help lists the verbs)"

// app_session_usage prints a verb's usage line from SESSION_VERBS; exit 1.
app_session_usage :: proc(verb: string) -> int {
	for v in SESSION_VERBS {
		if v.name != verb do continue
		fmt.eprintfln("usage: termctl %s %s", v.name, v.args)
		return 1
	}
	fmt.eprintln(APP_CLI_USAGE)
	return 1
}

// app_session_verb_names: every termctl verb, comma separated.
app_session_verb_names :: proc() -> string {
	names := make([dynamic]string, context.temp_allocator)
	for v in SESSION_VERBS do append(&names, v.name)
	append(&names, "run", "program", "skill", "studio")
	return strings.join(names[:], ", ", context.temp_allocator)
}

app_cli_help :: proc() -> int {
	fmt.println("term — GPU terminal emulator with persistent sessions\n")
	fmt.println("  term [options]                     open a window (or show the running one)")
	fmt.println("  term show | split <right|down> [id] | tab [id] | quit")
	fmt.println("  term session attach <id>           show a background session in the window")
	fmt.println("  term client attach|connect …       attach in window/tty or connect to another machine")
	fmt.println("  term transport stdio …             session link on stdin/stdout (ssh forced command)\n")
	fmt.println("Client & daemon CLIs:")
	fmt.println("  termctl --help                     drive sessions, run programs, studio, skill")
	fmt.println("  termd --help                       owner daemon control (status, stop, grant, kick)")
	return 0
}

app_cli_termctl_help :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.println("termctl — client CLI for term sessions and programs\n")
		fmt.println("SESSION VERBS:")
		for v in SESSION_VERBS do fmt.printfln("  %-8s %s", v.name, v.summary)
		fmt.println("\nPROGRAMS & UI:")
		fmt.println("  run      Run a term program (termctl run <program> --help)")
		fmt.println("  program  List or check programs (termctl program <ls|check>)")
		fmt.println("  studio   Native multi-surface GPU compositor TUI cockpit")
		fmt.println("  skill    Manage AI agent skill (termctl skill <setup|status|show|remove>)")
		fmt.println("\nInside a term session, $TERM_SESSION_ID is your own id (termctl whoami).")
		fmt.println("Exit codes: 0 ok · 1 error · 2 bad arguments / no core · 3 timed out · 4 exited · 5 rejected")
		fmt.println("Details: termctl <verb> --help")
		return 0
	}
	switch args[0] {
	case "run":     return app_cli_run({"--help"})
	case "program": return app_cli_program({"--help"})
	case "skill":   return app_cli_skill({"--help"})
	case "studio":  return app_cli_studio({"--help"})
	}
	for v in SESSION_VERBS {
		if v.name != args[0] do continue
		fmt.printfln("usage: termctl %s %s\n\n%s", v.name, v.args, v.summary)
		if len(v.detail) > 0 do fmt.printfln("\n%s", v.detail)
		return 0
	}
	fmt.eprintfln("termctl: unknown verb %q (termctl --help)", args[0])
	return 2
}
