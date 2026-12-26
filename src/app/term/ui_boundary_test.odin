package term

import "core:os"
import "core:strings"
import "core:testing"
import chrome_splits "../../../packages/splits"
import tabs_feat "../../features/tabs"

// Guard: src/app/term must never re-introduce legacy packages/ui imports.
@test
test_no_legacy_ui_imports_in_term :: proc(t: ^testing.T) {
	dir := "src/app/term"
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	testing.expect(t, err == nil, "read src/app/term dir")
	if err != nil do return

	for entry in entries {
		if !strings.has_suffix(entry.name, ".odin") do continue
		if entry.name == "ui_boundary_test.odin" do continue
		data, rerr := os.read_entire_file_from_path(entry.fullpath, context.temp_allocator)
		testing.expect(t, rerr == nil, "read source file")
		if rerr != nil do continue

		content := string(data)
		testing.expectf(
			t,
			!strings.contains(content, "packages/ui"),
			"%s must not import deleted packages/ui",
			entry.name,
		)
	}
}

@test
test_pill_and_divider_geometry_invariants :: proc(t: ^testing.T) {
	layout: Layout_State
	layout_init(&layout, 1.0, 8, 8, 1.0)
	layout.screen_w = 1280
	layout.screen_h = 800

	tabs: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tabs)
	defer tabs_feat.tabs_manager_destroy(&tabs)
	_, _ = tabs_feat.tabs_manager_create_tab(&tabs, "Shell", 1)

	props, pok := identity_pill_view_props(&layout, &tabs, 1.0)
	testing.expect(t, pok && gui_pill_geometry(nil, props).visible, "single tab pill resolves")

	gid, _ := tabs_feat.tabs_manager_create_group(&tabs, "Project", .Named)
	tabs.entries[0].group_id = gid
	gprops, gpok := identity_pill_view_props(&layout, &tabs, 1.0)
	testing.expect(t, gpok && gui_pill_geometry(nil, gprops).has_badge, "grouped tab shows badge")

	left_leaf := new(chrome_splits.Split_Node)
	right_leaf := new(chrome_splits.Split_Node)
	split_root := new(chrome_splits.Split_Node)
	defer { free(left_leaf); free(right_leaf); free(split_root) }
	left_leaf^ = {kind = .Leaf, pane_id = 1, rect = {8, 48, 628, 744}}
	right_leaf^ = {kind = .Leaf, pane_id = 2, rect = {644, 48, 628, 744}}
	split_root^ = {kind = .Horizontal, ratio = 0.5, rect = {8, 48, 1264, 744}, left = left_leaf, right = right_leaf}

	div_hit, div_ok := divider_hit_at(split_root, 640, 400, 1.0)
	testing.expect(t, div_ok && div_hit == split_root, "divider_hit_at must hit split divider")
}
