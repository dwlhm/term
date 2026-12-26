package feature_tabs_tests

import "core:testing"
import feature ".."
import chrome_splits "../../../../packages/ui/splits"

@test
test_tabs_lifecycle :: proc(t: ^testing.T) {
	tm: feature.Tabs_Manager
	feature.tabs_manager_init(&tm)
	defer feature.tabs_manager_destroy(&tm)

	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 0)

	id1, idx1 := feature.tabs_manager_create_tab(&tm, "Shell 1", 101)
	testing.expect_value(t, id1, u32(1))
	testing.expect_value(t, idx1, 0)
	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 1)

	id2, idx2 := feature.tabs_manager_create_tab(&tm, "Shell 2", 102)
	testing.expect_value(t, id2, u32(2))
	testing.expect_value(t, idx2, 1)
	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 2)

	// Check active tab
	act_idx, act_entry := feature.tabs_manager_get_active(&tm)
	testing.expect_value(t, act_idx, 0)
	testing.expect(t, act_entry != nil, "Active entry should not be nil")
	testing.expect_value(t, act_entry.active_pane_id, u32(101))

	// Switch active tab
	ok := feature.tabs_manager_select_tab(&tm, 1)
	testing.expect(t, ok, "Select tab failed")
	act_idx2, act_entry2 := feature.tabs_manager_get_active(&tm)
	testing.expect_value(t, act_idx2, 1)
	testing.expect_value(t, act_entry2.active_pane_id, u32(102))

	// Title update
	feature.tabs_manager_set_title(&tm, 1, "vim project.odin")
	testing.expect_value(t, string(act_entry2.title_buf[:act_entry2.title_len]), "vim project.odin")

	// Layout and draw list emission
	content_rect: [4]f32 = {0.0, 36.0, 800.0, 564.0}
	feature.tabs_manager_update_layout(&tm, content_rect)
	testing.expect_value(t, act_entry2.split_tree.rect, content_rect)

	// Close preceding tab 0: active index shifts from 1 to 0
	closed := feature.tabs_manager_close_tab(&tm, 0)
	testing.expect(t, closed, "Close tab 0 failed")
	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 1)
	testing.expect_value(t, tm.active_idx, 0)

	// Close final tab: active index resets to -1
	testing.expect(t, feature.tabs_manager_close_tab(&tm, 0))
	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 0)
	testing.expect_value(t, tm.active_idx, -1)
}

@test
test_tabs_use_order_is_most_recent_first :: proc(t: ^testing.T) {
	tm: feature.Tabs_Manager
	feature.tabs_manager_init(&tm)
	defer feature.tabs_manager_destroy(&tm)
	for i in 0 ..< 4 do feature.tabs_manager_create_tab(&tm, "t", u32(i + 1))

	order :: feature.tabs_manager_use_order
	testing.expect_value(t, order(&tm, 0), max(u64))
	testing.expect_value(t, order(&tm, 3), u64(0)) // never shown
	testing.expect_value(t, order(&tm, -1), u64(0))
	testing.expect_value(t, order(&tm, 4), u64(0))
	testing.expect_value(t, order(nil, 0), u64(0))

	testing.expect(t, feature.tabs_manager_select_tab(&tm, 2))
	testing.expect(t, feature.tabs_manager_select_tab(&tm, 1))
	testing.expect(t, order(&tm, 1) > order(&tm, 2) && order(&tm, 2) > order(&tm, 0) && order(&tm, 0) > order(&tm, 3))

	// Closing the active tab makes its neighbour active; it counts as used from then on.
	testing.expect(t, feature.tabs_manager_close_tab(&tm, 1))
	testing.expect_value(t, tm.active_idx, 1)
	testing.expect(t, feature.tabs_manager_select_tab(&tm, 2))
	testing.expect(t, order(&tm, 1) > order(&tm, 0))
}

@test
test_tabs_many_tabs_and_title_update :: proc(t: ^testing.T) {
	tm: feature.Tabs_Manager
	feature.tabs_manager_init(&tm)
	defer feature.tabs_manager_destroy(&tm)

	// Create 20 tabs
	for i in 0..<20 {
		feature.tabs_manager_create_tab(&tm, "Shell", u32(100 + i))
	}
	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 20)

	// Set dynamic masked titles
	feature.tabs_manager_set_title(&tm, 5, "~/project/term")
	feature.tabs_manager_set_title(&tm, 19, "nvim config.odin")

	_, entry5 := feature.tabs_manager_get_active(&tm)
	_ = entry5
	testing.expect_value(t, string(tm.entries[5].title_buf[:tm.entries[5].title_len]), "~/project/term")
	testing.expect_value(t, string(tm.entries[19].title_buf[:tm.entries[19].title_len]), "nvim config.odin")
}

@test
test_tabs_move_reordering :: proc(t: ^testing.T) {
	tm: feature.Tabs_Manager
	feature.tabs_manager_init(&tm)
	defer feature.tabs_manager_destroy(&tm)

	feature.tabs_manager_create_tab(&tm, "Tab 0", 100)
	feature.tabs_manager_create_tab(&tm, "Tab 1", 101)
	feature.tabs_manager_create_tab(&tm, "Tab 2", 102)

	// Initially active is 0
	act_idx, _ := feature.tabs_manager_get_active(&tm)
	testing.expect_value(t, act_idx, 0)

	// Move Tab 0 to position 2
	ok := feature.tabs_manager_move_tab(&tm, 0, 2)
	testing.expect(t, ok, "Move tab 0 to 2 failed")
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "Tab 1")
	testing.expect_value(t, string(tm.entries[1].title_buf[:tm.entries[1].title_len]), "Tab 2")
	testing.expect_value(t, string(tm.entries[2].title_buf[:tm.entries[2].title_len]), "Tab 0")

	// Active tab should have followed Tab 0 to index 2
	act_idx, _ = feature.tabs_manager_get_active(&tm)
	testing.expect_value(t, act_idx, 2)

	// Move Tab 1 (now at idx 0) to position 1
	ok = feature.tabs_manager_move_tab(&tm, 0, 1)
	testing.expect(t, ok, "Move tab 0 to 1 failed")
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "Tab 2")
	testing.expect_value(t, string(tm.entries[1].title_buf[:tm.entries[1].title_len]), "Tab 1")
	testing.expect_value(t, string(tm.entries[2].title_buf[:tm.entries[2].title_len]), "Tab 0")

	// Active tab (Tab 0) remains at idx 2
	act_idx, _ = feature.tabs_manager_get_active(&tm)
	testing.expect_value(t, act_idx, 2)
}

@test
test_tabs_custom_title_locking :: proc(t: ^testing.T) {
	tm: feature.Tabs_Manager
	feature.tabs_manager_init(&tm)
	defer feature.tabs_manager_destroy(&tm)

	feature.tabs_manager_create_tab(&tm, "Default", 100)

	// Initial non-custom title update
	ok := feature.tabs_manager_set_title(&tm, 0, "Shell Auto")
	testing.expect(t, ok, "Set default title should succeed")
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "Shell Auto")
	testing.expect_value(t, tm.entries[0].custom_title, false)

	// Set custom title locks updates
	ok = feature.tabs_manager_set_custom_title(&tm, 0, "My Custom Tab")
	testing.expect(t, ok, "Set custom title should succeed")
	testing.expect_value(t, tm.entries[0].custom_title, true)
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "My Custom Tab")

	// Non-forced update fails to overwrite
	ok = feature.tabs_manager_set_title(&tm, 0, "Overwritten Title")
	testing.expect(t, !ok, "Set title without force should fail when locked")
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "My Custom Tab")

	// Forced update succeeds
	ok = feature.tabs_manager_set_title(&tm, 0, "Forced Title", force = true)
	testing.expect(t, ok, "Set title with force should succeed")
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "Forced Title")

	// Reset custom title by passing empty string
	ok = feature.tabs_manager_set_custom_title(&tm, 0, "")
	testing.expect(t, ok, "Reset custom title should succeed")
	testing.expect_value(t, tm.entries[0].custom_title, false)

	// Non-forced update now succeeds again
	ok = feature.tabs_manager_set_title(&tm, 0, "New Auto Title")
	testing.expect(t, ok, "Set title should succeed after unlock")
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "New Auto Title")

	// Out of bounds check
	testing.expect(t, !feature.tabs_manager_set_custom_title(&tm, 99, "Invalid"))
}

@test
test_tabs_display_title_numbers_shared_titles :: proc(t: ^testing.T) {
	tm: feature.Tabs_Manager
	feature.tabs_manager_init(&tm)
	defer feature.tabs_manager_destroy(&tm)

	testing.expect_value(t, feature.tabs_manager_display_title(nil, 0), "Shell")
	testing.expect_value(t, feature.tabs_manager_display_title(&tm, 0), "Shell")

	for title, i in ([?]string{"zsh", "vim", "zsh", "", "Shell"}) {
		feature.tabs_manager_create_tab(&tm, title, u32(101 + i))
	}
	for want, i in ([?]string{"(1) zsh", "vim", "(2) zsh", "(1) Shell", "(2) Shell"}) {
		testing.expect_value(t, feature.tabs_manager_display_title(&tm, i), want)
	}
	testing.expect_value(t, feature.tab_entry_title(&tm.entries[2]), "zsh") // the stored title keeps no number

	// Tab order decides the number, and the last one left drops it.
	testing.expect(t, feature.tabs_manager_move_tab(&tm, 2, 0))
	testing.expect_value(t, feature.tabs_manager_display_title(&tm, 1), "(2) zsh")
	testing.expect(t, feature.tabs_manager_close_tab(&tm, 0))
	testing.expect_value(t, feature.tabs_manager_display_title(&tm, 0), "zsh")
}

@test
test_tabs_detach_tab_tree :: proc(t: ^testing.T) {
	tm: feature.Tabs_Manager
	feature.tabs_manager_init(&tm)
	defer feature.tabs_manager_destroy(&tm)

	feature.tabs_manager_create_tab(&tm, "Tab 0", 101)
	feature.tabs_manager_create_tab(&tm, "Tab 1", 102)
	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 2)

	// Detach Tab 0
	tree, active_pane_id, ok := feature.tabs_manager_detach_tab_tree(&tm, 0)
	testing.expect(t, ok, "Detach tab 0 should succeed")
	testing.expect(t, tree != nil, "Detached tree should not be nil")
	defer if tree != nil do chrome_splits.split_tree_destroy(tree, context.allocator)

	testing.expect_value(t, active_pane_id, u32(101))
	testing.expect_value(t, tree.pane_id, u32(101))
	testing.expect_value(t, feature.tabs_manager_tab_count(&tm), 1)

	// Remaining tab is Tab 1 at index 0
	testing.expect_value(t, string(tm.entries[0].title_buf[:tm.entries[0].title_len]), "Tab 1")
	testing.expect_value(t, tm.entries[0].active_pane_id, u32(102))

	// Detach invalid index
	bad_tree, bad_pane, bad_ok := feature.tabs_manager_detach_tab_tree(&tm, 5)
	testing.expect(t, !bad_ok, "Detach out-of-bounds tab should fail")
	testing.expect_value(t, bad_tree, nil)
	testing.expect_value(t, bad_pane, u32(0))
}
