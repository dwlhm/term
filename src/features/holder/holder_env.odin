package feature_holder

// The environment a session's program gets. The holder's own environment is
// frozen when the holder starts, so it carries the identity of whatever
// started it (another terminal, an agent session); those entries are not the
// program's and are dropped. A clean environment keeps only ENV_CLEAN_KEEP of
// it. Then TERM_ENV, then the request's entries, where a later entry replaces
// every earlier entry with the same key.

import "core:strings"
import posix "core:sys/posix"

// The same build define as the terminal's TERM_VERSION (the git tag).
@(private = "file")
TERM_VERSION :: #config(TERM_VERSION, "0.0.0-dev")

// Term's identity, set after the scrubbed holder environment (the request's
// entries win over both).
// No KITTY_WINDOW_ID: it tells programs they run in kitty, and some then drive
// `kitty @` remote control, which Term lacks. Kitty graphics support is found
// by its query (a=q), which Term answers.
@(private = "file")
TERM_ENV := [?]string{
	"TERM=xterm-256color",
	"COLORTERM=truecolor",
	"TERM_PROGRAM=term",
	"TERM_PROGRAM_VERSION=" + TERM_VERSION,
}

// Other terminals' identities (same entry syntax as below: an entry ending in
// '_' is a prefix). Term sets its own TERM, COLORTERM and TERM_PROGRAM*.
@(private = "file")
FOREIGN_TERMINAL_ENV := [?]string{
	"TERM", "COLORTERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERMINFO", "WT_SESSION",
	"GHOSTTY_", "KITTY_", "WEZTERM_", "ITERM_", "ALACRITTY_", "KONSOLE_", "WARP_", "TABBY_",
}

// Per-process markers of a coding-agent session. A program in a term session
// is not part of that agent session: Claude Code, for one, stops recording a
// session it takes for a child. The agents' own settings (e.g.
// CLAUDE_CODE_MAX_OUTPUT_TOKENS) still pass.
@(private = "file")
AGENT_SESSION_MARKERS := [?]string{
	"CLAUDECODE", "CLAUDE_PID", "CLAUDE_ENV_FILE", "CLAUDE_EFFORT",
	"CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT",
	"CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_MESSAGING_",
	"CODEX_THREAD_ID", "CODEX_SESSION_ID", "CODEX_SANDBOX", "CODEX_SANDBOX_",
	"CODEX_CI", "CODEX_PERMISSION_PROFILE",
	"AI_AGENT", "OPENCODE", "OPENCODE_SESSION_ID", "OPENCODE_TERMINAL",
}

// What a clean environment keeps: the user, locale and paths, Term's own
// session location (so `term` inside talks to this core), the ssh agent and
// XDG dirs. No tokens, no devshell: a login shell rebuilds it.
@(private = "file")
ENV_CLEAN_KEEP := [?]string{
	"HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "TZ",
	"LANG", "LANGUAGE", "LC_", "XDG_", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING",
	"TERM_SESSION_DIR", "TERM_CTL_SOCK", "TERM_SESSION_OWNED",
}

// _child_env: child_env of the holder's own environment.
@(private)
_child_env :: proc(request: []string, clean: bool) -> []string {
	own := make([dynamic]string, context.temp_allocator)
	if posix.environ != nil {
		for i := 0; posix.environ[i] != nil; i += 1 do append(&own, string(posix.environ[i]))
	}
	return child_env(own[:], request, clean)
}

// child_env composes a program's environment from own (the environment it
// would inherit) and the request's entries (an entry without a key is
// dropped); a pure function of its inputs (law P5). Strings are views of
// both; the slice is in context.temp_allocator.
child_env :: proc(own, request: []string, clean: bool) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	for entry in own {
		kept := _key_in(entry, ENV_CLEAN_KEEP[:]) if clean else !_key_in(entry, FOREIGN_TERMINAL_ENV[:]) && !_key_in(entry, AGENT_SESSION_MARKERS[:])
		if !kept || _overridden(entry, TERM_ENV[:]) || _overridden(entry, request) do continue
		append(&out, entry)
	}
	for entry in TERM_ENV do if !_overridden(entry, request) do append(&out, entry)
	for entry, i in request {
		if strings.index_byte(entry, '=') <= 0 || _overridden(entry, request[i + 1:]) do continue
		append(&out, entry)
	}
	return out[:]
}

// _key_in: entry's key is one of names, or starts with a name ending in '_'.
@(private = "file")
_key_in :: proc(entry: string, names: []string) -> bool {
	eq := strings.index_byte(entry, '=')
	if eq <= 0 do return false
	key := entry[:eq]
	for n in names {
		if strings.has_suffix(n, "_") {
			if strings.has_prefix(key, n) do return true
		} else if key == n {
			return true
		}
	}
	return false
}

// _overridden: an entry of by has entry's key.
@(private = "file")
_overridden :: proc(entry: string, by: []string) -> bool {
	eq := strings.index_byte(entry, '=')
	if eq <= 0 do return false
	for o in by do if len(o) > eq && o[eq] == '=' && o[:eq] == entry[:eq] do return true
	return false
}
