package term

TERM_SKILL_NAME: string : "term"

TERM_SKILL_CONTENT: string : (
	"---\n" +
	"name: term\n" +
	"description: >-\n" +
	"  Drive sessions of the term terminal emulator with its `termctl` CLI.\n" +
	"  Use when the shell runs inside term or the user mentions " +
	"\"termctl\":\n" +
	"  inspect sessions, run commands, send input, read screens, and " +
	"drive TUIs.\n" +
	"  This is NOT Luvus: never use the luvus CLI/skill for term " +
	"sessions.\n" +
	"---\n" +
	"\n" +
	"# termctl\n" +
	"\n" +
	"Every shell in a term window or started with `termctl new` " +
	"has an id;\n" +
	"programs get `TERM_SESSION_ID=<id>` (`termctl whoami`).\n" +
	"\n" +
	"## Rules\n" +
	"- Interacting with a session uses two core verbs:\n" +
	"  - `termctl send <id> …`: send text, keys, mouse events, or raw bytes " +
	"into PTY.\n" +
	"  - `termctl read [id] …`: read text, command output (`--last`), or " +
	"follow (`--tail`).\n" +
	"- Follow execution without polling (`--until` is repeatable, stops on first match):\n" +
	"  - `termctl read <id> --until finish`: wait for the next command finish " +
	"(exits with the command's exit code, or 1 on error without code).\n" +
	"  - `termctl read <id> --until prompt`: wait until session state is prompt " +
	"(5s grace if source stays pgrp without OSC 133, or `-t <d>`).\n" +
	"  - `termctl read <id> --until running|blocked`: wait until session enters " +
	"that state (exits immediately if already in it).\n" +
	"  - `termctl read <id> --until text:<regex>`: wait until a line " +
	"matches the regex.\n" +
	"  - `termctl read <id> --until idle:<dur>`: wait until no output " +
	"arrives for `<dur>` (e.g. `500ms`, `2s`, `1m`).\n" +
	"  - `termctl read <id> --until exit`: wait until process exits.\n" +
	"- Interrupt cleanly with `termctl cancel <id>` (SIGINT and wait for " +
	"prompt).\n" +
	"- Ask a session for something with `termctl tell`; it is taken by a worker " +
	"waiting in\n" +
	"  `termctl next` (no worker waiting: rejected at once, exit 5). Start `next` " +
	"before\n" +
	"  spawning a worker; omit `-t` for long tasks (waits forever) and use " +
	"`termctl tell --async` for fire-and-forget callbacks.\n" +
	"- When you get a request (`termctl next`), answer it with `termctl answer <request> " +
	"<text>`\n" +
	"  (`--failed` if you could not do it); report on the way with " +
	"`termctl progress`.\n" +
	"- Exit codes: 0 ok · 1 error or failed request · 2 bad args or no core · " +
	"3 timeout · 4 early exit · 5 rejected (also: your grant does not allow it).\n" +
	"- Parties on another machine (term installed there) come in through a " +
	"transport\n" +
	"  program (`term.transport` in Lua) with a grant of their own; `termd " +
	"grant ls`\n" +
	"  shows who is connected (principal, mode) and `termd kick <client>` drops one.\n" +
	"\n" +
	"## Commands\n" +
	"| Goal | Command |\n" +
	"|---|---|\n" +
	"| Who am I · list | `termctl whoami` · `termctl ls [--json]` |\n" +
	"| Start session | `termctl new [-d dir] [-s CxR] [-e K=V]… [--name name] [--clean-env] [-- prog args…]` |\n" +
	"| Window layout | `term split <right|down> [id]` · `term tab [id]` · `term show` |\n" +
	"| View in window | `term session attach <id>` |\n" +
	"| Resize session | `termctl resize <id> <COLSxROWS>` |\n" +
	"| Send input | `termctl send <id> [text] [--key K] [--click P] [--raw S]…` |\n" +
	"| Mouse input | `termctl mouse [id] click|scroll <col> <row> [--button left|middle|right] [--up|--down]` |\n" +
	"| Hold input lease | `termctl lease [id] [--pass] [--json]` (releases on SIGINT/SIGTERM/EOF) |\n" +
	"| Read screen | `termctl read [id] [-n lines] [--last] [--clean] [--elements]` |\n" +
	"| Follow updates | `termctl read [id] [--tail] [--until prompt|running|blocked|finish|exit|idle:<d>|text:<re>]… [-t d]` |\n" +
	"| Interrupt | `termctl cancel <id> [-t sec]` |\n" +
	"| Send signal | `termctl signal <id> <name|number>` |\n" +
	"| Terminate | `termctl kill <id>` |\n" +
	"| Ask a session | `termctl tell <id> <text|-> [--async] [-t s]` · `termctl result <request> [--wait|--cancel]` |\n" +
	"| Take requests | `termctl next [id] [-t s] [--json]` · `termctl answer <request> <text|-> [--failed]` · `termctl progress <request> <text>` |\n" +
	"| Run a term program | `termctl run <program> [args…]` (`termctl program ls` lists them) |\n" +
	"| Daemon & clients | `termd status` · `termd grant ls [--json]` · `termd kick <client>` · `termd stop --all` |\n" +
	"\n" +
	"## Recipes\n" +
	"```bash\n" +
	"# Run command in background session and wait for prompt:\n" +
	"SH=$(termctl new --name worker -d ~/project)\n" +
	"termctl send \"$SH\" \"make test\" --key Enter\n" +
	"termctl read \"$SH\" --until prompt\n" +
	"termctl read \"$SH\" --last\n" +
	"\n" +
	"# Ask a worker session and wait for its answer (stdout):\n" +
	"termctl tell \"$SH\" \"summarize the failing tests\"\n" +
	"\n" +
	"# Serve the requests sent to your own session:\n" +
	"termctl next --json        # {id, from, body}\n" +
	"termctl answer <id> \"done: 3 tests fixed\"\n" +
	"\n" +
	"# Wait for a spawned agent/worker to report back (no polling/timer):\n" +
	"termctl next \"$ME\" --json > /tmp/reply.json & NEXT_PID=$!\n" +
	"W=$(termctl new --name worker -d ~/project -- zsh -lic \"res=\\$(...); termctl tell $ME \\\"\\$res\\\" --async\")\n" +
	"term split right \"$W\"\n" +
	"wait $NEXT_PID\n" +
	"\n" +
	"# Split pane and view in running window:\n" +
	"term split right \"$SH\"\n" +
	"\n" +
	"# Programs: ready-made tools in Lua (termctl run <program> --help shows how):\n" +
	"termctl program ls\n" +
	"```\n" +
	"\n" +
	"## Driving TUIs: term programs\n" +
	"For full-screen programs (lazygit, vim, fzf), use or write a term program:\n" +
	"```bash\n" +
	"termctl program ls             # ready-made ones, each with --help\n" +
	"termctl snapshot <id>          # the screen and its elements, for writing one\n" +
	"```\n" +
	""
)
