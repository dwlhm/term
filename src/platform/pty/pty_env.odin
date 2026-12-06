package platform_pty

// The environment a spawned program gets. The holder's own environment is
// frozen when the holder starts, so it carries the identity of whatever
// started it (another terminal, an agent session); those entries are not the
// child's and are dropped. A clean environment keeps only ENV_CLEAN_KEEP of
// it. Then TERM_ENV, then extra_env, where a later entry replaces every
// earlier entry with the same key.

import "core:strings"
import posix "core:sys/posix"

// The same build define as the terminal's TERM_VERSION (the git tag).
@(private = "file")
TERM_VERSION :: #config(TERM_VERSION, "0.0.0-dev")

// Our identity, set after the scrubbed user environment (extra_env wins over both).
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

// Per-process markers of a coding-agent session (an entry ending in '_' is a
// prefix). A program in a term session is not part of that agent session:
// Claude Code, for one, stops recording a session it takes for a child.
// The agents' own settings (e.g. CLAUDE_CODE_MAX_OUTPUT_TOKENS) still pass.
@(private = "file")
AGENT_SESSION_MARKERS := [?]string{
	"CLAUDECODE", "CLAUDE_PID", "CLAUDE_ENV_FILE", "CLAUDE_EFFORT",
	"CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT",
	"CLAUDE_CODE_EXECPATH", "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_CODE_MESSAGING_",
	"CODEX_THREAD_ID", "CODEX_SESSION_ID", "CODEX_SANDBOX", "CODEX_SANDBOX_",
	"CODEX_CI", "CODEX_PERMISSION_PROFILE",
	"AI_AGENT", "OPENCODE", "OPENCODE_SESSION_ID", "OPENCODE_TERMINAL",
}

// What a clean environment keeps (same entry syntax): the user, locale and
// paths, Term's own session location (so `term` inside talks to this core),
// the ssh agent and XDG dirs. No tokens, no devshell: a login shell rebuilds it.
@(private = "file")
ENV_CLEAN_KEEP := [?]string{
	"HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "TZ",
	"LANG", "LANGUAGE", "LC_", "XDG_", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING",
	"TERM_SESSION_DIR", "TERM_CTL_SOCK", "TERM_SESSION_OWNED",
}

_is_foreign_term_env :: proc(entry: string) -> bool {
	if strings.has_prefix(entry, "TERM=") || strings.has_prefix(entry, "COLORTERM=") do return true
	if strings.has_prefix(entry, "TERM_PROGRAM=") || strings.has_prefix(entry, "TERM_PROGRAM_VERSION=") do return true
	if strings.has_prefix(entry, "GHOSTTY_") || strings.has_prefix(entry, "KITTY_") do return true
	if strings.has_prefix(entry, "WEZTERM_") || strings.has_prefix(entry, "ITERM_") do return true
	if strings.has_prefix(entry, "ALACRITTY_") || strings.has_prefix(entry, "KONSOLE_") do return true
	if strings.has_prefix(entry, "WARP_") || strings.has_prefix(entry, "TABBY_") do return true
	if strings.has_prefix(entry, "WT_SESSION=") || strings.has_prefix(entry, "TERMINFO=") do return true
	return false
}

_is_agent_session_env :: proc(entry: string) -> bool { return _key_in(entry, AGENT_SESSION_MARKERS[:]) }

_is_clean_env_kept :: proc(entry: string) -> bool { return _key_in(entry, ENV_CLEAN_KEEP[:]) }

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

@(private)
_exec_env :: proc(extra_env: []string, clean: bool) -> []cstring {
	out := make([dynamic]cstring)
	if posix.environ != nil {
		for i := 0; posix.environ[i] != nil; i += 1 {
			entry := string(posix.environ[i])
			dropped := !_is_clean_env_kept(entry) if clean else _is_foreign_term_env(entry) || _is_agent_session_env(entry)
			if dropped do continue
			if _overridden(entry, TERM_ENV[:]) || _overridden(entry, extra_env) do continue
			append(&out, strings.clone_to_cstring(entry))
		}
	}
	for entry in TERM_ENV do if !_overridden(entry, extra_env) do append(&out, strings.clone_to_cstring(entry))
	for entry, i in extra_env {
		if strings.index_byte(entry, '=') <= 0 || _overridden(entry, extra_env[i + 1:]) do continue
		append(&out, strings.clone_to_cstring(entry))
	}
	append(&out, nil)
	return out[:]
}

@(private = "file")
_overridden :: proc(entry: string, by: []string) -> bool {
	eq := strings.index_byte(entry, '=')
	if eq <= 0 do return false
	for o in by do if len(o) > eq && o[eq] == '=' && o[:eq] == entry[:eq] do return true
	return false
}
