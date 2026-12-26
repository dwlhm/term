package term

import "core:testing"
import gui "../../../packages/gui"
import chrome_splits "../../../packages/ui/splits"
import tabs_feat "../../features/tabs"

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
	tabs: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tabs)
	defer tabs_feat.tabs_manager_destroy(&tabs)
	_, _ = tabs_feat.tabs_manager_create_tab(&tabs, "t", 1)
	_, tab := tabs_feat.tabs_manager_get_active(&tabs)
	chrome_splits.split_node_split(tab.split_tree, .Horizontal, 0.5, 2)
	chrome_splits.split_tree_layout(tab.split_tree, {0.0, 0.0, 800.0, 600.0})

	u: gui.Ui
	testing.expect_value(t, gui.init(&u, gui.DEFAULT_CONFIG), nil)
	defer gui.destroy(&u)

	anim: Divider_Anim_State
	divider_anim_reset(&anim)

	// Resting state: zero commands emitted
	gui.frame_begin(&u, 800, 600, 0)
	gui_pane_overlays_build(&u, nil, &tabs, nil, nil, &anim, nil, 1.0)
	gui.frame_end(&u)
	testing.expect_value(t, len(gui.commands(&u)), 0)
}

@test
test_divider_view_emit_tree_borderless_minimal_capsule :: proc(t: ^testing.T) {
	tabs: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tabs)
	defer tabs_feat.tabs_manager_destroy(&tabs)
	_, _ = tabs_feat.tabs_manager_create_tab(&tabs, "t", 1)
	_, tab := tabs_feat.tabs_manager_get_active(&tabs)
	root := tab.split_tree
	chrome_splits.split_node_split(root, .Horizontal, 0.5, 2)
	chrome_splits.split_tree_layout(root, {0.0, 0.0, 800.0, 600.0})

	u: gui.Ui
	testing.expect_value(t, gui.init(&u, gui.DEFAULT_CONFIG), nil)
	defer gui.destroy(&u)

	anim: Divider_Anim_State
	divider_anim_reset(&anim)
	anim.active_node = root
	anim.current_pos = 250.0
	anim.alpha = 1.0
	anim.stretch = 1.0

	mouse: Mouse_State
	mouse.hovered_split_node = root

	// 1. Hover/Proximity state: pure borderless minimal capsule
	gui.frame_begin(&u, 800, 600, 0)
	gui_pane_overlays_build(&u, nil, &tabs, nil, &mouse, &anim, nil, 1.0)
	gui.frame_end(&u)

	has_shadow := false
	has_capsule_bg := false
	for cmd in gui.commands(&u) {
		testing.expect(t, cmd.kind != .Border, "must never emit .Border (borderless at all costs)")
		if cmd.kind == .Shadow do has_shadow = true
		if cmd.kind == .Rect {
			has_capsule_bg = true
			center_y := cmd.rect.y + cmd.rect.h * 0.5
			testing.expect(t, abs(center_y - 250.0) < 0.5, "capsule center must follow anim pos")
		}
	}
	testing.expect(t, has_shadow, "must have soft ambient drop shadow")
	testing.expect(t, has_capsule_bg, "capsule must have solid background")

	// 2. Dragging state: still borderless
	mouse.hovered_split_node = nil
	mouse.drag_split_node = root
	gui.frame_begin(&u, 800, 600, 0)
	gui_pane_overlays_build(&u, nil, &tabs, nil, &mouse, &anim, nil, 1.0)
	gui.frame_end(&u)
	for cmd in gui.commands(&u) {
		testing.expect(t, cmd.kind != .Border, "must never emit .Border during drag")
	}
}
