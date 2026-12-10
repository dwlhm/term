package ui_components_tests

import "core:testing"
import ui "../.."
import dl "../../draw_list"
import comp ".."

@(private = "file")
_test_measure_proc :: proc(ctx: rawptr, text: string, height: f32) -> f32 {
	return f32(len(text)) * height * 0.5
}

@(private = "file")
_test_measure :: proc() -> comp.Text_Measure {
	return comp.Text_Measure{width = _test_measure_proc}
}

@test
test_tab_bar_keycap_icon_and_visual_integrity :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	tabs := [2]comp.Tab_Item_Props{
		{
			id            = 1,
			title         = "claude",
			icon          = "✦",
			keycap        = "1",
			tooltip       = "/Users/dwlhm/project/term · claude · local · 1 pane",
			active        = true,
			hovered       = true,
			close_hovered = false,
		},
		{
			id            = 2,
			title         = "nvim",
			icon          = "V",
			keycap        = "2",
			tooltip       = "/Users/dwlhm/project/term · nvim · local · 2 panes",
			active        = false,
			hovered       = false,
			close_hovered = false,
		},
	}

	props := comp.Tab_Bar_Props{
		screen_w          = 1280,
		bar_h             = 38,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		cmd_held          = true,
		traffic_clearance = 76,
		window_margin     = 8,
		tabs              = tabs[:],
		measure           = _test_measure(),
	}

	res := comp.tab_bar_resolve(&scene, props)
	comp.tab_bar_emit(&draw_list, &res, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "tab bar scene must pass verification with 0 violations")

	item := res.items[0]
	testing.expect(t, item.show_keycap, "keycap should be shown when cmd is held")
	testing.expect(t, item.show_icon, "icon should be shown")

	kr := ui.box_rect(item.keycap_box)
	ir := ui.box_rect(item.icon_box)
	tr := ui.box_rect(item.title_box)

	testing.expect(t, kr[0] + kr[2] <= ir[0], "keycap must be to the left of icon")
	testing.expect(t, ir[0] + ir[2] <= tr[0], "icon must be to the left of title")
	if item.show_close {
		cr := ui.box_rect(item.close_box)
		testing.expect(t, tr[0] + tr[2] <= cr[0], "title must be to the left of close")
	}

	testing.expect_value(t, res.hover_tooltip_idx, 0)
}

// Owner's screenshot 2026-12-10: tab 0's path tooltip stayed on screen with nothing hovered,
// because hover_tooltip_idx started at 0. Two tabs keep the normal strip (not single-title mode).
@test
test_tab_bar_no_tooltip_without_hover :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	tabs := [2]comp.Tab_Item_Props{
		{id = 1, title = "zsh", icon = ">", active = true, tooltip = "~/a · zsh · local · 1 pane"},
		{id = 2, title = "vim", icon = "V", tooltip = "~/b · vim · local · 1 pane"},
	}
	props := comp.Tab_Bar_Props{screen_w = 1280, bar_h = 38, alpha = 1, scale = 1, interactive = true, traffic_clearance = 76, window_margin = 8, tabs = tabs[:]}
	res := comp.tab_bar_resolve(&scene, props)
	testing.expect_value(t, res.hover_tooltip_idx, -1)
	tabs[1].hovered = true
	res = comp.tab_bar_resolve(&scene, props)
	testing.expect_value(t, res.hover_tooltip_idx, 1)
}
