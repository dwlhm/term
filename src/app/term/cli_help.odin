package term

// One table describes every `term session` verb: the overview, per-verb help
// and usage errors all print from it.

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
		"[--output text|json]",
		"List sessions (state, pid, cwd, size, held-by, requests, title)",
		"",
	},
	{
		"attach",
		"<id>",
		"Show a background session in the running window",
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
			"[--output text|json]",
		"Read screen text, command output, or interactive UI elements",
		"Never alters session, size, scroll or focus. -n adds history; " +
			"--last reads\nlast command output; --clean strips box drawing; " +
			"--elements lists UI elements;\n--tail follows updates until " +
			"condition (--until, --prompt, --exit, --idle).",
	},
	{
		"send",
		"<id> [text] [--key K] [--click P] [--raw S]…",
		"Send keystrokes, text, mouse events or raw bytes into session",
		"Batched atomic input into the session's PTY. " +
			"Never alters scroll or focus.",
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
		"A worker of the session (waiting in `term session next`) takes the request.\n" +
			"With none waiting it is rejected at once (exit 5): there is no queue.\n" +
			"Progress notes go to stderr, the answer to stdout. --async prints the\n" +
			"request id and returns (read it later: term session result <id>).\n" +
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
			"term session answer <n> <text>. -t: give up after that many seconds\n" +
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

APP_CLI_USAGE :: "usage: term session <verb> … (term session --help lists the verbs)"

// app_session_usage prints a verb's usage line from SESSION_VERBS; exit 1.
app_session_usage :: proc(verb: string) -> int {
	for v in SESSION_VERBS {
		if v.name != verb do continue
		fmt.eprintfln("usage: term session %s %s", v.name, v.args)
		return 1
	}
	fmt.eprintln(APP_CLI_USAGE)
	return 1
}

// app_session_verb_names: every verb, comma separated (an unknown verb's error).
app_session_verb_names :: proc() -> string {
	names := make([dynamic]string, context.temp_allocator)
	for v in SESSION_VERBS do append(&names, v.name)
	return strings.join(names[:], ", ", context.temp_allocator)
}

app_cli_help :: proc() -> int {
	fmt.println("term — GPU terminal emulator with persistent sessions\n")
	fmt.println("  term                         open a window (or show the running one)")
	fmt.println("  term studio [--demo]         native multi-surface GPU compositor TUI cockpit")
	fmt.println("  term session <verb> …        sessions (below)")
	fmt.println("  term run <program> …         run a term program (term run <program> --help)")
	fmt.println("  term program <ls|check> …    the programs term run finds")
	fmt.println("  term client <attach|ls|kick|detach> …   who is connected; show a session in a window or this terminal")
	fmt.println("  term transport stdio …       a session link on stdin/stdout, for a pipe from elsewhere (ssh)")
	fmt.println("  term skill <setup|status|show|remove>   agent skill for AI coding agents")
	fmt.println("  term show | term split <right|down> [id] | term tab [id]")
	fmt.println("  term quit [-f] | term kill\n")
	fmt.println("SESSION VERBS:")
	for v in SESSION_VERBS do fmt.printfln("  %-8s %s", v.name, v.summary)
	fmt.println("\nInside a term session, $TERM_SESSION_ID is your own id (term session whoami).")
	fmt.println("Exit codes: 0 ok · 1 error (a request failed, was cancelled) · 2 no session core · 3 timed out · 4 wait --text ended first · 5 rejected")
	fmt.println("Details: term session <verb> --help")
	return 0
}

app_cli_session_help :: proc(args: []string) -> int {
	if len(args) == 0 do return app_cli_help()
	for v in SESSION_VERBS {
		if v.name != args[0] do continue
		fmt.printfln("usage: term session %s %s\n\n%s", v.name, v.args, v.summary)
		if len(v.detail) > 0 do fmt.printfln("\n%s", v.detail)
		return 0
	}
	fmt.eprintfln("term: unknown session verb %q (term session --help)", args[0])
	return 1
}
