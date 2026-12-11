package feature_session_tests

import "core:testing"
import session ".."
import hl "../../../../packages/headless"

@test
test_session_select_tab_title_uses_command_when_running :: proc(t: ^testing.T) {
	// 1. When running job has typed command, running_cmd (command) is used
	t1 := hl.select_tab_title(hl.Tab_Title_Inputs{
		running_cmd = "sleep 5",
		is_running  = true,
		cwd         = "/tmp",
	})
	testing.expect_value(t, t1, "sleep 5")

	// 2. When running job has complex command with flags
	t2 := hl.select_tab_title(hl.Tab_Title_Inputs{
		running_cmd = "git log -n 5 --oneline",
		is_running  = true,
		cwd         = "/tmp",
	})
	testing.expect_value(t, t2, "git log -n 5 --oneline")
}

@test
test_session_resolve_title_uses_command_with_process_fallback :: proc(t: ^testing.T) {
	l: Loopback_Link
	defer delete(l.written)
	sess := loopback_session(&l)
	defer session.session_destroy(sess)

	buf: [256]u8

	// Initially idle in /tmp -> shows folder "tmp"
	hl.session_set_info(sess, 100, 100, true, 0, "zsh", "/tmp")
	testing.expect_value(t, hl.session_resolve_title(sess, buf[:], "", "Fallback"), "tmp")

	// Job starts with command set -> shows typed command
	sess.command_running = true
	hl.session_set_command(sess, "cargo build --release")
	testing.expect_value(t, hl.session_resolve_title(sess, buf[:], "", "Fallback"), "cargo build --release")

	// Fallback to cleaned process name when command is empty
	hl.session_set_command(sess, "")
	hl.session_set_info(sess, 100, 100, true, 0, "cargo", "/tmp")
	testing.expect_value(t, hl.session_resolve_title(sess, buf[:], "", "Fallback"), "cargo")

	// Fallback when command is empty and process is a wrapper (.cargo-wrapped -> cargo)
	hl.session_set_info(sess, 100, 100, true, 0, ".cargo-wrapped", "/tmp")
	testing.expect_value(t, hl.session_resolve_title(sess, buf[:], "", "Fallback"), "cargo")

	// Job finishes (command_running = false, command cleared) -> back to folder
	sess.command_running = false
	hl.session_set_command(sess, "")
	hl.session_set_info(sess, 100, 100, true, 0, "zsh", "/tmp")
	testing.expect_value(t, hl.session_resolve_title(sess, buf[:], "", "Fallback"), "tmp")
}
