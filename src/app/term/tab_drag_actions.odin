package term

// Tab Drag Actions, Reordering Choreography & Drop Execution
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:math"
import "vendor:sdl3"
import comp "../../../packages/ui/components"
import chrome_splits "../../../packages/ui/splits"
import chrome_render "../../../packages/composer/chrome_gpu"
import mux_feat "../../features/multiplexer"
import tabs_feat "../../features/tabs"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import proto "../../features/session_proto"
import plat_win "../../platform/window"

app_tab_commit_rename :: proc(app: ^Term_App) {
	if app == nil do return
	rename := &app.layout.tab_rename
	if !rename.active do return
	new_title := text_input_as_string(&rename.input)
	tabs_feat.tabs_manager_set_custom_title(&app.tabs_mgr, rename.tab_idx, new_title)
	rename.active = false
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}

app_tab_cancel_rename :: proc(app: ^Term_App) {
	if app == nil do return
	rename := &app.layout.tab_rename
	if !rename.active do return
	rename.active = false
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}

app_tab_cancel_drag :: proc(app: ^Term_App) {
	if app == nil do return
	d := &app.layout.tab_drag
	if d.phase == .Idle || d.phase == .Fly_Back do return
	if d.phase == .Pressed {
		d.phase = .Idle
		return
	}

	_ = sdl3.CaptureMouse(false)
	plat_win.platform_set_window_movable(app.window.handle, true)

	if d.origin_active_idx >= 0 && d.origin_active_idx < len(app.tabs_mgr.entries) {
		app_select_tab(app, d.origin_active_idx)
	}

	pill_w := session_pill_width(&app.layout, &app.session_reg)
	g := tab_bar_geometry(&app.layout, pill_w)
	slot_x := g.tabs_x + f32(d.tab_idx) * (g.tab_w + g.tab_gap) - app.layout.tab_scroll_offset

	d.card_x.target = slot_x
	d.card_y.target = g.tab_y
	d.lift_spring.target = 0.0
	d.gap_spring.target = 1.0
	d.preview_alpha.target = 0.0
	d.phase = .Fly_Back
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}

app_tab_drag_start :: proc(app: ^Term_App, tab_idx: int, mx, my: f32) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return
	pill_w := session_pill_width(&app.layout, &app.session_reg)
	g := tab_bar_geometry(&app.layout, pill_w)
	tab_x := g.tabs_x + f32(tab_idx) * (g.tab_w + g.tab_gap) - app.layout.tab_scroll_offset

	d := &app.layout.tab_drag
	d^ = {}
	d.phase = .Pressed
	d.tab_idx = tab_idx
	d.start_mx = mx
	d.start_my = my
	d.current_mx = mx
	d.current_my = my
	d.grab_offset_x = clamp(mx - tab_x, 0.0, g.tab_w)
	d.origin_active_idx = app.tabs_mgr.model.active_idx
	d.target_canvas_idx = -1
	d.card_x = {val = tab_x, vel = 0.0, target = tab_x}
	d.card_y = {val = g.tab_y, vel = 0.0, target = g.tab_y}
}

@(private = "file")
_tab_drag_evaluate_reorder :: proc(app: ^Term_App, dx, slot_step: f32) {
	d := &app.layout.tab_drag
	cur_idx := d.tab_idx
	count := len(app.tabs_mgr.entries)

	if dx > slot_step * 0.5 && cur_idx + 1 < count {
		if tabs_feat.tabs_manager_move_tab(&app.tabs_mgr, cur_idx, cur_idx + 1) {
			d.tab_idx = cur_idx + 1
			d.start_mx += slot_step
			d.offset_x -= slot_step
		}
	} else if dx < -slot_step * 0.5 && cur_idx - 1 >= 0 {
		if tabs_feat.tabs_manager_move_tab(&app.tabs_mgr, cur_idx, cur_idx - 1) {
			d.tab_idx = cur_idx - 1
			d.start_mx -= slot_step
			d.offset_x += slot_step
		}
	}
}

@(private = "file")
_tab_drag_handle_dock_split :: proc(app: ^Term_App, mx, my: f32) {
	d := &app.layout.tab_drag
	p := mux_feat.multiplexer_pane_at(&app.mux, mx, my)
	if p == nil do p = mux_feat.multiplexer_get_focused_pane(&app.mux)
	if p != nil && p.rect[2] > 20.0 && p.rect[3] > 20.0 {
		zone, p_rect := chrome_splits.split_compute_drop_zone(p.rect, {mx, my}, app.layout.metrics.pane_gap)
		d.target_pane_id = p.id
		d.drop_zone = zone
		d.preview_rect.x.target = p_rect[0]
		d.preview_rect.y.target = p_rect[1]
		d.preview_rect.w.target = p_rect[2]
		d.preview_rect.h.target = p_rect[3]
		d.preview_alpha.target = 1.0 if zone != .None else 0.0
	} else {
		d.drop_zone = .None
		d.preview_alpha.target = 0.0
	}
}

app_tab_drag_motion :: proc(app: ^Term_App, mx, my, ratio: f32) -> (dirty: bool) {
	if app == nil do return false
	d := &app.layout.tab_drag
	if d.phase == .Idle || d.phase == .Fly_Back do return false
	d.current_mx, d.current_my = mx, my
	dx := mx - d.start_mx
	dy := my - d.start_my

	if d.phase == .Pressed {
		if math.hypot(dx, dy) < comp.TAB_DRAG_THRESHOLD * ratio {
			return false
		}
		_ = sdl3.CaptureMouse(true)
		plat_win.platform_set_window_movable(app.window.handle, false)
		d.phase = .Reorder
		d.lift_spring = {val = 0.0, vel = 0.0, target = 1.0}
		d.gap_spring = {val = 1.0, vel = 0.0, target = 1.0}
	}

	d.offset_x = dx

	g := tab_bar_geometry(&app.layout, session_pill_width(&app.layout, &app.session_reg))
	slot_step := g.tab_w + g.tab_gap
	tear_off_thresh := 20.0 * ratio
	reattach_thresh := 12.0 * ratio
	multi_tab := len(app.tabs_mgr.entries) > 1

	if d.phase == .Reorder {
		if multi_tab && (dy > tear_off_thresh || my > g.tab_y + g.tab_h + 10.0 * ratio) {
			d.phase = .Dock_Split
			d.gap_spring.target = 0.0
		} else {
			_tab_drag_evaluate_reorder(app, dx, slot_step)
		}
	} else if d.phase == .Dock_Split {
		if my <= g.tab_y + g.tab_h + reattach_thresh {
			d.phase = .Reorder
			d.gap_spring.target = 1.0
			d.preview_alpha.target = 0.0
			d.drop_zone = .None
		} else if mx < -24.0 * ratio || mx > app.layout.screen_w + 24.0 * ratio || my > app.layout.screen_h + 24.0 * ratio {
			d.phase = .Detach_Window
			d.preview_alpha.target = 0.0
		} else {
			_tab_drag_handle_dock_split(app, mx, my)
		}
	} else if d.phase == .Detach_Window {
		if mx >= 0.0 && mx <= app.layout.screen_w && my >= 0.0 && my <= app.layout.screen_h {
			d.phase = .Dock_Split
		}
	}

	d.card_x.target = mx - d.grab_offset_x
	d.card_y.target = g.tab_y if d.phase == .Reorder else (my - g.tab_h * 0.5)
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	return true
}

app_dock_tab_into_pane :: proc(app: ^Term_App, source_tab_idx: int, target_pane_id: u32, zone: chrome_splits.Split_Drop_Zone) {
	if app == nil || source_tab_idx < 0 || source_tab_idx >= len(app.tabs_mgr.entries) do return
	if target_pane_id == 0 || zone == .None do return

	tree, _, ok := tabs_feat.tabs_manager_detach_tab_tree(&app.tabs_mgr, source_tab_idx)
	if !ok || tree == nil do return

	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if active_tab == nil || active_tab.split_tree == nil do return

	target_leaf := chrome_splits.split_tree_find_leaf(active_tab.split_tree, target_pane_id)
	if target_leaf == nil do return

	_ = chrome_splits.split_node_graft(target_leaf, zone, tree, 0.5, app.tabs_mgr.allocator)
	target_p := mux_feat.multiplexer_get_pane(&app.mux, target_pane_id)
	if target_p != nil {
		drop_effect_on_drop(&app.drop_effect, {target_p.rect[0] + target_p.rect[2] * 0.5, target_p.rect[1] + target_p.rect[3] * 0.5}, target_pane_id, target_p.rect)
	}
	app_sync_layout_and_winsize(app, true)
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}

app_tear_off_tab_to_new_window :: proc(app: ^Term_App, source_tab_idx: int, mx, my: f32) {
	if app == nil || source_tab_idx < 0 || source_tab_idx >= len(app.tabs_mgr.entries) do return
	entry := &app.tabs_mgr.entries[source_tab_idx]
	p := mux_feat.multiplexer_get_pane(&app.mux, entry.active_pane_id)
	sess_id: u32 = 0
	if p != nil && p.session != nil {
		sess_id = client_feat.client_session_id(&app.client, p.session)
		sess_feat.session_provider_release(&app.mux.provider, p.session, false)
	}

	win_x, win_y: i32 = 0, 0
	_ = sdl3.GetWindowPosition(app.window.handle, &win_x, &win_y)
	global_x := win_x + i32(mx / app.window.pixel_ratio)
	global_y := win_y + i32(my / app.window.pixel_ratio)

	pos_buf: [32]u8
	pos_str := fmt.bprintf(pos_buf[:], "%d,%d", global_x, global_y)
	if sess_id > 0 {
		id_buf: [32]u8
		id_str := fmt.bprintf(id_buf[:], "%d", sess_id)
		proto.spawn_self({"--attach-window", id_str, "--pos", pos_str}, "")
	} else {
		proto.spawn_self({"--pos", pos_str}, "")
	}

	if len(app.tabs_mgr.entries) > 1 {
		app_close_tab(app, source_tab_idx)
	}
}

app_tab_drag_release :: proc(app: ^Term_App, mx, my, ratio: f32) -> (dirty: bool) {
	if app == nil do return false
	d := &app.layout.tab_drag
	if d.phase == .Idle || d.phase == .Fly_Back do return false

	if d.phase == .Pressed {
		tab_idx := d.tab_idx
		d.phase = .Idle
		app_select_tab(app, tab_idx)
		chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
		return true
	}

	_ = sdl3.CaptureMouse(false)
	plat_win.platform_set_window_movable(app.window.handle, true)

	tab_idx := d.tab_idx
	target_p := d.target_pane_id
	zone := d.drop_zone
	phase := d.phase

	d.preview_alpha.target = 0.0

	if phase == .Dock_Split && zone != .None && target_p > 0 {
		d.phase = .Idle
		app_dock_tab_into_pane(app, tab_idx, target_p, zone)
	} else if phase == .Detach_Window {
		d.phase = .Idle
		app_tear_off_tab_to_new_window(app, tab_idx, mx, my)
	} else {
		pill_w := session_pill_width(&app.layout, &app.session_reg)
		g := tab_bar_geometry(&app.layout, pill_w)
		slot_x := g.tabs_x + f32(tab_idx) * (g.tab_w + g.tab_gap) - app.layout.tab_scroll_offset
		d.card_x.target = slot_x
		d.card_y.target = g.tab_y
		d.lift_spring.target = 0.0
		d.gap_spring.target = 1.0
		d.phase = .Fly_Back
		d.drop_animating = true
		app_select_tab(app, tab_idx)
	}

	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	return true
}
