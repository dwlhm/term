package cli

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import rt "../../features/session_runtime"
import "../testenv"

@(test)
test_cli_daemon_stop_all_not_running :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "kill")
	defer testenv.restore(&e)
	testing.expect_value(t, app_cli_termctl({"daemon", "stop", "--all"}), 0)
}

// A session dir that cannot be used fails before any socket is reached:
// too long for a socket (incident 2026-11-24) or open to others (EC-1, EC-12, EC-15).
@(test)
test_cli_daemon_stop_all_bad_session_dir_fails :: proc(t: ^testing.T) {
	e := testenv.isolate(t, "bad")
	defer testenv.restore(&e)

	os.set_env(rt.SESSION_DIR_ENV, fmt.tprintf("%s/%s", e.base, strings.repeat("d", 100, context.temp_allocator)))
	testing.expect_value(t, app_cli_termctl({"daemon", "stop", "--all"}), 1)
	os.set_env(rt.SESSION_DIR_ENV, strings.repeat("/x", 200, context.temp_allocator))
	testing.expect_value(t, app_cli_termctl({"daemon", "stop", "--all"}), 1)
	open_dir := fmt.tprintf("%s/open", e.base)
	testing.expect(t, os.make_directory(open_dir, {.Read_User, .Write_User, .Execute_User, .Read_Other, .Execute_Other}) == nil, "open dir")
	os.set_env(rt.SESSION_DIR_ENV, open_dir)
	testing.expect_value(t, app_cli_termctl({"daemon", "stop", "--all"}), 1)
}
