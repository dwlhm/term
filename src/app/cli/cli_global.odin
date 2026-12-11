package cli

// The options before a termctl verb (docs/SPEC.md §3.3):
// `termctl [--peer <name>] [--session-dir <dir>] <verb> …`.

import "core:fmt"
import "core:os"
import "core:path/filepath"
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

// termctl_apply_globals aims this run, and the termctl processes it starts
// (a program's p.term), at the session dir and the peer; the exit code.
termctl_apply_globals :: proc(g: Termctl_Globals) -> int {
	if g.session_dir != "" {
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
	else do os.set_env(rt.PEER_ENV, peer)
	if err := rt.session_link_peer(peer); err.kind != .None {
		fmt.eprintfln("termctl: %s", err.reason)
		return EXIT_USAGE
	}
	return EXIT_OK
}
