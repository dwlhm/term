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
	groups := [2]comp.Group_Label_Props{
		{id = 1, first_tab = 0, name = "one", status = .Idle},
		{id = 2, first_tab = 2, name = "two", status = .Running},
	}
	measure := comp.Text_Measure{width = _label_measure_proc}
	w1 := comp.group_label_width(groups[0], 1.0, measure)
	w2 := comp.group_label_width(groups[1], 1.0, measure)
	leads: [comp.MAX_RESOLVED_TABS]f32
	comp.group_leads(groups[:], 3, 1.0, measure, &leads)
	testing.expect_value(t, leads[0], w1)
	testing.expect_value(t, leads[1], w1)
	testing.expect_value(t, leads[2], w1 + w2)
	testing.expect(t, w2 > comp.group_label_width(comp.Group_Label_Props{name = "two", status = .Idle}, 1.0, measure), "a status glyph adds room")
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
	groups := [1]comp.Group_Label_Props{{id = 1, first_tab = 0, name = "proj", color = {0.5, 0.5, 1, 1}, status = .Waiting, active = true}}
	props := _label_props(tabs[:], groups[:])
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.tab_bar_resolve(&scene, props)
	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)
	comp.tab_bar_emit(&draw_list, res, props)
	testing.expect(t, len(draw_list.commands) > 0, "emit writes commands")
}
