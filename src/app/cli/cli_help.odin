package cli

// Help and usage tables for `termctl` (docs/TERMCTL_SPEC.md).

import "core:fmt"
import "core:strings"

Verb_Help :: struct {
	name:    string,
	args:    string,
	summary: string,
	detail:  string,
}

GLOBAL_VERBS := [?]Verb_Help{
	{
		"new",
		"[-a | --attach] [--name <name>] [-d <dir>] [-s <COLSxROWS>] [-e K=V]… [--clean-env] [--contract <file.lua>] [--as <name>] [-- <cmd…>]",
		"Start a detached session and print its id (-a/--attach: interactive TTY)",
		"Without -- <cmd>, runs $SHELL -l. --name cannot be '.' or a reserved global verb.\n" +
			"--clean-env passes only user, locale, PATH, and Term variables (then -e).\n" +
			"--contract <file.lua> confines the session monotonically using the allow block\n" +
			"of a term.define{…} file; --as defaults to name in the file or cmd basename.",
	},
	{
		"ls",
		"[--peer | --grant | --program | --all] [--json]",
		"List sessions (default), peers, grants, programs, or all",
		"With global --peer <name> before ls, lists sessions on that peer.\n" +
			"--json outputs structured JSON for every filter mode.",
	},
	{
		"status",
		"[--json]",
		"Show local daemon status (never auto-spawns)",
		"Prints running state, version, wire protocol version, socket path, and counts.",
	},
	{
		"whoami",
		"",
		"Print the id of the current session ($TERM_SESSION_ID)",
		"",
	},
	{
		"peer",
		"<id | add | revoke | rm | ls> …",
		"Manage pinned peer keys and auto-bridge status",
		"  peer id [--json]\n" +
			"  peer add <file.lua> [--replace]\n" +
			"  peer add <name> <x25519:key> [--replace]\n" +
			"  peer revoke <name>\n" +
			"  peer rm <name>\n" +
			"  peer ls [--json]",
	},
	{
		"grant",
		"<ls | allow | revoke | check | log> …",
		"Manage authorization contracts and audit log",
		"  grant ls [--json]\n" +
			"  grant allow <file.lua> [--replace]\n" +
			"  grant revoke <client-id>\n" +
			"  grant check [--json] [file.lua…]\n" +
			"  grant log [--client <id|name>] [-n <N>] [--json]",
	},
	{
		"daemon",
		"<stop --all | kick <client-id>>",
		"Owner-only daemon lifecycle control",
		"  daemon stop --all          stop core and all sessions in this session-dir\n" +
			"  daemon kick <client-id>    disconnect one client",
	},
	{
		"program",
		"<ls | run | check> …",
		"List, run, or validate term.define{…} Lua programs",
		"  program ls [--json]\n" +
			"  program run <file.lua|name> [args…]\n" +
			"  program check <file.lua|name> [--json]",
	},
	{
		"docs",
		"[session | peer | grant | daemon | program | define | osc | install | uninstall | status]",
		"Print offline docs or manage AI agent host installation",
		"",
	},
	{
		"help",
		"[verb]",
		"Show usage overview or details for a verb/action",
		"",
	},
	{
		"kill",
		"--exited",
		"Remove every exited session and print each removed id",
		"Running sessions are left alone. One session: termctl <id|name|.> kill.",
	},
}

SESSION_ACTIONS := [?]Verb_Help{
	{
		"attach",
		"",
		"Attach interactive TTY to session (detach: Enter then ~.)",
		"Requires a terminal on stdin. Exits 0 detached · 4 exited · 2 no terminal/core.",
	},
	{
		"read",
		"[--last] [-n <lines>] [--block last|<n>|id:<k>] [--since <mark>] [--clean] [--elements] [--tail] " +
			"[-t|--timeout <d>] [--output text|json]",
		"Read screen text or command output, or follow the screen",
		"Non-destructive. --tail follows until the session ends or -t runs out. To wait: termctl <t> wait.\n" +
			"--block last --since <mark>: the command that ended after that send.",
	},
	{
		"wait",
		"[--while <state>] [--until <cond>]… [--since <mark>] [-t|--timeout <d>] [--json]",
		"Wait until the session leaves a state or a condition holds",
		"  --while <state>  running | blocked | idle | prompt: ends when it is in another state, and prints that one\n" +
			"  --until <cond>   prompt | running | blocked | idle | finish | exit | idle:<dur> | text:<regex>\n" +
			"  --since <mark>   from 'send … --mark': ignore a state the session was already in before that input\n" +
			"The first condition met ends the wait. --until finish exits with the command's exit code.\n" +
			"  m=$(termctl 3 send 'make test' --key Enter --mark)\n" +
			"  termctl 3 wait --while running --since \"$m\" -t 10m\n" +
			"Exits 0 met · 1 the mark is newer than the session · 3 timeout (wait again) · 4 the session ended.",
	},
	{
		"send",
		"<text> [--key <key>…] [--paste <text>] [--raw <bytes>] [--mark | --json]",
		"Send text, keys, or paste atomically into session",
		"First-come atomic input; use lease for exclusive control.\n" +
			"--mark prints a mark of this input for 'wait --since' and 'read --block last --since'.",
	},
	{
		"mouse",
		"click|scroll <col> <row> [--button left|middle|right] [--up|--down] [--json]",
		"Send encoded mouse click or scroll event (1-based col, row)",
		"",
	},
	{
		"snapshot",
		"[--history <N>] [--json] [--save <file>]",
		"Capture structured screen, terminal modes, and elements",
		"",
	},
	{
		"lease",
		"[--pass] [--json]",
		"Hold exclusive input lease in the foreground",
		"Streams lease events until signal, stdin EOF, or takeover/exit. Exits 5 if busy.",
	},
	{
		"cancel",
		"[-t <sec>]",
		"Send SIGINT and wait for the prompt to return",
		"",
	},
	{
		"signal",
		"<SIG>",
		"Send a POSIX signal to the foreground process group (e.g. INT, TERM, HUP, KILL)",
		"",
	},
	{
		"resize",
		"<COLSxROWS>",
		"Resize session PTY dimensions (2x1..1000x500)",
		"",
	},
	{
		"kill",
		"",
		"Stop the session cleanly",
		"",
	},
}

APP_CLI_USAGE :: "usage: termctl [--peer <name>] [--session-dir <dir>] <command | <id|name|.> <action>> … (termctl help)"

// app_session_usage prints a session action's usage line; returns EXIT_USAGE (2).
app_session_usage :: proc(action: string) -> int {
	for a in SESSION_ACTIONS {
		if a.name != action do continue
		if len(a.args) > 0 {
			fmt.eprintfln("usage: termctl <id|name|.> %s %s", a.name, a.args)
		} else {
			fmt.eprintfln("usage: termctl <id|name|.> %s", a.name)
		}
		return EXIT_USAGE
	}
	fmt.eprintln(APP_CLI_USAGE)
	return EXIT_USAGE
}

// app_session_action_names returns all per-session actions, comma separated.
app_session_action_names :: proc() -> string {
	names := make([dynamic]string, context.temp_allocator)
	for a in SESSION_ACTIONS do append(&names, a.name)
	return strings.join(names[:], ", ", context.temp_allocator)
}

app_cli_termctl_help :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.println("termctl — unified headless CLI for term\n")
		fmt.println("usage: termctl [--peer <name>] [--session-dir <dir>] <command | <id|name|.> <action>> …\n")
		fmt.println("GLOBAL OPTIONS (before command or session target):")
		fmt.println("  --peer <name>        route to $TERM_SESSION_DIR/peers/<name>.sock (env: TERM_PEER)")
		fmt.println("  --session-dir <dir>  use <dir> instead of $TERM_SESSION_DIR\n")
		fmt.println("GLOBAL COMMANDS:")
		for v in GLOBAL_VERBS do fmt.printfln("  %-8s %s", v.name, v.summary)
		fmt.println("\nPER-SESSION ACTIONS (termctl <id|name|.> <action>):")
		for a in SESSION_ACTIONS do fmt.printfln("  %-8s %s", a.name, a.summary)
		fmt.println("\nTarget '.' resolves to $TERM_SESSION_ID. Reserved global verbs cannot be used as --name.")
		fmt.println("Exit codes: 0 ok · 1 error · 2 bad args/no core · 3 timeout · 4 exited · 5 rejected")
		fmt.println("Details: termctl help <verb|action> · Full reference: termctl docs")
		return EXIT_OK
	}
	// A name can be both a global verb and a session action (kill): show both.
	found := false
	for v in GLOBAL_VERBS {
		if v.name != args[0] do continue
		if len(v.args) > 0 {
			fmt.printfln("usage: termctl %s %s\n\n%s", v.name, v.args, v.summary)
		} else {
			fmt.printfln("usage: termctl %s\n\n%s", v.name, v.summary)
		}
		if len(v.detail) > 0 do fmt.printfln("\n%s", v.detail)
		found = true
	}
	for a in SESSION_ACTIONS {
		if a.name != args[0] do continue
		if found do fmt.println()
		if len(a.args) > 0 {
			fmt.printfln("usage: termctl <id|name|.> %s %s\n\n%s", a.name, a.args, a.summary)
		} else {
			fmt.printfln("usage: termctl <id|name|.> %s\n\n%s", a.name, a.summary)
		}
		if len(a.detail) > 0 do fmt.printfln("\n%s", a.detail)
		found = true
	}
	if found do return EXIT_OK
	fmt.eprintfln("termctl: unknown verb or action %q (termctl help)", args[0])
	return EXIT_USAGE
}
