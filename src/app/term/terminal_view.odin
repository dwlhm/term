package term

// Terminal Grid View Orchestrator.
// Part of Tier 3 Application Shell (src/app/term/*).
//
// Delegates rendering entirely to the engine Terminal_Renderer in core_render
// without compiling shaders or encoding low-level GPU passes in the application layer.

import contract "../../../packages/composer/backend"
import terminal_render "../../core/render/terminal"
import core_terminal "../../../packages/vt"
import sess_feat "../../features/session"
import plat_font "../../platform/font"

MAX_TERMINAL_PANE_SLOTS :: 32

Terminal_Pane_Slot :: struct {
	pane_id:    u32,
	surface_id: u16,
	rend:       terminal_render.Terminal_Renderer,
	active:     bool,
}

Terminal_View :: struct {
	pipelines:   terminal_render.Terminal_Pipelines,
	cursor_rend: terminal_render.Terminal_Renderer,
	slots:       [MAX_TERMINAL_PANE_SLOTS]Terminal_Pane_Slot,
	device:      contract.Gpu_Device,
	queue:       contract.Gpu_Queue,
	format:      contract.Gpu_Format,
	atlas_view:  contract.Gpu_TextureView,
	emoji_view:  contract.Gpu_TextureView,
}

terminal_view_init :: proc(
	tv: ^Terminal_View,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	atlas_view: contract.Gpu_TextureView,
	emoji_view: contract.Gpu_TextureView,
) -> bool {
	if tv == nil do return false
	tv.device = device
	tv.queue = queue
	tv.format = format
	tv.atlas_view = atlas_view
	tv.emoji_view = emoji_view

	if !terminal_render.terminal_pipelines_init(&tv.pipelines, device, format) {
		return false
	}
	if !terminal_render.terminal_renderer_init_with_pipelines(&tv.cursor_rend, device, queue, format, atlas_view, emoji_view, &tv.pipelines) {
		return false
	}
	return true
}

terminal_view_get_or_create_renderer :: proc(tv: ^Terminal_View, pane_id: u32, surface_id: u16 = 0) -> ^terminal_render.Terminal_Renderer {
	if tv == nil do return nil
	for i in 0..<MAX_TERMINAL_PANE_SLOTS {
		if tv.slots[i].active && tv.slots[i].pane_id == pane_id && tv.slots[i].surface_id == surface_id {
			return &tv.slots[i].rend
		}
	}
	for i in 0..<MAX_TERMINAL_PANE_SLOTS {
		if !tv.slots[i].active {
			tv.slots[i].pane_id = pane_id
			tv.slots[i].surface_id = surface_id
			if !terminal_render.terminal_renderer_init_with_pipelines(
				&tv.slots[i].rend,
				tv.device,
				tv.queue,
				tv.format,
				tv.atlas_view,
				tv.emoji_view,
				&tv.pipelines,
			) {
				return nil
			}
			tv.slots[i].active = true
			return &tv.slots[i].rend
		}
	}
	return &tv.slots[0].rend
}

terminal_view_release_pane :: proc(tv: ^Terminal_View, pane_id: u32) {
	if tv == nil do return
	for i in 0..<MAX_TERMINAL_PANE_SLOTS {
		if tv.slots[i].active && tv.slots[i].pane_id == pane_id {
			terminal_render.terminal_renderer_destroy(&tv.slots[i].rend)
			tv.slots[i].active = false
			tv.slots[i].pane_id = 0
			tv.slots[i].surface_id = 0
			tv.slots[i].rend = {}
		}
	}
}

terminal_view_destroy :: proc(tv: ^Terminal_View) {
	if tv == nil do return
	for i in 0..<MAX_TERMINAL_PANE_SLOTS {
		if tv.slots[i].active {
			terminal_render.terminal_renderer_destroy(&tv.slots[i].rend)
			tv.slots[i].active = false
			tv.slots[i].pane_id = 0
		}
	}
	terminal_render.terminal_renderer_destroy(&tv.cursor_rend)
	terminal_render.terminal_pipelines_destroy(&tv.pipelines)
}

terminal_view_encode_cursor :: proc(
	tv: ^Terminal_View,
	enc: contract.Gpu_CommandEncoder,
	target_view: contract.Gpu_TextureView,
	text_atlas: ^plat_font.Text_Atlas,
	cell_w, cell_h: f32,
	ch: rune,
	is_wide, is_italic, is_bold: bool,
	shape: core_terminal.Cursor_Shape,
	cursor_color: [4]f32,
	cursor_text_color: [4]f32,
	border_radius: f32,
	outline_w: f32 = 0,
) {
	if tv == nil do return
	terminal_render.terminal_renderer_encode_cursor(
		&tv.cursor_rend,
		enc,
		target_view,
		text_atlas,
		cell_w,
		cell_h,
		ch,
		is_wide,
		is_italic,
		is_bold,
		shape,
		cursor_color,
		cursor_text_color,
		border_radius,
		outline_w,
	)
}

terminal_view_resolve_active_bg :: proc(sess: ^sess_feat.Terminal_Session) -> [4]f32 {
	if sess == nil do return terminal_render.theme_default_bg()

	// 1. Explicit OSC 11 background, or the foreground under DECSCNM
	if _, bg := terminal_render.terminal_default_colors(&sess.term); bg != nil {
		return bg.?
	}

	// 2. Active TUI grid background sampling (only active inside alternate screen, e.g. Neovim)
	if dc, pal, ok := core_terminal.terminal_sample_bg(&sess.term, sess.scroll_offset); ok {
		if dc.has_bg {
			return [4]f32{f32(dc.bg[0]) / 255.0, f32(dc.bg[1]) / 255.0, f32(dc.bg[2]) / 255.0, 1.0}
		}
		return terminal_render.palette_color_256(pal, &sess.term.colors.palette)
	}

	return terminal_render.theme_default_bg()
}

// pane_grid_pad returns the effective top-left padding for the terminal cell
// grid within a pane's content box. Anchoring to (base_pad_x, base_pad_y) keeps
// the top-left origin stationary during live window resize so sub-cell pixel
// deltas are absorbed smoothly at the right/bottom edges without sawtooth jitter.
pane_grid_pad :: proc(
	pane_rect: [4]f32,
	term_rows, term_cols: int,
	cell_w, cell_h: f32,
	base_pad_x, base_pad_y: f32,
) -> (pad_x, pad_y: f32) {
	return base_pad_x, base_pad_y
}

terminal_view_encode_pane :: proc(
	tv: ^Terminal_View,
	enc: contract.Gpu_CommandEncoder,
	sess: ^sess_feat.Terminal_Session,
	pane_id: u32,
	pane_rect: [4]f32,
	is_focused: bool,
	mouse: ^Mouse_State,
	time_elapsed: f32,
	target_view: contract.Gpu_TextureView,
	text_atlas: ^plat_font.Text_Atlas,
	metrics: Visual_Metrics,
	screen_w, screen_h: f32,
	load_op: contract.Gpu_Load_Op = .Load,
	hover_openable_bg, hover_blocked_bg: [4]f32,
	surface_id: u16 = 0,
	on_card: bool = false, // the gui draws the background: a popup's card
	search_highlight: bool = false,
	search_query: string = "",
) -> (dirty_cells: int) {
	if tv == nil || rawptr(enc) == nil || sess == nil || rawptr(target_view) == nil || text_atlas == nil do return 0
	g, d, _ := sess_feat.session_pane_parts(sess, surface_id)
	scroll_ptr := sess_feat.session_pane_scroll_offset(sess, surface_id)
	if g == nil || d == nil || scroll_ptr == nil do return 0

	rend := terminal_view_get_or_create_renderer(tv, pane_id, surface_id)
	if rend == nil do return 0

	sel_active := mouse != nil && mouse.selection.active && mouse.selection.pane_id == pane_id
	sel_r_start, sel_c_start, sel_r_end, sel_c_end := -1, -1, -1, -1
	if sel_active {
		if norm, ok := selection_normalize(mouse.selection); ok {
			sel_r_start, sel_c_start = norm.start_row, norm.start_col
			sel_r_end, sel_c_end = norm.end_row, norm.end_col
		} else {
			sel_active = false
		}
	}

	hover := terminal_render.Hyperlink_Highlight{}
	if mouse != nil && mouse.hover_link.active && mouse.hover_link.pane_id == pane_id {
		hover = terminal_render.Hyperlink_Highlight{
			active = true,
			row = mouse.hover_link.row,
			col_start = mouse.hover_link.col_start,
			col_end = mouse.hover_link.col_end,
			blocked = mouse.hover_link.blocked,
		}
	}

	eff_pad_x, eff_pad_y := pane_grid_pad(
		pane_rect,
		g.row_count,
		g.col_count,
		metrics.cell_w,
		metrics.cell_h,
		metrics.pane_pad_x,
		metrics.pane_pad_y,
	)

	_, default_bg := terminal_render.terminal_default_colors(&sess.term)
	bg, has_bg := default_bg.?
	radius := metrics.border_radius
	opacity := metrics.pane_opacity
	if on_card {
		if !has_bg do bg = terminal_render.theme_default_bg()
		has_bg = true
		bg[3] = 0 // not drawn: dim text fades toward it, reverse video swaps with it
		radius = 0.0
		opacity = 0.0
	}

	saved_g, saved_d := sess.term.grid, sess.term.damage
	saved_r, saved_c := sess.term.rows, sess.term.cols
	sess.term.grid, sess.term.damage = g^, d^
	sess.term.rows, sess.term.cols = g.row_count, g.col_count
	terminal_render.terminal_renderer_encode(
		rend,
		enc,
		&sess.term,
		target_view,
		text_atlas,
		pane_rect,
		metrics.cell_w,
		metrics.cell_h,
		eff_pad_x,
		eff_pad_y,
		scroll_ptr^,
		screen_w,
		screen_h,
		has_bg,
		bg,
		sel_r_start,
		sel_c_start,
		sel_r_end,
		sel_c_end,
		sel_active,
		hover,
		hover_openable_bg,
		hover_blocked_bg,
		load_op,
		radius,
		is_focused,
		opacity,
		terminal_render.theme_search_match_fg() if search_highlight else terminal_render.theme_selection_fg(),
		terminal_render.theme_search_match_bg() if search_highlight else terminal_render.theme_selection_bg(),
		search_query,
	)
	g^, d^ = sess.term.grid, sess.term.damage
	sess.term.grid, sess.term.damage = saved_g, saved_d
	sess.term.rows, sess.term.cols = saved_r, saved_c

	return rend.last_dirty_cells
}

terminal_view_render_pane :: proc(
	tv: ^Terminal_View,
	sess: ^sess_feat.Terminal_Session,
	pane_id: u32,
	pane_rect: [4]f32,
	is_focused: bool,
	mouse: ^Mouse_State,
	time_elapsed: f32,
	target_view: contract.Gpu_TextureView,
	text_atlas: ^plat_font.Text_Atlas,
	metrics: Visual_Metrics,
	screen_w, screen_h: f32,
	hover_openable_bg, hover_blocked_bg: [4]f32,
) {
	if tv == nil || sess == nil || rawptr(target_view) == nil || text_atlas == nil do return

	rend := terminal_view_get_or_create_renderer(tv, pane_id)
	if rend == nil do return

	sel_active := mouse != nil && mouse.selection.active && mouse.selection.pane_id == pane_id
	sel_r_start, sel_c_start, sel_r_end, sel_c_end := -1, -1, -1, -1
	if sel_active {
		if norm, ok := selection_normalize(mouse.selection); ok {
			sel_r_start, sel_c_start = norm.start_row, norm.start_col
			sel_r_end, sel_c_end = norm.end_row, norm.end_col
		} else {
			sel_active = false
		}
	}

	hover := terminal_render.Hyperlink_Highlight{}
	if mouse != nil && mouse.hover_link.active && mouse.hover_link.pane_id == pane_id {
		hover = terminal_render.Hyperlink_Highlight{
			active = true,
			row = mouse.hover_link.row,
			col_start = mouse.hover_link.col_start,
			col_end = mouse.hover_link.col_end,
			blocked = mouse.hover_link.blocked,
		}
	}

	eff_pad_x, eff_pad_y := pane_grid_pad(
		pane_rect,
		sess.term.rows,
		sess.term.cols,
		metrics.cell_w,
		metrics.cell_h,
		metrics.pane_pad_x,
		metrics.pane_pad_y,
	)

	_, default_bg := terminal_render.terminal_default_colors(&sess.term)
	program_bg, program_bg_set := default_bg.?
	terminal_render.terminal_renderer_render(
		rend,
		&sess.term,
		target_view,
		text_atlas,
		pane_rect,
		metrics.cell_w,
		metrics.cell_h,
		eff_pad_x,
		eff_pad_y,
		sess.scroll_offset,
		screen_w,
		screen_h,
		program_bg_set,
		program_bg,
		sel_r_start,
		sel_c_start,
		sel_r_end,
		sel_c_end,
		sel_active,
		hover,
		hover_openable_bg,
		hover_blocked_bg,
		metrics.border_radius,
		is_focused,
		metrics.pane_opacity,
	)
}
