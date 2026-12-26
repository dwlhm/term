package term

// Pane-level chrome overlays rendered on packages/gui:
// - Inactive-pane cursor
// - Scrollback scrollbar thumbs
// - Split divider jelly drag handles
// - File-drop target highlight border

import "core:math"
import gui "../../../packages/gui"
import chrome_splits "../../../packages/splits"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"

@(private = "file")
PANE_CURSOR_FAINT :: gui.Color(0x6C7086FF) // Catppuccin Mocha overlay0
@(private = "file")
PANE_SCROLL_MUTED :: gui.Color(0xA6ADC8FF) // subtext0
@(private = "file")
PANE_ACCENT :: gui.Color(0x89B4FAFF) // blue
@(private = "file")
PANE_DIV_RAISED :: gui.Color(0x313244FF) // surface0
@(private = "file")
PANE_DIV_HOVER :: gui.Color(0x45475AFF) // surface1

@(private = "file")
_pc_alpha :: proc "contextless" (c: gui.Color, a: f32) -> gui.Color {
	a := clamp(a, 0, 1)
	r := u8((u32(c) >> 24) & 0xFF)
	g := u8((u32(c) >> 16) & 0xFF)
	b := u8((u32(c) >> 8) & 0xFF)
	base := f32(u32(c) & 0xFF) / 255
	return gui.rgba(r, g, b, u8(clamp(base * a, 0, 1) * 255))
}

// pane_scrollbar_thumb draws the thumb of geom, which is in physical pixels; inv = 1 / density.
pane_scrollbar_thumb :: proc(ui: ^gui.Ui, geom: Scrollbar_Geometry, inv: f32, hovered, dragged: bool, key: u64) {
	a: f32 = 0.70 if dragged else (0.55 if hovered else 0.30)
	style := gui.Style {
		position = .Absolute,
		inset    = {left = gui.px(geom.track_x * inv), top = gui.px(geom.thumb_y * inv)},
		width    = gui.px(SCROLLBAR_WIDTH),
		height   = gui.px(max(f32(4), geom.thumb_h * inv)),
	}
	gui.node_open(ui, "pane_scrollbar", style, {bg = _pc_alpha(PANE_SCROLL_MUTED, a), radius = SCROLLBAR_WIDTH * 0.5}, key = key)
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
						vis: gui.Visual
						if cur_shape == .Block {
							vis = {border_color = PANE_CURSOR_FAINT, border_width = 1}
						} else {
							vis = {bg = PANE_CURSOR_FAINT}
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

	// 2. Split divider jelly handles
	if tabs != nil {
		_, active_tab := tabs_feat.tabs_manager_get_active(tabs)
		if active_tab != nil && active_tab.split_tree != nil {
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
			vis := gui.Visual {
				bg           = _pc_alpha(PANE_ACCENT, 0.035 * fade),
				border_color = _pc_alpha(PANE_ACCENT, 0.35 * fade),
				border_width = 1.5,
				radius       = r,
			}
			gui.node_open(ui, "drop_target", style, vis)
			gui.node_close(ui)
		}
	}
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
		bg_base := PANE_ACCENT if is_dragged else (PANE_DIV_HOVER if is_hovered else PANE_DIV_RAISED)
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
		vis := gui.Visual {
			bg            = _pc_alpha(bg_base, bg_a),
			top_highlight = _pc_alpha(0xFFFFFF26, handle_alpha),
			bottom_shade  = _pc_alpha(0x00000059, handle_alpha),
			radius        = rad,
			shadow        = {offset = {0, 2}, blur = 6, color = _pc_alpha(0x00000080, handle_alpha)},
		}
		gui.node_open(ui, "divider_handle", style, vis, key = k)
		gui.node_close(ui)
	}

	_emit_divider_handles_gui(ui, node.left, hovered_node, dragged_node, anim, inv, key_counter)
	_emit_divider_handles_gui(ui, node.right, hovered_node, dragged_node, anim, inv, key_counter)
}
