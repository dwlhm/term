package term

import "core:testing"
import "core:time"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import "vendor:sdl3"
import gui "../../../packages/gui"

@(test)
test_resolve_role :: proc(t: ^testing.T) {
	testing.expect_value(t, app_resolve_role(Cli_Options{}), Instance_Role.Primary)
	testing.expect_value(t, app_resolve_role(Cli_Options{standalone = true}), Instance_Role.Standalone)
	testing.expect_value(t, app_resolve_role(Cli_Options{attach_window = true, standalone = true}), Instance_Role.Secondary)
	testing.expect_value(t, app_resolve_role(Cli_Options{telemetry_path = "x"}), Instance_Role.Standalone)
	testing.expect_value(t, app_resolve_role(Cli_Options{grid_dump_dir = "x"}), Instance_Role.Standalone)
	testing.expect_value(t, app_resolve_role(Cli_Options{initial_cmd = "x"}), Instance_Role.Standalone)

	opts, ok := app_parse_cli_args({"term", "--standalone"})
	testing.expect(t, ok, "--standalone should continue")
	testing.expect_value(t, opts.standalone, true)
	testing.expect_value(t, app_resolve_role(opts), Instance_Role.Standalone)
}

@(test)
test_quit_with_nothing_shown_quits_at_once :: proc(t: ^testing.T) {
	for role in Instance_Role {
		app := new(Term_App)
		defer free(app)
		app.running, app.role = true, role
		app_request_quit_flow(app)
		testing.expect_value(t, app.running, false)
		testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)
	}
}

@(test)
test_quit_asks_only_about_active_rows_and_cancels :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.running, app.quit.phase = true, .Waiting
	app_quit_note_row(app, {id = 3, state = .Prompt, title = "zsh"})
	app_quit_note_row(app, {id = 4, state = .Running, active = true, title = "vim"})
	app_quit_note_row(app, {id = 4, state = .Running, active = true, title = "vim"})
	app_quit_rows_arrived(app)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, app.quit.count, 1)
	testing.expect(t, app.quit.candidates[0].keep, "running programs default to keep running")
	testing.expect(t, app.quit.dialog.anim.visible, "dialog open")
	testing.expect(t, quit_dialog_handle_key(app, sdl3.K_SPACE), "space handled")
	testing.expect(t, !app.quit.candidates[0].keep, "space toggles to kill")
	quit_dialog_handle_key(app, sdl3.K_ESCAPE)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Idle)
	testing.expect_value(t, app.running, true)
}

@(test)
test_quit_without_active_rows_quits :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	app.running, app.quit.phase = true, .Waiting
	app_quit_note_row(app, {id = 3, state = .Prompt})
	app_quit_rows_arrived(app)
	testing.expect_value(t, app.running, false)
}

@(test)
test_wait_timeout_follows_quit_wait :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	testing.expect_value(t, app_compute_wait_timeout_ms(app, false), -1)
	app.quit.phase = .Waiting
	app.quit.due_ns = time.tick_now()._nsec + 200 * 1_000_000
	ms := app_compute_wait_timeout_ms(app, false)
	testing.expect(t, ms > 0 && ms <= 201, "parks only until the quit wait ends")
}

@(test)
test_quit_dialog_emit_bounds_and_buttons :: proc(t: ^testing.T) {
	quit: App_Quit_State
	quit_dialog_open(&quit.dialog)
	_ = quit_dialog_update(&quit.dialog, 1.0)
	quit.candidates[0] = {id = 1, keep = true}
	quit.candidates[1] = {id = 2, keep = false}
	quit.count = 2

	u: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.measure_text = proc(_: rawptr, s: string, sz: f32) -> [2]f32 { return {f32(len(s)) * 7, sz * 1.2} }
	testing.expect_value(t, gui.init(&u, cfg), nil)
	defer gui.destroy(&u)

	gui.frame_begin(&u, 1280, 800, 0)
	_, shown := gui_quit_dialog_build(&u, &quit)
	gui.frame_end(&u)
	testing.expect(t, shown, "quit dialog shown")
	testing.expect(t, gui.modal_active(&u), "quit dialog is modal")

	keep_x, cancel_x, quit_x: f32 = -1, -1, -1
	for c in gui.commands(&u) {
		if c.kind != .Text do continue
		if c.text == "Keep All in Background" do keep_x = c.rect.x
		if c.text == "Cancel" do cancel_x = c.rect.x
		if c.text == "Kill 1, Keep 1" do quit_x = c.rect.x
	}
	testing.expect(t, keep_x >= 0 && cancel_x > keep_x && quit_x > cancel_x, "Keep All left of Cancel left of Kill 1, Keep 1")
}

// The core did not answer LIST in time: every shown session is asked about,
// kept by default, never killed blind (quit-scope Q4 / EC-17).
@(test)
test_quit_wait_timeout_asks_about_every_shown_session :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer { delete(app.mux.panes); free(app) }
	a, b := new(sess_feat.Terminal_Session), new(sess_feat.Terminal_Session)
	defer { free(a); free(b) }
	app.clients.local.links[0] = {state = .Attached, id = 7, sess = a}
	app.clients.local.links[1] = {state = .Attached, id = 9, sess = b}
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, kind = .Terminal, session = a})
	append(&app.mux.panes, mux_feat.Pane_Entry{id = 2, kind = .Terminal, session = b})
	app.running, app.quit.phase, app.quit.due_ns = true, .Waiting, 0
	app_quit_tick(app)
	testing.expect_value(t, app.running, true)
	testing.expect_value(t, app.quit.phase, Quit_Phase.Asking)
	testing.expect_value(t, app.quit.count, 2)
	for c in app_quit_candidates(app) do testing.expect(t, c.keep, "unknown programs default to keep running")
}
