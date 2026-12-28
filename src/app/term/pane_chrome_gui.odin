package term

// Pane-level chrome overlays rendered on packages/gui:
// - Inactive-pane cursor
// - Scrollback scrollbar thumbs
// - Split divider lines and their jelly drag handles
// - File-drop target highlight border
// - Zoom Pill of a maximized pane
// Lines and pill follow the FocusIdle (9a) and FocusActivePane (9n) artboards.

import "core:fmt"
import "core:math"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
PANE_CURSOR_FAINT :: gui.Color(0x6C7086FF) // Catppuccin Mocha overlay0
@(private = "file")
PANE_SCROLL_MUTED :: gui.Color(0xA6ADC8FF) // subtext0
@(private)
PANE_ACCENT :: gui.Color(0x89B4FAFF) // blue
@(private)
PANE_FAILED :: gui.Color(0xF38BA8FF) // red
@(private = "file")
PANE_SURFACE :: gui.Color(0x313244FF) // surface0: divider line, resting handle, pill
@(private = "file")
PANE_SURFACE_HOVER :: gui.Color(0x45475AFF) // surface1: hovered handle, pill button
@(private = "file")
PANE_TOP_HIGHLIGHT :: gui.Color(0xFFFFFF14) // 0.08
@(private = "file")
PANE_BOTTOM_SHADE :: gui.Color(0x00000059) // 0.35
@(private = "file")
PANE_SHADOW :: gui.Shadow{offset = {0, 2}, blur = 8, spread = 0, color = 0x00000066} // 0.40
@(private = "file")
DIVIDER_LINE_W :: f32(1)

// Zoom Pill
@(private = "file")
ZOOM_PILL_INSET :: f32(8) // from the bottom right corner of the pane card
@(private)
ZOOM_PILL_H :: f32(28)
// Between pills that share a corner of a pane.
@(private)
CORNER_STACK_GAP :: f32(6)
@(private = "file")
ZOOM_PILL_PAD_LEFT :: f32(11)
@(private = "file")
ZOOM_PILL_PAD_RIGHT :: f32(3)
@(private = "file")
ZOOM_PILL_GAP :: f32(9)
@(private = "file")
ZOOM_PILL_FONT :: f32(11)
@(private = "file")
ZOOM_PILL_BORDER :: gui.Color(0xFFFFFF0F) // 0.06
@(private = "file")
ZOOM_PILL_URGENT_BORDER :: gui.Color(0xF38BA842) // red, 0.26
@(private = "file")
ZOOM_PILL_TEXT :: gui.Color(0xCDD6F4FF) // text
@(private = "file")
ZOOM_PILL_SOFT :: gui.Color(0xBAC2DEFF) // subtext1: pane count and shortcut
@(private = "file")
ZOOM_BUTTON_H :: f32(22)
@(private = "file")
ZOOM_BUTTON_PAD_X :: f32(10)
@(private = "file")
ZOOM_BUTTON_HOVER :: gui.Color(0x585B70FF) // surface2
@(private = "file")
ZOOM_ITEM_GAP :: f32(6) // inside the button and the hidden pane's status
@(private = "file")
ZOOM_DOT :: f32(7)
@(private = "file")
ZOOM_NAME_MAX_W :: f32(160)

@(private = "file")
_pc_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(base * clamp(a, 0, 1) * 255 + 0.5))
}

POPUP_FAILED_LABEL :: "failed"
POPUP_RUNNING_LABEL :: "running"

// popup_status is what a popup shows of its state (9i). A popup has no program of its own:
// the status is that of the session that opened it.
popup_status :: proc(sess: ^sess_feat.Terminal_Session) -> tabs_feat.Group_Status {
	return tabs_feat.group_status_of(app_pane_facts(sess))
}

// popup_panel_status puts the status on a popup's frame: the bar and the word on its pill.
popup_panel_status :: proc(props: ^gui_widgets.Panel_Props, sess: ^sess_feat.Terminal_Session) {
	p := term_palette()
	switch popup_status(sess) {
	case .Failed:
		props.progress_mode, props.progress, props.progress_color = .Determinate, 1, term_color(p.danger)
		props.status, props.status_color = POPUP_FAILED_LABEL, term_color(p.danger)
	case .Running:
		props.progress_mode, props.progress_color = .Indeterminate, term_color(p.accent)
		props.status, props.status_color = POPUP_RUNNING_LABEL, term_color(p.accent)
	case .Idle, .Done, .Waiting:
	}
}

// pane_scrollbar_thumb draws the thumb of geom, which is in physical pixels; inv = 1 / density.
pane_scrollbar_thumb :: proc(ui: ^gui.Ui, geom: Scrollbar_Geometry, inv: f32, hovered, dragged: bool, key: u64) {
	p := term_palette()
	a: f32 = 0.70 if dragged else (0.55 if hovered else 0.30)
	style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(geom.track_x * inv), top = gui.px(geom.thumb_y * inv)},
		width    = gui.px(SCROLLBAR_WIDTH),
		height   = gui.px(max(f32(4), geom.thumb_h * inv)),
	}
	gui.node_open(ui, "pane_scrollbar", style, {bg = _pc_alpha(term_color(p.text_muted), a), radius = SCROLLBAR_WIDTH * 0.5}, key = key)
	gui.node_close(ui)
}

gui_pane_overlays_build :: proc(
	ui: ^gui.Ui,
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	mouse: ^Mouse_State,
	divider_anim: ^Divider_Anim_State,
	drop_effect: ^Drop_Effect_State,
	density: f32,
) {
	if ui == nil do return
	inv := 1.0 / max(f32(1.0), density)
	scale := layout.metrics.scale if layout != nil else max(f32(1.0), density)

	// 1. Inactive-pane cursor & scrollback thumbs
	if mux != nil {
		hovered_sb := mouse.hovered_scrollbar if mouse != nil else u32(0)
		dragged_sb := mouse.scrollbar_pane_id if mouse != nil else u32(0)

		for &pane in mux.panes {
			if pane.rect[2] <= 0 || pane.rect[3] <= 0 || pane.session == nil do continue

			g, _, p := sess_feat.session_pane_parts(pane.session, pane.surface_id)
			scroll_off := sess_feat.session_pane_scroll_offset(pane.session, pane.surface_id)

			// Inactive-pane cursor (focused pane cursor lives on CURSOR_LAYER_ID)
			if !pane.is_focused && g != nil && p != nil && scroll_off != nil && p.cursor.visible && layout != nil {
				cur_c := p.cursor.col
				cur_r := p.cursor.row + scroll_off^
				cur_pad_x, cur_pad_y := pane_grid_pad(
					pane.rect,
					g.row_count,
					g.col_count,
					layout.metrics.cell_w,
					layout.metrics.cell_h,
					layout.metrics.pane_pad_x,
					layout.metrics.pane_pad_y,
				)
				rows_visible := int((pane.rect[3] - 2.0 * cur_pad_y) / layout.metrics.cell_h)
				if cur_r >= 0 && cur_r < rows_visible {
					cur_shape: Cursor_Shape = .Block
					switch p.cursor.shape {
					case .Block:     cur_shape = .Block
					case .Beam:      cur_shape = .Beam
					case .Underline: cur_shape = .Underline
					}
					cur_rect := cursor_compute_rect(cur_c, cur_r, pane.rect, layout.metrics.cell_w, layout.metrics.cell_h, cur_pad_x, cur_pad_y, cur_shape)
					if cur_rect[0] + cur_rect[2] <= pane.rect[0] + pane.rect[2] &&
					   cur_rect[1] + cur_rect[3] <= pane.rect[1] + pane.rect[3] {
						style := gui.Style {
							position = .Absolute,
							inset    = {left = gui.px(cur_rect[0] * inv), top = gui.px(cur_rect[1] * inv)},
							width    = gui.px(max(f32(1), cur_rect[2] * inv)),
							height   = gui.px(max(f32(1), cur_rect[3] * inv)),
						}
						pal := term_palette()
						vis: gui.Visual
						if cur_shape == .Block {
							vis = {border_color = term_color(pal.text_faint), border_width = 1}
						} else {
							vis = {bg = term_color(pal.text_faint)}
						}
						gui.node_open(ui, "inactive_cursor", style, vis, key = u64(pane.id))
						gui.node_close(ui)
					}
				}
			}

			// Scrollback thumb
			if geom := scrollbar_geometry_for_pane(&pane, scale); geom.valid {
				pane_scrollbar_thumb(ui, geom, inv, hovered_sb == pane.id, dragged_sb == pane.id, u64(pane.id))
			}
		}
	}

	// 2. Split divider lines, then the jelly handles over them. A zoomed pane covers both.
	if tabs != nil {
		_, active_tab := tabs_feat.tabs_manager_get_active(tabs)
		if active_tab != nil && active_tab.split_tree != nil && !split_tree_zoomed(active_tab.split_tree, mux) {
			// Only the mux knows about zoom, so without it there are no lines.
			if mux != nil {
				r := active_tab.split_tree.rect
				line_key := u64(1)
				_emit_divider_lines_gui(ui, active_tab.split_tree, {r[0] * inv, r[1] * inv, r[2] * inv, r[3] * inv}, inv, &line_key)
			}
			hovered_div := mouse.hovered_split_node if mouse != nil else nil
			dragged_div := mouse.drag_split_node if mouse != nil else nil
			key_counter := u64(1)
			_emit_divider_handles_gui(ui, active_tab.split_tree, hovered_div, dragged_div, divider_anim, inv, &key_counter)
		}
	}

	// 3. Drag & drop target highlight
	if drop_effect != nil && drop_effect.enabled && drop_effect_is_active(drop_effect) && layout != nil {
		fade := drop_effect.exit_fade_t if drop_effect.is_exiting else 1.0
		if (drop_effect.is_dragging || drop_effect.is_exiting) && drop_effect.target_rect[2] > 20.0 && fade > 0.001 {
			pr := drop_effect.target_rect
			r := layout.metrics.border_radius * inv
			style := gui.Style {
				position = .Absolute,
				inset    = {left = gui.px(pr[0] * inv), top = gui.px(pr[1] * inv)},
				width    = gui.px(pr[2] * inv),
				height   = gui.px(pr[3] * inv),
			}
			pal := term_palette()
			vis := gui.Visual {
				bg           = _pc_alpha(term_color(pal.accent), 0.035 * fade),
				border_color = _pc_alpha(term_color(pal.accent), 0.35 * fade),
				border_width = 1.5,
				radius       = r,
			}
			gui.node_open(ui, "drop_target", style, vis)
			gui.node_close(ui)
		}
	}
}

// split_tree_zoomed: one pane of root fills the tab, as multiplexer_sync_split_rects lays it out.
split_tree_zoomed :: proc(root: ^chrome_splits.Split_Node, mux: ^mux_feat.Multiplexer) -> bool {
	if mux == nil || mux.zoomed_pane_id == 0 do return false
	return chrome_splits.split_tree_find_leaf(root, mux.zoomed_pane_id) != nil && mux_feat.multiplexer_get_pane(mux, mux.zoomed_pane_id) != nil
}

// _emit_divider_lines_gui draws a line in the middle of each gap. area (logical pixels)
// reaches up to the lines around node, not only to its panes, so lines meet in a T.
@(private = "file")
_emit_divider_lines_gui :: proc(ui: ^gui.Ui, node: ^chrome_splits.Split_Node, area: gui.Layout_Rect, inv: f32, key_counter: ^u64) {
	if node == nil || node.kind == .Leaf do return
	min_p, max_p := divider_bounds(node)
	at := math.floor((min_p + max_p) * 0.5 * inv)
	after := at + DIVIDER_LINE_W

	line, first, second := area, area, area
	if node.kind == .Horizontal {
		line.x, line.w = at, DIVIDER_LINE_W
		first.w = max(f32(0), at - area.x)
		second.x, second.w = after, max(f32(0), area.x + area.w - after)
	} else {
		line.y, line.h = at, DIVIDER_LINE_W
		first.h = max(f32(0), at - area.y)
		second.y, second.h = after, max(f32(0), area.y + area.h - after)
	}

	style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(line.x), top = gui.px(line.y)},
		width    = gui.px(line.w),
		height   = gui.px(line.h),
	}
	pal := term_palette()
	div_color := term_color(pal.surface_hover if pal.scheme == .Light else pal.surface)
	gui.node_open(ui, "divider_line", style, {bg = div_color}, key = key_counter^)
	gui.node_close(ui)
	key_counter^ += 1

	_emit_divider_lines_gui(ui, node.left, first, inv, key_counter)
	_emit_divider_lines_gui(ui, node.right, second, inv, key_counter)
}

@(private = "file")
_emit_divider_handles_gui :: proc(
	ui: ^gui.Ui,
	node: ^chrome_splits.Split_Node,
	hovered_node: ^chrome_splits.Split_Node,
	dragged_node: ^chrome_splits.Split_Node,
	anim: ^Divider_Anim_State,
	inv: f32,
	key_counter: ^u64,
) {
	if node == nil || node.kind == .Leaf do return
	is_dragged := (node == dragged_node)
	is_hovered := (node == hovered_node)

	has_handle := false
	handle_pos: f32 = 0
	handle_alpha: f32 = 0
	handle_stretch: f32 = 1

	if anim != nil && anim.active_node == node && anim.alpha > 0.005 {
		has_handle, handle_pos, handle_alpha, handle_stretch = true, anim.current_pos, anim.alpha, anim.stretch
	} else if anim == nil && (is_hovered || is_dragged) {
		has_handle, handle_pos, handle_alpha, handle_stretch = true, divider_node_center_pos(node), 1.0, 1.0
	}

	if has_handle {
		min_p, max_p := divider_bounds(node)
		c_axis := (min_p + max_p) * 0.5 * inv
		pos := handle_pos * inv
		pal := term_palette()
		bg_base := term_color(pal.accent) if is_dragged else (term_color(pal.surface_hover if pal.scheme == .Light else pal.surface_raised) if is_hovered else term_color(pal.surface_raised if pal.scheme == .Light else pal.surface))
		bg_a := (0.98 if is_dragged else (0.95 if is_hovered else 0.90)) * handle_alpha

		w, h: f32
		cx, cy: f32
		if node.kind == .Horizontal {
			h = 32.0 * handle_stretch
			w = max(f32(4.0), 6.0 / math.sqrt(max(f32(0.4), handle_stretch)))
			cx, cy = c_axis, pos
		} else {
			w = 32.0 * handle_stretch
			h = max(f32(4.0), 6.0 / math.sqrt(max(f32(0.4), handle_stretch)))
			cx, cy = pos, c_axis
		}
		rad := min(w, h) * 0.5
		k := key_counter^
		key_counter^ += 1
		style := gui.Style {
			position = .Absolute,
			inset    = {left = gui.px(cx - w * 0.5), top = gui.px(cy - h * 0.5)},
			width    = gui.px(w),
			height   = gui.px(h),
		}
		sh := term_shadow(pal.shadow_sm)
		sh.color = _pc_alpha(sh.color, handle_alpha)
		vis := gui.Visual {
			bg            = _pc_alpha(bg_base, bg_a),
			top_highlight = _pc_alpha(term_color(pal.top_highlight_soft), handle_alpha),
			bottom_shade  = _pc_alpha(term_color(pal.bottom_shade), handle_alpha),
			radius        = rad,
			shadow        = sh,
		}
		gui.node_open(ui, "divider_handle", style, vis, key = k)
		gui.node_close(ui)
	}

	_emit_divider_handles_gui(ui, node.left, hovered_node, dragged_node, anim, inv, key_counter)
	_emit_divider_handles_gui(ui, node.right, hovered_node, dragged_node, anim, inv, key_counter)
}

// Zoom_Pill_Hidden is the pane behind a zoomed one that needs the person most.
Zoom_Pill_Hidden :: struct {
	pane_id:      u32,
	name:         string,
	status_label: string,
	status_color: gui.Color, // dot and label
}

// Zoom_Pill_Result is about this frame only. hidden_pane_id is 0 unless hidden_clicked.
Zoom_Pill_Result :: struct {
	show_all_clicked: bool,
	hidden_clicked:   bool,
	hidden_pane_id:   u32,
}

// gui_zoom_pill_build draws the pill in the bottom right corner of the zoomed pane's card
// (logical pixels). Call it with only the gui's root node open. pane_count is all panes of
// the tab; with fewer than 2 nothing is hidden and there is no pill. An empty
// show_all_shortcut is left out. Set hidden only for a status that is urgent.
gui_zoom_pill_build :: proc(
	ui: ^gui.Ui,
	pane: gui.Layout_Rect,
	pane_count: int,
	show_all_shortcut: string,
	hidden: Maybe(Zoom_Pill_Hidden) = nil,
) -> (res: Zoom_Pill_Result) {
	if ui == nil || pane_count < 2 do return {}
	max_w := pane.w - 2 * ZOOM_PILL_INSET
	if max_w <= ZOOM_PILL_H || pane.h < ZOOM_PILL_H + 2 * ZOOM_PILL_INSET do return {}

	hidden_pane, has_hidden := hidden.?
	// In a narrow pane the content is cut on the left, so that Show All stays.
	style := gui.Style {
		position    = .Absolute,
		inset       = {
			right  = gui.px(ui.width - (pane.x + pane.w) + ZOOM_PILL_INSET),
			bottom = gui.px(ui.height - (pane.y + pane.h) + ZOOM_PILL_INSET),
		},
		max_width   = gui.px(max_w),
		height      = gui.px(ZOOM_PILL_H),
		padding     = {left = gui.px(ZOOM_PILL_PAD_LEFT), right = gui.px(ZOOM_PILL_PAD_RIGHT)},
		direction   = .Row,
		justify     = .Flex_End,
		align_items = .Center,
		column_gap  = gui.px(ZOOM_PILL_GAP),
	}
	pal := term_palette()
	visual := gui.Visual {
		bg            = term_color(pal.surface),
		top_highlight = term_color(pal.top_highlight_soft),
		bottom_shade  = term_color(pal.bottom_shade),
		border_color  = term_color(pal.danger_rim) if has_hidden else term_color(pal.border),
		border_width  = 1,
		radius        = ZOOM_PILL_H / 2,
		shadow        = term_shadow(pal.shadow_sm),
		flags         = {.Hit, .Clip}, // Hit: a click beside the buttons is not for the pane below
	}
	gui.node_open(ui, "zoom_pill", style, visual)
	defer gui.node_close(ui)

	count_buf: [40]u8 // node_open copies the text
	_zoom_pill_text(ui, fmt.bprintf(count_buf[:], "1 of %d panes", pane_count), term_color(pal.text_soft), key = 0)

	if has_hidden && _zoom_pill_hidden(ui, hidden_pane) {
		res.hidden_clicked = true
		res.hidden_pane_id = hidden_pane.pane_id
	}
	res.show_all_clicked = _zoom_pill_show_all(ui, show_all_shortcut)
	return res
}

@(private = "file")
_zoom_pill_hidden :: proc(ui: ^gui.Ui, pane: Zoom_Pill_Hidden) -> (clicked: bool) {
	style := gui.Style {
		height      = gui.px(ZOOM_BUTTON_H),
		min_width   = gui.px(0),
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(ZOOM_ITEM_GAP),
	}
	n := gui.node_open(ui, "zoom_hidden_pane", style, {cursor = .Pointer, flags = {.Hit}}, key = u64(pane.pane_id))
	defer gui.node_close(ui)

	gui.node_open(ui, "zoom_status_dot", {width = gui.px(ZOOM_DOT), height = gui.px(ZOOM_DOT), shrink = 0}, {bg = pane.status_color, radius = ZOOM_DOT / 2})
	gui.node_close(ui)

	if len(pane.name) > 0 {
		name_style := gui.Style {
			min_width   = gui.px(0),
			max_width   = gui.px(ZOOM_NAME_MAX_W),
			align_items = .Center,
			overflow    = {.Clip, .Clip},
		}
		gui.node_open(ui, "zoom_pane_name", name_style, {flags = {.Clip}})
		_zoom_pill_text(ui, pane.name, term_color(term_palette().text), key = 0)
		gui.node_close(ui)
	}
	_zoom_pill_text(ui, pane.status_label, pane.status_color, .Semi_Bold, key = 1)
	return .Clicked in gui.response(ui, n)
}

@(private = "file")
_zoom_pill_show_all :: proc(ui: ^gui.Ui, shortcut: string) -> (clicked: bool) {
	style := gui.Style {
		height      = gui.px(ZOOM_BUTTON_H),
		padding     = {left = gui.px(ZOOM_BUTTON_PAD_X), right = gui.px(ZOOM_BUTTON_PAD_X)},
		direction   = .Row,
		align_items = .Center,
		column_gap  = gui.px(ZOOM_ITEM_GAP),
		shrink      = 0,
	}
	n := gui.node_open(ui, "zoom_show_all", style, {})
	defer gui.node_close(ui)
	r := gui.response(ui, n)
	pal := term_palette()
	gui.node_set_visual(ui, n, {
		bg     = term_color(pal.surface_hover) if .Hovered in r else term_color(pal.surface_raised),
		radius = ZOOM_BUTTON_H / 2,
		cursor = .Pointer,
		flags  = {.Hit},
	})
	_zoom_pill_text(ui, "Show All", term_color(pal.text), .Medium, key = 0)
	_zoom_pill_text(ui, shortcut, term_color(pal.text_soft), .Medium, key = 1)
	return .Clicked in r
}

// _zoom_pill_text is one line at its measured size; the parent centers it.
@(private = "file")
_zoom_pill_text :: proc(ui: ^gui.Ui, text: string, color: gui.Color, weight := gui.Font_Weight.Regular, key: u64) {
	if len(text) == 0 do return
	gui.node_open(ui, "zoom_text", {shrink = 0}, {text_color = color, font_size = ZOOM_PILL_FONT, font_weight = weight}, text, key)
	gui.node_close(ui)
}
