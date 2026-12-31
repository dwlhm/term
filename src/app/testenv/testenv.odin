package testenv

// Test support for the CLI packages: a scratch TMPDIR with no session
// overrides and no peer, so a test never reaches the Term the developer is
// using (quit-scope IM-7). Paths carry the pid (parallel worktrees share /tmp).

import "core:fmt"
import "core:os"
import "core:testing"

import rt "../../features/session_runtime"
TMPDIR_ENV :: "TMPDIR"

// Session_Env holds what isolate replaced, for restore.
Session_Env :: struct {
	tmp, xdg_state, dir, sock, peer:                           string,
	had_tmp, had_xdg_state, had_dir, had_sock, had_peer:       bool,
	base:                                                      string,
}

// isolate points TMPDIR and XDG_STATE_HOME at a fresh /tmp/tq-<pid>-<name> and
// unsets the session dir, control socket and peer overrides.
isolate :: proc(t: ^testing.T, name: string) -> (e: Session_Env) {
	e.tmp, e.had_tmp = os.lookup_env(TMPDIR_ENV, context.allocator)
	e.xdg_state, e.had_xdg_state = os.lookup_env(rt.XDG_STATE_ENV, context.allocator)
	e.dir, e.had_dir = os.lookup_env(rt.SESSION_DIR_ENV, context.allocator)
	e.sock, e.had_sock = os.lookup_env(rt.CTL_SOCK_ENV, context.allocator)
	e.peer, e.had_peer = os.lookup_env(rt.PEER_ENV, context.allocator)
	e.base = fmt.aprintf("/tmp/tq-%d-%s", os.get_pid(), name)
	testing.expect(t, os.make_directory(e.base, {.Read_User, .Write_User, .Execute_User}) == nil, "scratch dir")
	os.set_env(TMPDIR_ENV, e.base)
	os.set_env(rt.XDG_STATE_ENV, e.base)
	os.unset_env(rt.SESSION_DIR_ENV)
	os.unset_env(rt.CTL_SOCK_ENV)
	os.unset_env(rt.PEER_ENV)
	rt.session_link_peer("")
	return
}

// restore puts back what isolate replaced and removes the scratch dir.
restore :: proc(e: ^Session_Env) {
	_put(TMPDIR_ENV, e.tmp, e.had_tmp)
	_put(rt.XDG_STATE_ENV, e.xdg_state, e.had_xdg_state)
	_put(rt.SESSION_DIR_ENV, e.dir, e.had_dir)
	_put(rt.CTL_SOCK_ENV, e.sock, e.had_sock)
	_put(rt.PEER_ENV, e.peer, e.had_peer)
	rt.session_link_peer("")
	os.remove_all(e.base)
	delete(e.tmp); delete(e.xdg_state); delete(e.dir); delete(e.sock); delete(e.peer); delete(e.base)
}

@(private = "file")
_put :: proc(key, v: string, had: bool) {
	if had do os.set_env(key, v)
	else do os.unset_env(key)
}
