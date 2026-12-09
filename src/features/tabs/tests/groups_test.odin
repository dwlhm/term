package feature_tabs_tests

import "core:testing"
import tabs ".."

@(private = "file")
_mock_exists_git :: proc(path: string) -> bool {
	return path == "/work/project/.git" || path == "/sym_target/.git"
}

@(private = "file")
_mock_exists_no_git :: proc(path: string) -> bool {
	return false
}

@(private = "file")
_mock_realpath_normal :: proc(path: string, out: []u8) -> (string, bool) {
	if path == "/missing" do return "", false
	if path == "/symlink" {
		n := copy(out, "/sym_target/src")
		return string(out[:n]), true
	}
	n := copy(out, path)
	return string(out[:n]), true
}

@(test)
test_project_key_git_root :: proc(t: ^testing.T) {
	buf: [256]u8
	key, name, ok := tabs.resolve_project_key_custom("/work/project/src/sub", buf[:], _mock_exists_git, _mock_realpath_normal)
	testing.expect(t, ok, "git root resolves")
	testing.expect_value(t, key, "/work/project")
	testing.expect_value(t, name, "project")
}

@(test)
test_project_key_folder_when_not_git :: proc(t: ^testing.T) {
	buf: [256]u8
	key, name, ok := tabs.resolve_project_key_custom("/home/user/notes", buf[:], _mock_exists_no_git, _mock_realpath_normal)
	testing.expect(t, ok, "non-git folder resolves")
	testing.expect_value(t, key, "/home/user/notes")
	testing.expect_value(t, name, "notes")
}

@(test)
test_project_key_follows_symlink :: proc(t: ^testing.T) {
	buf: [256]u8
	key, name, ok := tabs.resolve_project_key_custom("/symlink", buf[:], _mock_exists_git, _mock_realpath_normal)
	testing.expect(t, ok, "symlink resolves")
	testing.expect_value(t, key, "/sym_target")
	testing.expect_value(t, name, "sym_target")
}

@(test)
test_project_key_missing_cwd_has_no_group :: proc(t: ^testing.T) {
	buf: [256]u8
	_, _, ok := tabs.resolve_project_key_custom("/missing", buf[:], _mock_exists_git, _mock_realpath_normal)
	testing.expect(t, !ok, "a cwd that no longer exists gives no key")
}

@(test)
test_project_key_too_long_has_no_group :: proc(t: ^testing.T) {
	buf: [8]u8
	_, _, ok := tabs.resolve_project_key_custom("/work/project/src", buf[:], _mock_exists_git, _mock_realpath_normal)
	testing.expect(t, !ok, "a key that does not fit the buffer is refused, not cut")
}

@(test)
test_group_color_is_stable_and_opaque :: proc(t: ^testing.T) {
	c1 := tabs.group_color_from_key("/my/project")
	c2 := tabs.group_color_from_key("/my/project")
	testing.expect_value(t, c1, c2)
	testing.expect_value(t, c1[3], 1.0)
}

@(test)
test_group_status_is_highest_fact :: proc(t: ^testing.T) {
	testing.expect_value(t, tabs.group_status_of({alive = true}), tabs.Group_Status.Idle)
	testing.expect_value(t, tabs.group_status_of({alive = true, done = true}), tabs.Group_Status.Done)
	testing.expect_value(t, tabs.group_status_of({alive = true, done = true, running = true}), tabs.Group_Status.Running)
	testing.expect_value(t, tabs.group_status_of({alive = true, running = true}), tabs.Group_Status.Running)
	testing.expect_value(t, tabs.group_status_of({alive = true, running = true, notified = true}), tabs.Group_Status.Waiting)
	testing.expect_value(t, tabs.group_status_of({alive = true, blocked = true}), tabs.Group_Status.Waiting)
	testing.expect_value(t, tabs.group_status_of({alive = false, exit_code = 1, notified = true}), tabs.Group_Status.Failed)
	testing.expect_value(t, tabs.group_status_of({alive = true, program_error = true, running = true}), tabs.Group_Status.Failed)
	testing.expect_value(t, tabs.group_status_of({alive = false, exit_code = 0}), tabs.Group_Status.Idle)
}

@(test)
test_group_status_join_takes_the_worst :: proc(t: ^testing.T) {
	testing.expect_value(t, tabs.group_status_join(.Idle, .Done), tabs.Group_Status.Done)
	testing.expect_value(t, tabs.group_status_join(.Done, .Running), tabs.Group_Status.Running)
	testing.expect_value(t, tabs.group_status_join(.Failed, .Done), tabs.Group_Status.Failed)
	s := tabs.group_status_join(.Idle, .Running)
	s = tabs.group_status_join(s, .Waiting)
	testing.expect_value(t, s, tabs.Group_Status.Waiting)
	testing.expect_value(t, tabs.group_status_join(.Failed, .Running), tabs.Group_Status.Failed)
	testing.expect_value(t, tabs.group_status_name(.Done), "done")
	testing.expect_value(t, tabs.group_status_name(.Waiting), "waiting")
}

@(test)
test_group_name_limits_are_refused_not_cut :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	tabs.tabs_manager_init(&tm, {0, 0, 800, 40})
	defer tabs.tabs_manager_destroy(&tm)

	long := "0123456789012345678901234567890123456789012345678901234567890123"
	_, ok_long := tabs.tabs_manager_create_group(&tm, long, .Named)
	testing.expect(t, !ok_long, "64-byte name refused")
	_, ok_empty := tabs.tabs_manager_create_group(&tm, "", .Named)
	testing.expect(t, !ok_empty, "empty name refused")

	gid, ok := tabs.tabs_manager_create_group(&tm, "proj", .Named)
	testing.expect(t, ok, "name ok")
	testing.expect(t, !tabs.tabs_manager_rename_group(&tm, gid, long), "rename to 64 bytes refused")
	testing.expect_value(t, tabs.group_name(tabs.tabs_manager_find_group(&tm, gid)), "proj")
}

@(test)
test_group_invariants_one_group_per_tab :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	tabs.tabs_manager_init(&tm, {0, 0, 800, 40})
	defer tabs.tabs_manager_destroy(&tm)

	t1, idx1 := tabs.tabs_manager_create_tab(&tm, "Tab 1", 101)
	_, _ = tabs.tabs_manager_create_tab(&tm, "Tab 2", 102)
	g_auto, _ := tabs.tabs_manager_create_group(&tm, "proj", .Auto, "/path/proj")
	g_named, _ := tabs.tabs_manager_create_group(&tm, "build", .Named)

	testing.expect(t, tabs.tabs_manager_assign_tab_group(&tm, t1, g_auto, false), "assign to auto")
	testing.expect_value(t, tm.entries[idx1].group_id, g_auto)
	testing.expect_value(t, tm.entries[idx1].manual_group, false)

	testing.expect(t, tabs.tabs_manager_assign_tab_group(&tm, t1, g_named, true), "move to named")
	testing.expect_value(t, tm.entries[idx1].group_id, g_named)
	testing.expect_value(t, tm.entries[idx1].manual_group, true)
	testing.expect_value(t, tabs.tabs_manager_tab_count_for_group(&tm, g_auto), 0)
	testing.expect_value(t, tabs.tabs_manager_tab_count_for_group(&tm, g_named), 1)

	testing.expect(t, !tabs.tabs_manager_assign_tab_group(&tm, t1, 99, true), "unknown group refused")
	testing.expect_value(t, tm.entries[idx1].group_id, g_named)
}

@(test)
test_group_cleanup_keeps_named_drops_empty_auto :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	tabs.tabs_manager_init(&tm, {0, 0, 800, 40})
	defer tabs.tabs_manager_destroy(&tm)

	g_auto, _ := tabs.tabs_manager_create_group(&tm, "proj", .Auto, "/path/proj")
	g_named, _ := tabs.tabs_manager_create_group(&tm, "build", .Named)
	tabs.tabs_manager_cleanup_empty_auto_groups(&tm)
	testing.expect(t, tabs.tabs_manager_find_group(&tm, g_auto) == nil, "empty auto group removed")
	testing.expect(t, tabs.tabs_manager_find_group(&tm, g_named) != nil, "empty named group kept")
}

@(test)
test_reorder_lists_each_tab_once_and_groups_adjacent :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	tabs.tabs_manager_init(&tm, {0, 0, 800, 40})
	defer tabs.tabs_manager_destroy(&tm)

	ta, _ := tabs.tabs_manager_create_tab(&tm, "a", 1)
	tb, _ := tabs.tabs_manager_create_tab(&tm, "b", 2)
	tc, _ := tabs.tabs_manager_create_tab(&tm, "c", 3)
	td, _ := tabs.tabs_manager_create_tab(&tm, "d", 4)
	g1, _ := tabs.tabs_manager_create_group(&tm, "one", .Named)
	g2, _ := tabs.tabs_manager_create_group(&tm, "two", .Named)
	_ = tabs.tabs_manager_assign_tab_group(&tm, ta, g2, true)
	_ = tabs.tabs_manager_assign_tab_group(&tm, tc, g1, true)
	_ = tabs.tabs_manager_assign_tab_group(&tm, td, g2, true)
	tabs.tabs_manager_reorder_group_adjacent(&tm)

	testing.expect_value(t, len(tm.entries), 4)
	order := [4]u32{tm.entries[0].id, tm.entries[1].id, tm.entries[2].id, tm.entries[3].id}
	testing.expect_value(t, order, [4]u32{tc, ta, td, tb})
	testing.expect_value(t, tm.entries[tm.active_idx].id, ta)
}

@(test)
test_reorder_keeps_tab_whose_group_vanished :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	tabs.tabs_manager_init(&tm, {0, 0, 800, 40})
	defer tabs.tabs_manager_destroy(&tm)

	ta, _ := tabs.tabs_manager_create_tab(&tm, "a", 1)
	_, _ = tabs.tabs_manager_create_tab(&tm, "b", 2)
	gid, _ := tabs.tabs_manager_create_group(&tm, "one", .Named)
	_ = tabs.tabs_manager_assign_tab_group(&tm, ta, gid, true)
	_ = tabs.tabs_manager_remove_group(&tm, gid)
	tabs.tabs_manager_reorder_group_adjacent(&tm)

	testing.expect_value(t, len(tm.entries), 2)
	testing.expect_value(t, tm.entries[0].group_id, 0)
}
