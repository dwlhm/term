package feature_session_runtime_tests

// termctl --peer <name> reaches $TERM_SESSION_DIR/peers/<name>.sock instead
// of core.sock (docs/internal/TERMCTL_SPEC.md §2, §5); a missing link is "no core", and
// no core is ever started for a peer.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import ipc "../../../../packages/ipc"
import rt "../"

// _peer_scratch: a fresh session dir in TERM_SESSION_DIR; the caller removes it.
@(private = "file")
_peer_scratch :: proc(t: ^testing.T, name: string) -> string {
	dir := fmt.tprintf("/tmp/tqp-%d-%s", os.get_pid(), name)
	os.remove_all(dir)
	os.set_env(rt.SESSION_DIR_ENV, dir)
	return dir
}

@(private = "file")
_env_put :: proc(key, v: string, had: bool) {
	if had do os.set_env(key, v)
	else do os.unset_env(key)
}

@test
test_peer_endpoint_is_the_peers_socket :: proc(t: ^testing.T) {
	old, had := os.lookup_env(rt.SESSION_DIR_ENV, context.temp_allocator)
	defer _env_put(rt.SESSION_DIR_ENV, old, had)
	defer rt.session_link_peer("")
	dir := _peer_scratch(t, "ep")
	defer os.remove_all(dir)

	buf: [256]u8
	at, err := rt.session_endpoint(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, at, ipc.Endpoint{dir, "core.sock"})

	testing.expect_value(t, rt.session_link_peer("server").kind, ipc.Error_Kind.None)
	testing.expect_value(t, rt.session_peer(), "server")
	testing.expect(t, os.make_directory(fmt.tprintf("%s/peers", dir), {.Read_User, .Write_User, .Execute_User}) == nil, "peers dir")
	at, err = rt.session_endpoint(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, at, ipc.Endpoint{fmt.tprintf("%s/peers", dir), "server.sock"})

	testing.expect_value(t, rt.session_link_peer("").kind, ipc.Error_Kind.None)
	testing.expect_value(t, rt.session_peer(), "")
	at, err = rt.session_endpoint(buf[:])
	testing.expect_value(t, at, ipc.Endpoint{dir, "core.sock"})
}

// No peers dir, or no socket in it: no core (exit 2 in termctl), and none
// is started, whatever start asks.
@test
test_peer_without_link_is_no_core :: proc(t: ^testing.T) {
	old, had := os.lookup_env(rt.SESSION_DIR_ENV, context.temp_allocator)
	defer _env_put(rt.SESSION_DIR_ENV, old, had)
	defer rt.session_link_peer("")
	dir := _peer_scratch(t, "nolink")
	defer os.remove_all(dir)
	testing.expect_value(t, rt.session_link_peer("server").kind, ipc.Error_Kind.None)

	c: ipc.Client
	err := rt.session_open(&c, .Cli, start = true)
	testing.expect_value(t, err.kind, ipc.Error_Kind.No_Server)
	testing.expect_value(t, rt.error_text(err), "no link to peer server")

	testing.expect(t, os.make_directory(fmt.tprintf("%s/peers", dir), {.Read_User, .Write_User, .Execute_User}) == nil, "peers dir")
	err = rt.session_open(&c, .Cli, start = true)
	testing.expect_value(t, err.kind, ipc.Error_Kind.No_Server)
	testing.expect(t, !os.exists(fmt.tprintf("%s/core.sock", dir)), "no local core for a peer")
	testing.expect(t, !os.exists(fmt.tprintf("%s/peers/server.sock", dir)), "nothing listens for the peer")
}

// The history tier has a socket of its own: a peer link never reaches the
// local one in its place.
@test
test_peer_has_no_local_history :: proc(t: ^testing.T) {
	old, had := os.lookup_env(rt.SESSION_DIR_ENV, context.temp_allocator)
	defer _env_put(rt.SESSION_DIR_ENV, old, had)
	defer rt.session_link_peer("")
	dir := _peer_scratch(t, "hist")
	defer os.remove_all(dir)

	buf: [256]u8
	at, err := rt.history_endpoint(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, at, ipc.Endpoint{dir, "history.sock"})
	testing.expect_value(t, rt.session_link_peer("server").kind, ipc.Error_Kind.None)
	_, err = rt.history_endpoint(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.No_Server)
}

// A peer name is one plain path element; a bad one changes nothing.
@test
test_peer_name_is_one_path_element :: proc(t: ^testing.T) {
	defer rt.session_link_peer("")
	testing.expect_value(t, rt.session_link_peer("laptop").kind, ipc.Error_Kind.None)
	bad := [?]string{".", "..", "a/b", "/abs", "../up", "nul\x00x", strings.repeat("n", 200, context.temp_allocator)}
	for name in bad {
		testing.expectf(t, rt.session_link_peer(name).kind == .Unsafe_Path, "%q: want Unsafe_Path", name)
		testing.expectf(t, rt.session_peer() == "laptop", "%q changed the peer to %q", name, rt.session_peer())
	}
}

// T2 (Term core Spec v0, tab term): ctl.sock is never reached through a
// peer. With a peer chosen, the session link goes to peers/<name>.sock, and
// the control socket stays the local ctl.sock. (That only the same uid
// connects is the ipc listener's check, held with D1.)
@(test)
test_T2_a_peer_never_redirects_the_control_socket :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/t2-%d", os.get_pid())
	defer os.remove_all(dir)
	old_dir, had_dir := os.lookup_env(rt.SESSION_DIR_ENV, context.temp_allocator)
	old_ctl, had_ctl := os.lookup_env(rt.CTL_SOCK_ENV, context.temp_allocator)
	defer {
		if had_dir {
			os.set_env(rt.SESSION_DIR_ENV, old_dir)
		} else {
			os.unset_env(rt.SESSION_DIR_ENV)
		}
		if had_ctl {
			os.set_env(rt.CTL_SOCK_ENV, old_ctl)
		} else {
			os.unset_env(rt.CTL_SOCK_ENV)
		}
		_ = rt.session_link_peer("")
	}
	os.set_env(rt.SESSION_DIR_ENV, dir)
	os.unset_env(rt.CTL_SOCK_ENV)
	testing.expect(t, os.make_directory(dir, perms_0700()) == os.ERROR_NONE)
	testing.expect(t, os.make_directory(fmt.tprintf("%s/%s", dir, rt.PEERS_DIR), perms_0700()) == os.ERROR_NONE)
	testing.expect(t, rt.session_link_peer("laptop").kind == .None)

	buf: [256]u8
	ctl, err := rt.control_endpoint(buf[:])
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, ctl.dir, dir)
	testing.expect_value(t, ctl.name, "ctl.sock")
	sbuf: [256]u8
	sess, _ := rt.session_endpoint(sbuf[:])
	testing.expectf(t, strings.contains(sess.dir, rt.PEERS_DIR), "the session link does go to the peer (%v)", sess)
}

// A link aimed at a peer by argument (Term.app holds local and peer sessions
// at once) reaches peers/<name>.sock without touching
// the process-wide peer that termctl --peer sets, and never starts a core.
@test
test_peer_by_argument_leaves_the_process_peer_alone :: proc(t: ^testing.T) {
	old, had := os.lookup_env(rt.SESSION_DIR_ENV, context.temp_allocator)
	defer _env_put(rt.SESSION_DIR_ENV, old, had)
	defer rt.session_link_peer("")
	dir := _peer_scratch(t, "arg")
	defer os.remove_all(dir)
	buf: [256]u8
	at, err := rt.session_endpoint_peer(buf[:], "") // makes the session dir
	testing.expect_value(t, at, ipc.Endpoint{dir, "core.sock"})
	testing.expect(t, os.make_directory(fmt.tprintf("%s/peers", dir), {.Read_User, .Write_User, .Execute_User}) == nil, "peers dir")

	at, err = rt.session_endpoint_peer(buf[:], "box")
	testing.expect_value(t, err.kind, ipc.Error_Kind.None)
	testing.expect_value(t, at, ipc.Endpoint{fmt.tprintf("%s/peers", dir), "box.sock"})
	testing.expect_value(t, rt.session_peer(), "")
	at, err = rt.session_endpoint_peer(buf[:], "")
	testing.expect_value(t, at, ipc.Endpoint{dir, "core.sock"})

	// With termctl's peer set elsewhere, an explicit one still wins, and ""
	// still means this machine's core.
	testing.expect_value(t, rt.session_link_peer("other").kind, ipc.Error_Kind.None)
	at, _ = rt.session_endpoint_peer(buf[:], "box")
	testing.expect_value(t, at.name, "box.sock")
	at, _ = rt.session_endpoint_peer(buf[:], "")
	testing.expect_value(t, at, ipc.Endpoint{dir, "core.sock"})
	testing.expect_value(t, rt.session_peer(), "other")

	// No socket behind it: no core, and none is started for it.
	c: ipc.Client
	err = rt.session_open_peer(&c, .Viewer, "box", start = true)
	testing.expect_value(t, err.kind, ipc.Error_Kind.No_Server)
	testing.expect_value(t, rt.error_text_peer(err, "box"), "no link to peer box")
	testing.expect_value(t, rt.error_text_peer(err, ""), "no session is running")
	testing.expect(t, !os.exists(fmt.tprintf("%s/core.sock", dir)), "no local core for a peer")
}

// The same name rules as termctl --peer, for a name given by argument.
@test
test_peer_name_by_argument_is_one_path_element :: proc(t: ^testing.T) {
	testing.expect_value(t, rt.peer_name_problem("laptop"), "")
	bad := [?]string{".", "..", "a/b", "/abs", "../up", "nul\x00x", strings.repeat("n", 200, context.temp_allocator)}
	buf: [256]u8
	for name in bad {
		testing.expectf(t, rt.peer_name_problem(name) != "", "%q: want a problem", name)
		_, err := rt.session_endpoint_peer(buf[:], name)
		testing.expectf(t, err.kind == .Unsafe_Path, "%q: want Unsafe_Path, got %v", name, err.kind)
	}
}
