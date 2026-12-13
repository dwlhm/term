package cli

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:testing"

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
test_termd_grant_check :: proc(t: ^testing.T) {
	base_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(base_dir) == 0 do base_dir = "/tmp"
	file_name := fmt.tprintf("test_grant_check-%d.lua", os.get_pid())
	tmp_path := filepath.join({base_dir, file_name}, context.temp_allocator) or_else fmt.tprintf("/tmp/%s", file_name)
	src := `return term.define {
  allow = {
    observe = { sessions = "any", expiry = "1h" },
  },
}`
	_ = os.write_entire_file(tmp_path, transmute([]u8)src)
	defer os.remove(tmp_path)

	code := app_cli_termd([]string{"grant", "check", tmp_path})
	testing.expect_value(t, code, 0)
}

@(test)
test_termd_grant_revoke_cli_parse :: proc(t: ^testing.T) {
	code_no_args := app_cli_termd([]string{"grant", "revoke"})
	testing.expect_value(t, code_no_args, 2)

	code_extra := app_cli_termd([]string{"grant", "revoke", "1", "extra"})
	testing.expect_value(t, code_extra, 2)

	code_invalid := app_cli_termd([]string{"grant", "revoke", "abc"})
	testing.expect_value(t, code_invalid, 2)
}

@(test)
test_termd_grant_log_cli_parse_and_table :: proc(t: ^testing.T) {
	// 1. Argument validation
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "-n"}), 2)
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "-n", "0"}), 2)
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "-n", "-5"}), 2)
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "-n", "abc"}), 2)
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "--unknown"}), 2)

	// 2. Help output
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "--help"}), 0)

	// 3. No audit file -> exit 0
	saved_tmp := os.get_env("TMPDIR", context.temp_allocator)
	fake_tmp := fmt.tprintf("/tmp/test-log-cli-%d", os.get_pid())
	_ = os.make_directory(fake_tmp)
	defer os.remove_all(fake_tmp)

	os.set_env("TMPDIR", fake_tmp)
	defer {
		if len(saved_tmp) > 0 do os.set_env("TMPDIR", saved_tmp)
		else do os.unset_env("TMPDIR")
	}

	testing.expect_value(t, app_cli_termd([]string{"grant", "log"}), 0)
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "--json"}), 0)

	// 4. Fixture in shared dir
	uid_dir := fmt.tprintf("%s/term-%d", fake_tmp, os.get_uid())
	_ = os.make_directory(uid_dir)
	fixture_path := fmt.tprintf("%s/audit.jsonl", uid_dir)
	fixture_content := `{"ts":1732867200000,"event":"deny","client":65536,"principal":"local","kind":39,"class":"act","session":1,"reason":"this client may not act session 1"}
{"ts":1732867201000,"event":"narrow","client":65536,"principal":"local","kind":19}
{"ts":1732867202000,"event":"kick","client":1,"principal":"local","kind":118,"target":65536}
`
	_ = os.write_entire_file(fixture_path, transmute([]u8)fixture_content)

	testing.expect_value(t, app_cli_termd([]string{"grant", "log"}), 0)
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "--json"}), 0)
	testing.expect_value(t, app_cli_termd([]string{"grant", "log", "-n", "1"}), 0)
}

@(test)
test_termd_grant_log_rows :: proc(t: ^testing.T) {
	text := "{\"ts\":1732867200000,\"event\":\"deny\",\"client\":65536,\"principal\":\"a \\\"b\\\"\",\"kind\":39,\"class\":\"act\",\"session\":1,\"reason\":\"no\"}\n\n{\"ts\":1732867202000,\"event\":\"kick\",\"client\":1,\"principal\":\"local\",\"kind\":118,\"target\":65536}\nnot json\n"
	lines := _audit_tail(text, 50)
	testing.expect_value(t, len(lines), 3)
	testing.expect_value(t, len(_audit_tail(text, 1)), 1)
	testing.expect_value(t, _audit_tail(text, 1)[0], "not json")
	testing.expect_value(t, _audit_row(lines[0]), "2024-11-29 08:00:00 deny    65536      a \"b\"        act/1      no")
	testing.expect_value(t, _audit_row(lines[1]), "2024-11-29 08:00:02 kick    1          local        tgt 65536  ")
	testing.expect_value(t, _audit_row(lines[2]), "not json")
}
