package term

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

// Quit tests run against a scratch TMPDIR with no session overrides: a test
// must never reach the Term the developer is using (quit-scope IM-7).
@(private = "file")
Quit_Env :: struct { tmp, dir, sock: string, had_tmp, had_dir, had_sock: bool, base: string }

@(private = "file")
_quit_env_isolate :: proc(t: ^testing.T, name: string) -> (e: Quit_Env) {
	e.tmp, e.had_tmp = os.lookup_env("TMPDIR", context.allocator)
	e.dir, e.had_dir = os.lookup_env("TERM_SESSION_DIR", context.allocator)
	e.sock, e.had_sock = os.lookup_env("TERM_CTL_SOCK", context.allocator)
	e.base = fmt.aprintf("/tmp/tq-%d-%s", os.get_pid(), name)
	testing.expect(t, os.make_directory(e.base, {.Read_User, .Write_User, .Execute_User}) == nil, "scratch dir")
	os.set_env("TMPDIR", e.base)
	os.unset_env("TERM_SESSION_DIR")
	os.unset_env("TERM_CTL_SOCK")
	return
}

@(private = "file")
_quit_env_restore :: proc(e: ^Quit_Env) {
	_restore :: proc(key, v: string, had: bool) { if had do os.set_env(key, v); else do os.unset_env(key) }
	_restore("TMPDIR", e.tmp, e.had_tmp)
	_restore("TERM_SESSION_DIR", e.dir, e.had_dir)
	_restore("TERM_CTL_SOCK", e.sock, e.had_sock)
	os.remove_all(e.base)
	delete(e.tmp); delete(e.dir); delete(e.sock); delete(e.base)
}

@(test)
test_cli_quit_help :: proc(t: ^testing.T) {
	handled, code := app_run_control_cli([]string{"term", "quit", "--help"})
	testing.expect(t, handled)
	testing.expect_value(t, code, 0)
}

@(test)
test_cli_quit_not_running :: proc(t: ^testing.T) {
	e := _quit_env_isolate(t, "quit")
	defer _quit_env_restore(&e)
	handled, code := app_run_control_cli([]string{"term", "quit"})
	testing.expect(t, handled)
	testing.expect_value(t, code, 0)
}

@(test)
test_cli_stop_all_not_running :: proc(t: ^testing.T) {
	e := _quit_env_isolate(t, "kill")
	defer _quit_env_restore(&e)
	handled, code := app_run_control_cli([]string{"termd", "stop", "--all"})
	testing.expect(t, handled)
	testing.expect_value(t, code, 0)
}

// _shared_gui starts a Primary app on the shared dir of the scratch TMPDIR:
// the window a developer has open while a sandbox runs `termd stop --all`.
@(private = "file")
_shared_gui :: proc(t: ^testing.T) -> ^Term_App {
	app := new(Term_App)
	app.role, app.running = .Primary, true
	sess_feat.session_registry_init(&app.session_reg)
	err := app_control_start(app)
	testing.expectf(t, err.kind == .None, "app_control_start: %v", err)
	return app
}

@(private = "file")
_shared_gui_close :: proc(app: ^Term_App) {
	app_control_stop(app)
	sess_feat.session_registry_destroy(&app.session_reg)
	delete(app.mux.panes)
	free(app)
}

@(private = "file")
Cli_Run :: struct { args: []string, code: int, done: bool }

// _cli_while_serving runs one CLI command on a thread while app serves its
// control socket, as the GUI's event loop would.
@(private = "file")
_cli_while_serving :: proc(app: ^Term_App, args: ..string) -> int {
	run := Cli_Run{args = args}
	thr := thread.create_and_start_with_poly_data(&run, proc(r: ^Cli_Run) {
		_, r.code = app_run_control_cli(r.args)
		r.done = true
	})
	deadline := time.tick_now()._nsec + 5_000_000_000
	for !run.done && time.tick_now()._nsec < deadline {
		_ = app_control_poll(app)
		time.sleep(1 * time.Millisecond)
	}
	thread.join(thr)
	thread.destroy(thr)
	return run.code
}

// Incident 2026-11-24: `termd stop --all` from a sandbox's session dir must
// reach only the GUI of its own dir (EC-2).
@(test)
test_cli_stop_all_private_dir_spares_shared_gui :: proc(t: ^testing.T) {
	e := _quit_env_isolate(t, "spare")
	defer _quit_env_restore(&e)
	app := _shared_gui(t)
	defer _shared_gui_close(app)

	os.set_env("TERM_SESSION_DIR", fmt.tprintf("%s/sandbox", e.base))
	testing.expect_value(t, _cli_while_serving(app, "termd", "stop", "--all"), 0)
	testing.expect_value(t, app.running, true)
}

// A session dir that cannot be used fails before any socket is reached:
// too long for a socket (the incident) or open to others (EC-1, EC-12, EC-15).
@(test)
test_cli_stop_all_bad_session_dir_fails :: proc(t: ^testing.T) {
	e := _quit_env_isolate(t, "bad")
	defer _quit_env_restore(&e)
	app := _shared_gui(t)
	defer _shared_gui_close(app)

	os.set_env("TERM_SESSION_DIR", fmt.tprintf("%s/%s", e.base, strings.repeat("d", 100, context.temp_allocator)))
	testing.expect_value(t, _cli_while_serving(app, "termd", "stop", "--all"), 1)
	os.set_env("TERM_SESSION_DIR", strings.repeat("/x", 200, context.temp_allocator))
	testing.expect_value(t, _cli_while_serving(app, "termd", "stop", "--all"), 1)
	open_dir := fmt.tprintf("%s/open", e.base)
	testing.expect(t, os.make_directory(open_dir, {.Read_User, .Write_User, .Execute_User, .Read_Other, .Execute_Other}) == nil, "open dir")
	os.set_env("TERM_SESSION_DIR", open_dir)
	testing.expect_value(t, _cli_while_serving(app, "termd", "stop", "--all"), 1)
	testing.expect_value(t, app.running, true)
}

// `term quit` asks the window (its quit dialog, default keep) instead of
// killing what runs in it; `termd stop --all` ends everything, even while that
// dialog is open (EC-7, EC-16).
@(test)
test_cli_quit_asks_the_gui :: proc(t: ^testing.T) {
	e := _quit_env_isolate(t, "ask")
	defer _quit_env_restore(&e)
	app := _shared_gui(t)
	defer _shared_gui_close(app)
	shown := new(sess_feat.Terminal_Session)
	defer free(shown)
	app.client.links[0] = {state = .Attached, id = 5, sess = shown}
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, kind = .Terminal, session = shown})

	testing.expect_value(t, _cli_while_serving(app, "term", "quit"), 0)
	testing.expect_value(t, app.running, true)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Asking)

	testing.expect_value(t, _cli_while_serving(app, "termd", "stop", "--all"), 0)
	testing.expect_value(t, app.running, false)
}
