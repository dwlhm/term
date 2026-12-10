package ui_components_tests

import "core:math"
import "core:testing"
import ui "../.."
import dl "../../draw_list"
import comp ".."

@(private = "file")
_progress_measure_proc :: proc(ctx: rawptr, text: string, height: f32) -> f32 {
	return f32(len(text)) * height * 0.5
}

@(private = "file")
_progress_measure :: proc() -> comp.Text_Measure {
	return comp.Text_Measure{width = _progress_measure_proc}
}

@(private = "file")
_progress_base_props :: proc(tabs: []comp.Tab_Item_Props, screen_w: f32 = 1280) -> comp.Tab_Bar_Props {
	return comp.Tab_Bar_Props{
		screen_w          = screen_w,
		bar_h             = 38,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		traffic_clearance = 76,
		window_margin     = 8,
		tabs              = tabs,
		measure           = _progress_measure(),
	}
}

@test
test_tab_bar_progress_running_normal_62 :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [2]comp.Tab_Item_Props{
		{
			id       = 1,
			title    = "build",
			icon     = ">",
			active   = false,
			status   = .Running,
			progress = {state = .Normal, value = 62},
		},
		{id = 2, title = "other"},
	}

	res := comp.tab_bar_resolve(&scene, _progress_base_props(tabs[:]))
	item := res.items[0]
	pr := ui.box_rect(item.progress_box)
	cr := ui.box_rect(item.card_box)

	testing.expect(t, item.show_status_word, "running tab with Normal progress must show status word")
	testing.expect_value(t, item.status_word, "62%")
	testing.expect(t, pr[2] > 0 && pr[3] == 2.0, "progress_box must have positive width and 2px height")
	testing.expect(t, ui.box_contains(item.card_box, item.progress_box), "progress_box must lie inside card_box")
	testing.expect_value(t, pr[0], cr[0] + 10.0)
	testing.expect_value(t, pr[2], cr[2] - 20.0)
	testing.expect_value(t, pr[1] + pr[3], cr[1] + cr[3] - 3.0)
	testing.expect_value(t, item.progress_fill_w, math.round(pr[2] * 0.62))
}

@test
test_tab_bar_progress_failed_keeps_failed_word_and_bar :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [2]comp.Tab_Item_Props{
		{
			id       = 1,
			title    = "build",
			icon     = ">",
			active   = false,
			status   = .Failed,
			progress = {state = .Normal, value = 40},
		},
		{id = 2, title = "other"},
	}

	res := comp.tab_bar_resolve(&scene, _progress_base_props(tabs[:]))
	item := res.items[0]
	pr := ui.box_rect(item.progress_box)

	testing.expect(t, item.show_status_word, "failed tab must show status word")
	testing.expect_value(t, item.status_word, "failed")
	testing.expect(t, pr[2] > 0, "failed tab with progress must still resolve progress_box")
	testing.expect(t, ui.box_contains(item.card_box, item.progress_box), "progress_box must lie inside card_box")
	testing.expect_value(t, item.progress_fill_w, math.round(pr[2] * 0.40))
}

@test
test_tab_bar_progress_idle_none_unchanged :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [2]comp.Tab_Item_Props{
		{
			id       = 1,
			title    = "shell",
			icon     = ">",
			active   = false,
			status   = .Idle,
			progress = {state = .None, value = 0},
		},
		{id = 2, title = "other"},
	}

	res := comp.tab_bar_resolve(&scene, _progress_base_props(tabs[:]))
	item := res.items[0]

	testing.expect_value(t, ui.box_rect(item.progress_box)[2], f32(0))
	testing.expect_value(t, item.progress_fill_w, f32(0))
	testing.expect_value(t, ui.box_rect(item.status_box)[2], f32(0))
	testing.expect(t, !item.show_status_word, "idle tab with no progress must not show status word")
	testing.expect_value(t, item.status_word, "")
	// Expected title width without status: 164 - 8 (right) - 8 (left) - 16 (icon) - 6 (icon gap) = 126.
	testing.expect_value(t, ui.box_rect(item.title_box)[2], f32(126))
}

@test
test_tab_bar_progress_indeterminate_shows_running_and_bar :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [2]comp.Tab_Item_Props{
		{
			id       = 1,
			title    = "sync",
			icon     = ">",
			active   = false,
			status   = .Running,
			progress = {state = .Indeterminate, value = 0},
		},
		{id = 2, title = "other"},
	}

	res := comp.tab_bar_resolve(&scene, _progress_base_props(tabs[:]))
	item := res.items[0]
	pr := ui.box_rect(item.progress_box)

	testing.expect(t, item.show_status_word, "indeterminate tab must show status word")
	testing.expect_value(t, item.status_word, "running")
	testing.expect(t, pr[2] > 0, "indeterminate tab must resolve progress_box")
	testing.expect_value(t, item.progress_fill_w, math.round(pr[2] * 0.30))
}

@test
test_tab_bar_progress_mixed_scene_verifies :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	tabs := [6]comp.Tab_Item_Props{
		{id = 1, title = "idle",   icon = ">", active = false, status = .Idle,    progress = {state = .None,          value = 0}},
		{id = 2, title = "normal", icon = ">", active = true,  status = .Running, progress = {state = .Normal,        value = 62}},
		{id = 3, title = "failed", icon = ">", active = false, status = .Failed,  progress = {state = .Normal,        value = 40}},
		{id = 4, title = "indet",  icon = ">", active = false, status = .Running, progress = {state = .Indeterminate, value = 0}},
		{id = 5, title = "err",    icon = ">", active = false, status = .Idle,    progress = {state = .Error,         value = 25}},
		{id = 6, title = "paused", icon = ">", active = false, status = .Running, progress = {state = .Paused,        value = 80}},
	}

	props := _progress_base_props(tabs[:])
	res := comp.tab_bar_resolve(&scene, props)
	comp.tab_bar_emit(&draw_list, &res, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "tab bar scene with mixed progress must pass verification: %s", string(rep.first_error[:rep.first_error_len]))
	testing.expect_value(t, ui.box_rect(res.items[0].progress_box)[2], f32(0))
	testing.expect(t, ui.box_rect(res.items[1].progress_box)[2] > 0, "normal progress tab must have progress_box")
	testing.expect(t, ui.box_rect(res.items[2].progress_box)[2] > 0, "failed tab with progress must have progress_box")
	testing.expect(t, ui.box_rect(res.items[3].progress_box)[2] > 0, "indeterminate tab must have progress_box")
	testing.expect_value(t, res.items[4].status_word, "25%")
	testing.expect_value(t, res.items[5].status_word, "80%")
}
