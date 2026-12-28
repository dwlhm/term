package cli

// The options before a termctl verb (docs/internal/TERMCTL_SPEC.md §2):
// `termctl [--peer <name>] [--session-dir <dir>] <verb> …`.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import rt "../../features/session_runtime"

GLOBAL_PEER        :: "--peer"
GLOBAL_SESSION_DIR :: "--session-dir"

Termctl_Globals :: struct {
	peer:        string, // "" = $TERM_PEER, if any
	session_dir: string, // "" = $TERM_SESSION_DIR as it is
}

// termctl_parse_globals takes the global options off the front of args (the
// last of a repeated one wins); ok = false for one without a value.
termctl_parse_globals :: proc(args: []string) -> (g: Termctl_Globals, rest: []string, ok: bool) {
	rest = args
	for len(rest) > 0 && (rest[0] == GLOBAL_PEER || rest[0] == GLOBAL_SESSION_DIR) {
		if len(rest) < 2 || rest[1] == "" {
			fmt.eprintfln("termctl: %s needs a value", rest[0])
			return g, rest, false
		}
		if rest[0] == GLOBAL_PEER do g.peer = rest[1]
		else do g.session_dir = rest[1]
		rest = rest[2:]
	}
	return g, rest, true
}

// _session_dir_valid rejects empty paths, path traversal segments (".."), and
// control characters / NUL bytes in --session-dir.
@(private = "file")
_session_dir_valid :: proc(dir: string) -> bool {
	if len(dir) == 0 do return false
	for i := 0; i < len(dir); i += 1 {
		b := dir[i]
		if b < 0x20 || b == 0x7f do return false
	}
	for seg in strings.split_multi(dir, {"/", "\\"}, context.temp_allocator) {
		if seg == ".." do return false
	}
	return true
}

// termctl_apply_globals aims this run, and the termctl processes it starts
// (a program's p.term), at the session dir and the peer; the exit code.
termctl_apply_globals :: proc(g: Termctl_Globals) -> int {
	if g.session_dir != "" {
		if !_session_dir_valid(g.session_dir) {
			fmt.eprintln("termctl: invalid --session-dir: path traversal or control character")
			return EXIT_USAGE
		}
		// Absolute, though it may not exist yet: a core started for this run,
		// in another working dir, listens there too.
		dir := g.session_dir
		if !filepath.is_abs(dir) {
			cwd, cerr := os.get_working_directory(context.temp_allocator)
			if cerr != nil {
				fmt.eprintfln("termctl: %s: %v", dir, cerr)
				return EXIT_USAGE
			}
			dir, _ = filepath.join({cwd, dir}, context.temp_allocator)
		}
		os.set_env(rt.SESSION_DIR_ENV, dir)
	}
	peer := g.peer
	if peer == "" do peer = os.get_env(rt.PEER_ENV, context.temp_allocator)
	if err := rt.session_link_peer(peer); err.kind != .None {
		fmt.eprintfln("termctl: %s", err.reason)
		return EXIT_USAGE
	}
	if g.peer != "" do os.set_env(rt.PEER_ENV, g.peer)
	return EXIT_OK
}
