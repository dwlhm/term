package ui_components

import "core:math"
import ui ".."
import "../splits"

DIVIDER_PROXIMITY_THRESHOLD :: f32(36.0)
DIVIDER_HIT_TOLERANCE       :: f32(6.0)
MAX_RESOLVED_DIVIDERS       :: 64

Resolved_Dividers :: struct {
	nodes: [MAX_RESOLVED_DIVIDERS]^splits.Split_Node,
	count: int,
}

Divider_Anim_State :: struct {
	active_node:  ^splits.Split_Node,
	current_pos:  f32,
	target_pos:   f32,
	velocity:     f32,
	alpha:        f32,
	target_alpha: f32,
	stretch:      f32,
}

divider_anim_reset :: proc(anim: ^Divider_Anim_State) {
	if anim == nil do return
	anim^ = Divider_Anim_State{stretch = 1.0}
}

divider_anim_is_active :: proc(anim: ^Divider_Anim_State) -> bool {
	if anim == nil do return false
	if anim.alpha > 0.001 do return true
	return anim.active_node != nil && (abs(anim.velocity) > 0.2 || abs(anim.current_pos - anim.target_pos) > 0.2)
}

divider_anim_update :: proc(anim: ^Divider_Anim_State, dt: f32) -> bool {
	if anim == nil || anim.active_node == nil do return false

	eff_dt := clamp(dt, f32(0.001), f32(0.05))
	omega: f32 = 22.0
	zeta: f32 = 0.72
	diff := anim.current_pos - anim.target_pos
	accel := -omega * omega * diff - 2.0 * zeta * omega * anim.velocity

	anim.velocity += accel * eff_dt
	anim.current_pos += anim.velocity * eff_dt

	speed := abs(anim.velocity)
	target_stretch := 1.0 + clamp(speed * 0.0006, f32(0.0), f32(0.35))
	anim.stretch += (target_stretch - anim.stretch) * clamp(eff_dt * 16.0, f32(0.0), f32(1.0))

	if anim.alpha < anim.target_alpha {
		anim.alpha = min(anim.target_alpha, anim.alpha + eff_dt / 0.10)
	} else if anim.alpha > anim.target_alpha {
		anim.alpha = max(anim.target_alpha, anim.alpha - eff_dt / 0.16)
	}

	if anim.target_alpha == 0.0 && anim.alpha <= 0.002 && abs(anim.velocity) < 0.4 && abs(diff) < 0.4 {
		anim.alpha = 0.0
		anim.velocity = 0.0
		anim.current_pos = anim.target_pos
		anim.stretch = 1.0
		anim.active_node = nil
		return false
	}
	return divider_anim_is_active(anim)
}

divider_node_center_pos :: proc(node: ^splits.Split_Node) -> f32 {
	if node == nil do return 0.0
	if node.kind == .Horizontal do return node.rect[1] + node.rect[3] * 0.5
	if node.kind == .Vertical do return node.rect[0] + node.rect[2] * 0.5
	return 0.0
}

@(private)
_divider_bounds :: proc(node: ^splits.Split_Node) -> (min_p, max_p: f32) {
	if node.kind == .Horizontal {
		if node.left != nil && node.right != nil {
			return node.left.rect[0] + node.left.rect[2], node.right.rect[0]
		}
		p := node.rect[0] + node.rect[2] * splits.split_effective_ratio(node)
		return p, p
	}
	if node.left != nil && node.right != nil {
		return node.left.rect[1] + node.left.rect[3], node.right.rect[1]
	}
	p := node.rect[1] + node.rect[3] * splits.split_effective_ratio(node)
	return p, p
}

@(private = "file")
_divider_resolve_recursive :: proc(scene: ^ui.Ui_Scene, node: ^splits.Split_Node, res: ^Resolved_Dividers, tol: f32) {
	if node == nil || node.kind == .Leaf do return
	if res.count < MAX_RESOLVED_DIVIDERS && scene != nil {
		idx := res.count
		res.nodes[idx] = node
		res.count += 1
		min_p, max_p := _divider_bounds(node)
		if node.kind == .Horizontal {
			div_w := max(max_p - min_p, f32(1.0))
			hit_r := [4]f32{max(f32(0), min_p - tol), node.rect[1], div_w + tol * 2.0, node.rect[3]}
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
				kind   = .Split_Divider,
				index  = idx,
				box    = ui.box_from_rect(hit_r),
				cursor = .Col_Resize,
			})
		} else if node.kind == .Vertical {
			div_h := max(max_p - min_p, f32(1.0))
			hit_r := [4]f32{node.rect[0], max(f32(0), min_p - tol), node.rect[2], div_h + tol * 2.0}
			ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
				kind   = .Split_Divider,
				index  = idx,
				box    = ui.box_from_rect(hit_r),
				cursor = .Row_Resize,
			})
		}
	}
	if node.left != nil do _divider_resolve_recursive(scene, node.left, res, tol)
	if node.right != nil do _divider_resolve_recursive(scene, node.right, res, tol)
}

divider_resolve_tree :: proc(scene: ^ui.Ui_Scene, root: ^splits.Split_Node, scale: f32 = 1.0) -> Resolved_Dividers {
	res: Resolved_Dividers
	if root == nil || root.kind == .Leaf do return res
	tol := DIVIDER_HIT_TOLERANCE * max(f32(1.0), scale)
	_divider_resolve_recursive(scene, root, &res, tol)
	return res
}

@(private = "file")
_divider_distance_and_pos :: proc(node: ^splits.Split_Node, pt: [2]f32) -> (dist, proj, center: f32) {
	if node == nil || node.kind == .Leaf do return 1e9, 0, 0
	min_p, max_p := _divider_bounds(node)
	c_axis := (min_p + max_p) * 0.5
	if node.kind == .Horizontal {
		dx := abs(pt.x - c_axis)
		y0, y1 := node.rect[1], node.rect[1] + node.rect[3]
		dy := y0 - pt.y if pt.y < y0 else (pt.y - y1 if pt.y > y1 else 0.0)
		return math.sqrt(dx * dx + dy * dy), clamp(pt.y, y0, y1), (y0 + y1) * 0.5
	}
	dy := abs(pt.y - c_axis)
	x0, x1 := node.rect[0], node.rect[0] + node.rect[2]
	dx := x0 - pt.x if pt.x < x0 else (pt.x - x1 if pt.x > x1 else 0.0)
	return math.sqrt(dx * dx + dy * dy), clamp(pt.x, x0, x1), (x0 + x1) * 0.5
}

@(private = "file")
_find_nearest_recursive :: proc(
	node: ^splits.Split_Node, pt: [2]f32,
	best_node: ^^splits.Split_Node, best_dist, best_proj, best_center: ^f32,
) {
	if node == nil || node.kind == .Leaf do return
	if d, proj, center := _divider_distance_and_pos(node, pt); d < best_dist^ {
		best_dist^, best_node^, best_proj^, best_center^ = d, node, proj, center
	}
	if node.left != nil do _find_nearest_recursive(node.left, pt, best_node, best_dist, best_proj, best_center)
	if node.right != nil do _find_nearest_recursive(node.right, pt, best_node, best_dist, best_proj, best_center)
}

divider_find_nearest :: proc(node: ^splits.Split_Node, pt: [2]f32) -> (nearest: ^splits.Split_Node, min_dist, proj_pos, center_pos: f32) {
	min_dist = 1e9
	if node != nil && node.kind != .Leaf {
		_find_nearest_recursive(node, pt, &nearest, &min_dist, &proj_pos, &center_pos)
	}
	return
}

divider_anim_on_mouse_move :: proc(
	anim: ^Divider_Anim_State, root: ^splits.Split_Node,
	pt: [2]f32, hovered_node: ^splits.Split_Node, scale: f32 = 1.0,
) {
	if anim == nil || root == nil do return
	nearest, dist, proj_pos, center_pos := divider_find_nearest(root, pt)
	threshold := DIVIDER_PROXIMITY_THRESHOLD * scale

	if nearest != nil && (hovered_node == nearest || dist <= threshold) {
		if anim.active_node != nearest {
			if anim.active_node == nil || anim.alpha <= 0.05 {
				anim.current_pos = center_pos
				anim.velocity = 0.0
			}
			anim.active_node = nearest
		}
		handle_half := 20.0 * scale
		span_len := nearest.rect[3] if nearest.kind == .Horizontal else nearest.rect[2]
		span_start := nearest.rect[1] if nearest.kind == .Horizontal else nearest.rect[0]
		min_p, max_p := span_start + handle_half, span_start + span_len - handle_half
		anim.target_pos = (min_p + max_p) * 0.5 if min_p > max_p else clamp(proj_pos, min_p, max_p)
		anim.target_alpha = 1.0 if hovered_node == nearest else max(f32(0.35), clamp(1.0 - (dist / threshold), f32(0.0), f32(1.0)))
	} else {
		divider_anim_on_mouse_leave(anim)
	}
}

divider_anim_on_mouse_leave :: proc(anim: ^Divider_Anim_State) {
	if anim == nil do return
	anim.target_alpha = 0.0
	if anim.active_node != nil do anim.target_pos = divider_node_center_pos(anim.active_node)
}

divider_anim_on_drag :: proc(anim: ^Divider_Anim_State, node: ^splits.Split_Node, cursor_pos: f32, scale: f32 = 1.0) {
	if anim == nil || node == nil do return
	anim.active_node = node
	anim.target_alpha = 1.0
	handle_half := 20.0 * scale
	span_len := node.rect[3] if node.kind == .Horizontal else node.rect[2]
	span_start := node.rect[1] if node.kind == .Horizontal else node.rect[0]
	min_p, max_p := span_start + handle_half, span_start + span_len - handle_half
	anim.target_pos = (min_p + max_p) * 0.5 if min_p > max_p else clamp(cursor_pos, min_p, max_p)
}
