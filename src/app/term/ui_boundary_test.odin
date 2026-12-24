package term

import "core:os"
import "core:strings"
import "core:testing"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import chrome_splits "../../../packages/ui/splits"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"
import sess_feat "../../features/session"

@(test)
test_no_direct_draw_list_imports_in_app_widgets :: proc(t: ^testing.T) {
	dir := "src/app/term"
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, "failed to read src/app/term directory")
	}

	for entry in entries {
		if entry.type != .Regular do continue
		if !strings.has_suffix(entry.name, ".odin") do continue
		if strings.has_prefix(entry.name, "chrome_view") ||
		   strings.has_prefix(entry.name, "drop_effect") ||
		   strings.has_suffix(entry.name, "_test.odin") {
			continue
		}

		data, read_err := os.read_entire_file(entry.fullpath, context.temp_allocator)
		if read_err != nil do continue
		src := string(data)
		testing.expectf(
			t,
			!strings.contains(src, "draw_list\""),
			"%s must not import draw_list directly (only chrome_view.odin and drop_effect*.odin may)",
			entry.name,
		)
	}
}

@(test)
test_chrome_view_scene_verified_across_all_ui_states :: proc(t: ^testing.T) {
	cv := new(Chrome_View)
	defer {
		chrome_view_destroy(cv)
		free(cv)
	}
	cv.rend.width = 1280
	cv.rend.height = 800

	layout: Layout_State
	layout_init(&layout, 1.0, 8, 8, 1.0)
	layout.screen_w = 1280
	layout.screen_h = 800
	layout.tab_bar_anim_t = 1.0

	tabs: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tabs, layout_compute_tab_bar_rect(&layout))
	defer tabs_feat.tabs_manager_destroy(&tabs)
	tabs_feat.tabs_manager_create_tab(&tabs, "zsh", 1)
	tabs_feat.tabs_manager_create_tab(&tabs, "vim", 2)

	sess := new(sess_feat.Terminal_Session)
	defer free(sess)
	sess_feat.session_set_controller(sess, "agent:build", false)

	mux: mux_feat.Multiplexer
	defer delete(mux.panes)
	append(&mux.panes, mux_feat.Pane_Entry{
		id      = 1,
		session = sess,
		rect    = {8, 48, 1264, 744},
		is_focused = true,
	})

	// 1. Idle + Automation Banner
	_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, nil, nil, nil, 0.0)
	rep := ui.ui_verify_scene(&cv.scene)
	testing.expectf(t, rep.ok, "Idle scene verify failed: %s", string(rep.first_error[:rep.first_error_len]))

	// 2. Identity pill: grouped tab, each hover part, fullscreen mid slide-in
	gid, gok := tabs_feat.tabs_manager_create_group(&tabs, "web", .Named)
	testing.expect(t, gok, "group create")
	_ = tabs_feat.tabs_manager_assign_tab_group(&tabs, tabs.entries[0].id, gid, true)
	for part in comp.Identity_Pill_Part {
		layout.top_bar_hover = part
		_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, nil, nil, nil, 0.0)
		rep = ui.ui_verify_scene(&cv.scene)
		testing.expectf(t, rep.ok, "Identity pill hover %v verify failed: %s", part, string(rep.first_error[:rep.first_error_len]))
		testing.expect(t, cv.resolved_pill.has_badge, "a grouped active tab shows its badge")
	}
	layout.top_bar_hover = .None
	layout.is_fullscreen = true
	layout.tab_bar_anim_t = 0.6
	_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, nil, nil, nil, 0.0)
	rep = ui.ui_verify_scene(&cv.scene)
	testing.expectf(t, rep.ok, "Fullscreen pill verify failed: %s", string(rep.first_error[:rep.first_error_len]))
	layout.is_fullscreen = false
	layout.tab_bar_anim_t = 1.0

	// 3. Search Bar
	search: Search_State
	search.active = true
	text_input_init(&search.input)
	text_input_insert(&search.input, "needle")
	_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, nil, &search, nil, 0.0)
	rep = ui.ui_verify_scene(&cv.scene)
	testing.expectf(t, rep.ok, "Search bar verify failed: %s", string(rep.first_error[:rep.first_error_len]))

	// 4. Command Center
	cc: Command_Center_State
	command_center_init(&cc)
	cc_src := Command_Center_Sources{tabs = &tabs}
	command_center_open(&cc, .Commands, cc_src)
	_ = command_center_update(&cc, 1.0)
	_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, &cc, nil, nil, 0.0)
	rep = ui.ui_verify_scene(&cv.scene)
	testing.expectf(t, rep.ok, "Command Center verify failed: %s", string(rep.first_error[:rep.first_error_len]))

	// 5. Quit Dialog
	quit: App_Quit_State
	quit_dialog_open(&quit.dialog)
	_ = quit_dialog_update(&quit.dialog, 1.0)
	quit.candidates[0] = {id = 1, keep = true}
	quit.count = 1
	_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, nil, nil, nil, 0.0, nil, nil, 0, 0, nil, nil, &quit)
	rep = ui.ui_verify_scene(&cv.scene)
	testing.expectf(t, rep.ok, "Quit Dialog verify failed: %s", string(rep.first_error[:rep.first_error_len]))

	// 6. Takeover Dialog
	takeover: Takeover_Dialog_State
	modal_anim_open(&takeover.anim)
	_ = modal_anim_update(&takeover.anim, 1.0)
	takeover.owner_len = copy(takeover.owner_buf[:], "agent:build")
	_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, nil, nil, nil, 0.0, nil, nil, 0, 0, nil, nil, nil, &takeover)
	rep = ui.ui_verify_scene(&cv.scene)
	testing.expectf(t, rep.ok, "Takeover Dialog verify failed: %s", string(rep.first_error[:rep.first_error_len]))

	// Verify Modal_Backdrop blocks underlying tab hits
	hit, ok := ui.ui_scene_hit_test(&cv.scene, 100, 18)
	testing.expect(t, ok && hit.kind == .Modal_Backdrop, "Modal_Backdrop must block tab hits when Takeover Dialog is open")

	// 7. Split Divider in Ui_Scene
	left_leaf := new(chrome_splits.Split_Node)
	right_leaf := new(chrome_splits.Split_Node)
	split_root := new(chrome_splits.Split_Node)
	defer { free(left_leaf); free(right_leaf); free(split_root) }
	left_leaf^ = {kind = .Leaf, pane_id = 1, rect = {8, 48, 628, 744}}
	right_leaf^ = {kind = .Leaf, pane_id = 2, rect = {644, 48, 628, 744}}
	split_root^ = {kind = .Horizontal, ratio = 0.5, rect = {8, 48, 1264, 744}, left = left_leaf, right = right_leaf}
	_, active_tab := tabs_feat.tabs_manager_get_active(&tabs)
	prev_tree := active_tab.split_tree
	active_tab.split_tree = split_root
	defer { active_tab.split_tree = prev_tree }
	_ = chrome_view_build_draw_list(cv, &layout, &tabs, &mux, nil, nil, nil, 0.0)
	rep = ui.ui_verify_scene(&cv.scene)
	testing.expectf(t, rep.ok, "Split divider scene verify failed: %s", string(rep.first_error[:rep.first_error_len]))
	div_hit, div_ok := ui.ui_scene_hit_test(&cv.scene, 640, 400)
	testing.expect(t, div_ok && div_hit.kind == .Split_Divider && div_hit.cursor == .Col_Resize, "Split_Divider must resolve into Ui_Scene")
}
