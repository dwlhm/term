package cli

// termctl's global options (--peer, --session-dir, $TERM_PEER), `attach`
// and `new -a` (docs/internal/TERMCTL_SPEC.md §2, §3.2, §5): parsing, and every refusal that
// must happen before a core is reached or a session is made.

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"
import client_vt "../../features/client_vt"
import rt "../../features/session_runtime"
import proto "../../../packages/session_wire"
import plat_ipc "../../../packages/ipc"
import wait "../../../packages/wait"
import wait_posix "../../../packages/wait/driver/posix"

import "../testenv"

@(test)
test_termctl_parse_globals :: proc(t: ^testing.T) {
	Case :: struct {
		args: []string,
		g:    Termctl_Globals,
		rest: int, // args left for the verb
	}
	cases := [?]Case{
		{{}, {}, 0},
		{{"ls"}, {}, 1},
		{{"--peer", "server", "ls", "--json"}, {peer = "server"}, 2},
		{{"--session-dir", "/tmp/x", "--peer", "b", "read", "1"}, {peer = "b", session_dir = "/tmp/x"}, 2},
		{{"--peer", "a", "--peer", "b", "ls"}, {peer = "b"}, 1},
		{{"ls", "--peer", "b"}, {}, 3}, // after the verb it is the verb's
		{{"--peer", "b", "--help"}, {peer = "b"}, 1},
	}
	for c in cases {
		g, rest, ok := termctl_parse_globals(c.args)
		testing.expectf(t, ok && g == c.g && len(rest) == c.rest, "%v: got %v %v %v", c.args, ok, g, rest)
	}
	bad := [?][]string{{"--peer"}, {"--session-dir"}, {"--peer", ""}, {"--session-dir", "", "ls"}}
	for args in bad {
		_, _, ok := termctl_parse_globals(args)
		testing.expectf(t, !ok, "%v: want a usage error", args)
	}
}

// A peer with no link is no core: exit 2, and no local core is started for
// it, not even by `new`.
@(test)
test_termctl_peer_without_link_is_no_core :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "peer-nolink")
	defer {
		os.unset_env(rt.PEER_ENV)
		_ = rt.session_link_peer("")
		testenv.restore(&e)
	}
	dir := fmt.tprintf("%s/sd", e.base)

	cases := [?][]string{
		{"--session-dir", dir, "--peer", "server", "ls"},
		{"--session-dir", dir, "--peer", "server", "ls", "--json"},
		{"--session-dir", dir, "--peer", "server", "new", "--", "/bin/true"},
		{"--session-dir", dir, "--peer", "server", "1", "read"},
		{"--session-dir", dir, "--peer", "server", "server-shell", "attach"},
	}
	for argv in cases {
		testing.expectf(t, app_cli_termctl(argv) == EXIT_USAGE, "%v: want %d", argv, EXIT_USAGE)
		testing.expectf(t, !os.exists(fmt.tprintf("%s/core.sock", dir)), "%v started a core", argv)
	}
	testing.expect_value(t, os.get_env(rt.PEER_ENV, context.temp_allocator), "server") // for the termctl a program runs
	testing.expect_value(t, os.get_env(rt.SESSION_DIR_ENV, context.temp_allocator), dir)

	testing.expect_value(t, app_cli_termctl({"--peer", "a/b", "ls"}), EXIT_USAGE)
	testing.expect_value(t, app_cli_termctl({"--peer"}), EXIT_USAGE)
}

// $TERM_PEER picks the peer when no --peer is given; without either, the
// run is local again.
@(test)
test_termctl_peer_env :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "peer-env")
	defer testenv.restore(&e)
	os.set_env(rt.SESSION_DIR_ENV, fmt.tprintf("%s/sd", e.base))
	os.set_env(rt.PEER_ENV, "server")
	testing.expect_value(t, app_cli_termctl({"ls"}), EXIT_USAGE)
	testing.expect_value(t, rt.session_peer(), "server")
	testing.expect_value(t, app_cli_termctl({"--peer", "other", "ls"}), EXIT_USAGE)
	testing.expect_value(t, rt.session_peer(), "other")
	os.unset_env(rt.PEER_ENV)
	testing.expect_value(t, app_cli_termctl({"ls"}), EXIT_OK) // no local core: no sessions
	testing.expect_value(t, rt.session_peer(), "")
}

// --session-dir is made absolute: a core started for the run, in another
// working dir, must listen where this run looks.
@(test)
test_termctl_session_dir_is_absolute :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "sdir")
	defer testenv.restore(&e)
	cwd, _ := os.get_working_directory(context.temp_allocator)
	defer os.set_working_directory(cwd)
	testing.expect(t, os.set_working_directory(e.base) == nil, "cd")
	testing.expect_value(t, termctl_apply_globals({session_dir = "rel"}), EXIT_OK)
	here, _ := os.get_working_directory(context.temp_allocator) // e.base, symlinks resolved
	testing.expect_value(t, os.get_env(rt.SESSION_DIR_ENV, context.temp_allocator), fmt.tprintf("%s/rel", here))
	testing.expect_value(t, termctl_apply_globals({session_dir = "/abs/dir"}), EXIT_OK)
	testing.expect_value(t, os.get_env(rt.SESSION_DIR_ENV, context.temp_allocator), "/abs/dir")
}

@(test)
test_new_attach_parse :: proc(t: ^testing.T) {
	spec: proto.Spawn_Msg
	o: New_Only
	testing.expect(t, app_cli_parse_new({"-a", "-d", "/tmp", "--", "/bin/sh"}, &spec, &o))
	testing.expect(t, o.attach, "-a")
	testing.expect_value(t, spec.argv[0], "/bin/sh")
	o = {}
	testing.expect(t, app_cli_parse_new({"--name", "w", "--attach"}, &spec, &o), "--attach last, then the shell")
	testing.expect(t, o.attach, "--attach last")
	testing.expect(t, !app_cli_parse_new({"-a"}, &spec), "term tab new / pane split take no -a")
	testing.expect(t, !app_cli_parse_new({"-it"}, &spec, &o), "-it was replaced by -a/--attach")
}

// No terminal: attach and new -a refuse before a core is reached, and new
// -a makes no session.
@(test)
test_attach_needs_a_terminal :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "attach-notty")
	defer testenv.restore(&e)
	dir := fmt.tprintf("%s/sd", e.base)
	os.set_env(rt.SESSION_DIR_ENV, dir)
	fds: [2]posix.FD
	testing.expect(t, posix.pipe(&fds) == .OK, "pipe")
	defer { posix.close(fds[0]); posix.close(fds[1]) }

	p_in, p_out := wait_posix.fd_stream(fds[0]), wait_posix.fd_stream(fds[1])
	testing.expect_value(t, app_cli_attach("1", nil, p_in, p_out), EXIT_USAGE)
	testing.expect_value(t, app_cli_attach("worker", nil, p_in, p_out), EXIT_USAGE)
	testing.expect_value(t, app_cli_agent_new({"-a", "--", "/bin/sh"}, p_in, p_out), EXIT_USAGE)
	testing.expect_value(t, app_cli_agent_new({"--attach", "--", "/bin/sh"}, p_in, p_out), EXIT_USAGE)
	testing.expect(t, !os.exists(fmt.tprintf("%s/core.sock", dir)), "no core was reached")

	end, err := client_vt.client_vt_run(1, p_in, p_out)
	testing.expect_value(t, end, client_vt.End.No_Terminal)
	testing.expect_value(t, err.kind, plat_ipc.Error_Kind.None)

	testing.expect_value(t, app_cli_termctl({"attach"}), EXIT_USAGE)
	testing.expect_value(t, app_cli_termctl({"1", "attach", "extra"}), EXIT_USAGE)
}

@(test)
test_attach_exit_codes :: proc(t: ^testing.T) {
	cases := [?]struct{end: client_vt.End, code: int}{
		{.Detached, EXIT_OK},
		{.Terminal_Gone, EXIT_OK},
		{.Session_Ended, EXIT_EXITED},
		{.No_Terminal, EXIT_USAGE},
		{.Not_Served, EXIT_REJECTED},
		{.Core_Gone, EXIT_ERROR},
		{.Stream_Broken, EXIT_ERROR},
	}
	for c in cases do testing.expectf(t, attach_exit(c.end, {}, 1) == c.code, "%v: want %d", c.end, c.code)
	testing.expect_value(t, attach_exit(.Open_Failed, {kind = .No_Server}, 1), EXIT_USAGE)
	testing.expect_value(t, attach_exit(.Open_Failed, {kind = .Failed, code = u8(proto.Fail_Code.Not_Found)}, 1), EXIT_ERROR)
}

// --contract and --as belong to `termctl new` alone (--allow was removed);
// --as without --contract, or a contract that does not load / lacks allow, is a
// usage error before any core is reached.
@(test)
test_new_confine_parse :: proc(t: ^testing.T) {
	spec: proto.Spawn_Msg
	o: New_Only
	testing.expect(t, app_cli_parse_new({"--as", "claude", "--contract", "c.lua", "--", "claude"}, &spec, &o))
	testing.expect(t, o.as_name == "claude" && o.contract == "c.lua", "contract & as kept")
	testing.expect(t, !app_cli_parse_new({"--allow", "observe:sessions=any"}, &spec, &o), "--allow was removed")
	testing.expect(t, !app_cli_parse_new({"--contract", "c.lua"}, &spec), "term tab new / pane split take no contract")
	e := testenv.isolate(t, "new-confine")
	defer testenv.restore(&e)
	dir := fmt.tprintf("%s/sd", e.base)
	os.set_env(rt.SESSION_DIR_ENV, dir)
	testing.expect_value(t, app_cli_agent_new({"--as", "claude", "--", "/bin/true"}, wait.std_stream(.In), wait.std_stream(.Out)), EXIT_USAGE)
	testing.expect_value(t, app_cli_agent_new({"--contract", fmt.tprintf("%s/none.lua", e.base), "--", "/bin/true"}, wait.std_stream(.In), wait.std_stream(.Out)), EXIT_USAGE)

	// Contract file without allow block is rejected (exit 2)
	no_allow := fmt.tprintf("%s/no_allow.lua", e.base)
	_ = os.write_entire_file(no_allow, transmute([]u8)string(`return term.define { name = "only_name" }`))
	testing.expect_value(t, app_cli_agent_new({"--contract", no_allow, "--", "/bin/true"}, wait.std_stream(.In), wait.std_stream(.Out)), EXIT_USAGE)

	// Valid contract returns its `name` for default `--as`
	with_name := fmt.tprintf("%s/worker.lua", e.base)
	_ = os.write_entire_file(with_name, transmute([]u8)string(`return term.define { name = "worker-bot", allow = { observe = { sessions = "any", expiry = "1h" } } }`))
	_, cname, ccode := confine_resolve("new", with_name)
	testing.expect_value(t, ccode, EXIT_OK)
	testing.expect_value(t, cname, "worker-bot")

	testing.expect(t, !os.exists(dir), "no core was started")
}
