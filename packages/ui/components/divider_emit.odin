package ui_components

import "core:math"
import ui ".."
import dl "../draw_list"
import "../splits"

@(private = "file")
_divider_handle_colors :: proc(is_dragged, is_hovered: bool, alpha: f32) -> [4]f32 {
	if is_dragged {
		return ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, 0.98 * alpha)
	}
	if is_hovered {
		return ui.color_with_alpha(ui.COLOR_CHROME_HOVER, 0.95 * alpha)
	}
	return ui.color_with_alpha(ui.COLOR_CHROME_RAISED, 0.90 * alpha)
}

@(private = "file")
_emit_jelly_handle :: proc(
	draw_list: ^dl.Ui_Draw_List, cx, cy, alpha, stretch: f32,
	is_dragged, is_hovered, is_horiz_split: bool, scale: f32,
) {
	bg_col := _divider_handle_colors(is_dragged, is_hovered, alpha)

	if is_horiz_split {
		base_w, base_h := 6.0 * scale, 32.0 * scale
		h := base_h * stretch
		w := max(4.0 * scale, base_w / math.sqrt(max(f32(0.4), stretch)))
		r := w * 0.5
		rect := [4]f32{cx - w * 0.5, cy - h * 0.5, w, h}
		dl.ui_draw_shadow(draw_list, rect, ui.color_with_alpha(ui.COLOR_CHROME_SHADOW, alpha), r, {}, 2.5 * scale)
		dl.ui_draw_rounded_rect(draw_list, rect, bg_col, r)
	} else {
		base_w, base_h := 32.0 * scale, 6.0 * scale
		w := base_w * stretch
		h := max(4.0 * scale, base_h / math.sqrt(max(f32(0.4), stretch)))
		r := h * 0.5
		rect := [4]f32{cx - w * 0.5, cy - h * 0.5, w, h}
		dl.ui_draw_shadow(draw_list, rect, ui.color_with_alpha(ui.COLOR_CHROME_SHADOW, alpha), r, {}, 2.5 * scale)
		dl.ui_draw_rounded_rect(draw_list, rect, bg_col, r)
	}
}

divider_emit_tree :: proc(
	draw_list: ^dl.Ui_Draw_List,
	node: ^splits.Split_Node,
	hovered_node: ^splits.Split_Node,
	dragged_node: ^splits.Split_Node,
	anim: ^Divider_Anim_State = nil,
	scale: f32 = 1.0,
) {
	if draw_list == nil || node == nil || node.kind == .Leaf do return

	is_dragged := (node == dragged_node)
	is_hovered := (node == hovered_node)

	has_handle := false
	handle_pos: f32 = 0.0
	handle_alpha: f32 = 0.0
	handle_stretch: f32 = 1.0

	if anim != nil && anim.active_node == node && anim.alpha > 0.005 {
		has_handle, handle_pos, handle_alpha, handle_stretch = true, anim.current_pos, anim.alpha, anim.stretch
	} else if anim == nil && (is_hovered || is_dragged) {
		has_handle, handle_pos, handle_alpha, handle_stretch = true, divider_node_center_pos(node), 1.0, 1.0
	}

	if has_handle {
		min_p, max_p := _divider_bounds(node)
		c_axis := (min_p + max_p) * 0.5
		if node.kind == .Horizontal {
			_emit_jelly_handle(draw_list, c_axis, handle_pos, handle_alpha, handle_stretch, is_dragged, is_hovered, true, scale)
		} else if node.kind == .Vertical {
			_emit_jelly_handle(draw_list, handle_pos, c_axis, handle_alpha, handle_stretch, is_dragged, is_hovered, false, scale)
		}
	}

	if node.left != nil do divider_emit_tree(draw_list, node.left, hovered_node, dragged_node, anim, scale)
	if node.right != nil do divider_emit_tree(draw_list, node.right, hovered_node, dragged_node, anim, scale)
}
