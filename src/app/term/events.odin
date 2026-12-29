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
import contract "../../../packages/composer/backend"
import chrome_splits "../../../packages/splits"
import damage "../../../packages/vt/damage"
import ie "../../../packages/vt/input_encode"
import client_feat "../../features/session_client"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import ss "../../../packages/state_sync"
import sess_feat "../../features/session"
import hl "../../../packages/headless"

// FRAME_TICK_MS is the WaitEventTimeout wake interval: it paces cursor blink and
// top-bar animation, and bounds PTY output latency when no SDL event arrives.
FRAME_TICK_MS :: 8

// _top_bar_hit: the identity pill part under (mx, my) in physical pixels; in_bar is false outside the top bar.
@(private = "file")
_top_bar_hit :: proc(app: ^Term_App, mx, my: f32) -> (part: Gui_Pill_Part, in_bar: bool) {
	if app == nil do return .None, false
	in_bar = (!layout_bar_auto_hides(&app.layout) || app.layout.top_bar_anim_t > 0.5) && my >= 0 && my < app.layout.metrics.top_bar_height
	if !in_bar do return .None, false
	inv := 1.0 / max(f32(1.0), app.gui.density)
	return gui_pill_part_at(&app.gui.pill, mx * inv, my * inv), true
}

@(private)
_app_divider_hit :: proc(app: ^Term_App, mx, my: f32) -> (node: ^chrome_splits.Split_Node, ok: bool) {
	if app == nil || app.peek.active do return nil, false // a peek covers the dividers
	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if active_tab == nil || active_tab.split_tree == nil do return nil, false
	if p := app_pane_at(app, mx, my); p != nil && p.is_floating do return nil, false // so does a popup
	return divider_hit_at(active_tab.split_tree, mx, my, app.layout.metrics.scale)
}

app_handle_window_resize :: proc(app: ^Term_App) -> bool {
	curr_fs := plat_win.platform_is_fullscreen(app.window.handle)
	curr_fs_chrome := plat_win.platform_fullscreen_has_chrome(app.window.handle)
	fs_changed := app.layout.is_fullscreen != curr_fs || app.layout.fullscreen_has_chrome != curr_fs_chrome
	app.layout.is_fullscreen = curr_fs
	app.layout.fullscreen_has_chrome = curr_fs_chrome

	if fs_changed {
		if app.layout.is_fullscreen && !app.layout.fullscreen_has_chrome {
			// Native fullscreen without integrated chrome: hide the windowed unified NSToolbar.
			plat_win.platform_prepare_fullscreen(app.window.handle)
		} else if !app.layout.is_fullscreen {
			// Ensure unified titlebar properties stay applied on windowed return.
			plat_win.platform_setup_unified_titlebar(app.window.handle)
		}
		if !layout_bar_auto_hides(&app.layout) {
			app.layout.top_bar_anim_t = 1.0
		}
		app_apply_backdrop(app)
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
		app_mark_chrome_dirty(app)
		gui_host_resize(&app.gui, app_gui_window(app))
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
	app_mark_chrome_dirty(app)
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
			app_see_active_tab(app)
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
	_ = mouse_take_ignored_press(&app.mouse, ev.button) // its release never came here

	if app.quit.dialog.anim.visible || app.takeover.anim.visible || app.cmd_center.visible {
		return
	}

	// Empty top bar space: window drag and double-click maximize (pill clicks are handled by gui_host).
	if !app.layout.is_fullscreen && my >= 0 && my < app.layout.metrics.top_bar_height {
		if ev.button == sdl3.BUTTON_LEFT {
			plat_win.platform_set_window_movable(app.window.handle, true)
			if ev.clicks == 2 {
				plat_win.platform_toggle_maximize(app.window.handle)
			}
		}
		return
	}

	// Below top bar (terminal content, dividers, scrollbars): never let AppKit drag the window.
	plat_win.platform_set_window_movable(app.window.handle, false)

	// 1. Right-click on pane opens native macOS NSMenu
	if ev.button == sdl3.BUTTON_RIGHT {
		if p := app_pane_at(app, mx, my); p != nil {
			if !mux_feat.multiplexer_pane_takes_input(p) { // the menu acts on the focused pane, not on this one
				mouse_ignore_press(&app.mouse, ev.button)
				return
			}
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
			if active_tab != nil && !app.peek.active do active_tab.active_pane_id = p.id
		}
		app_show_pane_context_menu(app, mx, my)
		return
	}

	// 2. Scrollbar thumb drag (scrollback) takes precedence over selection.
	if ev.button == sdl3.BUTTON_LEFT {
		if pane := scrollbar_hit_pane(app, mx, my); pane != nil {
			if scrollbar_begin_drag(app, pane, my) {
				app_mark_chrome_dirty(app)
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
		if split_node, ok := _app_divider_hit(app, mx, my); ok {
			app.mouse.is_dragging_divider = true
			app.mouse.drag_split_node = split_node
			app.mouse.is_down = true
			app.mouse.button = u8(ev.button)
			shape := cursor.Mouse_Cursor.Col_Resize if (split_node.kind == .Horizontal) else cursor.Mouse_Cursor.Row_Resize
			app_set_mouse_cursor(shape)
			axis_pos := my if (split_node.kind == .Horizontal) else mx
			divider_anim_on_drag(&app.divider_anim, split_node, axis_pos, app.layout.metrics.scale)
			app_mark_chrome_dirty(app)
			return
		}
	}

	// Focus clicked pane & initiate selection or mouse reporting
	if p := app_pane_at(app, mx, my); p != nil {
		if !mux_feat.multiplexer_pane_takes_input(p) {
			mouse_ignore_press(&app.mouse, ev.button)
			return
		}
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
		if active_tab != nil && !app.peek.active {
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

// app_handle_mouse_leave clears the top bar hover when the pointer leaves the
// window: no motion event follows, so the pill would stay highlighted.
app_handle_mouse_leave :: proc(app: ^Term_App) -> (changed: bool) {
	changed = app.layout.pill_hover != .None || app.layout.top_bar_hovered
	app.layout.pill_hover = .None
	app.layout.top_bar_hovered = false
	return
}

app_handle_mouse_wheel :: proc(app: ^Term_App, ev: sdl3.MouseWheelEvent) {
	if app.quit.dialog.anim.visible || app.cmd_center.visible do return
	ratio := app.window.pixel_ratio
	mx := ev.mouse_x * ratio
	my := ev.mouse_y * ratio

	// The top bar has nothing to scroll; a wheel over it must not scroll a pane either.
	if (!layout_bar_auto_hides(&app.layout) || app.layout.top_bar_anim_t > 0.5) && my <= app.layout.metrics.top_bar_height {
		return
	}

	target_pane := app_pane_at(app, mx, my)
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
			if !mux_feat.multiplexer_pane_takes_input(target_pane) do return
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

app_handle_text_editing :: proc(app: ^Term_App, ev: sdl3.TextEditingEvent) {
	if app == nil do return
	if app.quit.dialog.anim.visible || app.takeover.anim.visible || app.cmd_center.visible do return
	text := string(ev.text)
	if len(text) > 0 {
		// Never let an earlier non-IME suppress_text_input drop the upcoming IME commit.
		app.suppress_text_input = false
	}
	if ime_on_editing(&app.ime, text, ev.start, ev.length) {
		app_mark_chrome_dirty(app)
	}
}

app_handle_text_input :: proc(app: ^Term_App, text: string, timestamp: u64 = 0) {
	if app.quit.dialog.anim.visible || app.takeover.anim.visible do return // modal: typing never reaches a pane
	was_composing := ime_on_commit(&app.ime, timestamp)
	if was_composing {
		app.suppress_text_input = false
		app_mark_chrome_dirty(app)
	} else if app.suppress_text_input {
		app.suppress_text_input = false
		return
	}
	if app.cmd_center.visible {
		command_center_handle_text(&app.cmd_center, text)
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
	// Reset any stale suppress flag from a previous keystroke whose TEXT_INPUT never fired.
	app.suppress_text_input = false
	if quit_dialog_handle_key(app, ev.key) || takeover_dialog_handle_key(app, ev.key) {
		app_mark_chrome_dirty(app)
		return
	}
	if ime_should_consume_key(&app.ime, ev) {
		return
	}
	if pressed := key_event_from_sdl(ev); app.peek.active && (keymap.Chord{pressed.key, pressed.mods}) == PEEK_CLOSE_CHORD {
		app_peek_close(app)
		return
	}
	if app.settings.open && ev.key == sdl3.K_ESCAPE { // gitleaks:allow (sdl3 key code)
		settings_close(&app.settings)
		app_mark_chrome_dirty(app)
		return
	}
	if app.search.active && ev.key == sdl3.K_ESCAPE { // gitleaks:allow (sdl3 key code)
		app_search_close(app)
		return
	}

	if app.cmd_center.visible {
		res := command_center_handle_key(&app.cmd_center, ev.key, ev.mod)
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
	if app == nil || app.gui.pointer_inside do return false // the gui covers the link
	mods := sdl3.GetModState()
	is_cmd := (mods & sdl3.KMOD_GUI) != sdl3.KMOD_NONE
	is_shift := (mods & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE
	mx, my := app.mouse.pos.x, app.mouse.pos.y

	hovered_pane := app_pane_at(app, mx, my)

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

// _drop_target: the pane under the pointer, or the focused one when there is none that takes input.
@(private = "file")
_drop_target :: proc(app: ^Term_App, mx, my: f32) -> ^mux_feat.Pane_Entry {
	if p := app_pane_at(app, mx, my); mux_feat.multiplexer_pane_takes_input(p) do return p
	return mux_feat.multiplexer_get_focused_pane(&app.mux)
}

app_handle_drop_position :: proc(app: ^Term_App, drop: sdl3.DropEvent) {
	if app == nil || !app.drop_effect.enabled do return
	ratio := app.window.pixel_ratio
	mx := f32(drop.x) * ratio
	my := f32(drop.y) * ratio

	target_pane := _drop_target(app, mx, my)
	p_id := target_pane.id if target_pane != nil else 0
	p_rect := target_pane.rect if target_pane != nil else [4]f32{0, 0, app.layout.screen_w, app.layout.screen_h}
	drop_effect_on_drag_pos(&app.drop_effect, {mx, my}, p_id, p_rect)
	app_mark_chrome_dirty(app)
}

app_handle_drop_file :: proc(app: ^Term_App, drop: sdl3.DropEvent, is_text: bool = false) {
	if app == nil do return
	ratio := app.window.pixel_ratio
	mx := f32(drop.x) * ratio
	my := f32(drop.y) * ratio

	target_pane := _drop_target(app, mx, my)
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
		app_mark_chrome_dirty(app)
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
	if layout_bar_auto_hides(&app.layout) && app.layout.top_bar_reveal_timer > 0.0 {
		reveal_ms := max(1, i32(app.layout.top_bar_reveal_timer * 1000.0) + 1)
		if timeout_ms < 0 || reveal_ms < timeout_ms do timeout_ms = reveal_ms
	}
	if gui_ms := app_gui_wait_ms(app); gui_ms >= 0 && (timeout_ms < 0 || gui_ms < timeout_ms) {
		timeout_ms = gui_ms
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

// app_gui_event offers ev to the gui, which is on top of everything. True when the gui took
// it. The gui asks for its own frames; dirty is set only for what changes below it.
app_gui_event :: proc(app: ^Term_App, ev: ^sdl3.Event, dirty: ^App_Event_Dirty) -> bool {
	// The text of a key that a pane already got; app_handle_text_input drops it.
	if ev.type == .TEXT_INPUT && app.suppress_text_input do return false

	was_inside := app.gui.pointer_inside
	pane_holds_pointer := app.mouse.is_down || app.mouse.is_dragging_divider || scrollbar_drag_active(app)
	if !gui_host_event(&app.gui, ev, pane_holds_pointer) do return false

	if ev.type == .MOUSE_MOTION {
		app.mouse.pos = {ev.motion.x, ev.motion.y} * app.window.pixel_ratio
		app.layout.mouse_y = app.mouse.pos.y
		if layout_bar_auto_hides(&app.layout) do dirty.chrome = true // the top bar hides by mouse_y
	}
	if app.gui.pointer_inside && !was_inside {
		_ = app_handle_mouse_leave(app)
		app.mouse.hover_link = {}
		app.mouse.hovered_split_node = nil
		app.mouse.hovered_scrollbar = 0
		divider_anim_on_mouse_leave(&app.divider_anim)
		// A drag on a widget must not move the window. Motion below the gui turns it on again.
		plat_win.platform_set_window_movable(app.window.handle, false)
		app_mark_chrome_dirty(app)
		dirty.term = true
		dirty.chrome = true
	}
	return true
}

// app_run_gui_actions runs what was done in the Overview and on a peek's sheet, and the
// shortcuts pressed while the gui had the keys.
app_run_gui_actions :: proc(app: ^Term_App) -> (ran: bool) {
	ran = app_overview_run(app)
	if app_peek_run(app) do ran = true
	if act := app.gui.pill_action; act != .None {
		app.gui.pill_action = .None
		app_execute_action(app, act)
		ran = true
	}
	if app.gui.pill_menu {
		app.gui.pill_menu = false
		pos := app.gui.pill_menu_pos * app.gui.density
		app_show_tab_context_menu(app, app.tabs_mgr.active_idx, pos.x, pos.y)
		ran = true
	}
	if tb := app.gui.top_bar_res; gui_host_top_bar_has_pending(&app.gui) {
		app.gui.top_bar_res = {}
		if tb.select_group_id != 0 {
			target_idx := -1
			if g := tabs_feat.tabs_manager_find_group(&app.tabs_mgr, tb.select_group_id); g != nil && g.last_active_tab_id != 0 {
				if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, g.last_active_tab_id); idx >= 0 && app.tabs_mgr.entries[idx].group_id == tb.select_group_id {
					target_idx = idx
				}
			}
			if target_idx < 0 {
				for &e, i in app.tabs_mgr.entries {
					if e.group_id == tb.select_group_id {
						target_idx = i
						break
					}
				}
			}
			if target_idx >= 0 {
				app_select_tab(app, target_idx)
			} else {
				// Empty group: spawn its first tab inside that group so clicking any group works.
				_ = app_new_tab_in_group(app, tb.select_group_id)
			}
			overview_close(&app.overview)
			ran = true
		}
		if tb.select_ungrouped {
			best_idx := -1
			best_seq: u64 = 0
			for &e, i in app.tabs_mgr.entries {
				if e.group_id != 0 do continue
				if best_idx < 0 || e.last_used > best_seq {
					best_idx = i
					best_seq = e.last_used
				}
			}
			if best_idx >= 0 do app_select_tab(app, best_idx)
			overview_close(&app.overview)
			ran = true
		}
		if tb.active_group_clicked || tb.overview_clicked {
			app_execute_action(app, .Tab_Overview_Toggle)
			ran = true
		}
		if tb.new_group_clicked {
			_ = app_create_new_group_and_select(app)
			overview_close(&app.overview)
			ran = true
		}
		if tb.select_tab_id != 0 {
			if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, tb.select_tab_id); idx >= 0 {
				app_select_tab(app, idx)
			}
			overview_close(&app.overview)
			ran = true
		}
		if tb.close_tab_id != 0 {
			if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, tb.close_tab_id); idx >= 0 {
				app_request_close_tabs(app, idx)
			}
			ran = true
		}
		if tb.new_tab_clicked {
			app_new_tab_in_active_group(app)
			overview_close(&app.overview)
			ran = true
		}
		if tb.tab_overflow_clicked {
			app_execute_action(app, .Tab_List_Toggle)
			ran = true
		}
		if tb.tab_menu_tab_id != 0 {
			if idx := tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, tb.tab_menu_tab_id); idx >= 0 {
				pos := tb.tab_menu_pos * app.gui.density
				app_show_tab_context_menu(app, idx, pos.x, pos.y)
			}
			ran = true
		}
		if tb.group_menu_id != 0 {
			pos := tb.group_menu_pos * app.gui.density
			app_show_group_context_menu(app, tb.group_menu_id, pos.x, pos.y)
			ran = true
		}
		if tb.move_tab_id != 0 && tb.move_tab_beside_id != 0 {
			_ = tabs_feat.tabs_manager_place_tab(&app.tabs_mgr, tb.move_tab_id, tb.move_tab_beside_id, tb.move_tab_after)
			app_mark_chrome_dirty(app)
			ran = true
		}
		if tb.move_group_id != 0 && tb.move_group_beside_id != 0 {
			_ = tabs_feat.tabs_manager_place_group(&app.tabs_mgr, tb.move_group_id, tb.move_group_beside_id, tb.move_group_after)
			app_mark_chrome_dirty(app)
			ran = true
		}
		if tb.popup_toggle.kind != .None {
			_ = app_toggle_popup(app, tb.popup_toggle.pane_id, tb.popup_toggle.surface_id)
			overview_close(&app.overview)
			ran = true
		}
		if tb.popup_close.kind != .None {
			app_close_popup(app, tb.popup_close.pane_id, tb.popup_close.surface_id)
			ran = true
		}
		if tb.popup_new_clicked {
			_ = app_open_popup_for_pane(app, app.mux.focused_pane_id)
			overview_close(&app.overview)
			ran = true
		}
		if tb.popups_open_overview {
			app_overview_open_popups(app)
			ran = true
		}
		if tb.bg_open_overview {
			app_overview_toggle(app, {level = .Background})
			ran = true
		}
		if tb.bg_peek_id != 0 {
			peer := tb.bg_peek_peer
			_ = app_peek_open(app, tb.bg_peek_id, sess_feat.registry_text(&peer))
			ran = true
		}
		if tb.bg_attach_id != 0 {
			peer := tb.bg_attach_peer
			_ = app_attach_background_session(app, tb.bg_attach_id, sess_feat.registry_text(&peer))
			overview_close(&app.overview)
			ran = true
		}
		if tb.bg_kill_count > 0 {
			app_request_kill_sessions(app, tb.bg_kill_ids[:tb.bg_kill_count])
			ran = true
		}
	}
	if tab_id := app.gui.toast_open_tab; tab_id != 0 {
		app.gui.toast_open_tab = 0
		app_select_tab(app, tabs_feat.tabs_manager_tab_index(&app.tabs_mgr, tab_id))
		ran = true
	}
	if app.gui.toast_open_waiting {
		app.gui.toast_open_waiting = false
		app_overview_open_waiting(app)
		ran = true
	}
	if popup := app.gui.popup_open; popup.kind != .None {
		app.gui.popup_open = {}
		overview_close(&app.overview)
		_ = app_toggle_popup(app, popup.pane_id, popup.surface_id) // false: it closed since the click
		ran = true
	}
	if drag := app.gui.popup_drag; drag.pane_id != 0 {
		app.gui.popup_drag = {}
		app_drag_popup(app, drag.pane_id, drag.delta, drag.started)
		ran = true
	}
	if resize := app.gui.popup_resize; resize.pane_id != 0 {
		app.gui.popup_resize = {}
		app_resize_popup(app, resize.pane_id, resize.delta, resize.started)
		ran = true
	}
	if pane_id := app.gui.popup_minimize; pane_id != 0 {
		app.gui.popup_minimize = 0
		app_minimize_popup(app, pane_id)
		ran = true
	}
	if pane_id := app.gui.popup_maximize; pane_id != 0 {
		app.gui.popup_maximize = 0
		app_toggle_popup_maximize(app, pane_id)
		ran = true
	}
	if pane_id := app.gui.popup_close; pane_id != 0 {
		app.gui.popup_close = 0
		if p := mux_feat.multiplexer_get_pane(&app.mux, pane_id); p != nil {
			if root := mux_feat.multiplexer_find_surface_pane(&app.mux, p.session, 0); root != nil {
				app_close_popup(app, root.id, p.surface_id)
			}
		}
		ran = true
	}
	if app.gui.popup_open_all {
		app.gui.popup_open_all = false
		app_overview_open_popups(app)
		ran = true
	}
	if app.gui.popup_new_clicked {
		app.gui.popup_new_clicked = false
		_ = app_open_popup_for_pane(app, app.mux.focused_pane_id)
		overview_close(&app.overview)
		ran = true
	}
	if res := app.gui.zoom_res; res != {} {
		app.gui.zoom_res = {}
		if res.show_all_clicked do app_unzoom(app)
		else if res.hidden_clicked do app_zoom_to_pane(app, res.hidden_pane_id)
		ran = true
	}
	if drop := app.gui.status_drop; drop.pane_id != 0 {
		app.gui.status_drop = {}
		app_move_status_corner(app, drop.pane_id, status_corner_from_anchor(drop.corner))
		ran = true
	}
	if app.gui.banner_takeover {
		app.gui.banner_takeover = false
		app_takeover_open(app)
		ran = true
	}
	if act := app.gui.pane_hover_action; act.pane_id != 0 {
		app.gui.pane_hover_action = {}
		switch act.kind {
		case .None:
		case .Split_Pane:      _ = app_split_pane_auto(app, act.pane_id)
		case .Change_To_Popup: _ = app_change_pane_to_popup(app, act.pane_id)
		case .Close:           app_request_close_pane(app, act.pane_id)
		}
		ran = true
	}
	if app.gui.quit_has_res {
		res := app.gui.quit_res
		app.gui.quit_has_res = false
		app.gui.quit_res = {}
		quit_dialog_apply_result(app, res)
		ran = true
	}
	if app.gui.takeover_has_res {
		res := app.gui.takeover_res
		app.gui.takeover_has_res = false
		app.gui.takeover_res = {}
		takeover_dialog_apply_result(app, res)
		ran = true
	}
	if icon_picker_poll(app) do ran = true
	if folder_picker_poll(app) do ran = true
	if app_poll_main_menu(app) do ran = true
	if app.gui.settings_has_res {
		res := app.gui.settings_res
		app.gui.settings_has_res = false
		app.gui.settings_res = {}
		settings_apply_result(app, res)
		ran = true
	}
	if app.gui.search_has_res {
		res := app.gui.search_res
		app.gui.search_has_res = false
		app.gui.search_res = {}
		app_search_apply_result(app, res)
		ran = true
	}
	if app.gui.cc_has_res {
		res := app.gui.cc_res
		app.gui.cc_has_res = false
		app.gui.cc_res = {}
		cc_res := command_center_apply_palette_result(&app.cmd_center, res)
		if cc_res.handled do app_apply_command_center_result(app, cc_res)
		ran = true
	}
	count := app.gui.action_count
	app.gui.action_count = 0
	for action in app.gui.actions[:count] {
		if !app_overview_shortcut(app, action) do app_execute_action(app, action)
	}
	return ran || count > 0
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
		if app_gui_event(app, &ev, &dirty) {
			if !sdl3.PollEvent(&ev) do break
			continue
		}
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
			app_mark_chrome_dirty(app)
			dirty.term = true
			dirty.chrome = true
		case .WINDOW_MOUSE_LEAVE:
			if app_handle_mouse_leave(app) {
				app_mark_chrome_dirty(app)
				dirty.chrome = true
			}
		case .WINDOW_FOCUS_LOST:
			app.window_focused = false
			keymap.resolver_reset(&app.key_resolver)
			ime_clear(&app.ime)
			app.suppress_text_input = false
			gui_host_on_focus_lost(&app.gui)
			pane := mux_feat.multiplexer_get_focused_pane(&app.mux)
			if pane != nil && pane.session != nil {
				mouse_protocol_report_focus(pane.session, false, pane.surface_id)
			}
			_ = _clear_pill_hover(app)
			app.mouse.hover_link = {}
			divider_anim_on_mouse_leave(&app.divider_anim)
			app_set_mouse_cursor(.Default)
			plat_win.platform_set_window_movable(app.window.handle, true)
			app_mark_chrome_dirty(app)
			dirty.term = true
			dirty.chrome = true
		case .WINDOW_PIXEL_SIZE_CHANGED, .WINDOW_RESIZED, .WINDOW_EXPOSED, .WINDOW_LEAVE_FULLSCREEN, .WINDOW_ENTER_FULLSCREEN, .WINDOW_RESTORED:
			sdl3.FlushEvents(sdl3.EventType.WINDOW_RESIZED, sdl3.EventType.WINDOW_PIXEL_SIZE_CHANGED)
			if app_handle_window_resize(app) || ev.type == .WINDOW_EXPOSED || ev.type == .WINDOW_RESTORED {
				dirty.term = true
				dirty.chrome = true
			}
		case .SYSTEM_THEME_CHANGED:
			if config_resolve_theme_mode(&app.config) == .System {
				app_apply_theme(app)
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
			if layout_bar_auto_hides(&app.layout) && ((prev_mouse_y <= app.layout.metrics.auto_hide_trigger_y) != (my <= app.layout.metrics.auto_hide_trigger_y)) {
				dirty.chrome = true
			}

			if app.quit.dialog.anim.visible || app.takeover.anim.visible || app.cmd_center.visible {
				if _clear_pill_hover(app) do dirty.chrome = true
				if !sdl3.PollEvent(&ev) do break
				continue
			}

			_, in_bar := _top_bar_hit(app, mx, my)
			app.layout.top_bar_hovered = in_bar
			if _clear_pill_hover(app) {
				app_mark_chrome_dirty(app)
				dirty.chrome = true
			}

			// Only empty top-bar space may move the window; dragging inside terminal panes selects text.
			plat_win.platform_set_window_movable(app.window.handle, in_bar && !app.layout.is_fullscreen)

			// A0. Dragging the scrollback thumb
			if scrollbar_drag_active(app) {
				dirty.chrome = true
				if pane := mux_feat.multiplexer_get_pane(&app.mux, app.mouse.scrollbar_pane_id); pane != nil {
					scrollbar_update_drag(app, pane, my)
					app_mark_chrome_dirty(app)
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

				app_mark_chrome_dirty(app)
				if !sdl3.PollEvent(&ev) do break
				continue
			}

			// A1. Scrollbar hover highlight
			hovered_sb: u32 = 0
			if pane := scrollbar_hit_pane(app, mx, my); pane != nil do hovered_sb = pane.id
			if hovered_sb != app.mouse.hovered_scrollbar {
				app.mouse.hovered_scrollbar = hovered_sb
				app_mark_chrome_dirty(app)
				dirty.chrome = true
			}

			// B. If not dragging, perform hover test on split dividers for cursor & grip highlight
			prev_hovered := app.mouse.hovered_split_node
			app.mouse.hovered_split_node = nil
			divider_cursor_handled := false
			_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
			if active_tab != nil && active_tab.split_tree != nil {
				if split_node, ok := _app_divider_hit(app, mx, my); ok {
					app.mouse.hovered_split_node = split_node
					app.mouse.hovered_is_horiz = (split_node.kind == .Horizontal)
					cur := cursor.Mouse_Cursor.Col_Resize if split_node.kind == .Horizontal else cursor.Mouse_Cursor.Row_Resize
					app_set_mouse_cursor(cur)
					divider_cursor_handled = true
					if prev_hovered != split_node {
						app_mark_chrome_dirty(app)
						dirty.chrome = true
					}
				}
				divider_anim_on_mouse_move(&app.divider_anim, active_tab.split_tree, {mx, my}, app.mouse.hovered_split_node, app.layout.metrics.scale)
			} else {
				divider_anim_on_mouse_leave(&app.divider_anim)
			}
			if prev_hovered != nil && app.mouse.hovered_split_node == nil {
				app_mark_chrome_dirty(app)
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

			hovered_pane := app_pane_at(app, mx, my)

			// C. Autonomous Cursor Determination: Chrome View -> Hyperlink (Cmd-gated) -> Terminal/Session -> Window Default
			if !divider_cursor_handled {
				if hovered_sb != 0 {
					if app.mouse.hover_link.active do dirty.term = true
					app.mouse.hover_link = {}
					app_set_mouse_cursor(.Pointer)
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
			up_mx := f32(ev.button.x) * app.window.pixel_ratio
			up_my := f32(ev.button.y) * app.window.pixel_ratio
			_, up_in_bar := _top_bar_hit(app, up_mx, up_my)
			plat_win.platform_set_window_movable(app.window.handle, up_in_bar && !app.layout.is_fullscreen)
			if scrollbar_drag_active(app) {
				scrollbar_end_drag(app)
				app_mark_chrome_dirty(app)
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
				app_mark_chrome_dirty(app)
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
			ignored := mouse_take_ignored_press(&app.mouse, ev.button.button)
			if pane != nil && !ignored && mouse_protocol_should_handle(pane.session, is_shift, pane.surface_id) {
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
		case .TEXT_EDITING:
			dirty.term = true
			dirty.chrome = true
			app_handle_text_editing(app, ev.edit)
		case .TEXT_INPUT:
			dirty.term = true
			dirty.chrome = true
			cursor_reset_blink(&app.cursor, u64(time.duration_nanoseconds(time.since(app.start_time))))
			diagnostics_text(&app.diag, string(ev.text.text))
			app_handle_text_input(app, string(ev.text.text), ev.text.timestamp)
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
				app_mark_chrome_dirty(app)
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
				app_mark_chrome_dirty(app)
			}
		}

		if !sdl3.PollEvent(&ev) do break
	}

	return dirty
}

// _clear_pill_hover drops the pill highlight; true when something changed.
@(private = "file")
_clear_pill_hover :: proc(app: ^Term_App) -> bool {
	if app.layout.pill_hover == .None do return false
	app.layout.pill_hover = .None
	app_mark_chrome_dirty(app)
	return true
}
