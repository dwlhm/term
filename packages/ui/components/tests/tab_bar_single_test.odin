package ui_components_tests

import "core:math"
import "core:testing"
import ui "../.."
import dl "../../draw_list"
import comp ".."

@(private = "file")
_single_measure_proc :: proc(ctx: rawptr, text: string, height: f32) -> f32 {
	return f32(len(text)) * height * 0.5
}

@(private = "file")
_single_props :: proc(
	tabs: []comp.Tab_Item_Props,
	groups: []comp.Group_Label_Props = nil,
	screen_w: f32 = 1280,
) -> comp.Tab_Bar_Props {
	return comp.Tab_Bar_Props{
		screen_w          = screen_w,
		bar_h             = 40,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		traffic_clearance = 76,
		window_margin     = 8,
		tabs              = tabs,
		groups            = groups,
		measure           = comp.Text_Measure{width = _single_measure_proc},
	}
}

@test
test_tab_bar_single_ungrouped_centered_no_capsule :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	tabs := [1]comp.Tab_Item_Props{
		{
			id      = 7,
			title   = "nvim",
			cwd     = "~/project/term",
			icon    = "V",
			keycap  = "1",
			tooltip = "/Users/x/project/term · nvim · local · 1 pane",
			active  = true,
			hovered = true,
			status  = .Running,
		},
	}

	props := _single_props(tabs[:])
	props.cmd_held = true
	res := comp.tab_bar_resolve(&scene, props)
	comp.tab_bar_emit(&draw_list, &res, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "single-tab scene must verify: %s", string(rep.first_error[:rep.first_error_len]))
	testing.expect(t, res.single_mode, "one ungrouped tab must enter single mode")

	item := res.items[0]
	testing.expect_value(t, item.presentation, comp.Tab_Presentation.Single_Title)
	testing.expect(t, !item.show_close, "single mode must have no close button")
	testing.expect(t, !item.show_keycap, "single mode must have no keycap")
	testing.expect(t, !item.show_icon, "single mode must have no tab icon")
	testing.expect_value(t, res.hover_tooltip_idx, -1)
	testing.expect_value(t, res.close_tooltip_idx, -1)

	// Centered on window width (±1), not the strip.
	cr := ui.box_rect(item.card_box)
	center_x := cr[0] + cr[2] * 0.5
	testing.expectf(t, math.abs(center_x - props.screen_w * 0.5) <= 1.0, "title group center %.2f must match screen_w/2 %.2f", center_x, props.screen_w * 0.5)

	// Glyph, name, where, status all inside bar and ordered left-to-right with 8px gap.
	testing.expect(t, item.show_glyph, "running tab must show glyph")
	testing.expect(t, item.show_where, "folder must be shown")
	testing.expect(t, item.show_status_word, "running tab must show status word")
	testing.expect(t, ui.box_contains(res.bar_box, item.glyph_box), "glyph box inside bar")
	testing.expect(t, ui.box_contains(res.bar_box, item.title_box), "title box inside bar")
	testing.expect(t, ui.box_contains(res.bar_box, item.where_box), "where box inside bar")
	testing.expect(t, ui.box_contains(res.bar_box, item.status_box), "status box inside bar")

	gr := ui.box_rect(item.glyph_box)
	tr := ui.box_rect(item.title_box)
	wr := ui.box_rect(item.where_box)
	sr := ui.box_rect(item.status_box)
	testing.expect(t, gr[0] + gr[2] < tr[0], "glyph precedes name")
	testing.expect(t, tr[0] + tr[2] < wr[0], "name precedes where")
	testing.expect(t, wr[0] + wr[2] < sr[0], "where precedes status word")

	// Hit-testing title hits .Tab_Item index 0; + button is present and hittable.
	hit, ok := ui.ui_scene_hit_test(&scene, cr[0] + cr[2] * 0.5, cr[1] + cr[3] * 0.5)
	testing.expect(t, ok && hit.kind == .Tab_Item && hit.index == 0, "title must keep .Tab_Item hit box (index 0)")

	nr := ui.box_rect(res.new_tab_box)
	nhit, nok := ui.ui_scene_hit_test(&scene, nr[0] + nr[2] * 0.5, nr[1] + nr[3] * 0.5)
	testing.expect(t, nok && nhit.kind == .Tab_New, "+ button must be present and hittable")

	// No card background rect emitted for the tab; name bold, where muted, status colored; no hover tooltip.
	found_card_bg := false
	found_name := false
	found_where := false
	found_status := false
	found_tooltip := false
	for cmd in draw_list.commands {
		if cmd.kind == .Rounded_Rect && cmd.rect == cr {
			found_card_bg = true
		}
		if cmd.kind == .Text_Run && cmd.text == "nvim" && cmd.color == ui.COLOR_TAB_TEXT_ACTIVE && cmd.border_width == 1.0 {
			found_name = true
		}
		if cmd.kind == .Text_Run && cmd.text == "~/project/term" && cmd.color == ui.COLOR_CHROME_TEXT_MUTED {
			found_where = true
		}
		if cmd.kind == .Text_Run && cmd.text == "running" && cmd.color == ui.COLOR_CHROME_ACCENT {
			found_status = true
		}
		if cmd.kind == .Text_Run && cmd.text == tabs[0].tooltip {
			found_tooltip = true
		}
	}
	testing.expect(t, !found_card_bg, "single mode must not emit a card background")
	testing.expect(t, found_name, "single mode must emit bold tab name in COLOR_TAB_TEXT_ACTIVE")
	testing.expect(t, found_where, "single mode must emit folder in COLOR_CHROME_TEXT_MUTED")
	testing.expect(t, found_status, "single mode must emit status word in its status color")
	testing.expect(t, !found_tooltip, "single mode must not emit hover tooltip")
}

@test
test_tab_bar_single_progress_normal_62_full_bar_width :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1000, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	tabs := [1]comp.Tab_Item_Props{
		{
			id       = 1,
			title    = "build",
			cwd      = "~/project/term",
			active   = true,
			status   = .Running,
			progress = {state = .Normal, value = 62},
		},
	}

	props := _single_props(tabs[:], nil, 1000)
	res := comp.tab_bar_resolve(&scene, props)
	comp.tab_bar_emit(&draw_list, &res, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "single-tab progress scene must verify: %s", string(rep.first_error[:rep.first_error_len]))

	item := res.items[0]
	pr := ui.box_rect(item.progress_box)
	br := ui.box_rect(res.bar_box)
	testing.expect_value(t, pr[0], br[0])
	testing.expect_value(t, pr[2], br[2])
	testing.expect_value(t, pr[3], f32(2.0))
	testing.expect_value(t, pr[1] + pr[3], br[1] + br[3])
	testing.expect_value(t, item.progress_fill_w, math.round(br[2] * 0.62))
	testing.expect_value(t, item.status_word, "62%")

	found_track := false
	found_fill := false
	for cmd in draw_list.commands {
		if cmd.kind == .Rounded_Rect && cmd.rect == pr {
			found_track = true
		}
		if cmd.kind == .Rounded_Rect && cmd.rect == ([4]f32{pr[0], pr[1], item.progress_fill_w, pr[3]}) && cmd.color == ui.COLOR_CHROME_ACCENT {
			found_fill = true
		}
	}
	testing.expect(t, found_track, "full-width progress track must be emitted")
	testing.expect(t, found_fill, "62% progress fill must be emitted")
}

@test
test_tab_bar_single_excluded_when_grouped_multi_renaming_or_dragging :: proc(t: ^testing.T) {
	// 1. One tab inside a group -> normal strip with card.
	{
		scene: ui.Ui_Scene
		ui.ui_scene_reset(&scene, 1280, 800)
		draw_list: dl.Ui_Draw_List
		dl.ui_draw_list_init(&draw_list)
		defer dl.ui_draw_list_destroy(&draw_list)

		tabs := [1]comp.Tab_Item_Props{{id = 1, title = "api", active = true}}
		groups := [1]comp.Group_Label_Props{{id = 10, first_tab = 0, last_tab = 0, name = "work", color = ui.COLOR_CHROME_ACCENT, active = true}}
		props := _single_props(tabs[:], groups[:])
		res := comp.tab_bar_resolve(&scene, props)
		comp.tab_bar_emit(&draw_list, &res, props)

		testing.expect(t, !res.single_mode, "grouped single tab must use normal strip")
		testing.expect_value(t, res.items[0].presentation, comp.Tab_Presentation.In_Strip)
		cr := ui.box_rect(res.items[0].card_box)
		found_card := false
		for cmd in draw_list.commands {
			if cmd.kind == .Rounded_Rect && cmd.rect == cr do found_card = true
		}
		testing.expect(t, found_card, "grouped single tab must emit card background")
		testing.expect(t, ui.ui_verify_scene(&scene).ok, "grouped single tab scene must verify")
	}

	// 2. Two tabs -> normal strip with card.
	{
		scene: ui.Ui_Scene
		ui.ui_scene_reset(&scene, 1280, 800)
		tabs := [2]comp.Tab_Item_Props{
			{id = 1, title = "one", active = true},
			{id = 2, title = "two"},
		}
		res := comp.tab_bar_resolve(&scene, _single_props(tabs[:]))
		testing.expect(t, !res.single_mode, "two tabs must use normal strip")
		testing.expect_value(t, res.items[0].presentation, comp.Tab_Presentation.In_Strip)
		testing.expect_value(t, res.items[1].presentation, comp.Tab_Presentation.In_Strip)
	}

	// 3. One tab while renaming -> normal strip card so text input works.
	{
		scene: ui.Ui_Scene
		ui.ui_scene_reset(&scene, 1280, 800)
		tabs := [1]comp.Tab_Item_Props{{id = 1, title = "one", active = true, renaming = true, rename_text = "new"}}
		res := comp.tab_bar_resolve(&scene, _single_props(tabs[:]))
		testing.expect(t, !res.single_mode, "renaming single tab must use normal strip")
		testing.expect_value(t, res.items[0].presentation, comp.Tab_Presentation.In_Strip)
	}

	// 4. One tab while dragging -> normal floating card.
	{
		scene: ui.Ui_Scene
		ui.ui_scene_reset(&scene, 1280, 800)
		tabs := [1]comp.Tab_Item_Props{{id = 1, title = "one", active = true}}
		props := _single_props(tabs[:])
		props.drag = comp.Tab_Drag_Props{phase = .Reorder, tab_idx = 0, card_x = 120, card_y = 6}
		res := comp.tab_bar_resolve(&scene, props)
		testing.expect(t, !res.single_mode, "dragging single tab must not use single mode")
		testing.expect_value(t, res.items[0].presentation, comp.Tab_Presentation.Floating)
	}
}

@test
test_tab_bar_single_narrow_drops_where_before_status_and_clears_traffic_lights :: proc(t: ^testing.T) {
	tabs := [1]comp.Tab_Item_Props{
		{
			id     = 1,
			title  = "long-program-name",
			cwd    = "~/very/deep/project/directory/path",
			active = true,
			status = .Failed,
		},
	}

	// Narrow enough that name + where + status cannot fit, so where is dropped while status word stays.
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 360, 800)
	props := _single_props(tabs[:], nil, 360)
	res := comp.tab_bar_resolve(&scene, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "narrow single-tab scene must verify: %s", string(rep.first_error[:rep.first_error_len]))
	testing.expect(t, res.single_mode, "narrow single tab stays in single mode")

	item := res.items[0]
	testing.expect(t, !item.show_where, "narrow window must drop 'where' before status word")
	testing.expect(t, item.show_status_word, "narrow window must keep status word after dropping 'where'")
	testing.expect_value(t, item.status_word, "failed")
	testing.expect(t, item.show_glyph, "narrow window must keep status glyph")

	cr := ui.box_rect(item.card_box)
	strip_r := ui.box_rect(res.strip_box)
	testing.expect(t, cr[0] >= props.traffic_clearance, "title must not overlap traffic-light clearance")
	testing.expect(t, cr[0] + cr[2] <= strip_r[0] + strip_r[2] + 0.5, "title must stay left of right-side buttons")
	testing.expect(t, ui.box_contains(res.strip_box, item.card_box), "title card_box must lie inside strip_box")
}

@test
test_tab_bar_unhovered_strip_does_not_default_hover_tooltip_to_tab_zero :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [2]comp.Tab_Item_Props{
		{id = 1, title = "a", active = true, hovered = false, tooltip = "should not show"},
		{id = 2, title = "b", active = false, hovered = false},
	}
	res := comp.tab_bar_resolve(&scene, _single_props(tabs[:]))
	testing.expect_value(t, res.hover_tooltip_idx, -1)
}
