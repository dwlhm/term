package term

import "core:math"
import "core:testing"
import comp "../../../packages/ui/components"
import chrome_dl "../../../packages/ui/draw_list"
import chrome_splits "../../../packages/ui/splits"

@test
test_divider_anim_spring_and_settle :: proc(t: ^testing.T) {
	root := chrome_splits.split_node_create_leaf(1)
	defer chrome_splits.split_tree_destroy(root)
	chrome_splits.split_node_split(root, .Horizontal, 0.5, 2)
	chrome_splits.split_tree_layout(root, {0.0, 0.0, 800.0, 600.0})

	anim: Divider_Anim_State
	divider_anim_reset(&anim)
	testing.expect(t, !divider_anim_is_active(&anim), "initial state must be idle")

	// 1. Activate proximity at cursor y = 200.0 (center is 300.0)
	divider_anim_on_mouse_move(&anim, root, {400.0, 200.0}, root, 1.0)
	testing.expect(t, anim.active_node == root, "must target root horizontal split")
	testing.expect_value(t, anim.target_pos, f32(200.0))
	testing.expect_value(t, anim.target_alpha, f32(1.0))
	testing.expect(t, divider_anim_is_active(&anim), "must be active when target_alpha > 0")

	// 2. Advance spring physics: current_pos moves toward target_pos (200.0)
	prev_pos := anim.current_pos
	for _ in 0..<10 {
		_ = divider_anim_update(&anim, 0.016)
	}
	testing.expect(t, anim.current_pos < prev_pos, "position must move toward 200.0 from 300.0")
	testing.expect(t, anim.alpha > 0.5, "alpha must fade in")

	// 3. Move cursor far away: handle must spring back to center (300.0) and fade out
	divider_anim_on_mouse_move(&anim, root, {100.0, 200.0}, nil, 1.0)
	testing.expect_value(t, anim.target_pos, f32(300.0))
	testing.expect_value(t, anim.target_alpha, f32(0.0))

	// 4. Advance time until spring settles at center and alpha reaches 0
	for _ in 0..<120 {
		_ = divider_anim_update(&anim, 0.016)
	}
	testing.expect_value(t, anim.alpha, f32(0.0))
	testing.expect(t, abs(anim.current_pos - 300.0) < 1.0, "must settle near center")
	testing.expect(t, !divider_anim_is_active(&anim), "must return to 0 Hz idle when settled")
}

@test
test_divider_anim_jelly_stretch :: proc(t: ^testing.T) {
	anim: Divider_Anim_State
	divider_anim_reset(&anim)
	root := chrome_splits.split_node_create_leaf(10)
	defer chrome_splits.split_tree_destroy(root)
	chrome_splits.split_node_split(root, .Vertical, 0.5, 20)
	chrome_splits.split_tree_layout(root, {0.0, 0.0, 800.0, 600.0})

	anim.active_node = root
	anim.current_pos = 100.0
	anim.target_pos = 700.0
	anim.target_alpha = 1.0

	// Rapid update causes high acceleration and velocity
	for _ in 0..<5 {
		_ = divider_anim_update(&anim, 0.016)
	}
	testing.expect(t, abs(anim.velocity) > 50.0, "velocity must be significant")
	testing.expect(t, anim.stretch > 1.02, "jelly stretch must exceed 1.0 during motion")
}

@test
test_divider_view_emit_tree_clean_resting :: proc(t: ^testing.T) {
	root := chrome_splits.split_node_create_leaf(1)
	defer chrome_splits.split_tree_destroy(root)
	chrome_splits.split_node_split(root, .Horizontal, 0.5, 2)
	chrome_splits.split_tree_layout(root, {0.0, 0.0, 800.0, 600.0})

	dl: chrome_dl.Ui_Draw_List
	chrome_dl.ui_draw_list_init(&dl)
	defer chrome_dl.ui_draw_list_destroy(&dl)

	anim: Divider_Anim_State
	divider_anim_reset(&anim)

	// Resting state: zero border commands and zero lines in gutter
	comp.divider_emit_tree(&dl, root, nil, nil, &anim, 1.0)
	testing.expect(t, len(dl.commands) == 0, "no border or handle emitted at resting state")
}

@test
test_divider_view_emit_tree_borderless_minimal_capsule :: proc(t: ^testing.T) {
	root := chrome_splits.split_node_create_leaf(1)
	defer chrome_splits.split_tree_destroy(root)
	chrome_splits.split_node_split(root, .Horizontal, 0.5, 2)
	chrome_splits.split_tree_layout(root, {0.0, 0.0, 800.0, 600.0})

	dl: chrome_dl.Ui_Draw_List
	chrome_dl.ui_draw_list_init(&dl)
	defer chrome_dl.ui_draw_list_destroy(&dl)

	anim: Divider_Anim_State
	divider_anim_reset(&anim)
	anim.active_node = root
	anim.current_pos = 250.0
	anim.alpha = 1.0
	anim.stretch = 1.0

	// 1. Hover/Proximity state: pure borderless minimal capsule with zero inner dots
	comp.divider_emit_tree(&dl, root, root, nil, &anim, 1.0)

	has_shadow := false
	has_capsule_bg := false
	for cmd in dl.commands {
		testing.expect(t, cmd.kind != .Border, "must never emit .Border (borderless at all costs)")
		testing.expect(t, cmd.kind != .Rect, "must never emit .Rect lines in gutter")

		if cmd.kind == .Shadow {
			has_shadow = true
		}
		if cmd.kind == .Rounded_Rect {
			has_capsule_bg = true
			center_y := cmd.rect[1] + cmd.rect[3] * 0.5
			testing.expect(t, abs(center_y - 250.0) < 0.5, "capsule center must follow anim pos")
		}
	}
	testing.expect(t, has_shadow, "must have soft ambient drop shadow")
	testing.expect(t, has_capsule_bg, "capsule must have solid background")
	testing.expect_value(t, len(dl.commands), 2) // exactly shadow + capsule

	// 2. Dragging state: still 100% borderless minimal capsule!
	chrome_dl.ui_draw_list_clear(&dl)
	comp.divider_emit_tree(&dl, root, nil, root, &anim, 1.0)

	for cmd in dl.commands {
		testing.expect(t, cmd.kind != .Border, "must never emit .Border during drag")
		testing.expect(t, cmd.kind != .Rect, "must never emit .Rect during drag")
	}
	testing.expect_value(t, len(dl.commands), 2)
}
