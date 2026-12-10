package ui_components_tests

import "core:testing"
import ui "../.."
import dl "../../draw_list"
import comp ".."

@(private = "file")
_label_measure_proc :: proc(ctx: rawptr, text: string, height: f32) -> f32 {
	return f32(len(text)) * height * 0.5
}

@(private = "file")
_label_props :: proc(tabs: []comp.Tab_Item_Props, groups: []comp.Group_Label_Props) -> comp.Tab_Bar_Props {
	return comp.Tab_Bar_Props{
		screen_w    = 1280,
		bar_h       = 38,
		alpha       = 1.0,
		scale       = 1.0,
		interactive = true,
		tabs        = tabs,
		groups      = groups,
		measure     = comp.Text_Measure{width = _label_measure_proc},
	}
}

@(private = "file")
_three_tabs :: proc() -> [3]comp.Tab_Item_Props {
	return {{id = 1, title = "a"}, {id = 2, title = "b"}, {id = 3, title = "c"}}
}

@test
test_group_labels_sit_before_their_first_tab :: proc(t: ^testing.T) {
	tabs := _three_tabs()
	groups := [2]comp.Group_Label_Props{
		{id = 10, first_tab = 0, name = "alpha", color = {1, 0, 0, 1}, status = .Failed},
		{id = 11, first_tab = 2, name = "beta", color = {0, 1, 0, 1}, status = .Waiting},
	}
	props := _label_props(tabs[:], groups[:])
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.tab_bar_resolve(&scene, props)

	testing.expect_value(t, res.label_count, 2)
	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "scene with labels passes verification")

	first := res.labels[0]
	testing.expect_value(t, first.id, u32(10))
	testing.expect(t, ui.box_rect(first.box)[0] + ui.box_rect(first.box)[2] <= ui.box_rect(res.items[0].card_box)[0], "label 10 ends before tab 0")

	second := res.labels[1]
	testing.expect_value(t, second.id, u32(11))
	testing.expect(t, ui.box_rect(second.box)[0] >= ui.box_rect(res.items[1].card_box)[0] + ui.box_rect(res.items[1].card_box)[2], "label 11 starts after tab 1")
	testing.expect(t, ui.box_rect(second.box)[0] + ui.box_rect(second.box)[2] <= ui.box_rect(res.items[2].card_box)[0], "label 11 ends before tab 2")
}

@test
test_group_leads_add_up_label_widths :: proc(t: ^testing.T) {
	// [A: tabs 0-1], ungrouped tab 2, [B: tabs 3-5]
	groups := [2]comp.Group_Label_Props{
		{id = 1, first_tab = 0, last_tab = 1, name = "alpha", status = .Idle},
		{id = 2, first_tab = 3, last_tab = 5, name = "beta", status = .Running},
	}
	measure := comp.Text_Measure{width = _label_measure_proc}
	wA := comp.group_label_width(groups[0], 1.0, measure)
	wB := comp.group_label_width(groups[1], 1.0, measure)
	in_extra := comp.GROUP_TRAY_ITEM_GAP - comp.TAB_BAR_ITEM_GAP
	strip_extra := comp.GROUP_STRIP_GAP - comp.TAB_BAR_ITEM_GAP
	tray_pad := comp.GROUP_TRAY_PAD_X

	leads: [comp.MAX_RESOLVED_TABS]f32
	comp.group_leads(groups[:], 6, 1.0, measure, &leads)
	testing.expect_value(t, leads[0], wA)
	testing.expect_value(t, leads[1], wA + in_extra)
	testing.expect_value(t, leads[2], wA + in_extra + tray_pad + strip_extra)
	testing.expect_value(t, leads[3], wA + in_extra + tray_pad + strip_extra + strip_extra + wB)
	testing.expect_value(t, leads[4], leads[3] + in_extra)
	testing.expect_value(t, leads[5], leads[4] + in_extra)

	// Badge shows name only (status glyph does not widen the badge).
	testing.expect_value(t, wB, comp.group_label_width(comp.Group_Label_Props{name = "beta", status = .Idle}, 1.0, measure))
	testing.expect_value(t, comp.group_trailing_pad(groups[:], 6, 1.0), tray_pad)
	testing.expect_value(t, comp.group_trailing_pad(groups[:1], 3, 1.0), f32(0))
}

@test
test_group_label_hit_carries_group_id :: proc(t: ^testing.T) {
	tabs := _three_tabs()
	groups := [1]comp.Group_Label_Props{{id = 42, first_tab = 1, name = "proj", status = .Idle}}
	props := _label_props(tabs[:], groups[:])
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.tab_bar_resolve(&scene, props)
	testing.expect_value(t, res.label_count, 1)

	lr := ui.box_rect(res.labels[0].box)
	hit, ok := ui.ui_scene_hit_test(&scene, lr[0] + lr[2] * 0.5, lr[1] + lr[3] * 0.5)
	testing.expect(t, ok, "label area is hittable")
	testing.expect_value(t, hit.kind, ui.Ui_Target_Kind.Group_Label)
	testing.expect_value(t, hit.id, u32(42))
}

@test
test_label_scrolled_out_is_not_placed :: proc(t: ^testing.T) {
	tabs := _three_tabs()
	groups := [1]comp.Group_Label_Props{{id = 1, first_tab = 2, name = "far", status = .Idle}}
	props := _label_props(tabs[:], groups[:])
	props.scroll_offset = 400
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.tab_bar_resolve(&scene, props)
	testing.expect_value(t, res.label_count, 0)
	testing.expect(t, ui.ui_verify_scene(&scene).ok, "scene without the label still verifies")
}

@test
test_verifier_rejects_label_on_a_tab :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	tab_box := ui.box_from_rect({100, 4, 164, 28})
	ui.ui_scene_push_visual(&scene, ui.Ui_Visual_Instance{kind = .Tab_Item, index = 0, id = 1, box = tab_box})
	ui.ui_scene_push_visual(&scene, ui.Ui_Visual_Instance{kind = .Group_Label, index = 0, id = 2, box = ui.box_from_rect({120, 4, 80, 28})})

	rep := ui.ui_verify_scene(&scene)
	testing.expect_value(t, rep.overlap_errors, 1)
	testing.expect(t, !rep.ok, "a label drawn over a tab must fail verification")
}

@test
test_label_emit_draws_without_error :: proc(t: ^testing.T) {
	tabs := _three_tabs()
	groups := [1]comp.Group_Label_Props{{id = 1, first_tab = 0, last_tab = 1, name = "proj", color = {0.5, 0.5, 1, 1}, status = .Waiting, active = true}}
	props := _label_props(tabs[:], groups[:])
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.tab_bar_resolve(&scene, props)
	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)
	comp.tab_bar_emit(&draw_list, &res, props)
	testing.expect(t, len(draw_list.commands) > 0, "emit writes commands")
}

@test
test_group_tray_spacing_containment_active_bg_and_uppercase :: proc(t: ^testing.T) {
	tabs := [6]comp.Tab_Item_Props{
		{id = 1, title = "a0", active = true},
		{id = 2, title = "a1"},
		{id = 3, title = "u2"},
		{id = 4, title = "b3"},
		{id = 5, title = "b4"},
		{id = 6, title = "b5"},
	}
	col_a := [4]f32{0.537, 0.706, 0.980, 1.0}
	col_b := [4]f32{0.651, 0.890, 0.631, 1.0}
	groups := [2]comp.Group_Label_Props{
		{id = 10, first_tab = 0, last_tab = 1, name = "alpha", color = col_a, active = true},
		{id = 20, first_tab = 3, last_tab = 5, name = "beta", color = col_b},
	}
	props := _label_props(tabs[:], groups[:])
	props.screen_w = 1600
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1600, 800)
	res := comp.tab_bar_resolve(&scene, props)

	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "grouped tray scene must pass verification: %s", string(rep.first_error[:rep.first_error_len]))
	testing.expect_value(t, res.tray_count, 2)
	testing.expect_value(t, res.label_count, 2)

	// In-group gap == 10*s; gap between tray A end and ungrouped tab 2 == 16*s; gap between tab 2 and tray B start == 16*s.
	r0 := ui.box_rect(res.items[0].card_box)
	r1 := ui.box_rect(res.items[1].card_box)
	r2 := ui.box_rect(res.items[2].card_box)
	tray_a := ui.box_rect(res.trays[0].box)
	tray_b := ui.box_rect(res.trays[1].box)
	testing.expect_value(t, r1[0] - (r0[0] + res.tab_w), comp.GROUP_TRAY_ITEM_GAP)
	testing.expect_value(t, r2[0] - (tray_a[0] + tray_a[2]), comp.GROUP_STRIP_GAP)
	testing.expect_value(t, tray_b[0] - (r2[0] + res.tab_w), comp.GROUP_STRIP_GAP)

	// Tray box contains its badge and all of its tabs.
	testing.expect(t, ui.box_contains(res.trays[0].box, res.labels[0].box), "tray A contains badge A")
	testing.expect(t, ui.box_contains(res.trays[0].box, res.items[0].card_box), "tray A contains tab 0")
	testing.expect(t, ui.box_contains(res.trays[0].box, res.items[1].card_box), "tray A contains tab 1")
	testing.expect(t, ui.box_contains(res.trays[1].box, res.labels[1].box), "tray B contains badge B")
	testing.expect(t, ui.box_contains(res.trays[1].box, res.items[3].card_box), "tray B contains tab 3")
	testing.expect(t, ui.box_contains(res.trays[1].box, res.items[5].card_box), "tray B contains tab 5")

	// Active grouped tab gets group color at alpha 0.24; inactive grouped tab stays transparent.
	expected_active_bg := [4]f32{col_a[0], col_a[1], col_a[2], comp.GROUP_ACTIVE_TAB_BG_ALPHA}
	testing.expect_value(t, res.items[0].bg_color, expected_active_bg)
	testing.expect_value(t, res.items[1].bg_color, ui.COLOR_TAB_INACTIVE_BG)

	// Badge text is uppercased in resolve and emitted as bold text without allocation.
	testing.expect_value(t, comp.group_label_text(&res.labels[0]), "ALPHA")
	testing.expect_value(t, comp.group_label_text(&res.labels[1]), "BETA")

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)
	comp.tab_bar_emit(&draw_list, &res, props)

	found_tray, found_badge_text, found_tray_edge := false, false, false
	tray_idx, badge_text_idx := -1, -1
	for cmd, idx in draw_list.commands {
		if cmd.kind == .Rounded_Rect && cmd.rect == tray_a && cmd.color[3] == comp.GROUP_TRAY_BG_ALPHA {
			found_tray = true
			tray_idx = idx
		}
		if cmd.kind == .Border && cmd.rect == tray_a && cmd.border_color[3] == comp.GROUP_TRAY_BORDER_ALPHA {
			found_tray_edge = true
		}
		if cmd.kind == .Text_Run && cmd.text == "ALPHA" {
			found_badge_text = true
			badge_text_idx = idx
			testing.expect_value(t, cmd.color, comp.group_badge_text_color(col_a))
			testing.expect_value(t, cmd.border_width, f32(1.0)) // bold
		}
	}
	testing.expect(t, found_tray, "tray A rounded rect must be emitted")
	testing.expect(t, found_tray_edge, "the tray has a 1px edge in the group color")
	testing.expect(t, found_badge_text, "uppercased badge text ALPHA must be emitted")
	testing.expect(t, tray_idx < badge_text_idx, "tray must be emitted before badge")
}

@test
test_group_tray_scale_doubles_every_spacing :: proc(t: ^testing.T) {
	tabs := [4]comp.Tab_Item_Props{
		{id = 1, title = "a0", active = true},
		{id = 2, title = "a1"},
		{id = 3, title = "u2"},
		{id = 4, title = "b3"},
	}
	groups := [2]comp.Group_Label_Props{
		{id = 10, first_tab = 0, last_tab = 1, name = "work", color = {0.5, 0.7, 1, 1}, active = true},
		{id = 20, first_tab = 3, last_tab = 3, name = "play", color = {0.6, 0.9, 0.6, 1}},
	}
	p1 := _label_props(tabs[:], groups[:])
	p1.screen_w = 1600
	p2 := p1
	p2.scale = 2.0
	p2.screen_w = 3200
	p2.bar_h = 76

	s1, s2: ui.Ui_Scene
	ui.ui_scene_reset(&s1, 1600, 800)
	ui.ui_scene_reset(&s2, 3200, 1600)
	r1 := comp.tab_bar_resolve(&s1, p1)
	r2 := comp.tab_bar_resolve(&s2, p2)

	testing.expect(t, ui.ui_verify_scene(&s1).ok, "scale 1 scene verifies")
	testing.expect(t, ui.ui_verify_scene(&s2).ok, "scale 2 scene verifies")

	for i in 0..<4 {
		testing.expect_value(t, r2.leads[i], r1.leads[i] * 2.0)
	}
	testing.expect_value(t, ui.box_rect(r2.trays[0].box)[2], ui.box_rect(r1.trays[0].box)[2] * 2.0)
	testing.expect_value(t, ui.box_rect(r2.trays[0].box)[3], ui.box_rect(r1.trays[0].box)[3] * 2.0)
	testing.expect_value(t, ui.box_rect(r2.labels[0].box)[2], ui.box_rect(r1.labels[0].box)[2] * 2.0)
	testing.expect_value(t, ui.box_rect(r2.labels[0].box)[3], ui.box_rect(r1.labels[0].box)[3] * 2.0)
	testing.expect_value(t, comp.group_trailing_pad(groups[:], 4, 2.0), comp.group_trailing_pad(groups[:], 4, 1.0) * 2.0)
}

@test
test_group_tray_partial_scroll_clips_tray_and_hides_badge :: proc(t: ^testing.T) {
	tabs := _three_tabs()
	groups := [1]comp.Group_Label_Props{
		{id = 1, first_tab = 0, last_tab = 1, name = "proj", color = {0.5, 0.5, 1, 1}},
	}
	props := _label_props(tabs[:], groups[:])
	props.scroll_offset = 24 // scrolls badge partly past strip_x while tabs stay visible
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.tab_bar_resolve(&scene, props)

	testing.expect_value(t, res.label_count, 0)
	testing.expect_value(t, res.tray_count, 1)
	strip_x := ui.box_rect(res.strip_box)[0]
	testing.expect_value(t, ui.box_rect(res.trays[0].box)[0], strip_x)
	testing.expect(t, ui.ui_verify_scene(&scene).ok, "partially scrolled tray still verifies")
}
