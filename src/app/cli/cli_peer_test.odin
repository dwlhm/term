package cli

// Unit, edge-case, and security tests for `termctl peer <id|add|revoke|rm|ls>`
// (docs/PEER_SPEC.md, docs/sprints/SPRINT_04_PEER_HELPER.md).

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import osauth "../../platform/osauth"

@(private = "file")
TEST_KEY_A :: "x25519:AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE"
@(private = "file")
TEST_KEY_B :: "x25519:AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI"
@(private = "file")
TEST_KEY_C :: "x25519:AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM"

@(private = "file")
_Peer_Test_Env :: struct {
	base:        string,
	old_xdg:     string,
	had_xdg:     bool,
	old_sess:    string,
	had_sess:    bool,
}

@(private = "file")
_peer_test_env_setup :: proc(tag: string) -> _Peer_Test_Env {
	e: _Peer_Test_Env
	e.old_xdg, e.had_xdg = os.lookup_env("XDG_CONFIG_HOME", context.allocator)
	e.old_sess, e.had_sess = os.lookup_env("TERM_SESSION_DIR", context.allocator)
	e.base = fmt.aprintf("/tmp/tp-%d-%s", os.get_pid(), tag)
	_ = os.remove_all(e.base)
	_ = os.make_directory_all(fmt.tprintf("%s/cfg", e.base))
	sess := fmt.tprintf("%s/sess", e.base)
	_ = os.make_directory_all(sess)
	_ = posix.chmod(fmt.ctprintf("%s", sess), {.IRUSR, .IWUSR, .IXUSR})
	os.set_env("XDG_CONFIG_HOME", fmt.tprintf("%s/cfg", e.base))
	os.set_env("TERM_SESSION_DIR", sess)
	return e
}

@(private = "file")
_peer_test_env_teardown :: proc(e: ^_Peer_Test_Env) {
	if e.had_xdg do os.set_env("XDG_CONFIG_HOME", e.old_xdg)
	else do os.unset_env("XDG_CONFIG_HOME")
	if e.had_sess do os.set_env("TERM_SESSION_DIR", e.old_sess)
	else do os.unset_env("TERM_SESSION_DIR")
	delete(e.old_xdg)
	delete(e.old_sess)
	_ = os.remove_all(e.base)
	delete(e.base)
}

@(private = "file")
_Mock_Auth :: struct {
	calls: int,
	err:   osauth.Auth_Error,
}

@(private = "file")
_mock_peer_auth :: proc(reason: string, tty: posix.FD, data: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error) {
	_ = reason
	_ = tty
	m := cast(^_Mock_Auth)data
	m.calls += 1
	return .Password, m.err
}

@(test)
test_peer_add_shortcut_replace_and_key_uniqueness :: proc(t: ^testing.T) {
	e := _peer_test_env_setup("sc")
	defer _peer_test_env_teardown(&e)

	auth := _Mock_Auth{err = .Cancelled}
	testing.expect_value(t, app_cli_peer_add_with_auth({"box", TEST_KEY_A}, _mock_peer_auth, &auth), EXIT_OK)
	testing.expect_value(t, auth.calls, 0) // default-deny shortcut never asks OS auth

	pin_path, ok := peer_pin_path("box")
	testing.expect(t, ok, "pin path")
	testing.expect(t, os.exists(pin_path), "pin file created")
	st: posix.stat_t
	testing.expect(t, posix.lstat(fmt.ctprintf("%s", pin_path), &st) == .OK, "lstat pin")
	testing.expect_value(t, _peer_mode_bits(st), 0o600)

	gpath, _ := grant_path("box")
	testing.expect(t, !os.exists(gpath), "shortcut creates no grant (default-deny)")

	// Same key again is idempotent
	testing.expect_value(t, app_cli_peer_add_with_auth({"box", TEST_KEY_A}, _mock_peer_auth, &auth), EXIT_OK)

	// Duplicate name with different key without --replace fails and keeps old key
	testing.expect_value(t, app_cli_peer_add_with_auth({"box", TEST_KEY_B}, _mock_peer_auth, &auth), EXIT_ERROR)
	got_key, perr := peer_pin_read(pin_path)
	testing.expect_value(t, perr, "")
	testing.expect_value(t, got_key, TEST_KEY_A)

	// One key = one peer (duplicate key under another name fails)
	testing.expect_value(t, app_cli_peer_add_with_auth({"other", TEST_KEY_A}, _mock_peer_auth, &auth), EXIT_ERROR)

	// --replace updates key
	testing.expect_value(t, app_cli_peer_add_with_auth({"box", TEST_KEY_B, "--replace"}, _mock_peer_auth, &auth), EXIT_OK)
	got_key, perr = peer_pin_read(pin_path)
	testing.expect_value(t, perr, "")
	testing.expect_value(t, got_key, TEST_KEY_B)
}

@(test)
test_peer_add_lua_default_deny_and_os_auth_gate :: proc(t: ^testing.T) {
	e := _peer_test_env_setup("lua")
	defer _peer_test_env_teardown(&e)

	// 1. Peer-only Lua file (main must NEVER run; no OS auth; default-deny)
	peer_only := fmt.tprintf("%s/alpha.lua", e.base)
	_ = os.write_entire_file(peer_only, transmute([]u8)string(
		"return term.define {\n" +
		"  peer = { key = \"" + TEST_KEY_A + "\" },\n" +
		"  main = function() error(\"main must never execute\") end,\n" +
		"}\n",
	))
	auth := _Mock_Auth{err = .Cancelled}
	testing.expect_value(t, app_cli_peer_add_with_auth({peer_only}, _mock_peer_auth, &auth), EXIT_OK)
	testing.expect_value(t, auth.calls, 0)
	alpha_pin, _ := peer_pin_path("alpha")
	alpha_grant, _ := grant_path("alpha")
	testing.expect(t, os.exists(alpha_pin), "alpha pin exists")
	testing.expect(t, !os.exists(alpha_grant), "alpha has no grant (default-deny)")

	// 2. Peer + allow Lua file: OS auth denied -> EXIT_REJECTED, neither pin nor grant written
	peer_allow := fmt.tprintf("%s/beta.lua", e.base)
	_ = os.write_entire_file(peer_allow, transmute([]u8)string(
		"return term.define {\n" +
		"  name = \"beta\",\n" +
		"  peer = { key = \"" + TEST_KEY_B + "\" },\n" +
		"  allow = {\n" +
		"    observe = { sessions = \"any\", expiry = \"1h\" },\n" +
		"  },\n" +
		"  main = function() error(\"main must never execute\") end,\n" +
		"}\n",
	))
	testing.expect_value(t, app_cli_peer_add_with_auth({peer_allow}, _mock_peer_auth, &auth), EXIT_REJECTED)
	testing.expect_value(t, auth.calls, 1)
	beta_pin, _ := peer_pin_path("beta")
	beta_grant, _ := grant_path("beta")
	testing.expect(t, !os.exists(beta_pin), "failed auth must not write pin")
	testing.expect(t, !os.exists(beta_grant), "failed auth must not write grant")

	// 3. OS auth succeeds -> both pin (0600) and grant (0600) written
	auth.err = .None
	testing.expect_value(t, app_cli_peer_add_with_auth({peer_allow}, _mock_peer_auth, &auth), EXIT_OK)
	testing.expect_value(t, auth.calls, 2)
	testing.expect(t, os.exists(beta_pin), "beta pin written")
	testing.expect(t, os.exists(beta_grant), "beta grant written")

	// 4. --replace with peer-only file resets beta back to default-deny without OS auth
	peer_deny := fmt.tprintf("%s/beta_deny.lua", e.base)
	_ = os.write_entire_file(peer_deny, transmute([]u8)string(
		"return term.define {\n" +
		"  name = \"beta\",\n" +
		"  peer = { key = \"" + TEST_KEY_B + "\" },\n" +
		"}\n",
	))
	auth.err = .Cancelled
	testing.expect_value(t, app_cli_peer_add_with_auth({peer_deny, "--replace"}, _mock_peer_auth, &auth), EXIT_OK)
	testing.expect_value(t, auth.calls, 2) // no extra auth call
	testing.expect(t, os.exists(beta_pin), "beta pin kept")
	testing.expect(t, !os.exists(beta_grant), "beta grant removed on deny-all replace")
}

@(test)
test_peer_revoke_keeps_pin_and_rm_removes_all :: proc(t: ^testing.T) {
	e := _peer_test_env_setup("rev")
	defer _peer_test_env_teardown(&e)

	peer_file := fmt.tprintf("%s/gamma.lua", e.base)
	_ = os.write_entire_file(peer_file, transmute([]u8)string(
		"return term.define {\n" +
		"  peer = { key = \"" + TEST_KEY_C + "\" },\n" +
		"  allow = { observe = { sessions = \"any\", expiry = \"2h\" } },\n" +
		"}\n",
	))
	auth := _Mock_Auth{err = .None}
	testing.expect_value(t, app_cli_peer_add_with_auth({peer_file}, _mock_peer_auth, &auth), EXIT_OK)

	pin_path, _ := peer_pin_path("gamma")
	gpath, _ := grant_path("gamma")
	testing.expect(t, os.exists(pin_path) && os.exists(gpath), "pin and grant present")

	// peer revoke removes grant, keeps pin (instant, no OS auth)
	testing.expect_value(t, app_cli_peer_revoke({"gamma"}), EXIT_OK)
	testing.expect(t, os.exists(pin_path), "revoke must preserve pin")
	testing.expect(t, !os.exists(gpath), "revoke must remove grant")

	rows, has_err := peer_collect_list(grant_list())
	testing.expect(t, !has_err, "no error")
	testing.expect_value(t, len(rows), 1)
	testing.expect_value(t, rows[0].grant, "deny-all")

	// Idempotent revoke on pinned peer without grant succeeds; unknown peer fails
	testing.expect_value(t, app_cli_peer_revoke({"gamma"}), EXIT_OK)
	testing.expect_value(t, app_cli_peer_revoke({"unknown-peer"}), EXIT_ERROR)

	// peer rm removes pin (and grant if any)
	testing.expect_value(t, app_cli_peer_rm({"gamma"}), EXIT_OK)
	testing.expect(t, !os.exists(pin_path), "rm removes pin")
	testing.expect_value(t, app_cli_peer_rm({"gamma"}), EXIT_ERROR)
}

@(test)
test_peer_illegal_names_and_strict_modes_0600 :: proc(t: ^testing.T) {
	e := _peer_test_env_setup("sec")
	defer _peer_test_env_teardown(&e)

	auth := _Mock_Auth{err = .None}
	bad_names := [?]string{"..", ".", "a/b", "a\\b", "local", "tab\there", ""}
	for bad in bad_names {
		testing.expectf(t, app_cli_peer_add_with_auth({bad, TEST_KEY_A}, _mock_peer_auth, &auth) == EXIT_USAGE, "add %q: want EXIT_USAGE", bad)
		testing.expectf(t, app_cli_peer_revoke({bad}) == EXIT_USAGE, "revoke %q: want EXIT_USAGE", bad)
		testing.expectf(t, app_cli_peer_rm({bad}) == EXIT_USAGE, "rm %q: want EXIT_USAGE", bad)
	}

	// Group-readable pin (0644) must be refused
	testing.expect_value(t, app_cli_peer_add_with_auth({"open", TEST_KEY_A}, _mock_peer_auth, &auth), EXIT_OK)
	open_pin, _ := peer_pin_path("open")
	testing.expect(t, posix.chmod(fmt.ctprintf("%s", open_pin), {.IRUSR, .IWUSR, .IRGRP, .IROTH}) == .OK, "chmod 0644")
	_, perr := peer_pin_read(open_pin)
	testing.expect(t, strings.contains(perr, "0600"), "0644 refused")
	rows, has_err := peer_collect_list(nil)
	testing.expect(t, has_err, "peer_collect_list flags unsafe pin")
	testing.expect_value(t, len(rows), 1)
	testing.expect(t, len(rows[0].error) > 0, "row carries error")
	// Unsafe existing pin blocks adding new peers
	testing.expect_value(t, app_cli_peer_add_with_auth({"next", TEST_KEY_B}, _mock_peer_auth, &auth), EXIT_ERROR)
	testing.expect(t, posix.chmod(fmt.ctprintf("%s", open_pin), {.IRUSR, .IWUSR}) == .OK, "restore 0600")

	// Symlink pin must be refused
	target := fmt.tprintf("%s/real.pub", e.base)
	_ = os.write_entire_file(target, transmute([]u8)string(TEST_KEY_B + "\n"))
	sym_pin, _ := peer_pin_path("sym")
	testing.expect(t, posix.symlink(fmt.ctprintf("%s", target), fmt.ctprintf("%s", sym_pin)) == .OK, "symlink")
	_, serr := peer_pin_read(sym_pin)
	testing.expect(t, strings.contains(serr, "symlink"), "symlink refused")
}

@(test)
test_peer_ls_live_stale_and_expired_states :: proc(t: ^testing.T) {
	e := _peer_test_env_setup("ls")
	defer _peer_test_env_teardown(&e)

	auth := _Mock_Auth{err = .None}
	testing.expect_value(t, app_cli_peer_add_with_auth({"srv", TEST_KEY_A}, _mock_peer_auth, &auth), EXIT_OK)

	// Write an already-expired grant to verify `expired` status in peer ls
	gpath, _ := grant_path("srv")
	past := time.to_unix_nanoseconds(time.now()) - i64(10 * time.Second)
	exp_src := fmt.tprintf(
		"return term.define {{\n  name = \"srv\",\n  expires_at = %d,\n  allow = {{ observe = {{ sessions = \"any\", expiry = \"1h\" }} }},\n}}\n",
		past,
	)
	testing.expect(t, grant_write(gpath, exp_src), "write expired grant")

	// Stale .ctl file (no listener) must report inactive and 0 live bridges
	sess_dir := fmt.tprintf("%s/sess", e.base)
	peers_dir := fmt.tprintf("%s/peers", sess_dir)
	_ = os.make_directory_all(peers_dir)
	stale_ctl := fmt.tprintf("%s/srv.ctl", peers_dir)
	_ = os.write_entire_file(stale_ctl, nil)

	testing.expect_value(t, peer_count_live_bridges(sess_dir), 0)
	grants := grant_list()
	if len(grants) > 0 && len(grants[0].err) > 0 {
		testing.expectf(t, false, "unexpected grant err: %s", grants[0].err)
	}
	rows, has_err := peer_collect_list(grants)
	testing.expect(t, !has_err, "no pin error")
	testing.expect_value(t, len(rows), 1)
	testing.expect_value(t, rows[0].bridge, "inactive")
	testing.expect_value(t, rows[0].grant, "expired")

	// Now bind a real live mock .ctl Unix listener in a child process
	_ = os.remove(stale_ctl)
	addr := posix.sockaddr_un{sun_family = .UNIX}
	when ODIN_OS == .Darwin do addr.sun_len = c.uchar(size_of(posix.sockaddr_un))
	copy(addr.sun_path[:], transmute([]u8)stale_ctl)
	lfd := posix.socket(.UNIX, .STREAM, {})
	testing.expect(t, lfd >= 0, "socket")
	testing.expect(t, posix.bind(lfd, cast(^posix.sockaddr)&addr, size_of(posix.sockaddr_un)) == .OK, "bind")
	testing.expect(t, posix.listen(lfd, 4) == .OK, "listen")

	pid := posix.fork()
	if pid == 0 {
		// Serve up to 3 requests ("status" or "unlink"), then exit cleanly.
		for _ in 0 ..< 3 {
			cfd := posix.accept(lfd, nil, nil)
			if cfd < 0 do break
			buf: [64]u8
			n := posix.read(cfd, raw_data(buf[:]), len(buf))
			req := strings.trim_space(string(buf[:max(n, 0)]))
			reply := "{\"peer\":\"srv\",\"role\":\"dialer\"}\n"
			_ = posix.write(cfd, raw_data(reply), len(reply))
			posix.close(cfd)
			if req == "unlink" {
				_ = posix.unlink(fmt.ctprintf("%s", stale_ctl))
				break
			}
		}
		posix.close(lfd)
		posix._exit(0)
	}
	posix.close(lfd)
	defer {
		_ = posix.kill(pid, .SIGTERM)
		status: c.int
		_ = posix.waitpid(pid, &status, {})
	}

	testing.expect_value(t, peer_count_live_bridges(sess_dir), 1)
	rows, has_err = peer_collect_list(grant_list())
	testing.expect(t, !has_err, "no error with live ctl")
	testing.expect_value(t, rows[0].bridge, "active")

	// peer rm sends unlink to live .ctl, removes pin + grant, and socket disappears
	testing.expect_value(t, app_cli_peer_rm({"srv"}), EXIT_OK)
	testing.expect(t, !os.exists(stale_ctl), "live ctl socket unlinked by peer rm")
}

@(test)
test_peer_id_helper_delegation :: proc(t: ^testing.T) {
	e := _peer_test_env_setup("id")
	defer _peer_test_env_teardown(&e)

	ok_helper := fmt.tprintf("%s/mock-ok", e.base)
	fail_helper := fmt.tprintf("%s/mock-fail", e.base)
	_ = os.write_entire_file(ok_helper, transmute([]u8)string("#!/bin/sh\nexit 0\n"))
	_ = os.write_entire_file(fail_helper, transmute([]u8)string("#!/bin/sh\nexit 1\n"))
	_ = posix.chmod(fmt.ctprintf("%s", ok_helper), {.IRUSR, .IWUSR, .IXUSR})
	_ = posix.chmod(fmt.ctprintf("%s", fail_helper), {.IRUSR, .IWUSR, .IXUSR})

	// Missing helper returns EXIT_ERROR
	testing.expect_value(t, app_cli_peer_id_with_helper({}, ""), EXIT_ERROR)
	// Bad flag returns EXIT_USAGE
	testing.expect_value(t, app_cli_peer_id_with_helper({"--bogus"}, ok_helper), EXIT_USAGE)
	// Valid helper passes through exit code 0
	testing.expect_value(t, app_cli_peer_id_with_helper({}, ok_helper), EXIT_OK)
	testing.expect_value(t, app_cli_peer_id_with_helper({"--json"}, ok_helper), EXIT_OK)
	// Failing helper propagates non-zero exit code
	testing.expect_value(t, app_cli_peer_id_with_helper({}, fail_helper), EXIT_ERROR)
}


@(test)
test_peer_add_shortcut_replace_clears_grant :: proc(t: ^testing.T) {
	e := _peer_test_env_setup("shortcut_replace")
	defer _peer_test_env_teardown(&e)

	// Start with a file that has both peer key and allow grant
	f := fmt.tprintf("%s/srv.lua", e.base)
	src := fmt.tprintf(`return term.define {{
	name = "srv",
	peer = {{ key = "%s" }},
	allow = {{ observe = {{ sessions = "any", expiry = "1h" }} }},
}}`, TEST_KEY_A)
	_ = os.write_entire_file(f, transmute([]u8)src)

	ok_auth := proc(_: string, _: posix.FD, _: rawptr) -> (osauth.Auth_Method, osauth.Auth_Error) { return .Touch_Id, .None }
	testing.expect_value(t, app_cli_peer_add_with_auth({f}, ok_auth, nil), EXIT_OK)
	gpath, _ := grant_path("srv")
	testing.expect(t, os.exists(gpath), "grant created initially")

	// Replacing via 1-line shortcut must reset to deny-all (remove grant file)
	testing.expect_value(t, app_cli_peer_add_with_auth({"srv", TEST_KEY_B, "--replace"}, ok_auth, nil), EXIT_OK)
	testing.expect(t, !os.exists(gpath), "shortcut --replace must remove existing grant")
}
