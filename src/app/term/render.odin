package term

// Term Surface Rendering, Layer Composition & Layout Synchronization
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:os"
import "core:strings"
import "core:time"
import contract "../../../packages/composer/backend"
import composer "../../../packages/composer"
import pipeline "../../../packages/composer/pipeline"
import scheduler "../../../packages/composer/scheduler"
import frame "../../../packages/composer/frame"
import "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import terminal_render "../../core/render/terminal"
import ui "../../core/theme"
import chrome_splits "../../../packages/splits"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import telemetry "../../features/telemetry"
import core_terminal "../../../packages/vt"
import terminal_grid "../../../packages/vt/grid"
import hl "../../../packages/headless"
import rt "../../features/session_runtime"

// tab_title_mask_path replaces $HOME or /Users/<user> / /home/<user> with ~
tab_title_mask_path :: proc(title: string, allocator := context.temp_allocator) -> string {
	if len(title) == 0 do return "Shell"

	// 1. Exact $HOME match or prefix
	home := os.get_env("HOME", allocator)
	if len(home) > 0 {
		if title == home do return "~"
		if strings.has_prefix(title, home) {
			rest := title[len(home):]
			if len(rest) > 0 && rest[0] == '/' {
				return strings.concatenate({"~", rest}, allocator)
			}
		}
		if idx := strings.index(title, home); idx >= 0 {
			before := title[:idx]
			after := title[idx + len(home):]
			return strings.concatenate({before, "~", after}, allocator)
		}
	}

	// 2. Generic /Users/<user> or /home/<user> heuristic fallback
	user_prefix := "/Users/" when ODIN_OS == .Darwin else "/home/"
	if strings.has_prefix(title, user_prefix) {
		rest := title[len(user_prefix):]
		if slash_idx := strings.index_byte(rest, '/'); slash_idx >= 0 {
			return strings.concatenate({"~", rest[slash_idx:]}, allocator)
		} else {
			return "~"
		}
	}

	// Always allocator's: callers pass titles read into their own stack buffers.
	return strings.clone(title, allocator)
}

// app_pane_title resolves the user-facing title for a pane (e.g. masked cwd or foreground process).
app_pane_title :: proc(app: ^Term_App, pane_id: u32, default_fallback: string = "Shell") -> string {
	if app == nil || pane_id == 0 do return default_fallback
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if p == nil do return default_fallback
	if p.kind == .Terminal && p.session != nil {
		scratch_title: [512]u8
		raw := hl.session_resolve_title(p.session, scratch_title[:], os.get_env(rt.HOME_ENV, context.temp_allocator), default_fallback)
		// Shorten chained shell commands like "clear; sleep 600" to their last active command segment.
		if semi := strings.last_index_byte(raw, ';'); semi >= 0 && semi + 1 < len(raw) {
			tail := strings.trim_space(raw[semi + 1:])
			if len(tail) > 0 do raw = tail
		}
		return tab_title_mask_path(raw, context.temp_allocator)
	}
	return default_fallback
}

// app_sync_tab_titles reads dynamic PTY foreground process, CWD, and OSC titles from active pane sessions and updates tabs
app_sync_tab_titles :: proc(app: ^Term_App) -> (dirty: bool) {
	if app == nil do return false

	for i in 0..<len(app.tabs_mgr.entries) {
		entry := &app.tabs_mgr.entries[i]
		pane_id: u32 = 0
		if entry.split_tree != nil {
			if leaf := chrome_splits.split_tree_first_leaf(entry.split_tree); leaf != nil {
				pane_id = leaf.pane_id
			}
		}
		if pane_id == 0 {
			pane_id = entry.active_pane_id
		}

		target_title := app_peer_title(app, pane_id, app_pane_title(app, pane_id, "Shell"))
		current := string(entry.title_buf[:entry.title_len])
		// A title the user set stays (set_title refuses it): nothing changed then.
		if current != target_title && tabs_feat.tabs_manager_set_title(&app.tabs_mgr, i, target_title) {
			app_mark_chrome_dirty(app)
			dirty = true
		}
	}
	if app_sync_tabs_group(app) {
		app_mark_chrome_dirty(app)
		dirty = true
	}
	return dirty
}

// app_sync_layout_and_winsize synchronizes the active tab split geometry
// and updates the PTY window size (TIOCSWINSZ) for any mutated terminal panes.
app_sync_layout_and_winsize :: proc(app: ^Term_App, sync_titles: bool = true) -> (dirty: bool) {
	if sync_titles {
		now := time.now()
		if time.duration_milliseconds(time.diff(app.last_title_sync, now)) >= 200 {
			app.last_title_sync = now
			if app_sync_tab_titles(app) do dirty = true
		}
	}

	// Sync OSC 8400 splits with active tab split tree
	if surface_sync_split_tree(app) do dirty = true

	// Sync active tab split tree with uniform margin == pane gap
	content_area := layout_compute_content_area(&app.layout)
	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if active_tab != nil && active_tab.split_tree != nil {
		layout_split_tree_with_uniform_gaps(active_tab.split_tree, content_area, app.layout.metrics.pane_gap)
		mux_feat.multiplexer_sync_split_rects(&app.mux, active_tab.split_tree)
	}
	surface_sync_floating_rects(app, content_area)
	app_peek_sync_rect(app)

	// Winsize PTY & surface grid synchronization across all panes
	for &pane in app.mux.panes {
		if _app_resize_pane_rect(app, &pane, pane.rect) do dirty = true
	}
	return dirty
}

@(private = "file")
_app_resize_pane_rect :: proc(app: ^Term_App, pane: ^mux_feat.Pane_Entry, rect: [4]f32) -> (dirty: bool) {
	if pane == nil || pane.kind != .Terminal || pane.session == nil || rect[2] <= 20 || rect[3] <= 20 do return false
	cw := max(1.0, app.layout.metrics.cell_w)
	ch := max(1.0, app.layout.metrics.cell_h)
	cols := max(1, int((rect[2] - 2.0 * app.layout.metrics.pane_pad_x + 0.5) / cw))
	rows := max(1, int((rect[3] - 2.0 * app.layout.metrics.pane_pad_y + 0.5) / ch))
	xpixel := u16(f32(cols) * cw)
	ypixel := u16(f32(rows) * ch)
	w_px, h_px, sp := pane_content_pixel_size(rect, app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y, app.layout.metrics.scale)
	if sess_feat.session_resize_pane(pane.session, pane.surface_id, u16(cols), u16(rows), xpixel, ypixel, w_px, h_px, sp) {
		dirty = true
	}
	if app.mouse.is_dragging_divider {
		dirty = true
	}
	return dirty
}

@(private = "file")
_app_resize_split_tree :: proc(app: ^Term_App, node: ^chrome_splits.Split_Node) -> (dirty: bool) {
	if node == nil do return false
	if node.kind == .Leaf {
		return _app_resize_pane_rect(app, mux_feat.multiplexer_get_pane(&app.mux, node.pane_id), node.rect)
	}
	left_dirty := _app_resize_split_tree(app, node.left)
	right_dirty := _app_resize_split_tree(app, node.right)
	return left_dirty || right_dirty
}

// app_sync_tab_winsize lays out tab's split tree and updates its panes' PTY
// sizes without disturbing the active tab's rendered pane rects.
app_sync_tab_winsize :: proc(app: ^Term_App, tab: ^tabs_feat.Tab_Entry) -> (dirty: bool) {
	if app == nil || tab == nil || tab.split_tree == nil do return false
	content_area := layout_compute_content_area(&app.layout)
	layout_split_tree_with_uniform_gaps(tab.split_tree, content_area, app.layout.metrics.pane_gap)
	return _app_resize_split_tree(app, tab.split_tree)
}

// app_needs_animation reports whether a continuous multi-frame transition is active
// (in-flight top-bar slide or 3D water drop ripple). Cursor blink is deadline-driven
// via Frame_Scheduler.next_deadline on CURSOR_LAYER_ID, never a continuous 120Hz loop.
app_needs_animation :: proc(app: ^Term_App) -> bool {
	if app.layout.top_bar_anim_t > 0.0 && app.layout.top_bar_anim_t < 1.0 do return true
	if drop_effect_is_active(&app.drop_effect) do return true
	if (app.cmd_center.visible && app.cmd_center.anim_t < 1.0) || app.cmd_center.closing do return true
	if settings_visible(&app.settings) do return true
	if modal_anim_active(app.quit.dialog.anim) do return true
	if modal_anim_active(app.takeover.anim) do return true
	if divider_anim_is_active(&app.divider_anim) do return true
	// the held-input warning is drawn until it times out
	if app.automation_notice.session != nil && automation_notice_active(app.automation_notice, app.automation_notice.session) do return true
	return false
}

// app_sync_cursor_layer updates the dedicated CURSOR_LAYER_ID (151, .Overlay)
// geometry, pane scissor clip, corner radius, and discrete 500ms blink opacity
// directly via compositor uniforms (zero raster passes on move or blink).
app_sync_cursor_layer :: proc(app: ^Term_App, now_ns: u64) -> (damaged: bool) {
	if app == nil do return false
	l := pipeline.composer_pipeline_get_layer(&app.composer.pipe, CURSOR_LAYER_ID)
	if l == nil do return false

	p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	_, _, foc_p := sess_feat.session_pane_parts(p.session if p != nil else nil, p.surface_id if p != nil else 0)
	can_show := p != nil && p.kind == .Terminal && p.session != nil && foc_p != nil &&
	            p.rect[2] > 0 && p.rect[3] > 0 &&
	            foc_p.cursor.visible && !app.ime.active &&
	            !app.cmd_center.visible && !app.quit.dialog.anim.visible && !app.takeover.anim.visible && !settings_visible(&app.settings) &&
	            (!overview_is_open(&app.overview) || app.peek.active) &&
	            !(p.is_floating && app.gui.popup_cuts.count > 0) // a popup's cursor lies above the gui's panels

	can_blink := can_show && app.window_focused && foc_p.cursor.blinking
	toggled := cursor_update_blink(&app.cursor, now_ns, can_blink)
	app_recompute_next_deadline(app, now_ns, time.to_unix_nanoseconds(time.now()) / 1_000_000)

	target_rect, target_scissor, target_opacity, target_radius, content_dirty := _cursor_eval_state(app, p, can_show, can_blink)

	cur_w := u32(max(1.0, target_rect.w))
	cur_h := u32(max(1.0, target_rect.h))
	if l.width != cur_w || l.height != cur_h {
		l, _ = pipeline.composer_pipeline_acquire_layer(&app.composer.pipe, CURSOR_LAYER_ID, .Overlay, cur_w, cur_h)
		content_dirty = true
	}
	if content_dirty {
		pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, CURSOR_LAYER_ID)
	}

	uniforms_changed := l.dest_rect != target_rect || l.scissor_rect != target_scissor || l.opacity != target_opacity || l.corner_radius != target_radius
	if uniforms_changed {
		l.dest_rect = target_rect
		l.scissor_rect = target_scissor
		l.opacity = target_opacity
		l.corner_radius = target_radius
		scheduler.scheduler_mark_damage(&app.composer.sched, CURSOR_LAYER_ID)
	}

	return toggled || uniforms_changed || content_dirty
}

@(private = "file")
_cursor_eval_state :: proc(
	app: ^Term_App,
	p: ^mux_feat.Pane_Entry,
	can_show, can_blink: bool,
) -> (target_rect, target_scissor: composer.Composer_Rect, target_opacity, target_radius: f32, content_dirty: bool) {
	if !can_show || p == nil || p.session == nil do return {}, {}, 0.0, 0.0, false

	g, _, parser_ptr := sess_feat.session_pane_parts(p.session, p.surface_id)
	scroll_ptr := sess_feat.session_pane_scroll_offset(p.session, p.surface_id)
	if g == nil || parser_ptr == nil || scroll_ptr == nil do return {}, {}, 0.0, 0.0, false

	scroll_off := scroll_ptr^
	cur_c := parser_ptr.cursor.col
	cur_r := parser_ptr.cursor.row + scroll_off
	if cur_r < 0 || cur_r >= g.row_count || cur_c < 0 || cur_c >= g.col_count {
		return {}, {}, 0.0, 0.0, false
	}
	box_rect := p.rect
	cur_pad_x, cur_pad_y := pane_grid_pad(
		p.rect, g.row_count, g.col_count,
		app.layout.metrics.cell_w, app.layout.metrics.cell_h,
		app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y,
	)

	cur_shape: Cursor_Shape = .Block
	switch parser_ptr.cursor.shape {
	case .Block:     cur_shape = .Block
	case .Beam:      cur_shape = .Beam
	case .Underline: cur_shape = .Underline
	}

	cur_ch: rune = ' '
	is_wide, is_italic, is_bold := false, false, false
	logical_r := cur_r - scroll_off
	if logical_r >= 0 && logical_r < g.row_count {
		if row := terminal_grid.grid_get_row(g, logical_r); row != nil {
			if cur_c >= 0 && cur_c < len(row.cells) {
				cell_val := row.cells[cur_c]
				cur_ch = cell_val.char
				is_wide = core_terminal.Cell_Flag.Wide_Lead in cell_val.flags
				is_italic = core_terminal.Style_Flag.Italic in cell_val.style
				is_bold = core_terminal.Style_Flag.Bold in cell_val.style
			}
		}
	}

	cw := app.layout.metrics.cell_w * 2.0 if is_wide else app.layout.metrics.cell_w
	ch := app.layout.metrics.cell_h
	cur_x := box_rect[0] + cur_pad_x + f32(cur_c) * app.layout.metrics.cell_w
	cur_y := box_rect[1] + cur_pad_y + f32(cur_r) * ch

	if cur_x + cw > box_rect[0] + box_rect[2] || cur_y + ch > box_rect[1] + box_rect[3] do return {}, {}, 0.0, 0.0, false

	target_rect = composer.rect_make(cur_x, cur_y, cw, ch)
	target_scissor = composer.rect_make(box_rect[0], box_rect[1], box_rect[2], box_rect[3])
	hollow := !app.window_focused && cur_shape == .Block
	target_radius = (2.0 * app.layout.metrics.scale) if cur_shape == .Block && !hollow else 0.0

	if hollow {
		target_opacity = 1.0
	} else if !app.window_focused {
		target_opacity = 0.35 // a beam or underline has no inside to leave empty
	} else if !parser_ptr.cursor.blinking || app.cursor.is_visible {
		target_opacity = 1.0
	}

	// The theme's cursor, or the one a program set (OSC 12), opaque: it shows that exact color.
	cur_rgb := ui.terminal_theme.cursor
	if rgb, ok := core_terminal.terminal_dynamic_color(&p.session.term, .Cursor); ok do cur_rgb = rgb
	cur_color := ui.rgb_f32(cur_rgb)

	content_dirty = cur_c != app.cursor.last_col || cur_r != app.cursor.last_row ||
	                cur_ch != app.cursor.last_char || cur_shape != app.cursor.shape ||
	                app.window_focused != app.cursor.last_focused || p.id != app.cursor.last_pane_id ||
	                cur_color != app.cursor.last_color
	app.cursor.shape = cur_shape
	if content_dirty {
		app.cursor.last_col = cur_c
		app.cursor.last_row = cur_r
		app.cursor.last_char = cur_ch
		app.cursor.last_shape = cur_shape
		app.cursor.last_focused = app.window_focused
		app.cursor.last_pane_id = p.id
		app.cursor.last_is_wide = is_wide
		app.cursor.last_is_italic = is_italic
		app.cursor.last_is_bold = is_bold
		app.cursor.last_color = cur_color
	}
	return target_rect, target_scissor, target_opacity, target_radius, content_dirty
}

App_Frame_Context :: struct {
	app: ^Term_App,
}

@(private = "file")
_app_frame_acquire :: proc(user: rawptr) -> (contract.Gpu_Texture, contract.Gpu_TextureView, bool) {
	ctx := (^App_Frame_Context)(user)
	if ctx == nil || ctx.app == nil || ctx.app.surface == nil do return nil, nil, false
	tex, view, _ := contract.get_surface_texture(ctx.app.surface)
	if rawptr(view) == nil do return nil, nil, false
	return tex, view, true
}

// cursor_text_rgb is the color of the character under a block cursor of color
// cursor: paper on a dark cursor, black on a light one, whatever the theme is,
// as a program can set the cursor's color (OSC 12).
@(private)
cursor_text_rgb :: proc(cursor: [3]u8) -> [3]u8 {
	return ui.TERMINAL_THEME_LIGHT.background if ui.rgb_is_dark(cursor) else ui.TERMINAL_THEME_DARK.background
}

@(private = "file")
_app_raster_cursor :: proc(app: ^Term_App, enc: contract.Gpu_CommandEncoder, l: ^composer.Composer_Layer) -> bool {
	p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	_, _, parser_ptr := sess_feat.session_pane_parts(p.session if p != nil else nil, p.surface_id if p != nil else 0)
	if p == nil || p.session == nil || parser_ptr == nil || l.width == 0 || l.height == 0 {
		pass := contract.begin_render_pass(enc, l.view, {0, 0, 0, 0}, .Clear)
		if rawptr(pass) != nil do contract.end_render_pass(pass)
		return true
	}
	cur_rgb := [3]u8{
		u8(clamp(app.cursor.last_color[0], 0, 1) * 255 + 0.5),
		u8(clamp(app.cursor.last_color[1], 0, 1) * 255 + 0.5),
		u8(clamp(app.cursor.last_color[2], 0, 1) * 255 + 0.5),
	}
	cur_text_col := ui.rgb_f32(cursor_text_rgb(cur_rgb))
	terminal_view_encode_cursor(
		&app.term_view,
		enc,
		l.view,
		&app.text_atlas,
		app.layout.metrics.cell_w,
		app.layout.metrics.cell_h,
		app.cursor.last_char,
		app.cursor.last_is_wide,
		app.cursor.last_is_italic,
		app.cursor.last_is_bold,
		parser_ptr.cursor.shape,
		app.cursor.last_color,
		cur_text_col,
		l.corner_radius,
		0 if app.window_focused else max(1, app.layout.metrics.scale),
	)
	return true
}

// app_pane_rasterizes reports whether the terminal layer draws pane at all. The
// kitty animation wake (kitty_anim_wake.odin) uses the same test: a pane it
// waits for but never draws would leave its frame due forever. A peek has the
// floating layer for itself.
app_pane_rasterizes :: proc(app: ^Term_App, pane: ^mux_feat.Pane_Entry) -> bool {
	if pane.is_floating && app_pane_covered(app, pane) do return false
	return pane.kind == .Terminal && pane.session != nil && pane.rect[2] > 10
}

@(private = "file")
_app_raster_one_pane :: proc(
	app: ^Term_App,
	enc: contract.Gpu_CommandEncoder,
	l: ^composer.Composer_Layer,
	pane: ^mux_feat.Pane_Entry,
	floating: bool,
	first: ^bool,
	target_w, target_h: f32,
) {
	if !app_pane_rasterizes(app, pane) || pane.is_floating != floating do return
	load_op: contract.Gpu_Load_Op = .Clear if first^ else .Load
	props, on_card := surface_view_chrome_props(pane, app.gui.density)
	if on_card && !first^ {
		// The gui draws a popup's card, pill, and (when searching it) Find bar under this layer:
		// the popups below must not show on them.
		pill := gui_widgets.panel_pill_rect(&app.gui.ui, props)
		covered: [3][4]f32
		covered[0] = pane.rect
		covered[1] = [4]f32{pill.x, pill.y, pill.w, pill.h} * app.gui.density
		count := 2
		if app.search.active && pane.is_focused && app.gui.search_rect.w > 0 {
			sr := app.gui.search_rect
			covered[2] = [4]f32{sr.x, sr.y, sr.w, sr.h} * app.gui.density
			count = 3
		}
		terminal_render.terminal_cutout_encode(&app.term_view.pipelines, enc, l.view, covered[:count], target_w, target_h)
	}
	first^ = false
	search_q := app_search_query(app) if (app.search.active && pane.is_focused) else ""
	dirty_cells := terminal_view_encode_pane(
		&app.term_view, enc, pane.session, pane.id, pane.rect, pane.is_focused && app.window_focused,
		&app.mouse, app.time_elapsed, l.view, &app.text_atlas, app.layout.metrics,
		target_w, target_h, load_op, app.hyperlink_openable_bg,
		app.hyperlink_blocked_bg, pane.surface_id, on_card,
		app.search.active && app.search.has_match,
		search_q,
	)
	telemetry.telemetry_add_pane(&app.diag.tel, dirty_cells)
}

@(private = "file")
_app_raster_terminal_layer :: proc(app: ^Term_App, enc: contract.Gpu_CommandEncoder, l: ^composer.Composer_Layer, floating: bool) -> bool {
	first := true
	target_w := f32(max(u32(1), l.width))
	target_h := f32(max(u32(1), l.height))
	if floating {
		ordered: [mux_feat.MAX_FLOATING_ORDER]^mux_feat.Pane_Entry
		count := mux_feat.multiplexer_floating_pane_order(&app.mux, ordered[:])
		for i in 0 ..< count {
			_app_raster_one_pane(app, enc, l, ordered[i], floating, &first, target_w, target_h)
		}
		if !first && app.popup_cuts.count > 0 {
			terminal_render.terminal_cutout_encode(&app.term_view.pipelines, enc, l.view, app.popup_cuts.rects[:app.popup_cuts.count], target_w, target_h)
		}
	} else {
		for i in 0 ..< len(app.mux.panes) {
			_app_raster_one_pane(app, enc, l, &app.mux.panes[i], floating, &first, target_w, target_h)
		}
	}
	if first {
		pass := contract.begin_render_pass(enc, l.view, {0.0, 0.0, 0.0, 0.0}, .Clear)
		if rawptr(pass) != nil do contract.end_render_pass(pass)
	}
	return true
}

@(private = "file")
_app_frame_raster :: proc(user: rawptr, enc: contract.Gpu_CommandEncoder, l: ^composer.Composer_Layer) -> bool {
	ctx := (^App_Frame_Context)(user)
	if ctx == nil || ctx.app == nil || rawptr(enc) == nil || l == nil do return false
	app := ctx.app

	switch l.id {
	case TERMINAL_LAYER_ID:
		area := layout_compute_content_area(&app.layout)
		composer_view_snapshot_tabs(&app.composer, enc, l, &app.tabs_mgr, composer.rect_make(area[0], area[1], area[2], area[3]))
		drawn := _app_raster_terminal_layer(app, enc, l, false)
		// The Overview has the picture in its next frame.
		if composer_view_capture_drawn(&app.composer, enc, l) do gui.invalidate(&app.gui.ui)
		return drawn

	case POPUP_LAYER_ID:
		return _app_raster_terminal_layer(app, enc, l, true)

	case CURSOR_LAYER_ID:
		return _app_raster_cursor(app, enc, l)

	case CHROME_LAYER_ID:
		return gui_host_encode(&app.gui, enc, l.view, {f32(l.width), f32(l.height)}, app.drop_effect.splashes[:], .Clear)
	}

	return false
}

@(private = "file")
_app_frame_present :: proc(user: rawptr, tex: contract.Gpu_Texture, view: contract.Gpu_TextureView) -> bool {
	ctx := (^App_Frame_Context)(user)
	if ctx == nil || ctx.app == nil || ctx.app.surface == nil do return false
	contract.present_surface(ctx.app.surface)
	contract.release_surface_texture(tex, view)
	return true
}

@(private)
_app_wants_popup_layer :: proc(mux: ^mux_feat.Multiplexer) -> bool {
	if mux == nil do return false
	for &pane in mux.panes {
		if pane.is_floating && pane.kind == .Terminal && pane.session != nil do return true
	}
	return false
}

@(private = "file")
_app_sync_composer_layers :: proc(app: ^Term_App) {
	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	tree: ^chrome_splits.Split_Node = nil
	if active_tab != nil do tree = active_tab.split_tree
	wants: [MAX_APP_LAYER_WANTS]App_Layer_Want
	count := composer_view_build_app_layer_wants(app.mux.panes[:], tree, wants[:])
	// Images of the tab's popups would lie above the peek.
	if app.peek.active do count = app_layer_wants_drop_floating(wants[:count])
	// The popups lie above the gui, so they leave out its panels in front of them.
	cuts := app.gui.popup_cuts
	for r in cuts.rects[:cuts.count] do count = app_layer_wants_drop_floating(wants[:count], r)
	if cuts != app.popup_cuts {
		app.popup_cuts = cuts
		pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, POPUP_LAYER_ID)
		scheduler.scheduler_mark_damage(&app.composer.sched, POPUP_LAYER_ID)
	}
	popup_op: f32 = 1.0 if app.peek.active else gui_host_popup_opacity(&app.gui)
	popup_op *= 1 - gui_host_popup_dim(&app.gui)
	composer_view_sync_popup(&app.composer, _app_wants_popup_layer(&app.mux))
	if popup_layer := pipeline.composer_pipeline_get_layer(&app.composer.pipe, POPUP_LAYER_ID); popup_layer != nil {
		if popup_layer.opacity != popup_op {
			popup_layer.opacity = popup_op
			scheduler.scheduler_mark_damage(&app.composer.sched, POPUP_LAYER_ID)
		}
	}
	composer_view_sync_app_layers(&app.composer, wants[:count], app.window_visible, popup_op)
	order: [COMPOSER_LAYER_ORDER_CAP]composer.Layer_Id
	chrome_on_top := (overview_is_shown(&app.overview) || settings_visible(&app.settings)) && !gui_host_peek_in_front(&app.gui)
	composer_view_build_layer_order(&app.composer, &app.mux, wants[:count], order[:], chrome_on_top)
}

// app_gui_window returns the window's size in logical pixels, and the physical pixels per
// logical one.
app_gui_window :: proc(app: ^Term_App) -> (size: [2]f32, density: f32) {
	w := &app.window
	if w.width <= 0 || w.pixel_w <= 0 do return {f32(w.pixel_w), f32(w.pixel_h)}, 1
	density = f32(w.pixel_w) / f32(w.width)
	return {f32(w.pixel_w), f32(w.pixel_h)} / density, density
}

// app_gui_wait_ms is gui_host_wait_ms; a window nobody sees needs no gui frames.
app_gui_wait_ms :: proc(app: ^Term_App) -> i32 {
	if !app.window_visible do return -1
	return gui_host_wait_ms(&app.gui, time.since(app.start_time))
}

// app_gui_frame brings the gui up to date; true when its layer must be drawn again.
app_gui_frame :: proc(app: ^Term_App) -> (damaged: bool) {
	// Auto-hiding fullscreen has no fixed top bar to leave room for.
	app.overview.props.top_inset = 0 if layout_bar_auto_hides(&app.layout) else app.layout.metrics.top_bar_height / max(app.gui.density, 1)
	app_peek_sync(app)
	app_overview_sync(app)
	damaged = gui_host_frame(&app.gui, time.since(app.start_time), drop_effect_has_waves(&app.drop_effect))
	if app.gui.pointer_inside do app_set_mouse_cursor(gui_host_cursor(&app.gui))
	gui_host_sync_text_input(&app.gui, app.window.handle)
	return damaged
}

// app_render_frame executes production frame_tick: rasters only dirty layers onto
// a single CommandEncoder, composites via Composer_Pipeline, submits, and presents once.
app_render_frame :: proc(app: ^Term_App, term_dirty: bool = true, chrome_event_dirty: bool = false) {
	chrome_dirty := app_gui_frame(app) || chrome_event_dirty

	now_ns := u64(time.duration_nanoseconds(time.since(app.start_time)))

	_app_sync_composer_layers(app)
	if term_dirty {
		pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, TERMINAL_LAYER_ID)
		scheduler.scheduler_mark_damage(&app.composer.sched, TERMINAL_LAYER_ID)
		pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, POPUP_LAYER_ID)
		scheduler.scheduler_mark_damage(&app.composer.sched, POPUP_LAYER_ID)
	}
	if chrome_dirty {
		pipeline.composer_pipeline_mark_dirty(&app.composer.pipe, CHROME_LAYER_ID)
		scheduler.scheduler_mark_damage(&app.composer.sched, CHROME_LAYER_ID)
	}

	ctx := App_Frame_Context{app = app}
	driver := frame.Frame_Driver{
		user    = &ctx,
		acquire = _app_frame_acquire,
		raster  = _app_frame_raster,
		present = _app_frame_present,
	}

	out := frame.frame_tick(&app.composer.sched, &app.composer.pipe, nil, &driver, now_ns)
	app.last_frame_acquire_failed = (out.fail == .Acquire_Failed)
	post_now := time.now()
	post_ns := u64(time.duration_nanoseconds(time.diff(app.start_time, post_now)))
	post_unix_ms := time.to_unix_nanoseconds(post_now) / 1_000_000
	app_recompute_next_deadline(app, post_ns, post_unix_ms)
}
