package cli

// Built-in offline documentation for `termctl docs [topic]` and `termctl docs install`.

DOCS_TOPICS :: [?]string{"agent", "session", "peer", "grant", "daemon", "program", "define", "osc"}

docs_topic_content :: proc(topic: string) -> (string, bool) {
	switch topic {
	case "agent":   return TERM_DOCS_AGENT, true
	case "session": return TERM_DOCS_SESSION, true
	case "peer":    return TERM_DOCS_PEER, true
	case "grant":   return TERM_DOCS_GRANT, true
	case "daemon":  return TERM_DOCS_DAEMON, true
	case "program": return TERM_DOCS_PROGRAM, true
	case "define":  return TERM_DOCS_DEFINE, true
	case "osc":     return TERM_DOCS_OSC, true
	}
	return "", false
}

TERM_DOCS_OVERVIEW :: `# termctl — Unified Headless CLI Reference

termctl is the single headless CLI for managing Term sessions, peers, grants,
daemon lifecycle, and Lua Effect programs. It works from any terminal without Term.app.

## Global Options (before any command or session target)
  --peer <name>        Route operations to $TERM_SESSION_DIR/peers/<name>.sock (env: TERM_PEER)
  --session-dir <dir>  Use <dir> instead of $TERM_SESSION_DIR

## Global Commands (11 reserved verbs)
  termctl new [-a|--attach] [--name <name>] [-d <dir>] [-s <COLSxROWS>]
              [-e K=V]... [--clean-env] [--contract <file.lua>] [--as <name>] [-- <cmd...>]
  termctl ls [--peer | --grant | --program | --all] [--json]
  termctl status [--json]
  termctl whoami
  termctl peer <id|add|revoke|rm|ls> ...
  termctl grant <ls|allow|revoke|check|log> ...
  termctl daemon <stop --all | kick <client-id>>
  termctl program <ls|run|check> ...
  termctl docs [agent|session|peer|grant|daemon|program|define|osc | install|uninstall|status]
  termctl help [verb]
  termctl kill --exited                # remove every exited session

## Per-Session Operations
  termctl <id|name|.> <attach|read|send|mouse|snapshot|lease|cancel|signal|resize|kill>

  Use '.' as the target inside a Term session to refer to $TERM_SESSION_ID.
  Reserved global verbs and '.' cannot be used as --name in 'termctl new'.

## Exit Codes
  0  ok
  1  general error / operation failed
  2  bad arguments, reserved name, or core.sock / peer socket unavailable
  3  timeout (--until, -t)
  4  session exited before operation completed
  5  rejected (Forbidden, Busy / leased, OS auth failed, or unsupported input mode)

Run 'termctl docs <topic>' for focused documentation:
  agent · session · peer · grant · daemon · program · define · osc`

TERM_DOCS_AGENT :: `# termctl docs agent — Working From an Agent

## First Look
  termctl whoami                     # your own session id ($TERM_SESSION_ID)
  termctl ls                         # ID, STATE, PROCESS, NAME, APP for every local session
  termctl peer ls                    # peer names; a remote session is 'termctl --peer <name> <id> ...'
  termctl ls --all                   # sessions, peers, grants and programs in one call

## Run a Command in a Shell Session
  termctl <t> send 'make test' --key Enter
  termctl <t> read --until finish -t 10m    # wait for the command; exit 3 on timeout
  termctl <t> read --last                   # output of the last command (shell integration)
Wait with 'read --until', never with sleep.

## send: Every Argument Is One Item, Sent in Order
  plain argument     typed key by key; "\n" in it is an Enter key, "\t" a Tab key
                     (and "\r" an Enter key); any other control is refused: --key or --raw
  --key <name>       one key; the next argument is its name
  --paste <text>     takes the next argument as its text; bracketed paste only if
                     the program turned it on (?2004), else typed like plain text
  --raw <bytes>      bytes as given; escapes \n \r \t \e \\ \xHH
An argument that starts with '-' is read as an option: send such text with --paste.
'send --key Enter' alone is valid; text is optional.
  WRONG  termctl <t> send "hi" --paste --key Enter   # pastes "--key", types "Enter"
  RIGHT  termctl <t> send "hi" --key Enter

## Key Names (case does not matter)
  Enter Return Tab Backspace Escape Esc Delete Insert Home End PageUp PageDown
  Up Down Left Right F1..F35 Space, or one printable character (a, /, ...)
  Modifiers join with '+': ctrl+c  ctrl+d  alt+b  shift+Tab  ctrl+alt+Delete
  Not valid: C-c, ^C.

## Talking to Another Agent's TUI
  termctl ls                                  # its STATE should be idle before you type
  termctl <t> send "message" --key Enter
  termctl <t> read --until 'text:<start of message>' -t 10s   # it arrived (ssh lags;
                                              # a plain read right after send can show the old screen)
  termctl <t> read --until idle:5s -t 15m     # its turn ended: no output for 5s
prompt, running, idle and blocked test the state now, not a change: right after
send the agent is often still 'idle', so '--until idle' returns at once, and an
agent behind ssh may never show 'running'. finish waits for a new finish event.
'blocked' (OSC 7501) means it waits for a permission answer.
Only send input to a session the user asked you to drive.

## When It Fails
  exit 2  bad arguments, or no core / peer socket: check 'termctl status', 'peer ls'
  exit 3  --until timed out: the session is still running, read it again
  exit 5  rejected: no grant for that peer, or another client holds the lease

## The Window: term (only when the user works in Term.app)
termctl drives sessions; term arranges them in Term.app (starting it if
needed). Same pattern: thing, target, action.
  term <session> attach|focus|zoom|detach  show, focus, zoom, hide (keeps running)
  term tab new -- <cmd>                      a tab running cmd; prints the session id
  term tab <id|title|.> select | rename <n>
  term popup new -- <cmd>                    a popup over the active tab; prints the session id
  term view ls --json                        tabs and the sessions they show
Do not rearrange the user's window unless asked.`

TERM_DOCS_SESSION :: `# termctl docs session — Session Lifecycle & I/O

## Creating & Listing Sessions
  id=$(termctl new --name build -- make test)   # detached (default), prints numeric ID
  termctl new -a -- zsh                         # create and attach interactive TTY
  termctl new --contract worker.lua --as w -- cmd  # confine with term.define{allow=...}
  termctl ls [--json]                           # list local sessions
  termctl --peer prod ls                        # list sessions on peer 'prod'
  termctl whoami                                # print $TERM_SESSION_ID

## Per-Session Actions: termctl <id|name|.> <action>
  termctl <t> attach                            # interactive TTY (detach: Enter then ~.)
  termctl <t> read [--last] [-n <lines>] [--tail] [--output text|json]
                   [--until prompt|running|blocked|idle|finish|exit|idle:<dur>|text:<regex>]
                   [-t <timeout>]
  termctl <t> send [<text>] [--key <key>] [--paste <text>] [--raw <bytes>]...
  termctl <t> mouse click|scroll <col> <row> [--button left|middle|right] [--up|--down]
  termctl <t> snapshot [--history <N>] [--json] [--save <file>]
  termctl <t> lease [--pass] [--json]
  termctl <t> cancel [-t <sec>]
  termctl <t> signal <SIG>
  termctl <t> resize <COLSxROWS>
  termctl <t> kill`

TERM_DOCS_PEER :: `# termctl docs peer — Peer Identity & Auto-Bridge

Peers authenticate via pinned X25519 public keys and Noise XX encryption.
Every newly pinned peer starts default-deny unless an 'allow' contract is granted.

## Commands
  termctl peer id [--json]                        # print local x25519:... key & fingerprint
  termctl peer add <file.lua> [--replace]         # pin key (+ grant if 'allow' present; OS auth required)
  termctl peer add <name> <x25519:key> [--replace] # pin key only (default-deny, no OS auth)
  termctl peer revoke <name>                      # drop grant + cut active streams (keeps pin, no OS auth)
  termctl peer rm <name>                          # remove pin + grant + close bridge (no OS auth)
  termctl peer ls [--json]                        # list pins, bridge state, and grant status

## Connecting (over SSH, from a local Term session)
  termctl new --name prod-link -- ssh user@server -t termctl new -a
The server's attach client announces the bridge; it lasts while that attach
runs (detach, session end or SSH drop closes it). Run it again to reconnect.
A server session alone does not bridge: only an attach reads the SSH terminal.
  termctl peer ls                                 # BRIDGE active once linked

## Reaching a Peer
  termctl --peer <name> ls
  termctl --peer <name> <id> read`

TERM_DOCS_GRANT :: `# termctl docs grant — Authorization & Audit

Grants are declarative Lua manifests ('term.define{ allow = { ... } }') stored
atomically (0600) in $XDG_CONFIG_HOME/term/grants/<name>.lua.
Widening access requires OS authentication; revoking is instant without OS auth.

## Commands
  termctl grant ls [--json]                       # list active grants and connected clients
  termctl grant allow <file.lua> [--replace]      # validate & install grant (OS auth required)
  termctl grant revoke <client-id>                # revoke connected client immediately (no OS auth)
  termctl grant check [--json] [file.lua...]      # validate manifests; expired grant = failure
  termctl grant log [--client <id|name>] [-n <N>] [--json]  # read audit log`

TERM_DOCS_DAEMON :: `# termctl docs daemon — Owner-Only Daemon Control

## Status & Lifecycle
  termctl status [--json]              # daemon status, wire version, socket, counts (never auto-spawns)
  termctl daemon stop --all            # stop term-core and all sessions in this session-dir
  termctl daemon kick <client-id>      # force-disconnect one connected client`

TERM_DOCS_PROGRAM :: `# termctl docs program — Lua Effect Programs

Programs are pure Lua files returning 'term.define{ name, description, args, main }'.
The native executor performs all IO, sandboxing, and grant enforcement.

## Discovery Order
  1. ./.term/programs/<name>.lua
  2. $XDG_CONFIG_HOME/term/programs/<name>.lua

## Commands
  termctl program ls [--json]                    # list discovered programs
  termctl program run <file.lua|name> [args...]  # execute program in native Effect runtime
  termctl program check <file.lua|name> [--json] # validate syntax & contract without running main`

TERM_DOCS_DEFINE :: `# termctl docs define — Unified Lua Manifest (term.define)

All Term Lua files (peer, grant, contract, program) share one declarative format:

  return term.define {
    name        = "worker",
    description = "Confined build worker",

    peer = {
      key = "x25519:AbCdEf...",
    },

    allow = {
      spawn   = { max = 4,          expiry = "8h" },
      observe = { sessions = "any", expiry = "8h" },
      act     = { sessions = "own", expiry = "8h" },
    },

    args = {
      { "target", "make target", default = "test" },
    },
    main = function(p, args)
      -- executed only by 'termctl program run'
    end,
  }

Subcommands read only the fields they need; 'main' is never called by peer/grant/new/check.`

TERM_DOCS_OSC :: `# termctl docs osc — In-Band Terminal Sequences

Term uses standard and private OSC sequences for non-destructive observation:
  - OSC 133 (FinalTerm / shell integration): prompt, command start, output, and exit status
    powering 'termctl <t> read --last', '--block', and '--until prompt|finish'.
  - OSC 8 (Hyperlinks): detected as interactive elements in 'termctl <t> snapshot'.
  - OSC 8400: optional viewer layout hints (handled by GUI viewers; ignored by headless core).`

// TERM_DOCS_REVISION orders skill contents across builds, so a refresh only
// replaces an older one. Bump it whenever TERM_DOCS_SKILL_CONTENT changes
// (test_docs_skill_content_matches_revision fails until you do).
TERM_DOCS_REVISION :: "5"
TERM_DOCS_REVISION_MARK :: "<!-- term-docs-revision: " + TERM_DOCS_REVISION + " -->"

TERM_DOCS_SKILL_CONTENT :: `---
name: term
description: Drive sessions of the term terminal emulator with its termctl CLI. Use when the shell runs inside term or the user mentions "termctl": inspect sessions, run commands, send input, read screens, and drive TUIs. This is NOT Luvus: never use the luvus CLI/skill for term sessions.
---

` + TERM_DOCS_AGENT + "\n\n" + TERM_DOCS_OVERVIEW + "\n\n" + TERM_DOCS_SESSION + "\n\n" + TERM_DOCS_REVISION_MARK + "\n"
