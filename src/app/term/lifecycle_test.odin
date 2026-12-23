package term

import "core:testing"
import "core:time"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import "vendor:sdl3"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import chrome_dl "../../../packages/ui/draw_list"

@(test)
test_resolve_role :: proc(t: ^testing.T) {
	testing.expect_value(t, app_resolve_role(Cli_Options{}), Instance_Role.Primary)
	testing.expect_value(t, app_resolve_role(Cli_Options{telemetry_path = "x"}), Instance_Role.Standalone)
	testing.expect_value(t, app_resolve_role(Cli_Options{grid_dump_dir = "x"}), Instance_Role.Standalone)
	testing.expect_value(t, app_resolve_role(Cli_Options{initial_cmd = "x"}), Instance_Role.Standalone)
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
	layout: Layout_State
	layout_init(&layout, 2.0, 8, 8, 1.0)
	layout.screen_w = 2560
	layout.screen_h = 1600

	d: Quit_Dialog_State
	quit_dialog_open(&d)
	_ = quit_dialog_update(&d, 1.0)

	cands := [2]Quit_Candidate{{id = 1, keep = true}, {id = 2, keep = false}}
	dl: chrome_dl.Ui_Draw_List
	chrome_dl.ui_draw_list_init(&dl)
	defer chrome_dl.ui_draw_list_destroy(&dl)

	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, layout.screen_w, layout.screen_h)
	qrows_buf: [comp.MAX_LIST_DIALOG_ROWS]comp.List_Dialog_Row
	qbtns_buf: [len(Quit_Button)]comp.List_Dialog_Button
	qhints_buf: [2][2]string
	qprops, qok := quit_dialog_props(&d, cands[:], &layout, &qrows_buf, &qbtns_buf, &qhints_buf)
	testing.expect(t, qok, "quit props ok")
	res := comp.list_dialog_resolve(&scene, qprops)
	comp.list_dialog_emit(&dl, res, qprops)
	testing.expect_value(t, res.row_count, 2)
	modal_r := ui.box_rect(res.modal_box)
	for i in 0..<res.row_count {
		r := ui.box_rect(res.rows[i].row_box)
		testing.expect(t, r[0] >= modal_r[0] && r[1] >= modal_r[1] &&
			r[0]+r[2] <= modal_r[0]+modal_r[2] &&
			r[1]+r[3] <= modal_r[1]+modal_r[3], "quit row inside modal")
	}
	for b in 0..<res.button_count {
		br := ui.box_rect(res.button_boxes[b])
		testing.expect(t, br[2] > 0 && br[0] >= modal_r[0] && br[0]+br[2] <= modal_r[0]+modal_r[2], "button inside modal")
	}
	kill_r := ui.box_rect(res.button_boxes[int(Quit_Button.Kill_All)])
	keep_r := ui.box_rect(res.button_boxes[int(Quit_Button.Keep_All)])
	quit_r := ui.box_rect(res.button_boxes[int(Quit_Button.Quit)])
	testing.expect(t, kill_r[0]+kill_r[2] <= keep_r[0], "Kill_All left of Keep_All")
	testing.expect(t, keep_r[0]+keep_r[2] <= quit_r[0], "Keep_All left of Quit")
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
