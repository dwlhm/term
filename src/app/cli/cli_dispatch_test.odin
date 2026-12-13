package cli

// Dispatch unit tests of the termctl and termd verb tables (args after the
// binary name). GUI verbs belong to term; termd is an internal helper only.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"

@(test)
test_dispatch_termctl :: proc(t: ^testing.T) {
	ok_cases := [][]string{
		{"termctl", "--help"},
		{"termctl", "ls", "--help"},
		{"termctl", "help", "new"},
		{"termctl", "help", "read"},
		{"termctl", "help", "peer"},
		{"termctl", "help", "grant"},
		{"termctl", "help", "daemon"},
		{"termctl", "help", "status"},
		{"termctl", "status", "--help"},
		{"termctl", "grant", "--help"},
		{"termctl", "grant", "ls", "--help"},
		{"termctl", "grant", "allow", "--help"},
		{"termctl", "grant", "revoke", "--help"},
		{"termctl", "grant", "check", "--help"},
		{"termctl", "grant", "log", "--help"},
		{"termctl", "daemon", "--help"},
		{"termctl", "daemon", "stop", "--help"},
		{"termctl", "daemon", "kick", "--help"},
		{"termctl", "peer", "--help"},
		{"termctl", "peer", "id", "--help"},
		{"termctl", "peer", "add", "--help"},
		{"termctl", "peer", "revoke", "--help"},
		{"termctl", "peer", "rm", "--help"},
		{"termctl", "peer", "ls", "--help"},
		{"termctl", "program", "--help"},
		{"termctl", "program", "run", "--help"},
		{"termctl", "program", "check", "--help"},
		{"termctl", "docs"},
		{"termctl", "docs", "--help"},
		{"termctl", "docs", "session"},
		{"termctl", "docs", "define"},
		{"termctl", "1", "read", "--help"},
		{"termctl", "--version"},
	}
	for argv in ok_cases do testing.expectf(t, app_cli_termctl(argv[1:]) == 0, "%v: want 0", argv)

	bad_cases := [][]string{
		{"termctl"},
		{"termctl", "--unknown-flag"},
		{"termctl", "top"},
		{"termctl", "view", "ls"},
		{"termctl", "group", "ls"},
		{"termctl", "tab", "new"},
		{"termctl", "pane", "split"},
		{"termctl", "show"},
		{"termctl", "split", "right"},
		{"termctl", "quit"},
		{"termctl", "next"},
		{"termctl", "answer"},
		{"termctl", "tell", "1", "hi"},
		{"termctl", "queue"},
		{"termctl", "progress"},
		{"termctl", "result"},
		{"termctl", "bogus"},
		{"termctl", "run"},
		{"termctl", "check"},
		{"termctl", "studio"},
		{"termctl", "skill"},
		{"termctl", "program"},
		{"termctl", "program", "run"},
		{"termctl", "program", "check"},
		{"termctl", "docs", "unknown-topic"},
		{"termctl", "1", "unknown-action"},
		{"termctl", "status", "--bogus"},
		{"termctl", "grant"},
		{"termctl", "grant", "bogus"},
		{"termctl", "grant", "remove", "foo"},
		{"termctl", "grant", "ls", "--bogus"},
		{"termctl", "grant", "allow"},
		{"termctl", "grant", "allow", "--class", "observe:sessions=any"},
		{"termctl", "daemon"},
		{"termctl", "daemon", "bogus"},
		{"termctl", "daemon", "stop"},
		{"termctl", "daemon", "stop", "--bogus"},
		{"termctl", "daemon", "kick"},
		{"termctl", "daemon", "kick", "abc"},
		{"termctl", "peer"},
		{"termctl", "peer", "bogus"},
		{"termctl", "peer", "add"},
		{"termctl", "peer", "revoke"},
		{"termctl", "peer", "rm"},
		{"termctl", "peer", "ls", "--bogus"},
		{"termctl", "peer", "id", "--bogus"},
	}
	for argv in bad_cases do testing.expectf(t, app_cli_termctl(argv[1:]) == 2, "%v: want 2", argv)
}

@(test)
test_owner_verbs_reject_peer_flag :: proc(t: ^testing.T) {
	old_peer, had_peer := os.lookup_env(rt.PEER_ENV, context.allocator)
	defer {
		if had_peer do os.set_env(rt.PEER_ENV, old_peer)
		else do os.unset_env(rt.PEER_ENV)
		_ = rt.session_link_peer(old_peer if had_peer else "")
		delete(old_peer)
	}
	peer_cases := [][]string{
		{"--peer", "box", "status"},
		{"--peer", "box", "grant", "ls"},
		{"--peer", "box", "daemon", "stop", "--all"},
		{"--peer", "box", "peer", "ls"},
		{"--peer", "box", "peer", "id"},
		{"--peer", "box", "peer", "rm", "box"},
	}
	for argv in peer_cases {
		testing.expectf(t, app_cli_termctl(argv) == 2, "%v: want 2", argv)
	}
}

@(test)
test_dispatch_termd_internal_helper_only :: proc(t: ^testing.T) {
	ok_cases := [][]string{
		{"termd", "--help"},
		{"termd", "--version"},
		{"termd", "bridge-stream", "--help"},
	}
	for argv in ok_cases do testing.expectf(t, app_cli_termd(argv[1:]) == 0, "%v: want 0", argv)

	bad_cases := [][]string{
		{"termd"},
		{"termd", "status"},
		{"termd", "stop", "--all"},
		{"termd", "grant", "ls"},
		{"termd", "kick", "1"},
		{"termd", "ls"},
		{"termd", "bridge-stream"},
	}
	for argv in bad_cases do testing.expectf(t, app_cli_termd(argv[1:]) == 2, "%v: want 2", argv)
}

@(test)
test_termctl_status_no_server_never_spawns :: proc(t: ^testing.T) {
	old_dir, had_dir := os.lookup_env("TERM_SESSION_DIR", context.allocator)
	defer {
		if had_dir do os.set_env("TERM_SESSION_DIR", old_dir)
		else do os.unset_env("TERM_SESSION_DIR")
		delete(old_dir)
	}
	dir := fmt.aprintf("/tmp/tdst-%d", os.get_pid())
	defer {
		os.remove_all(dir)
		delete(dir)
	}
	os.set_env("TERM_SESSION_DIR", dir)

	testing.expect_value(t, app_cli_termctl({"status"}), 2)
	testing.expect_value(t, app_cli_termctl({"status", "--json"}), 2)

	sock, _ := filepath.join({dir, "core.sock"}, context.temp_allocator)
	testing.expect(t, !os.exists(sock), "termctl status must not auto-spawn core")

	// Stale peer socket files without a live .ctl listener are not counted as active bridges.
	peers_dir, _ := filepath.join({dir, "peers"}, context.temp_allocator)
	_ = os.make_directory_all(peers_dir)
	p1, _ := filepath.join({peers_dir, "box.sock"}, context.temp_allocator)
	_ = os.write_entire_file(p1, nil)
	testing.expect_value(t, _count_peer_bridges(dir), 0)
}

@(test)
test_termctl_status_json_and_errors :: proc(t: ^testing.T) {
	want := Status_Json{
		running      = true,
		version      = "2.1.1",
		link_version = "0.7.0",
		socket       = "/tmp/t/core.sock",
		sessions     = 3,
		clients      = 2,
		peer_bridges = 1,
	}
	text, ok := _format_status_json(want, context.temp_allocator)
	testing.expect(t, ok)
	got: Status_Json
	testing.expect(t, json.unmarshal_string(text, &got, allocator = context.temp_allocator) == nil)
	testing.expect_value(t, got, want)
	testing.expect(t, _print_status(want, true))
	testing.expect(t, _print_status(want, false))

	closed: plat_ipc.Client
	_, serr := _count_sessions(&closed)
	testing.expect_value(t, serr.kind, plat_ipc.Error_Kind.Closed)
	_, cerr := _count_clients(&closed)
	testing.expect_value(t, cerr.kind, plat_ipc.Error_Kind.Closed)
}
