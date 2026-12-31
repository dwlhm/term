package cli

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import rt "../../features/session_runtime"

@(test)
test_termctl_check_valid_contract :: proc(t: ^testing.T) {
	base_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(base_dir) == 0 do base_dir = "/tmp"
	file_name := fmt.tprintf("test_valid_define-%d.lua", os.get_pid())
	tmp_path := filepath.join({base_dir, file_name}, context.temp_allocator) or_else fmt.tprintf("/tmp/%s", file_name)
	src := `return term.define {
  name = "worker",
  allow = {
    spawn = { max = 4, expiry = "8h" },
    observe = { sessions = "any", expiry = "8h" },
    act = { sessions = "own", expiry = "8h" },
  },
}`
	_ = os.write_entire_file(tmp_path, transmute([]u8)src)
	defer os.remove(tmp_path)

	code := app_cli_termctl([]string{"program", "check", tmp_path})
	testing.expect_value(t, code, 0)

	code_json := app_cli_termctl([]string{"program", "check", "--json", tmp_path})
	testing.expect_value(t, code_json, 0)
}

@(test)
test_G_L2_termctl_check_empty_field_fails :: proc(t: ^testing.T) {
	base_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(base_dir) == 0 do base_dir = "/tmp"
	file_name := fmt.tprintf("test_empty_kill-%d.lua", os.get_pid())
	tmp_path := filepath.join({base_dir, file_name}, context.temp_allocator) or_else fmt.tprintf("/tmp/%s", file_name)
	src := `return term.define {
    allow = {
      spawn = { max = 8, expiry = "8h" },
      kill = {},
    },
  }`
	_ = os.write_entire_file(tmp_path, transmute([]u8)src)
	defer os.remove(tmp_path)

	code := app_cli_termctl([]string{"program", "check", tmp_path})
	testing.expect_value(t, code, 1)
}

@(test)
test_termctl_check_missing_file :: proc(t: ^testing.T) {
	code := app_cli_termctl([]string{"program", "check", "does_not_exist_xyz.lua"})
	testing.expect_value(t, code, 2)
}

@(test)
test_termctl_grant_check :: proc(t: ^testing.T) {
	e := _grant_env_push()
	defer _grant_env_pop(e)
	tmp_path := fmt.tprintf("%s/extra_check.lua", e.base)
	src := `return term.define {
  allow = {
    observe = { sessions = "any", expiry = "1h" },
  },
}`
	_ = os.write_entire_file(tmp_path, transmute([]u8)src)

	code := app_cli_termctl([]string{"grant", "check", tmp_path})
	testing.expect_value(t, code, 0)
}

@(test)
test_termctl_grant_revoke_cli_parse :: proc(t: ^testing.T) {
	testing.expect_value(t, app_cli_termctl([]string{"grant", "revoke"}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "revoke", "1", "extra"}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "revoke", "abc"}), 2)
}

@(private = "file")
_grant_log_capture_proc :: proc(data: rawptr) -> int {
	args := (cast(^[]string)data)^
	return app_cli_termctl(args)
}

@(test)
test_termctl_grant_log_cli_parse_and_client_filter :: proc(t: ^testing.T) {
	// 1. Argument validation
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "-n"}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "-n", "0"}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "-n", "-5"}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "-n", "abc"}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "--client"}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "--client", ""}), 2)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "--unknown"}), 2)

	// 2. Help output
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "--help"}), 0)

	// 3. No audit file -> exit 0
	saved_tmp := os.get_env("TMPDIR", context.temp_allocator)
	saved_xdg := os.get_env(rt.XDG_STATE_ENV, context.temp_allocator)
	fake_tmp := fmt.tprintf("/tmp/test-log-cli-%d", os.get_pid())
	_ = os.make_directory(fake_tmp)
	defer os.remove_all(fake_tmp)

	os.set_env("TMPDIR", fake_tmp)
	os.set_env(rt.XDG_STATE_ENV, fake_tmp)
	defer {
		if len(saved_tmp) > 0 do os.set_env("TMPDIR", saved_tmp)
		else do os.unset_env("TMPDIR")
		if len(saved_xdg) > 0 do os.set_env(rt.XDG_STATE_ENV, saved_xdg)
		else do os.unset_env(rt.XDG_STATE_ENV)
	}

	testing.expect_value(t, app_cli_termctl([]string{"grant", "log"}), 0)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "--json"}), 0)

	// 4. Fixture in shared state dir
	uid_dir := fmt.tprintf("%s/%s", fake_tmp, rt.APP_NAME)
	_ = os.make_directory(uid_dir)
	fixture_path := fmt.tprintf("%s/audit.jsonl", uid_dir)
	fixture_content := `{"ts":1732867200000,"event":"deny","client":65536,"principal":"worker","kind":39,"class":"act","session":1,"reason":"this client may not act session 1"}
{"ts":1732867201000,"event":"narrow","client":65536,"principal":"worker","kind":19}
{"ts":1732867202000,"event":"kick","client":1,"principal":"local","kind":118,"target":65536}
{"ts":1732867203000,"event":"narrow","client":70000,"principal":"peer-b","kind":19}
`
	_ = os.write_entire_file(fixture_path, transmute([]u8)fixture_content)

	testing.expect_value(t, app_cli_termctl([]string{"grant", "log"}), 0)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "--json"}), 0)
	testing.expect_value(t, app_cli_termctl([]string{"grant", "log", "-n", "1"}), 0)

	// 5. --client filter by principal name
	args_worker := []string{"grant", "log", "--client", "worker", "--json"}
	code, out := _grant_capture(posix.FD(1), _grant_log_capture_proc, &args_worker)
	testing.expect_value(t, code, 0)
	testing.expect(t, strings.contains(out, `"principal":"worker"`), "matches worker")
	testing.expect(t, !strings.contains(out, `"principal":"peer-b"`), "excludes peer-b")

	// 6. --client filter by numeric client ID (matches client & target) + -n limit
	args_id := []string{"grant", "log", "--client", "65536", "-n", "1", "--json"}
	code_id, out_id := _grant_capture(posix.FD(1), _grant_log_capture_proc, &args_id)
	testing.expect_value(t, code_id, 0)
	testing.expect(t, strings.contains(out_id, `"event":"kick"`), "tail 1 after filter is kick targeting 65536")

	// 7. --client filter with no match (edge case)
	args_none := []string{"grant", "log", "--client", "ghost", "--json"}
	code_none, out_none := _grant_capture(posix.FD(1), _grant_log_capture_proc, &args_none)
	testing.expect_value(t, code_none, 0)
	testing.expect_value(t, strings.trim_space(out_none), "")

	args_none_txt := []string{"grant", "log", "--client", "ghost"}
	code_txt, out_txt := _grant_capture(posix.FD(1), _grant_log_capture_proc, &args_none_txt)
	testing.expect_value(t, code_txt, 0)
	testing.expect(t, strings.contains(out_txt, "no audit entries"), "no match text message")
}

@(test)
test_termctl_grant_log_rows :: proc(t: ^testing.T) {
	text := "{\"ts\":1732867200000,\"event\":\"deny\",\"client\":65536,\"principal\":\"a \\\"b\\\"\",\"kind\":39,\"class\":\"act\",\"session\":1,\"reason\":\"no\"}\n\n{\"ts\":1732867202000,\"event\":\"kick\",\"client\":1,\"principal\":\"local\",\"kind\":118,\"target\":65536}\nnot json\n"
	lines := _audit_tail(text, 50)
	testing.expect_value(t, len(lines), 3)
	testing.expect_value(t, len(_audit_tail(text, 1)), 1)
	testing.expect_value(t, _audit_tail(text, 1)[0], "not json")
	testing.expect_value(t, _audit_row(lines[0]), "2024-11-29 08:00:00 deny    65536      a \"b\"        act/1      no")
	testing.expect_value(t, _audit_row(lines[1]), "2024-11-29 08:00:02 kick    1          local        tgt 65536  ")
	testing.expect_value(t, _audit_row(lines[2]), "not json")
}
