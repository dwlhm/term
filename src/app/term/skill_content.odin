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
	"  - `termctl read <id> --block last|<n>|id:<k>`: a finished command's " +
	"output from the history tier (`--until finish --block last` waits for the " +
	"next one and prints it; exit 2 if history is down, 1 if no such block).\n" +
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
	"- Each session has an internal task queue (IDs: session `54`, task `54#7`, message `54#7.3`):\n" +
	"  - `termctl tell [session] <text> [--urgency low|normal|high|critical] [--timeout d]`: enqueue a task (prints `54#7`; never writes to PTY; cap full exits 5).\n" +
	"  - `termctl tell <req> <text>`: reply in the task thread (prints `54#7.N`; extends claim lease if you hold the claim).\n" +
	"  - `termctl tell <req> --done ok|fail [text]` | `--cancel`: complete (idempotent) or cancel.\n" +
	"  - `termctl queue claim [session] [--max n] [--no-wait]` | `queue claim <req>`: claim highest-urgency pending task(s). Claims belong to your session (`$TERM_SESSION_ID`), surviving reconnects.\n" +
	"  - `termctl queue [session]`, `queue show <req> [--since <msg>]`, `queue release <req>`, `queue wait <req> [--for reply|done] [--timeout d]`, `queue set [session] --max-claim n --cap n`.\n" +
	"- Exit codes: 0 ok · 1 error or failed request · 2 bad args or no core · " +
	"3 timeout · 4 early exit · 5 rejected (also: your grant does not allow it).\n" +
	"- Parties on another machine (term installed there) come in through a " +
	"transport\n" +
	"  program (`term.transport` in Lua) with a grant of their own; `termd " +
	"grant ls`\n" +
	"  shows who is connected (principal, mode) and `termd kick <client>` drops one.\n" +
	"  Named grants are owner-owned `term.contract{}` Lua files in\n" +
	"  `$XDG_CONFIG_HOME/term/grants` (default `~/.config/term/grants`):\n" +
	"  `termd grant allow <nama> [--class k] [--for d | --always] [--replace]`\n" +
	"  asks the OS once before writing, `termd grant check [--json] [file.lua]...`\n" +
	"  evaluates them, `termd grant remove <nama>` deletes one, and `termd grant\n" +
	"  ls [--json]` lists both clients and grant files. Default: 24h.\n" +
	"\n" +
	"## Commands\n" +
	"| Goal | Command |\n" +
	"|---|---|\n" +
	"| Who am I · list | `termctl whoami` · `termctl ls [--json]` |\n" +
	"| Start session | `termctl new [-d dir] [-s CxR] [-e K=V]… [--name name] [--notify <id-or-self>] [--clean-env] [-- prog args…]` |\n" +
	"| Window layout | `termctl tab new [--view v] [--group g] [--session id | -- cmd…]` · `termctl tab move <tab> --group g | --ungroup` · `termctl pane split [--dir h|v] [--session id | -- cmd…]` · `termctl view ls [--tree]` |\n" +
	"| Tab groups | `termctl group new [--name n]` · `termctl group ls [--json]` · `termctl group rename <g> <nama>` · `termctl group close <g>` (tabs close, sessions keep running) |\n" +
	"| Resize session | `termctl resize <id> <COLSxROWS>` |\n" +
	"| Send input | `termctl send <id> [text] [--key K] [--click P] [--raw S]…` |\n" +
	"| Mouse input | `termctl mouse [id] click|scroll <col> <row> [--button left|middle|right] [--up|--down]` |\n" +
	"| Hold input lease | `termctl lease [id] [--pass] [--json]` (releases on SIGINT/SIGTERM/EOF) |\n" +
	"| Read screen | `termctl read [id] [-n lines] [--last] [--block last|<n>|id:<k>] [--clean] [--elements]` |\n" +
	"| Follow updates | `termctl read [id] [--tail] [--until prompt|running|blocked|finish|exit|idle:<d>|text:<re>]… [-t d]` |\n" +
	"| Interrupt | `termctl cancel <id> [-t sec]` |\n" +
	"| Send signal | `termctl signal <id> <name|number>` |\n" +
	"| Terminate | `termctl kill <id>` |\n" +
	"| Enqueue / reply | `termctl tell [session] <text> [--urgency u] [--timeout d]` · `termctl tell <req> <text> \\| --done ok\\|fail [text] \\| --cancel` |\n" +
	"| Queue ops | `termctl queue [session]` · `queue show <req>` · `queue claim [session] [--max n] [--no-wait]` · `queue release <req>` · `queue wait <req> [--for reply\\|done]` · `queue set [session] --max-claim n --cap n` |\n" +
	"| Run a term program | `termctl run <program> [args…]` (`termctl program ls` lists them) |\n" +
	"| Run as a narrowed guest | `termctl guest [--as n] [--contract c.lua] [--allow observe:sessions=any;expiry=never,...] -- <cmd…>` (the program starts only after the core registers its pid; a nested guest can only narrow) |\n" +
	"| Daemon & clients | `termd status` · `termd grant ls [--json]` · `termd kick <client>` · `termd stop --all` |\n" +
	"| Named grants | `termd grant allow <nama> [--class k] [--for d \\| --always] [--replace]` · `termd grant check [--json] [file.lua]...` · `termd grant remove <nama>` |\n" +
	"\n" +
	"## Recipes\n" +
	"```bash\n" +
	"# Run command in background session and wait for prompt:\n" +
	"SH=$(termctl new --name worker -d ~/project)\n" +
	"termctl send \"$SH\" \"make test\" --key Enter\n" +
	"termctl read \"$SH\" --until prompt\n" +
	"termctl read \"$SH\" --last\n" +
	"\n" +
	"# Enqueue a task on lead session L, claim from worker W, reply, finish, and wait:\n" +
	"REQ=$(termctl tell \"$L\" \"build\" --urgency high)   # e.g. 54#1\n" +
	"termctl queue claim \"$L\"                          # in worker session W\n" +
	"termctl tell \"$REQ\" \"40%\"                         # reply 54#1.2 (extends lease)\n" +
	"termctl queue show \"$REQ\"\n" +
	"termctl tell \"$REQ\" --done ok \"passed\"\n" +
	"termctl queue wait \"$REQ\" --for done\n" +
	"\n" +
	"# Split pane and view in running window:\n" +
	"term split right \"$SH\"\n" +
	"\n" +
	"# Programs: ready-made tools in Lua (termctl run <program> --help shows how):\n" +
	"termctl program ls\n" +
	"\n" +
	"# Orchestrate child agents: give each a route back to your session,\n" +
	"# plus a core safety net when the child exits or blocks:\n" +
	"CH=$(termctl new --name reviewer --notify self -d ~/project/repo -e TERM_PARENT=$TERM_SESSION_ID -- claude -p \"review the diff\")\n" +
	"termctl ls                              # running | blocked | prompt | exit per session\n" +
	"termctl read \"$CH\" --last               # check without waiting (-n 40 adds history)\n" +
	"termctl read \"$CH\" --until finish -t 2m  # wait only when you need the result\n" +
	"# In the child, report back (types into the parent's PTY as ordinary input):\n" +
	"termctl send \"$TERM_PARENT\" \"DONE review 3 findings in auth\" --key enter\n" +
	"# termctl tell is different: never reaches a PTY; workers take it via queue claim.\n" +
	"# --notify only types `[term] session <id> <name> exited <code>` / `is blocked` once;\n" +
	"# results still come from the child via termctl send. Check termctl ls for state.\n" +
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
