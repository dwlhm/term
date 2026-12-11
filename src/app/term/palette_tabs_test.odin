package term

import "core:testing"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import chrome_dl "../../../packages/ui/draw_list"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import hl "../../../packages/headless"

@test
test_tabs_palette_rows_secondary_subtitle :: proc(t: ^testing.T) {
	app := new(Term_App)
	defer free(app)
	tabs_feat.tabs_manager_init(&app.tabs_mgr, {0, 0, 800, 30})
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)

	sess := sess_feat.session_create({cols = 80, rows = 24}, 0, {})
	defer sess_feat.session_destroy(sess)
	hl.session_set_info(sess, 10, 10, true, 0, "claude", "/Users/dwlhm/project/term")

	append(&app.mux.panes, mux_feat.Pane_Entry{id = 1, kind = .Terminal, session = sess})
	defer delete(app.mux.panes)

	tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "term", 1)

	src := app_command_center_sources(app)

	cc: Command_Center_State
	command_center_init(&cc)
	command_center_open(&cc, .Tabs, src)
	_ = command_center_update(&cc, 1.0)

	var_layout: Layout_State
	layout_init(&var_layout, 1.0)
	var_layout.screen_w = 1280
	var_layout.screen_h = 800

	chips_buf: [len(Command_Center_Mode)]comp.Command_Palette_Chip
	rows_buf: [comp.MAX_PALETTE_ROWS]comp.Command_Palette_Row
	hints_buf: [4][2]string

	cc_props, cc_ok := command_center_props(&cc, src, &var_layout, &chips_buf, &rows_buf, &hints_buf)
	testing.expect(t, cc_ok, "command center props must resolve successfully")
	testing.expect_value(t, len(cc_props.rows), 1)

	tab_row := rows_buf[0]
	testing.expect_value(t, tab_row.kind, comp.Command_Palette_Row_Kind.Tab)
	testing.expect_value(t, tab_row.title, "term")
	testing.expect_value(t, tab_row.subtitle, "term · claude · 1 pane")

	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.command_palette_resolve(&scene, cc_props)

	dl: chrome_dl.Ui_Draw_List
	chrome_dl.ui_draw_list_init(&dl)
	defer chrome_dl.ui_draw_list_destroy(&dl)
	comp.command_palette_emit(&dl, res, cc_props)

	found_subtitle := false
	for cmd in dl.commands {
		if cmd.kind == .Text_Run && cmd.text == "term · claude · 1 pane" {
			testing.expect_value(t, cmd.color, ui.color_with_alpha(ui.COLOR_CHROME_TEXT_MUTED, 1.0))
			found_subtitle = true
			break
		}
	}
	testing.expect(t, found_subtitle, "subtitle text must be emitted with Subtext0 color")
}
