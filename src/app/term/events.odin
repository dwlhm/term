package term

// Term Event Processing, Input Routing & Dispatch
// Part of Tier 3 Application Shell (src/app/term/*).

import "base:intrinsics"
import "base:runtime"
import "core:time"
import "vendor:sdl3"
import keymap "../../../packages/keymap"

import cursor "../../../packages/vt/cursor"
import plat_win "../../platform/window"
import contract "../../core/render/contract"
import chrome_render "../../../packages/composer/chrome_gpu"
import ui "../../../packages/ui"
import chrome_splits "../../../packages/ui/splits"
import damage "../../../packages/vt/damage"
import ie "../../../packages/vt/input_encode"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import ss "../../../packages/state_sync"
import sess_feat "../../features/session"
import hl "../../../packages/headless"

// FRAME_TICK_MS is the WaitEventTimeout wake interval: it paces cursor blink and
// tab-bar animation, and bounds PTY output latency when no SDL event arrives.
FRAME_TICK_MS :: 8

@(private = "file")
_scene_tab_bar_hit :: proc(cv: ^Chrome_View, mx, my: f32) -> (hover: Tab_Bar_Hover, in_bar: bool) {
	hover = {kind = .None, tab_idx = -1}
	if cv == nil do return hover, false
	hit, ok := ui.ui_scene_hit_test(&cv.scene, mx, my)
	if !ok do return hover, false
	#partial switch hit.kind {
	case .Tab_Overview:       return {kind = .Overview, tab_idx = -1}, true
	case .Tab_New:            return {kind = .New_Tab, tab_idx = -1}, true
	case .Session_Pill:       return {kind = .Session_Pill, tab_idx = -1}, true
	case .Tab_Close:          return {kind = .Tab_Close, tab_idx = hit.index}, true
	case .Tab_Item:           return {kind = .Tab, tab_idx = hit.index}, true
	case .Group_Label:        return {kind = .Group, tab_idx = -1, group_id = hit.id}, true
	case .Tab_Bar_Background: return hover, true
	}
	return hover, false
}

@(private = "file")
_scene_divider_hit :: proc(cv: ^Chrome_View, mx, my: f32) -> (node: ^chrome_splits.Split_Node, ok: bool) {
	if cv == nil do return nil, false
	hit, hit_ok := ui.ui_scene_hit_test(&cv.scene, mx, my)
	if !hit_ok || hit.kind != .Split_Divider do return nil, false
	if hit.index < 0 || hit.index >= cv.resolved_dividers.count do return nil, false
	node = cv.resolved_dividers.nodes[hit.index]
	return node, node != nil
}

app_handle_window_resize :: proc(app: ^Term_App) -> bool {
	curr_fs := plat_win.platform_is_fullscreen(app.window.handle)
	fs_changed := app.layout.is_fullscreen != curr_fs
	app.layout.is_fullscreen = curr_fs

	if fs_changed && !app.layout.is_fullscreen {
		// SDL3 resets NSWindow styleMask & titlebar properties when exiting macOS fullscreen space.
		// Re-apply unified titlebar (FullSizeContentView, TitleHidden, TitlebarAppearsTransparent)
		// BEFORE querying pixel size and computing size_changed so setStyleMask:'s synchronous
		// viewport update is captured in the same pass.
		plat_win.platform_setup_unified_titlebar(app.window.handle)
		blur_enabled := config_resolve_window_blur(&app.config)
		plat_win.platform_setup_metal_layer(app.window.handle, !blur_enabled)
	}

	plat_win.window_update_pixel_size(&app.window)
	if app.window.pixel_w <= 0 || app.window.pixel_h <= 0 do return false

	scale := app.window.pixel_ratio
	scale_changed := app.layout.metrics.scale != scale
	layout_set_scale(&app.layout, scale)

	if app.text_atlas.cell_w > 0 {
		app.layout.metrics.cell_w = app.text_atlas.cell_w
		app.layout.metrics.cell_h = app.text_atlas.cell_h
	}
	if app.text_atlas.ui_cell_w > 0 {
		app.layout.metrics.ui_cell_w = app.text_atlas.ui_cell_w
		app.layout.metrics.ui_cell_h = app.text_atlas.ui_cell_h
		app.layout.metrics.ui_atlas = &app.text_atlas.ui_glyph_atlas.atlas
	}

	target_w := f32(app.window.pixel_w)
	target_h := f32(app.window.pixel_h)
	size_changed := app.layout.screen_w != target_w ||
		app.layout.screen_h != target_h ||
		app.composer.screen_w != target_w ||
		app.composer.screen_h != target_h ||
		scale_changed

	if !size_changed && !fs_changed do return false

	// Rendering pipeline is fully in pixel space.
	app.layout.screen_w = target_w
	app.layout.screen_h = target_h

	if size_changed {
		contract.configure_surface(app.surface, app.device, app.format, u32(app.window.pixel_w), u32(app.window.pixel_h))
		composer_view_resize(&app.composer, app.layout.screen_w, app.layout.screen_h)
		chrome_view_resize(&app.chrome_view, u32(app.layout.screen_w), u32(app.layout.screen_h))
	}

	app.mouse.cell_w = app.layout.metrics.cell_w
	app.mouse.cell_h = app.layout.metrics.cell_h
	app.mouse.pad_x = app.layout.metrics.pane_pad_x
	app.mouse.pad_y = app.layout.metrics.pane_pad_y

	app_sync_layout_and_winsize(app, false)
	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil {
			if _, d, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id); d != nil {
				damage.damage_mark_all(d)
			}
		}
	}
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	return true
}

app_event_watch :: proc "c" (userdata: rawptr, event: ^sdl3.Event) -> bool {
	if event == nil || userdata == nil do return true
	#partial switch event.type {
	case .WINDOW_RESIZED, .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_EXPOSED, .WINDOW_LEAVE_FULLSCREEN, .WINDOW_ENTER_FULLSCREEN, .WINDOW_RESTORED:
		app := (^Term_App)(userdata)
		if app == nil || !app.running || app.window.handle == nil do return true
		if event.window.windowID != sdl3.GetWindowID(app.window.handle) do return true
		if app.in_event_watch {
			app.resize_pending = true
			return true
		}
		context = runtime.default_context()
		defer free_all(context.temp_allocator)
		app.in_event_watch = true
		defer app.in_event_watch = false
		for {
			app.resize_pending = false
			for &p in app.mux.panes do if p.session != nil do sess_feat.session_set_pixel_requests_paused(p.session, !app.window_visible)
			_, shown_pre := mux_feat.multiplexer_drain_all(&app.mux)
			resized := app_handle_window_resize(app)
			_, shown_post := mux_feat.multiplexer_drain_all(&app.mux)
			app_mark_active_tab_seen(&app.tabs_mgr, &app.mux)
			expose := event.type == .WINDOW_EXPOSED || event.type == .WINDOW_RESTORED
			if resized || shown_pre || shown_post || expose {
				app_render_frame(app, true)
			}
			if !app.resize_pending do break
		}
	}
	return true
}

app_handle_mouse_button_down :: proc(app: ^Term_App, ev: sdl3.MouseButtonEvent) {
	// Scale SDL3 logical coords to pixel space on Retina displays.
	ratio := app.window.pixel_ratio
	mx := f32(ev.x) * ratio
	my := f32(ev.y) * ratio

	if quit_dialog_handle_click(app, mx, my) || takeover_dialog_handle_click(app, mx, my) {
		chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
		return
	}
	if app.cmd_center.visible {
		res := command_center_handle_click(&app.cmd_center, &app.chrome_view.scene, app.chrome_view.resolved_cc.modal_box, mx, my, app_command_center_sources(app))
		if res.handled {
			app_apply_command_center_result(app, res)
			return
		}
	}

	// Click on tab pills, buttons, or free space in tab bar
	if hover, in_bar := _scene_tab_bar_hit(&app.chrome_view, mx, my); in_bar {
		if ev.button == sdl3.BUTTON_MIDDLE {
			if hover.kind == .Tab || hover.kind == .Tab_Close {
				app_request_close_tabs(app, hover.tab_idx)
				app.layout.tab_bar_hover = {kind = .None, tab_idx = -1}
			}
			return
		}
		if ev.button == sdl3.BUTTON_RIGHT {
			if hover.kind == .Tab || hover.kind == .Tab_Close {
				app_show_tab_context_menu(app, hover.tab_idx, mx, my)
			}
			return
		}
		switch hover.kind {
		case .Overview:
			app_execute_action(app, .Tab_Overview_Toggle)
		case .New_Tab:
			app_execute_action(app, .Tab_New)
		case .Session_Pill:
			app_execute_action(app, .Sessions_Toggle)
		case .Group:
			app_group_focus(app, hover.group_id)
		case .Tab_Close:
			app_request_close_tabs(app, hover.tab_idx)
			app.layout.tab_bar_hover = {kind = .None, tab_idx = -1}
		case .Tab:
			if ev.clicks == 2 {
				app_tab_start_rename(app, hover.tab_idx)
			} else {
				if app.layout.tab_rename.active && app.layout.tab_rename.tab_idx != hover.tab_idx {
					app_tab_commit_rename(app)
				}
				app_tab_drag_start(app, hover.tab_idx, mx, my)
			}
		case .None:
			plat_win.platform_set_window_movable(app.window.handle, true)
			if ev.clicks == 2 {
				plat_win.platform_toggle_maximize(app.window.handle)
			}
		}
		return
	}

	// 1. Right-click on pane opens native macOS NSMenu
	if ev.button == sdl3.BUTTON_RIGHT {
		if p := mux_feat.multiplexer_pane_at(&app.mux, mx, my); p != nil {
			old_focus := app.mux.focused_pane_id
			if old_focus != p.id {
				keymap.resolver_reset(&app.key_resolver)
				if old_p := mux_feat.multiplexer_get_pane(&app.mux, old_focus); old_p != nil && old_p.session != nil {
					mouse_protocol_report_focus(old_p.session, false, old_p.surface_id)
				}
				mux_feat.multiplexer_focus_pane(&app.mux, p.id)
				if p.session != nil {
					mouse_protocol_report_focus(p.session, true, p.surface_id)
				}
			}
			_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
			if active_tab != nil do active_tab.active_pane_id = p.id
		}
		app_show_pane_context_menu(app, mx, my)
		return
	}

	// 2. Scrollbar thumb drag (scrollback) takes precedence over selection.
	if ev.button == sdl3.BUTTON_LEFT {
		if pane := scrollbar_hit_pane(app, mx, my); pane != nil {
			if scrollbar_begin_drag(app, pane, my) {
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				return
			}
		}
	}

	// 3. Cmd+Click on an OSC 8 hyperlink opens it in the default browser.
	if ev.button == sdl3.BUTTON_LEFT && (sdl3.GetModState() & sdl3.KMOD_GUI) != sdl3.KMOD_NONE {
		if app_open_hyperlink_at(app, mx, my) do return
	}

	// 4. Left-click on split divider or drag handle button
	if ev.button == sdl3.BUTTON_LEFT {
		if split_node, ok := _scene_divider_hit(&app.chrome_view, mx, my); ok {
			app.mouse.is_dragging_divider = true
			app.mouse.drag_split_node = split_node
			app.mouse.is_down = true
			app.mouse.button = u8(ev.button)
			shape := cursor.Mouse_Cursor.Col_Resize if (split_node.kind == .Horizontal) else cursor.Mouse_Cursor.Row_Resize
			app_set_mouse_cursor(shape)
			axis_pos := my if (split_node.kind == .Horizontal) else mx
			divider_anim_on_drag(&app.divider_anim, split_node, axis_pos, app.layout.metrics.scale)
			chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
			return
		}
	}

	// Focus clicked pane & initiate selection or mouse reporting
	if p := mux_feat.multiplexer_pane_at(&app.mux, mx, my); p != nil {
		old_focus_id := app.mux.focused_pane_id
		if old_focus_id != p.id {
			keymap.resolver_reset(&app.key_resolver)
			if old_p := mux_feat.multiplexer_get_pane(&app.mux, old_focus_id); old_p != nil && old_p.session != nil {
				mouse_protocol_report_focus(old_p.session, false, old_p.surface_id)
			}
			mux_feat.multiplexer_focus_pane(&app.mux, p.id)
			if p.session != nil {
				mouse_protocol_report_focus(p.session, true, p.surface_id)
			}
		}
		_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		if active_tab != nil {
			active_tab.active_pane_id = p.id
		}
		scroll_ptr := sess_feat.session_pane_scroll_offset(p.session, p.surface_id)
		scroll_off := scroll_ptr^ if scroll_ptr != nil else 0
		mods := sdl3.GetModState()
		is_shift := (mods & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE
		is_alt   := (mods & sdl3.KMOD_ALT)   != sdl3.KMOD_NONE
		is_ctrl  := (mods & sdl3.KMOD_CTRL)  != sdl3.KMOD_NONE

		if mouse_protocol_should_handle(p.session, is_shift, p.surface_id) {
			g, _, _ := sess_feat.session_pane_parts(p.session, p.surface_id)
			eff_px, eff_py := pane_grid_pad(p.rect, g.row_count if g != nil else 1, g.col_count if g != nil else 1, app.layout.metrics.cell_w, app.layout.metrics.cell_h, app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y)
			if mev, ok := mouse_protocol_event(p.session, .Press, u8(ev.button), mx, my, p.rect, app.layout.metrics.cell_w, app.layout.metrics.cell_h, eff_px, eff_py, 0.0, is_shift, is_alt, is_ctrl, p.surface_id); ok {
				_ = sess_feat.session_send_input(p.session, p.surface_id, mev)
				app_automation_note_input(app, p.session)
			}
			app.mouse.pos = {mx, my}
			app.mouse.is_down = true
			app.mouse.button = u8(ev.button)
		} else {
			mouse_on_button_down(&app.mouse, {mx, my}, u8(ev.button), p.id, p.rect, p.session, scroll_off, int(ev.clicks), is_shift, is_alt, p.surface_id)
		}
	}
}

// app_handle_mouse_leave clears the tab bar hover when the pointer leaves the
// window: no motion event follows, so a tab's tooltip would stay on screen.
app_handle_mouse_leave :: proc(app: ^Term_App) -> (changed: bool) {
	changed = app.layout.tab_bar_hover.kind != .None || app.layout.tab_bar_hovered
	app.layout.tab_bar_hover = {kind = .None, tab_idx = -1}
	app.layout.tab_bar_hovered = false
	return
}

app_handle_mouse_wheel :: proc(app: ^Term_App, ev: sdl3.MouseWheelEvent) {
	if app.quit.dialog.anim.visible do return
	ratio := app.window.pixel_ratio
	mx := ev.mouse_x * ratio
	my := ev.mouse_y * ratio

	// If Command Center / Tab Switcher modal is visible, route wheel scrolling to it
	if app.cmd_center.visible {
		command_center_handle_wheel(&app.cmd_center, ev.y)
		app.layout.tab_bar_force = true
		return
	}

	// If scrolling over tab bar, scroll tabs horizontally smoothly
	if (!app.layout.is_fullscreen || app.layout.tab_bar_anim_t > 0.5) && my <= app.layout.metrics.tab_bar_height {
		scale := app.layout.metrics.scale
		wheel_delta := (ev.x != 0.0 ? ev.x : -ev.y) * 16.0 * scale
		app.layout.tab_scroll_offset += wheel_delta
		pill_w := session_pill_width(&app.layout, &app.session_reg)
		layout_tab_bar_clamp_scroll(&app.layout, len(app.tabs_mgr.entries), pill_w)
		app.layout.tab_bar_hover = {kind = .None, tab_idx = -1}
		chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
		app.layout.tab_bar_reveal_timer = 2.0
		return
	}

	target_pane := mux_feat.multiplexer_pane_at(&app.mux, mx, my)
	if target_pane == nil {
		target_pane = mux_feat.multiplexer_get_focused_pane(&app.mux)
	}

	if target_pane != nil && target_pane.session != nil {
		sess := target_pane.session
		sid := target_pane.surface_id
		g, _, parser_ptr := sess_feat.session_pane_parts(sess, sid)
		scroll_ptr := sess_feat.session_pane_scroll_offset(sess, sid)
		if g == nil || parser_ptr == nil || scroll_ptr == nil do return

		mods := sdl3.GetModState()
		is_shift := (mods & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE
		is_alt   := (mods & sdl3.KMOD_ALT)   != sdl3.KMOD_NONE
		is_ctrl  := (mods & sdl3.KMOD_CTRL)  != sdl3.KMOD_NONE

		eff_speed := app.scroll_speed if app.scroll_speed > 0.0 else 1.0
		// Bounded like the wheel steps below: a huge configured speed (JSON5
		// allows Infinity) never reaches the int conversion.
		sess.scroll_accum = clamp(sess.scroll_accum + ev.y * eff_speed, -1000, 1000)
		if abs(sess.scroll_accum) < 1.0 do return

		ticks := int(sess.scroll_accum)
		sess.scroll_accum -= f32(ticks)

		// A program tracking the mouse gets wheel reports, one on the alternate
		// screen (less, vim, man) arrow keys: the core encodes which (D7).
		if mouse_protocol_wheel_to_program(ie.wheel_modes(parser_ptr), is_shift) {
			eff_px, eff_py := pane_grid_pad(target_pane.rect, g.row_count, g.col_count, app.layout.metrics.cell_w, app.layout.metrics.cell_h, app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y)
			at, _ := mouse_protocol_event(sess, .Wheel, 0, mx, my, target_pane.rect, app.layout.metrics.cell_w, app.layout.metrics.cell_h, eff_px, eff_py, 1.0 if ticks > 0 else -1.0, is_shift, is_alt, is_ctrl, sid)
			_ = sess_feat.session_send_input(sess, sid, ss.Wheel_Input{steps = i16(clamp(ticks, -1000, 1000)), col = at.col, row = at.row, px = at.px, py = at.py, mods = at.mods})
		} else {
			// In normal screen (shell CLI output), scroll viewport into scrollback history
			scroll_ptr^ = clamp(scroll_ptr^ + ticks, 0, g.history_count)
			// At the end of what the viewer holds, a state-sync session fetches more.
			if sid == 0 && scroll_ptr^ == g.history_count do sess_feat.session_request_history(sess)
			if app.mouse.is_down && app.mouse.button == sdl3.BUTTON_LEFT {
				mouse_on_motion(&app.mouse, app.mouse.pos, target_pane.rect, sess, scroll_ptr^, sid)
			}
		}
	}
}

app_handle_text_input :: proc(app: ^Term_App, text: string) {
	if app.quit.dialog.anim.visible || app.takeover.anim.visible do return // modal: typing never reaches a pane
	if app.suppress_text_input {
		app.suppress_text_input = false
		return
	}
	if app.search.active {
		app_search_append(app, text)
	} else if app.layout.tab_rename.active {
		text_input_insert(&app.layout.tab_rename.input, text)
		chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	} else if app.cmd_center.visible {
		command_center_handle_text(&app.cmd_center, text, app_command_center_sources(app))
	} else {
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil && p.session != nil {
			if app.mouse.selection.active {
				mouse_clear_selection(&app.mouse)
			}
			if scroll_ptr := sess_feat.session_pane_scroll_offset(p.session, p.surface_id); scroll_ptr != nil {
				scroll_ptr^ = 0
			}
			_ = sess_feat.session_send_input(p.session, p.surface_id, ss.Raw_Input{bytes = transmute([]u8)text})
			app_automation_note_input(app, p.session)
		}
	}
}

app_handle_key_down :: proc(app: ^Term_App, ev: sdl3.KeyboardEvent) {
	if quit_dialog_handle_key(app, ev.key) || takeover_dialog_handle_key(app, ev.key) {
		chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
		return
	}
	if app.search.active {
		switch ev.key {
		case sdl3.K_ESCAPE:
			app_search_close(app)
			return
		case sdl3.K_RETURN, sdl3.K_KP_ENTER:
			app_search_step(app, (ev.mod & sdl3.KMOD_SHIFT) == sdl3.KMOD_NONE)
			return
		}
		if app_search_handle_key(app, ev.key, ev.mod) {
			return
		}
	}

	if app.layout.tab_rename.active {
		switch ev.key {
		case sdl3.K_RETURN, sdl3.K_KP_ENTER:
			app_tab_commit_rename(app)
			return
		case sdl3.K_ESCAPE:
			app_tab_cancel_rename(app)
			return
		}
		changed, handled := text_input_handle_key(&app.layout.tab_rename.input, ev.key, ev.mod)
		if changed {
			chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
		}
		if handled do return
	}

	if tab_drag_is_active(&app.layout) && ev.key == sdl3.K_ESCAPE { // gitleaks:allow (sdl3 key code)
		app_tab_cancel_drag(app)
		return
	}

	if app.cmd_center.visible {
		res := command_center_handle_key(&app.cmd_center, ev.key, ev.mod, app_command_center_sources(app))
		if res.handled {
			app_apply_command_center_result(app, res)
			return
		}
	}

	// Escape clears text selection if active
	if ev.key == sdl3.K_ESCAPE && app.mouse.selection.active { // gitleaks:allow (sdl3 key code)
		mouse_clear_selection(&app.mouse)
		return
	}

	is_shift := (ev.mod & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE

	// If text selection is active, pressing an unshifted arrow key deselects
	if app.mouse.selection.active && !is_shift {
		switch ev.key {
		case sdl3.K_LEFT, sdl3.K_RIGHT, sdl3.K_UP, sdl3.K_DOWN:
			mouse_clear_selection(&app.mouse)
		}
	}

	p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	in_alt_screen := term_focused_in_alt_screen(&app.mux)

	path_buf: [3]keymap.Scope
	path := term_focus_path(in_alt_screen, &path_buf)
	res := keymap.resolve(&app.km, &app.key_resolver, path, key_event_from_sdl(ev))

	switch res.kind {
	case .Command:
		if act, ok := command_to_action(res.command); ok {
			app_execute_action(app, act)
		}
	case .Pending, .Unbound, .Discarded, .Ignored_Repeat:
		// Consumed by keymap; send nothing to the PTY.
	case .Unhandled:
		if p == nil || p.session == nil do return
		kev, _, encoded := _encode_sdl_key(p.session, ev, .Repeat if ev.repeat else .Press, p.surface_id, config_resolve_kitty_super_keys(&app.config))
		if !encoded do return
		if app.mouse.selection.active {
			mouse_clear_selection(&app.mouse)
		}
		if scroll_ptr := sess_feat.session_pane_scroll_offset(p.session, p.surface_id); scroll_ptr != nil {
			scroll_ptr^ = 0
		}
		_ = sess_feat.session_send_input(p.session, p.surface_id, kev)
		app_automation_note_input(app, p.session)
		// A keystroke that SDL also reports as TEXT_INPUT must not be
		// delivered twice: Option combos arrive as ESC+char and, under the
		// Kitty "report all keys" flag, plain printable keys arrive as
		// CSI u while the platform still emits the character as text.
		if kev.mods & {.Super, .Ctrl} == {} && ie.key_is_printable(kev) {
			app.suppress_text_input = true
		}
	}
}

// _encode_sdl_key encodes an SDL key for the target pane's parser, with the modes
// it asked for (DECCKM, Kitty keyboard flags, modifyOtherKeys).
@(private = "file")
_encode_sdl_key :: proc(sess: ^sess_feat.Terminal_Session, ev: sdl3.KeyboardEvent, kind: ie.Key_Event_Kind, surface_id: u16 = 0, kitty_super_keys: bool = false) -> (kev: ie.Key_Event, res: ie.Encoded, ok: bool) {
	modes, modes_ok := sess_feat.session_pane_key_modes(sess, surface_id)
	if !modes_ok do return {}, {}, false
	modes.kitty_super_keys = kitty_super_keys
	kev = sdl_key_event(ev.key, ev.mod, kind) or_return
	kev.kitty_super_keys = kitty_super_keys
	sdl_key_layout(&kev, ev.scancode, ev.mod)
	res = ie.encode_key(kev, modes) or_return
	return kev, res, true
}

// app_handle_key_up reports key releases when the application enabled the Kitty
// keyboard protocol's event-type reporting.
app_handle_key_up :: proc(app: ^Term_App, ev: sdl3.KeyboardEvent) {
	p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	if p == nil || p.session == nil do return

	// encode_key reports a release only under Kitty event-type reporting and
	// never for keys sent as legacy bytes (they have no event field).
	kev, _, encoded := _encode_sdl_key(p.session, ev, .Release, p.surface_id, config_resolve_kitty_super_keys(&app.config))
	if !encoded do return
	_ = sess_feat.session_send_input(p.session, p.surface_id, kev)
}

// app_update_hyperlink_hover synchronizes the OSC 8 hover highlight and mouse
// cursor against the pointer's position and the Cmd modifier state.
// - Background tint: shows whenever hovering over a link (plain hover OR Cmd+hover).
// - Mouse cursor: changes to Hand (Pointer) / Not_Allowed ONLY when Cmd is held!
app_update_hyperlink_hover :: proc(app: ^Term_App) -> bool {
	if app == nil do return false
	mods := sdl3.GetModState()
	is_cmd := (mods & sdl3.KMOD_GUI) != sdl3.KMOD_NONE
	is_shift := (mods & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE
	mx, my := app.mouse.pos.x, app.mouse.pos.y

	hovered_pane := mux_feat.multiplexer_pane_at(&app.mux, mx, my)

	new_hover: Hyperlink_Hover
	if !app.mouse.is_down && hovered_pane != nil && hovered_pane.kind == .Terminal && hovered_pane.session != nil {
		new_hover = app_hyperlink_highlight(app, mx, my)
	}

	changed := (app.mouse.hover_link != new_hover)
	app.mouse.hover_link = new_hover

	if hovered_pane != nil && hovered_pane.kind == .Terminal && hovered_pane.session != nil {
		if is_cmd && new_hover.active {
			app_set_mouse_cursor(.Not_Allowed if new_hover.blocked else .Pointer)
		} else {
			app_set_mouse_cursor(hl.model_mouse_cursor(hovered_pane.session, is_shift))
		}
	} else {
		app_set_mouse_cursor(.Default)
	}

	return changed
}

app_handle_drop_position :: proc(app: ^Term_App, drop: sdl3.DropEvent) {
	if app == nil || !app.drop_effect.enabled do return
	ratio := app.window.pixel_ratio
	mx := f32(drop.x) * ratio
	my := f32(drop.y) * ratio

	target_pane := mux_feat.multiplexer_pane_at(&app.mux, mx, my)
	if target_pane == nil do target_pane = mux_feat.multiplexer_get_focused_pane(&app.mux)
	p_id := target_pane.id if target_pane != nil else 0
	p_rect := target_pane.rect if target_pane != nil else [4]f32{0, 0, app.layout.screen_w, app.layout.screen_h}
	drop_effect_on_drag_pos(&app.drop_effect, {mx, my}, p_id, p_rect)
	chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
}

app_handle_drop_file :: proc(app: ^Term_App, drop: sdl3.DropEvent, is_text: bool = false) {
	if app == nil do return
	ratio := app.window.pixel_ratio
	mx := f32(drop.x) * ratio
	my := f32(drop.y) * ratio

	target_pane := mux_feat.multiplexer_pane_at(&app.mux, mx, my)
	if target_pane == nil do target_pane = mux_feat.multiplexer_get_focused_pane(&app.mux)
	if target_pane != nil {
		mux_feat.multiplexer_focus_pane(&app.mux, target_pane.id)
	}
	p_id := target_pane.id if target_pane != nil else 0
	p_rect := target_pane.rect if target_pane != nil else [4]f32{0, 0, app.layout.screen_w, app.layout.screen_h}
	drop_effect_on_drop(&app.drop_effect, {mx, my}, p_id, p_rect)

	if target_pane != nil && target_pane.session != nil && drop.data != nil {
		raw_data := string(drop.data)
		payload := escape_shell_path(raw_data, context.temp_allocator) if !is_text else raw_data
		if len(payload) > 0 {
			_ = sess_feat.session_send_input(target_pane.session, target_pane.surface_id, ss.Paste_Input{text = payload})
		}
	}
	if app.drop_effect.enabled {
		chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	}
}

app_wakeup_callback :: proc "contextless" (user_data: rawptr) {
	if user_data == nil do return
	app := (^Term_App)(user_data)
	if !intrinsics.atomic_exchange_explicit(&app.wakeup_pending, true, .Acq_Rel) {
		ev: sdl3.Event
		ev.type = .USER
		_ = sdl3.PushEvent(&ev)
	}
}

app_compute_wait_timeout_ms :: proc(app: ^Term_App, non_blocking: bool) -> i32 {
	if app == nil || non_blocking do return 0
	if intrinsics.atomic_load_explicit(&app.wakeup_pending, .Acquire) do return 0
	if app.last_frame_acquire_failed do return FRAME_TICK_MS
	if app.composer.sched.force_next || app.composer.sched.damage_pending do return 0
	if app_needs_animation(app) || _app_any_pane_sync_output(app) do return FRAME_TICK_MS
	if len(app.diag.grid_dump_dir) > 0 do return 16

	timeout_ms := app_quit_wait_ms(app)
	// A lost peer's client tries to link again on time (client_set_retry).
	if retry := client_feat.client_set_retry_wait_ms(&app.clients); retry >= 0 && (timeout_ms < 0 || retry < timeout_ms) {
		timeout_ms = max(1, retry)
	}
	if app.layout.is_fullscreen && app.layout.tab_bar_reveal_timer > 0.0 {
		reveal_ms := max(1, i32(app.layout.tab_bar_reveal_timer * 1000.0) + 1)
		if timeout_ms < 0 || reveal_ms < timeout_ms do timeout_ms = reveal_ms
	}

	if app.composer.sched.next_deadline > 0 {
		now_ns := u64(time.duration_nanoseconds(time.since(app.start_time)))
		if now_ns >= app.composer.sched.next_deadline do return 0
		rem_ms := max(1, i32((app.composer.sched.next_deadline - now_ns + 999_999) / 1_000_000))
		if timeout_ms < 0 || rem_ms < timeout_ms {
			timeout_ms = rem_ms
		}
	}
	return timeout_ms
}

App_Event_Dirty :: struct {
	term:   bool,
	chrome: bool,
}

app_process_events :: proc(app: ^Term_App, non_blocking: bool = false) -> (dirty: App_Event_Dirty) {
	ev: sdl3.Event
	timeout_ms := app_compute_wait_timeout_ms(app, non_blocking)
	if timeout_ms == 0 {
		if !sdl3.PollEvent(&ev) {
			intrinsics.atomic_store_explicit(&app.wakeup_pending, false, .Release)
			return {}
		}
	} else if timeout_ms < 0 {
		if !sdl3.WaitEvent(&ev) {
			intrinsics.atomic_store_explicit(&app.wakeup_pending, false, .Release)
			return {}
		}
	} else {
		if !sdl3.WaitEventTimeout(&ev, timeout_ms) {
			intrinsics.atomic_store_explicit(&app.wakeup_pending, false, .Release)
			return {}
		}
	}
	intrinsics.atomic_store_explicit(&app.wakeup_pending, false, .Release)

	for {
		app.window_visible = app_window_visible_after(app.window_visible, ev.type)
		#partial switch ev.type {
		case .QUIT, .WINDOW_CLOSE_REQUESTED:
			dirty.chrome = true
			app_request_quit_flow(app)
		case .WINDOW_FOCUS_GAINED:
			app.window_focused = true
			cursor_reset_blink(&app.cursor, u64(time.duration_nanoseconds(time.since(app.start_time))))
			pane := mux_feat.multiplexer_get_focused_pane(&app.mux)
			if pane != nil && pane.session != nil {
				mouse_protocol_report_focus(pane.session, true, pane.surface_id)
			}
			dirty.term = true
			dirty.chrome = true
		case .WINDOW_MOUSE_LEAVE:
			if app_handle_mouse_leave(app) {
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				dirty.chrome = true
			}
		case .WINDOW_FOCUS_LOST:
			app.window_focused = false
			keymap.resolver_reset(&app.key_resolver)
			pane := mux_feat.multiplexer_get_focused_pane(&app.mux)
			if pane != nil && pane.session != nil {
				mouse_protocol_report_focus(pane.session, false, pane.surface_id)
			}
			if app.mouse.hover_link.active {
				dirty.term = true
			}
			if app.layout.tab_bar_hover.kind != .None {
				app.layout.tab_bar_hover = {kind = .None, tab_idx = -1}
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				dirty.chrome = true
			}
			if tab_drag_is_active(&app.layout) {
				app_tab_cancel_drag(app)
			}
			if app.layout.tab_rename.active {
				app_tab_commit_rename(app)
			}
			app.mouse.hover_link = {}
			divider_anim_on_mouse_leave(&app.divider_anim)
			app_set_mouse_cursor(.Default)
			plat_win.platform_set_window_movable(app.window.handle, true)
			dirty.term = true
		case .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_RESIZED, .WINDOW_EXPOSED, .WINDOW_LEAVE_FULLSCREEN, .WINDOW_ENTER_FULLSCREEN, .WINDOW_RESTORED:
			sdl3.FlushEvents(sdl3.EventType.WINDOW_RESIZED, sdl3.EventType.WINDOW_PIXEL_SIZE_CHANGED)
			if app_handle_window_resize(app) || ev.type == .WINDOW_EXPOSED || ev.type == .WINDOW_RESTORED {
				dirty.term = true
				dirty.chrome = true
			}
		case .MOUSE_MOTION:
			ratio := app.window.pixel_ratio
			mx := f32(ev.motion.x) * ratio
			my := f32(ev.motion.y) * ratio
			prev_mouse_y := app.layout.mouse_y
			app.layout.mouse_y = my
			app.mouse.pos = {mx, my}
			if app.layout.is_fullscreen && ((prev_mouse_y <= app.layout.metrics.auto_hide_trigger_y) != (my <= app.layout.metrics.auto_hide_trigger_y)) {
				dirty.chrome = true
			}

			if app.quit.dialog.anim.visible {
				if app.layout.tab_bar_hover.kind != .None {
					app.layout.tab_bar_hover = {kind = .None, tab_idx = -1}
					chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
					dirty.chrome = true
				}
				if quit_dialog_handle_motion(app, mx, my) {
					chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
					dirty.chrome = true
				}
				if !sdl3.PollEvent(&ev) do break
				continue
			}
			if app.cmd_center.visible {
				if app.layout.tab_bar_hover.kind != .None {
					app.layout.tab_bar_hover = {kind = .None, tab_idx = -1}
					chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
					dirty.chrome = true
				}
				if command_center_handle_motion(&app.cmd_center, &app.chrome_view.scene, mx, my) {
					chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
					dirty.chrome = true
				}
				if !sdl3.PollEvent(&ev) do break
				continue
			}

			new_tb_hover, in_tb := _scene_tab_bar_hit(&app.chrome_view, mx, my)
			app.layout.tab_bar_hovered = in_tb
			if new_tb_hover != app.layout.tab_bar_hover {
				app.layout.tab_bar_hover = new_tb_hover
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				dirty.chrome = true
			}

			// If mouse is over interactive tab elements or active drag, disable window dragging so tab dragging works
			is_interactive := (in_tb && new_tb_hover.kind != .None) || tab_drag_is_active(&app.layout)
			plat_win.platform_set_window_movable(app.window.handle, !is_interactive)

			// Tab dragging and spatial reordering / dock split / detach
			if app.layout.tab_drag.phase != .Idle && app.layout.tab_drag.phase != .Fly_Back {
				if app_tab_drag_motion(app, mx, my, ratio) {
					dirty.chrome = true
				}
			}

			// A0. Dragging the scrollback thumb
			if scrollbar_drag_active(app) {
				dirty.chrome = true
				if pane := mux_feat.multiplexer_get_pane(&app.mux, app.mouse.scrollbar_pane_id); pane != nil {
					scrollbar_update_drag(app, pane, my)
					chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
					dirty.term = true
				}
				if !sdl3.PollEvent(&ev) do break
				continue
			}

			// A. If dragging split divider, dynamically update partition ratio
			if app.mouse.is_dragging_divider && app.mouse.drag_split_node != nil {
				dirty.chrome = true
				dirty.term = true
				node := app.mouse.drag_split_node
				scale := app.layout.metrics.scale
				gap := app.layout.metrics.pane_gap

				if node.kind == .Horizontal {
					app_set_mouse_cursor(.Col_Resize)
					avail_w := max(1.0, node.rect[2] - gap)
					new_left_w := mx - node.rect[0] - gap * 0.5
					new_ratio := new_left_w / avail_w
					min_ratio := clamp((60.0 * scale) / avail_w, 0.05, 0.45)
					max_ratio := 1.0 - min_ratio
					node.ratio = clamp(new_ratio, min_ratio, max_ratio)
					divider_anim_on_drag(&app.divider_anim, node, my, scale)
				} else if node.kind == .Vertical {
					app_set_mouse_cursor(.Row_Resize)
					avail_h := max(1.0, node.rect[3] - gap)
					new_top_h := my - node.rect[1] - gap * 0.5
					new_ratio := new_top_h / avail_h
					min_ratio := clamp((40.0 * scale) / avail_h, 0.05, 0.45)
					max_ratio := 1.0 - min_ratio
					node.ratio = clamp(new_ratio, min_ratio, max_ratio)
					divider_anim_on_drag(&app.divider_anim, node, mx, scale)
				}

				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				if !sdl3.PollEvent(&ev) do break
				continue
			}

			// A1. Scrollbar hover highlight
			hovered_sb: u32 = 0
			if pane := scrollbar_hit_pane(app, mx, my); pane != nil do hovered_sb = pane.id
			if hovered_sb != app.mouse.hovered_scrollbar {
				app.mouse.hovered_scrollbar = hovered_sb
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				dirty.chrome = true
			}

			// B. If not dragging, perform hover test on split dividers for cursor & grip highlight
			prev_hovered := app.mouse.hovered_split_node
			app.mouse.hovered_split_node = nil
			divider_cursor_handled := false
			_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
			if active_tab != nil && active_tab.split_tree != nil {
				if split_node, ok := _scene_divider_hit(&app.chrome_view, mx, my); ok {
					app.mouse.hovered_split_node = split_node
					app.mouse.hovered_is_horiz = (split_node.kind == .Horizontal)
					cur := cursor.Mouse_Cursor.Col_Resize if split_node.kind == .Horizontal else cursor.Mouse_Cursor.Row_Resize
					app_set_mouse_cursor(cur)
					divider_cursor_handled = true
					if prev_hovered != split_node {
						chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
						dirty.chrome = true
					}
				}
				divider_anim_on_mouse_move(&app.divider_anim, active_tab.split_tree, {mx, my}, app.mouse.hovered_split_node, app.layout.metrics.scale)
			} else {
				divider_anim_on_mouse_leave(&app.divider_anim)
			}
			if prev_hovered != nil && app.mouse.hovered_split_node == nil {
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				dirty.chrome = true
			}

			if app.mouse.hovered_split_node != nil {
				if !sdl3.PollEvent(&ev) do break
				continue
			}

			mods := sdl3.GetModState()
			is_shift := (mods & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE
			is_alt   := (mods & sdl3.KMOD_ALT)   != sdl3.KMOD_NONE
			is_ctrl  := (mods & sdl3.KMOD_CTRL)  != sdl3.KMOD_NONE

			hovered_pane := mux_feat.multiplexer_pane_at(&app.mux, mx, my)

			// C. Autonomous Cursor Determination: Chrome View -> Hyperlink (Cmd-gated) -> Terminal/Session -> Window Default
			if !divider_cursor_handled {
				if cur, handled := chrome_view_cursor(&app.chrome_view, &app.layout, &app.tabs_mgr, &app.cmd_center, {mx, my}, &app.session_reg); handled {
					if app.mouse.hover_link.active do dirty.term = true
					app.mouse.hover_link = {}
					app_set_mouse_cursor(cur)
				} else if hovered_pane != nil {
					if hovered_pane.kind == .Terminal && hovered_pane.session != nil {
						if app_update_hyperlink_hover(app) do dirty.term = true
					} else {
						if app.mouse.hover_link.active do dirty.term = true
						app.mouse.hover_link = {}
						app_set_mouse_cursor(.Default)
					}
				} else {
					if app.mouse.hover_link.active do dirty.term = true
					app.mouse.hover_link = {}
					app_set_mouse_cursor(.Default)
				}
			}

			pane := hovered_pane if hovered_pane != nil else mux_feat.multiplexer_get_focused_pane(&app.mux)
			pane_rect := pane.rect if pane != nil else [4]f32{0, 0, 0, 0}
			sess := pane.session if pane != nil else nil
			sid := pane.surface_id if pane != nil else u16(0)
			scroll_ptr := sess_feat.session_pane_scroll_offset(sess, sid)
			scroll_off := scroll_ptr^ if scroll_ptr != nil else 0

			// Report mouse motion only to the focused pane when hovered or when dragging within it
			if pane != nil && pane.is_focused && mouse_protocol_should_handle(sess, is_shift, sid) {
				// The tracking mode (?1002 drag / ?1003 any motion) decides what is reported.
				btn := app.mouse.button if app.mouse.is_down else u8(0)
				g, _, _ := sess_feat.session_pane_parts(sess, sid)
				eff_px, eff_py := pane_grid_pad(pane_rect, g.row_count if g != nil else 1, g.col_count if g != nil else 1, app.layout.metrics.cell_w, app.layout.metrics.cell_h, app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y)
				if mev, ok := mouse_protocol_event(sess, .Motion, btn, mx, my, pane_rect, app.layout.metrics.cell_w, app.layout.metrics.cell_h, eff_px, eff_py, 0.0, is_shift, is_alt, is_ctrl, sid); ok {
					_ = sess_feat.session_send_input(sess, sid, mev)
				}
			} else {
				prev_sel := app.mouse.selection
				mouse_on_motion(&app.mouse, {mx, my}, pane_rect, sess, scroll_off, sid)
				if app.mouse.selection != prev_sel {
					dirty.term = true
				}
			}
		case .MOUSE_BUTTON_DOWN:
			dirty.chrome = true
			dirty.term = true
			app_handle_mouse_button_down(app, ev.button)
		case .MOUSE_BUTTON_UP:
			dirty.chrome = true
			dirty.term = true
			if app.layout.tab_drag.phase != .Idle && app.layout.tab_drag.phase != .Fly_Back {
				ratio := app.window.pixel_ratio
				mx := f32(ev.button.x) * ratio
				my := f32(ev.button.y) * ratio
				if app_tab_drag_release(app, mx, my, ratio) {
					dirty.chrome = true
				}
			}
			plat_win.platform_set_window_movable(app.window.handle, true)
			if scrollbar_drag_active(app) {
				scrollbar_end_drag(app)
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
			}
			if app.mouse.is_dragging_divider {
				app.mouse.is_dragging_divider = false
				app.mouse.drag_split_node = nil
				mouse_on_button_up(&app.mouse, u8(ev.button.button))
				if app.mouse.hovered_split_node != nil {
					shape := cursor.Mouse_Cursor.Col_Resize if app.mouse.hovered_is_horiz else cursor.Mouse_Cursor.Row_Resize
					app_set_mouse_cursor(shape)
				} else {
					app_set_mouse_cursor(.Default)
				}
				mx := f32(ev.button.x) * app.window.pixel_ratio
				my := f32(ev.button.y) * app.window.pixel_ratio
				_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
				if active_tab != nil && active_tab.split_tree != nil {
					divider_anim_on_mouse_move(&app.divider_anim, active_tab.split_tree, {mx, my}, app.mouse.hovered_split_node, app.layout.metrics.scale)
				} else {
					divider_anim_on_mouse_leave(&app.divider_anim)
				}
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
				if !sdl3.PollEvent(&ev) do break
				continue
			}

			pane := mux_feat.multiplexer_get_focused_pane(&app.mux)
			ratio := app.window.pixel_ratio
			mx := f32(ev.button.x) * ratio
			my := f32(ev.button.y) * ratio
			mods := sdl3.GetModState()
			is_shift := (mods & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE
			is_alt   := (mods & sdl3.KMOD_ALT)   != sdl3.KMOD_NONE
			is_ctrl  := (mods & sdl3.KMOD_CTRL)  != sdl3.KMOD_NONE
			if pane != nil && mouse_protocol_should_handle(pane.session, is_shift, pane.surface_id) {
				g, _, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id)
				eff_px, eff_py := pane_grid_pad(pane.rect, g.row_count if g != nil else 1, g.col_count if g != nil else 1, app.layout.metrics.cell_w, app.layout.metrics.cell_h, app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y)
				if mev, ok := mouse_protocol_event(pane.session, .Release, u8(ev.button.button), mx, my, pane.rect, app.layout.metrics.cell_w, app.layout.metrics.cell_h, eff_px, eff_py, 0.0, is_shift, is_alt, is_ctrl, pane.surface_id); ok {
					_ = sess_feat.session_send_input(pane.session, pane.surface_id, mev)
				}
			}
			mouse_on_button_up(&app.mouse, u8(ev.button.button))
		case .MOUSE_WHEEL:
			dirty.term = true
			dirty.chrome = true
			app_handle_mouse_wheel(app, ev.wheel)
		case .TEXT_INPUT:
			dirty.term = true
			dirty.chrome = true
			cursor_reset_blink(&app.cursor, u64(time.duration_nanoseconds(time.since(app.start_time))))
			diagnostics_text(&app.diag, string(ev.text.text))
			app_handle_text_input(app, string(ev.text.text))
		case .KEY_DOWN:
			dirty.term = true
			dirty.chrome = true
			cursor_reset_blink(&app.cursor, u64(time.duration_nanoseconds(time.since(app.start_time))))
			diagnostics_key(&app.diag, "down", ev.key)
			app_handle_key_down(app, ev.key)
			if app_update_hyperlink_hover(app) do dirty.term = true
		case .KEY_UP:
			app_handle_key_up(app, ev.key)
			if app_update_hyperlink_hover(app) do dirty.term = true
		case .DROP_BEGIN:
			dirty.chrome = true
			drop_effect_on_drag_begin(&app.drop_effect)
			if app.drop_effect.enabled {
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
			}
		case .DROP_POSITION:
			dirty.chrome = true
			app_handle_drop_position(app, ev.drop)
		case .DROP_FILE:
			dirty.chrome = true
			dirty.term = true
			app_handle_drop_file(app, ev.drop, false)
		case .DROP_TEXT:
			dirty.chrome = true
			dirty.term = true
			app_handle_drop_file(app, ev.drop, true)
		case .DROP_COMPLETE:
			dirty.chrome = true
			drop_effect_on_drag_complete(&app.drop_effect)
			if app.drop_effect.enabled {
				chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
			}
		}

		if !sdl3.PollEvent(&ev) do break
	}

	cmd_held := (sdl3.GetModState() & sdl3.KMOD_GUI) != sdl3.KMOD_NONE
	if app.layout.cmd_held != cmd_held {
		app.layout.cmd_held = cmd_held
		dirty.chrome = true
		chrome_render.chrome_renderer_mark_dirty(&app.chrome_view.rend, true)
	}

	return dirty
}
