package term

TERM_SKILL_NAME: string : "term"

TERM_SKILL_CONTENT: string : (
	"---\n" +
	"name: term\n" +
	"description: >-\n" +
	"  Drive sessions of the term terminal emulator with its `term " +
	"session` CLI.\n" +
	"  Use when the shell runs inside term or the user mentions " +
	"\"term session\":\n" +
	"  inspect sessions, run commands, send input, read screens, and " +
	"drive TUIs.\n" +
	"  This is NOT Luvus: never use the luvus CLI/skill for term " +
	"sessions.\n" +
	"---\n" +
	"\n" +
	"# term sessions\n" +
	"\n" +
	"Every shell in a term window or started with `term session new` " +
	"has an id;\n" +
	"programs get `TERM_SESSION_ID=<id>` (`term session whoami`).\n" +
	"\n" +
	"## Rules\n" +
	"- Interacting with a session uses two core verbs:\n" +
	"  - `send <id> …`: send text, keys, mouse events, or raw bytes " +
	"into PTY.\n" +
	"  - `read [id] …`: read text, command output (`--last`), or " +
	"follow (`--tail`).\n" +
	"- Follow execution without polling:\n" +
	"  - `read <id> --tail --prompt`: stream updates until prompt " +
	"returns (waits 5s startup grace for OSC 133, or `-t s`).\n" +
	"  - `read <id> --tail --until \"<text>\"`: stream updates until " +
	"text appears.\n" +
	"  - `read <id> --tail --exit`: wait until process exits.\n" +
	"- Interrupt cleanly with `cancel <id>` (SIGINT and wait for " +
	"prompt).\n" +
	"- Ask a session for something with `tell`; it is taken by a worker " +
	"waiting in\n" +
	"  `next` (no worker waiting: rejected at once, exit 5). Start `next` " +
	"before\n" +
	"  spawning a worker; omit `-t` for long tasks (waits forever) and use " +
	"`tell --async` for fire-and-forget callbacks.\n" +
	"- When you get a request (`next`), answer it with `answer <request> " +
	"<text>`\n" +
	"  (`--failed` if you could not do it); report on the way with " +
	"`progress`.\n" +
	"- Exit codes: 0 ok · 1 error or failed request · 2 no core · " +
	"3 timeout · 4 early exit · 5 rejected (also: your grant does not allow it).\n" +
	"- Parties on another machine (term installed there) come in through a " +
	"transport\n" +
	"  program (`term.transport` in Lua) with a grant of their own; `term " +
	"client ls`\n" +
	"  shows who is connected (principal, mode) and `term client kick` drops one.\n" +
	"\n" +
	"## Commands\n" +
	"| Goal | Command |\n" +
	"|---|---|\n" +
	"| Who am I · list | `term session whoami` · `ls [--output json]` |\n" +
	"| Start session | `new [-d dir] [-s CxR] [-e K=V]… [--name name] [--clean-env] [-- prog args…]` |\n" +
	"| Window layout | `term split <right|down> [id]` · `term tab [id]` · `term show` |\n" +
	"| View in window | `attach <id>` |\n" +
	"| Resize session | `resize <id> <COLSxROWS>` |\n" +
	"| Send input | `send <id> [text] [--key K] [--click P] [--raw S]…` |\n" +
	"| Read screen | `read [id] [-n lines] [--last] [--clean] [--elements]` |\n" +
	"| Follow updates | `read [id] --tail [--until S] [--prompt] [--exit]` |\n" +
	"| Interrupt | `cancel <id> [-t sec]` |\n" +
	"| Send signal | `signal <id> <name|number>` |\n" +
	"| Terminate | `kill <id>` |\n" +
	"| Ask a session | `tell <id> <text|-> [--async] [-t s]` · `result <request> [--wait|--cancel]` |\n" +
	"| Take requests | `next [id] [-t s] [--json]` · `answer <request> <text|-> [--failed]` · `progress <request> <text>` |\n" +
	"| Run a term program | `term run <program> [args…]` (`term program ls` lists them) |\n" +
	"| Who is connected | `term client ls [--output json]` · `term client kick <client>` |\n" +
	"\n" +
	"## Recipes\n" +
	"```bash\n" +
	"# Run command in background session and wait for prompt:\n" +
	"SH=$(term session new --name worker -d ~/project)\n" +
	"term session send \"$SH\" \"make test\" --key Enter\n" +
	"term session read \"$SH\" --tail --prompt\n" +
	"term session read \"$SH\" --last\n" +
	"\n" +
	"# Ask a worker session and wait for its answer (stdout):\n" +
	"term session tell \"$SH\" \"summarize the failing tests\"\n" +
	"\n" +
	"# Serve the requests sent to your own session:\n" +
	"term session next --json        # {id, from, body}\n" +
	"term session answer <id> \"done: 3 tests fixed\"\n" +
	"\n" +
	"# Wait for a spawned agent/worker to report back (no polling/timer):\n" +
	"term session next \"$ME\" --json > /tmp/reply.json & NEXT_PID=$!\n" +
	"W=$(term session new --name worker -d ~/project -- zsh -lic \"res=\\$(...); term session tell $ME \\\"\\$res\\\" --async\")\n" +
	"term split right \"$W\"\n" +
	"wait $NEXT_PID\n" +
	"\n" +
	"# Split pane and view in running window:\n" +
	"term split right \"$SH\"\n" +
	"\n" +
	"# Programs: ready-made tools in Lua (term run <program> --help shows how):\n" +
	"term program ls\n" +
	"```\n" +
	"\n" +
	"## Driving TUIs: term programs\n" +
	"For full-screen programs (lazygit, vim, fzf), use or write a term program:\n" +
	"```bash\n" +
	"term program ls                # ready-made ones, each with --help\n" +
	"term session snapshot <id>     # the screen and its elements, for writing one\n" +
	"```\n" +
	""
)
