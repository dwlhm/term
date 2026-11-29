package term

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(test)
test_termctl_check_valid_contract :: proc(t: ^testing.T) {
	code := app_cli_termctl([]string{"check", "contracts/agent.lua"})
	testing.expect_value(t, code, 0)

	code_json := app_cli_termctl([]string{"check", "--json", "contracts/agent.lua"})
	testing.expect_value(t, code_json, 0)
}

@(test)
test_G_L2_termctl_check_empty_field_fails :: proc(t: ^testing.T) {
	base_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(base_dir) == 0 do base_dir = "/tmp"
	file_name := fmt.tprintf("test_empty_kill-%d.lua", os.get_pid())
	tmp_path := filepath.join({base_dir, file_name}, context.temp_allocator) or_else fmt.tprintf("/tmp/%s", file_name)
	src := `return term.contract {
    guests = { "claude" },
    allow = {
      spawn = { max = 8, expiry = "8h" },
      kill = {},
    },
  }`
	_ = os.write_entire_file(tmp_path, transmute([]u8)src)
	defer os.remove(tmp_path)

	code := app_cli_termctl([]string{"check", tmp_path})
	testing.expect_value(t, code, 1)
}

@(test)
test_termctl_check_missing_file :: proc(t: ^testing.T) {
	code := app_cli_termctl([]string{"check", "does_not_exist_xyz.lua"})
	testing.expect_value(t, code, 2)
}

@(test)
test_termd_grant_check :: proc(t: ^testing.T) {
	code := app_cli_termd([]string{"grant", "check", "contracts/agent.lua"})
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
