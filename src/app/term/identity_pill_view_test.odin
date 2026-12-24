package term

import "core:testing"

import atlas "../../core/render/atlas"
import tabs_feat "../../features/tabs"

@(private = "file")
_pill_layout :: proc() -> Layout_State {
	layout: Layout_State
	layout_init(&layout, 1.0, 8, 8, 0.45)
	layout.screen_w = 1280
	layout.screen_h = 800
	return layout
}

@test
test_identity_pill_view_props_follow_active_tab :: proc(t: ^testing.T) {
	layout := _pill_layout()
	tm: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tm, layout_compute_tab_bar_rect(&layout))
	defer tabs_feat.tabs_manager_destroy(&tm)

	_, ok := identity_pill_view_props(&layout, &tm)
	testing.expect(t, !ok, "no tab: no pill")

	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "zsh", 1)
	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "vim main.odin", 2)
	_ = tabs_feat.tabs_manager_select_tab(&tm, 1)
	p, pok := identity_pill_view_props(&layout, &tm)
	testing.expect(t, pok, "a tab: a pill")
	testing.expect_value(t, p.title, "vim main.odin")
	testing.expect_value(t, p.group_name, "")
	testing.expect_value(t, p.offset_y, f32(0))
	testing.expect(t, p.interactive && !p.is_fullscreen, "windowed pill is interactive")

	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "zsh", 3)
	_ = tabs_feat.tabs_manager_select_tab(&tm, 2)
	p, _ = identity_pill_view_props(&layout, &tm)
	testing.expect_value(t, p.title, "(2) zsh")
}

@test
test_identity_pill_view_props_fullscreen_reveal :: proc(t: ^testing.T) {
	layout := _pill_layout()
	tm: tabs_feat.Tabs_Manager
	tabs_feat.tabs_manager_init(&tm, layout_compute_tab_bar_rect(&layout))
	defer tabs_feat.tabs_manager_destroy(&tm)
	_, _ = tabs_feat.tabs_manager_create_tab(&tm, "zsh", 1)

	layout.is_fullscreen = true
	layout.tab_bar_anim_t = 0
	_, ok := identity_pill_view_props(&layout, &tm)
	testing.expect(t, !ok, "hidden fullscreen bar: no pill")

	// Mid slide-in: drawn above its rest position, not yet clickable.
	layout.tab_bar_anim_t = 0.4
	p, pok := identity_pill_view_props(&layout, &tm)
	testing.expect(t, pok, "sliding bar: a pill")
	testing.expect(t, p.offset_y < 0, "a sliding pill starts above the window")
	testing.expect(t, !p.interactive, "a pill under half shown takes no clicks")

	layout.tab_bar_anim_t = 1
	p, _ = identity_pill_view_props(&layout, &tm)
	testing.expect_value(t, p.offset_y, f32(0))
	testing.expect(t, p.interactive && p.is_fullscreen, "fully shown fullscreen pill is interactive")
}

@test
test_layout_set_scale_preserves_ui_atlas_metrics :: proc(t: ^testing.T) {
	dummy_atlas: atlas.Atlas
	layout: Layout_State
	layout_init(&layout, 1.0, 8, 8, 0.45)
	layout.metrics.ui_cell_w = 29.0
	layout.metrics.ui_cell_h = 48.0
	layout.metrics.ui_atlas = &dummy_atlas

	layout_set_scale(&layout, 2.0)
	testing.expect_value(t, layout.metrics.ui_cell_w, f32(29.0))
	testing.expect_value(t, layout.metrics.ui_cell_h, f32(48.0))
	testing.expect_value(t, layout.metrics.ui_atlas, &dummy_atlas)
}
