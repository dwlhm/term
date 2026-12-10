package ui_components_tests

import "core:testing"
import ui "../.."
import dl "../../draw_list"
import comp ".."

@(private = "file")
_status_measure_proc :: proc(ctx: rawptr, text: string, height: f32) -> f32 {
	return f32(len(text)) * height * 0.5
}

@(private = "file")
_status_measure :: proc() -> comp.Text_Measure {
	return comp.Text_Measure{width = _status_measure_proc}
}

@(private = "file")
_base_props :: proc(tabs: []comp.Tab_Item_Props, screen_w: f32 = 1280) -> comp.Tab_Bar_Props {
	return comp.Tab_Bar_Props{
		screen_w          = screen_w,
		bar_h             = 38,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		traffic_clearance = 76,
		window_margin     = 8,
		tabs              = tabs,
		measure           = _status_measure(),
	}
}

@test
test_tab_bar_status_idle_leaves_title_unchanged :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [2]comp.Tab_Item_Props{
		{
			id     = 1,
			title  = "shell",
			icon   = ">",
			active = false,
			status = .Idle,
		},
		{id = 2, title = "other"},
	}

	res := comp.tab_bar_resolve(&scene, _base_props(tabs[:]))
	item := res.items[0]

	testing.expect_value(t, ui.box_rect(item.status_box)[2], f32(0))
	testing.expect(t, !item.show_status_word, "idle tab must not show status word")
	// Expected title width without status: 164 - 8 (right) - 8 (left) - 16 (icon) - 6 (icon gap) = 126.
	testing.expect_value(t, ui.box_rect(item.title_box)[2], f32(126))
}

@test
test_tab_bar_status_failed_normal_width :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [2]comp.Tab_Item_Props{
		{
			id     = 1,
			title  = "build",
			icon   = ">",
			active = true,
			status = .Failed,
		},
		{id = 2, title = "other"},
	}

	res := comp.tab_bar_resolve(&scene, _base_props(tabs[:]))
	item := res.items[0]
	sr := ui.box_rect(item.status_box)
	tr := ui.box_rect(item.title_box)

	testing.expect(t, sr[2] > 0, "failed tab must have non-empty status box")
	testing.expect(t, item.show_status_word, "failed tab at normal width must show status word")
	testing.expect(t, ui.box_contains(item.card_box, item.status_box), "status box must lie inside card box")
	testing.expect(t, tr[0] + tr[2] <= sr[0], "title box must end before status box")
}

@test
test_tab_bar_status_narrow_card_drops_word_keeps_glyph :: proc(t: ^testing.T) {
	tab := comp.Tab_Item_Props{
		id     = 1,
		title  = "build",
		icon   = ">",
		active = false,
		status = .Failed,
	}
	item := comp.Resolved_Tab_Item{
		index        = 0,
		id           = 1,
		presentation = .In_Strip,
		card_box     = ui.box_from_rect({0, 0, 90, comp.TAB_BAR_ITEM_H}),
	}

	comp.tab_cut_card_children(&item, tab, {}, false, 1.0, comp.TAB_BAR_ITEM_H, _status_measure())
	sr := ui.box_rect(item.status_box)

	testing.expect(t, !item.show_status_word, "narrow card must drop status word")
	testing.expect_value(t, sr[2], comp.GROUP_LABEL_GLYPH)
	testing.expect(t, ui.box_contains(item.card_box, item.status_box), "glyph status box must lie inside card box")

	// Very narrow card: even glyph does not leave 48px for title.
	tiny := comp.Resolved_Tab_Item{
		index        = 0,
		id           = 1,
		presentation = .In_Strip,
		card_box     = ui.box_from_rect({0, 0, 56, comp.TAB_BAR_ITEM_H}),
	}
	comp.tab_cut_card_children(&tiny, tab, {}, false, 1.0, comp.TAB_BAR_ITEM_H, _status_measure())
	testing.expect_value(t, ui.box_rect(tiny.status_box)[2], f32(0))
	testing.expect(t, !tiny.show_status_word, "very narrow card must not show status word")
}

@test
test_tab_bar_status_mixed_scene_verifies :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	tabs := [5]comp.Tab_Item_Props{
		{id = 1, title = "idle",    icon = ">", active = false, status = .Idle},
		{id = 2, title = "done",    icon = ">", active = false, status = .Done},
		{id = 3, title = "running", icon = ">", active = false, status = .Running},
		{id = 4, title = "waiting", icon = ">", active = false, status = .Waiting},
		{id = 5, title = "failed",  icon = ">", active = true,  status = .Failed},
	}

	props := _base_props(tabs[:])
	res := comp.tab_bar_resolve(&scene, props)
	comp.tab_bar_emit(&draw_list, &res, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "tab bar scene with mixed statuses must pass verification")
	testing.expect_value(t, ui.box_rect(res.items[0].status_box)[2], f32(0))
	testing.expect(t, ui.box_rect(res.items[1].status_box)[2] > 0, "done tab must show status")
	testing.expect_value(t, res.items[1].status_word, "done")
	testing.expect(t, ui.box_rect(res.items[2].status_box)[2] > 0, "running tab must show status")
	testing.expect(t, ui.box_rect(res.items[3].status_box)[2] > 0, "waiting tab must show status")
	testing.expect(t, ui.box_rect(res.items[4].status_box)[2] > 0, "failed tab must show status")
}

@test
test_tab_bar_status_done_emits_glyph_and_word :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	tabs := [2]comp.Tab_Item_Props{
		{id = 1, title = "build", icon = ">", active = false, status = .Done},
		{id = 2, title = "other"},
	}

	props := _base_props(tabs[:])
	res := comp.tab_bar_resolve(&scene, props)
	comp.tab_bar_emit(&draw_list, &res, props)

	item := res.items[0]
	testing.expect(t, ui.box_rect(item.status_box)[2] > 0, "done tab must have non-empty status box")
	testing.expect(t, item.show_status_word, "done tab at normal width must show status word")
	testing.expect_value(t, item.status_word, "done")

	found_word := false
	found_dot := false
	for cmd in draw_list.commands {
		if cmd.kind == .Text_Run && cmd.text == "done" && cmd.color == ui.COLOR_CHROME_SUCCESS {
			found_word = true
		}
		if cmd.kind == .Rounded_Rect && cmd.color == ui.COLOR_CHROME_SUCCESS {
			found_dot = true
		}
	}
	testing.expect(t, found_word, "done tab must emit 'done' in COLOR_CHROME_SUCCESS")
	testing.expect(t, found_dot, "done tab must emit solid dot glyph in COLOR_CHROME_SUCCESS")
}

@test
test_tab_bar_status_unread_bell_and_priority :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	tabs := [5]comp.Tab_Item_Props{
		{id = 1, title = "notif3",   icon = ">", active = false, status = .Waiting, unread = 3},
		{id = 2, title = "notif120", icon = ">", active = false, status = .Waiting, unread = 120},
		{id = 3, title = "blocked",  icon = ">", active = false, status = .Waiting, unread = 4, blocked = true},
		{id = 4, title = "failed",   icon = ">", active = false, status = .Failed,  unread = 5},
		{id = 5, title = "prog",     icon = ">", active = true,  status = .Waiting, unread = 2, progress = {state = .Normal, value = 50}},
	}

	props := _base_props(tabs[:])
	res := comp.tab_bar_resolve(&scene, props)
	comp.tab_bar_emit(&draw_list, &res, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "tab bar scene with unread badges must pass verification")

	testing.expect(t, res.items[0].show_status_word, "unread 3 tab must show status word")
	testing.expect_value(t, res.items[0].status_word, "3")
	testing.expect_value(t, res.items[1].status_word, "99+")
	testing.expect_value(t, res.items[2].status_word, "needs you")
	testing.expect_value(t, res.items[3].status_word, "failed")
	testing.expect_value(t, res.items[4].status_word, "2")
	testing.expect(t, ui.box_rect(res.items[4].progress_box)[2] > 0, "progress bar still draws alongside unread count")

	found_3 := false
	found_99_plus := false
	bell_rects := 0
	for cmd in draw_list.commands {
		if cmd.kind == .Text_Run && cmd.text == "3" && cmd.color == ui.COLOR_CHROME_WARNING {
			found_3 = true
		}
		if cmd.kind == .Text_Run && cmd.text == "99+" && cmd.color == ui.COLOR_CHROME_WARNING {
			found_99_plus = true
		}
		if cmd.kind == .Rounded_Rect && cmd.color == ui.COLOR_CHROME_WARNING {
			bell_rects += 1
		}
	}
	testing.expect(t, found_3, "unread 3 must emit '3' in COLOR_CHROME_WARNING")
	testing.expect(t, found_99_plus, "unread 120 must emit '99+' in COLOR_CHROME_WARNING")
	// 4 bell glyphs (tabs 0,1,2,4) * 3 rounded rects per bell = 12 warning rects.
	testing.expect(t, bell_rects >= 12, "unread and blocked tabs must emit bell glyphs in COLOR_CHROME_WARNING")
}
