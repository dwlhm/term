package feature_session_client

// Every binary that shows sessions is also its own holder and core: the tiers
// start each other by running this executable with argv[0] set to
// `libexec/term/holder`, `libexec/term/core` or `libexec/term/history`, dispatched first thing in main.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import history_feat "../history"
import holder_feat "../holder"
import core_feat "../session_core"
import proto "../session_proto"

// client_tier_main is the tier entry of a real binary's main: it registers the
// binary as a tier dispatcher (so it may self-exec tiers) and dispatches.
client_tier_main :: proc(args: []string) -> (handled: bool, code: int) {
	proto.register_tier_dispatcher()
	return client_tier_dispatch(args)
}

// client_tier_dispatch runs `libexec/term/holder <socket>`, `libexec/term/core`
// or `libexec/term/history` based on args[0] (no window, no SDL). handled = false for every other call.
client_tier_dispatch :: proc(args: []string) -> (handled: bool, code: int) {
	if len(args) == 0 do return false, 0
	if _argv0_is(args[0], proto.TIER_HOLDER_ARGV0) {
		if len(args) != 2 {
			fmt.eprintln("usage: libexec/term/holder <socket>")
			return true, 2
		}
		return true, holder_feat.holder_run(args[1])
	}
	if _argv0_is(args[0], proto.TIER_CORE_ARGV0) {
		if len(args) != 1 {
			fmt.eprintln("usage: libexec/term/core")
			return true, 2
		}
		return true, core_feat.core_run()
	}
	if _argv0_is(args[0], proto.TIER_HISTORY_ARGV0) {
		if len(args) != 1 {
			fmt.eprintln("usage: libexec/term/history")
			return true, 2
		}
		return true, history_feat.history_run()
	}
	return false, 0
}

@(private = "file")
_argv0_is :: proc(argv0, suffix: string) -> bool {
	if argv0 == suffix do return true
	if len(argv0) <= len(suffix) || !strings.has_suffix(argv0, suffix) do return false
	return argv0[len(argv0) - len(suffix) - 1] == '/'
}

// client_use_private_session points this process (and the core and holder it
// starts) at a session dir of its own: a scripted run never touches the user's
// sessions, and its tiers end with it, however it ends (SESSION_OWNED_ENV).
client_use_private_session :: proc() -> bool {
	buf, name_buf, path_buf: [256]u8
	dir, err := proto.session_dir(buf[:])
	if err.kind != .None do return false
	path, ok := proto.session_path(path_buf[:], dir, fmt.bprintf(name_buf[:], "s%d", int(posix.getpid())))
	return ok && os.set_env(proto.SESSION_DIR_ENV, path) == nil && os.set_env(proto.SESSION_OWNED_ENV, "1") == nil
}
