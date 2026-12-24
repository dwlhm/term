package ui_tests

import "core:testing"
import ui "../"

@(test)
test_rectcut_cuts_and_contains :: proc(t: ^testing.T) {
	root := ui.box_root(1000, 600)
	rem := root

	top := ui.box_cut_top(&rem, 40, 8)
	testing.expect_value(t, ui.box_rect(top), [4]f32{0, 0, 1000, 40})
	testing.expect_value(t, ui.box_rect(rem), [4]f32{0, 48, 1000, 552})

	left := ui.box_cut_left(&rem, 200, 10)
	testing.expect_value(t, ui.box_rect(left), [4]f32{0, 48, 200, 552})
	testing.expect_value(t, ui.box_rect(rem), [4]f32{210, 48, 790, 552})

	right := ui.box_cut_right(&rem, 100, 10)
	testing.expect_value(t, ui.box_rect(right), [4]f32{900, 48, 100, 552})
	testing.expect_value(t, ui.box_rect(rem), [4]f32{210, 48, 680, 552})

	bottom := ui.box_cut_bottom(&rem, 50, 2)
	testing.expect_value(t, ui.box_rect(bottom), [4]f32{210, 550, 680, 50})
	testing.expect_value(t, ui.box_rect(rem), [4]f32{210, 48, 680, 500})

	inset := ui.box_inset(rem, 10, 20)
	testing.expect_value(t, ui.box_rect(inset), [4]f32{220, 68, 660, 460})
	testing.expect(t, ui.box_contains(root, inset), "inset must be inside root")
	testing.expect(t, !ui.box_overlaps(top, rem), "top and rem must not overlap")
	testing.expect(t, !ui.box_overlaps(left, right), "left and right must not overlap")

	centered := ui.box_center(ui.box_from_rect({100, 100, 200, 100}), 80, 40)
	testing.expect_value(t, ui.box_rect(centered), [4]f32{160, 130, 80, 40})

	cy := ui.box_center_y(ui.box_from_rect({10, 20, 100, 40}), 16)
	testing.expect_value(t, ui.box_rect(cy), [4]f32{10, 32, 100, 16})
}

@(test)
test_scene_hit_test_and_modal_backdrop :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 800, 600)

	pill_box := ui.box_from_rect({10, 4, 120, 32})
	badge_box := ui.box_from_rect({104, 10, 16, 16})
	backdrop_box := ui.box_root(800, 600)
	modal_btn := ui.box_from_rect({300, 300, 120, 36})

	testing.expect(t, ui.ui_scene_push_hit(&scene, {kind = .Identity_Title, box = pill_box, cursor = .Pointer}))
	testing.expect(t, ui.ui_scene_push_hit(&scene, {kind = .Identity_Group, box = badge_box, cursor = .Pointer}))

	// Without backdrop, the badge wins over the pill in reverse Z-order.
	hit, ok := ui.ui_scene_hit_test(&scene, 110, 16)
	testing.expect(t, ok)
	testing.expect_value(t, hit.kind, ui.Ui_Target_Kind.Identity_Group)

	// Push Modal_Backdrop + Modal_Button on top.
	testing.expect(t, ui.ui_scene_push_hit(&scene, {kind = .Modal_Backdrop, box = backdrop_box, cursor = .Default, is_backdrop = true}))
	testing.expect(t, ui.ui_scene_push_hit(&scene, {kind = .Modal_Button, index = 1, box = modal_btn, cursor = .Pointer}))

	// Clicking over the underlying badge now hits Modal_Backdrop.
	hit2, ok2 := ui.ui_scene_hit_test(&scene, 110, 16)
	testing.expect(t, ok2)
	testing.expect_value(t, hit2.kind, ui.Ui_Target_Kind.Modal_Backdrop)
	testing.expect(t, hit2.is_backdrop)

	// Clicking inside Modal_Button hits Modal_Button.
	hit3, ok3 := ui.ui_scene_hit_test(&scene, 350, 315)
	testing.expect(t, ok3)
	testing.expect_value(t, hit3.kind, ui.Ui_Target_Kind.Modal_Button)
}

@(test)
test_verify_scene_positive_and_negative :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 800, 600)

	parent := ui.box_from_rect({0, 0, 400, 40})
	child := ui.box_from_rect({8, 4, 120, 32})
	testing.expect(t, ui.ui_scene_push_visual(&scene, {kind = .Identity_Title, box = parent}))
	testing.expect(t, ui.ui_scene_push_visual(&scene, {kind = .Identity_Group, box = child, parent_box = parent, has_parent = true}))
	testing.expect(t, ui.ui_scene_push_hit(&scene, {kind = .Identity_Group, box = child}))

	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "valid scene must pass verification")

	// Negative 1: child outside parent
	ui.ui_scene_reset(&scene, 800, 600)
	bad_child := ui.box_from_rect({350, 4, 120, 32})
	ui.ui_scene_push_visual(&scene, {kind = .Identity_Group, box = bad_child, parent_box = parent, has_parent = true})
	rep_cont := ui.ui_verify_scene(&scene)
	testing.expect(t, !rep_cont.ok, "child outside parent must fail")
	testing.expect_value(t, rep_cont.containment_errors, 1)
	testing.expect(t, rep_cont.first_error_len > 0)

	// Negative 2: a single-instance kind pushed twice
	ui.ui_scene_reset(&scene, 800, 600)
	ui.ui_scene_push_visual(&scene, {kind = .Identity_Group, box = child, parent_box = parent, has_parent = true})
	ui.ui_scene_push_visual(&scene, {kind = .Identity_Group, box = child, parent_box = parent, has_parent = true})
	rep_dup := ui.ui_verify_scene(&scene)
	testing.expect(t, !rep_dup.ok, "duplicate Identity_Group must fail")
	testing.expect_value(t, rep_dup.duplicate_errors, 1)

	// A kind outside SINGLE_INSTANCE_KINDS may repeat.
	ui.ui_scene_reset(&scene, 800, 600)
	ui.ui_scene_push_visual(&scene, {kind = .Modal_Row, index = 0, box = child})
	ui.ui_scene_push_visual(&scene, {kind = .Modal_Row, index = 1, box = child})
	testing.expect(t, ui.ui_verify_scene(&scene).ok, "repeated Modal_Row must pass")

	// Negative 3: hit box outside screen bounds
	ui.ui_scene_reset(&scene, 800, 600)
	ui.ui_scene_push_hit(&scene, {kind = .Modal_Button, box = ui.box_from_rect({750, 10, 100, 30})})
	rep_bounds := ui.ui_verify_scene(&scene)
	testing.expect(t, !rep_bounds.ok, "hit box outside screen bounds must fail")
	testing.expect_value(t, rep_bounds.bounds_errors, 1)
}
