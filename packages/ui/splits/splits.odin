package splits

// Pure Declarative UI Geometry Engine - Binary Split Tree Topology.
// Part of core_chrome: Tier 1 Autonomous Core Primitives. Invariant: ZERO GPU Dependencies.

import "base:runtime"
import "core:math"
import "../draw_list"

Split_Kind :: enum { Leaf, Horizontal, Vertical }
Split_Drop_Zone :: enum u8 { None, Left, Right, Top, Bottom }

Split_Node :: struct {
	kind:    Split_Kind,
	ratio:   f32,
	pane_id: u32,
	left:    ^Split_Node,
	right:   ^Split_Node,
	rect:    [4]f32,
}

split_node_create_leaf :: proc(pane_id: u32, allocator := context.allocator) -> ^Split_Node {
	node := new(Split_Node, allocator)
	node.kind = .Leaf
	node.pane_id = pane_id
	node.ratio = 0.5
	return node
}

split_node_split :: proc(node: ^Split_Node, kind: Split_Kind, ratio: f32, new_pane_id: u32, allocator := context.allocator) -> (left: ^Split_Node, right: ^Split_Node) {
	if node == nil || node.kind != .Leaf do return nil, nil

	left = new(Split_Node, allocator)
	left.kind = .Leaf
	left.pane_id = node.pane_id
	left.ratio = 0.5

	right = new(Split_Node, allocator)
	right.kind = .Leaf
	right.pane_id = new_pane_id
	right.ratio = 0.5

	node.kind = kind
	node.ratio = clamp(_finite_ratio_or_half(ratio), 0.1, 0.9)
	node.pane_id = 0
	node.left, node.right = left, right
	return left, right
}

split_compute_drop_zone :: proc(rect: [4]f32, pt: [2]f32, gap: f32 = 8.0) -> (zone: Split_Drop_Zone, preview_rect: [4]f32) {
	if rect[2] <= 0 || rect[3] <= 0 do return .None, {}
	if pt.x < rect[0] || pt.x > rect[0] + rect[2] || pt.y < rect[1] || pt.y > rect[1] + rect[3] do return .None, {}

	dl := pt.x - rect[0]
	dr := (rect[0] + rect[2]) - pt.x
	dt := pt.y - rect[1]
	db := (rect[1] + rect[3]) - pt.y

	zone = .Left
	min_d := dl
	if dr < min_d { min_d = dr; zone = .Right }
	if dt < min_d { min_d = dt; zone = .Top }
	if db < min_d { min_d = db; zone = .Bottom }

	rx, ry, rw, rh := rect[0], rect[1], rect[2], rect[3]
	switch zone {
	case .None:
		preview_rect = {}
	case .Left:
		hw := max(f32(0.0), (rw - gap) * 0.5)
		preview_rect = {rx, ry, hw, rh}
	case .Right:
		hw := max(f32(0.0), (rw - gap) * 0.5)
		preview_rect = {rx + rw - hw, ry, hw, rh}
	case .Top:
		hh := max(f32(0.0), (rh - gap) * 0.5)
		preview_rect = {rx, ry, rw, hh}
	case .Bottom:
		hh := max(f32(0.0), (rh - gap) * 0.5)
		preview_rect = {rx, ry + rh - hh, rw, hh}
	}
	return zone, preview_rect
}

split_node_graft :: proc(target_leaf: ^Split_Node, zone: Split_Drop_Zone, incoming: ^Split_Node, initial_ratio: f32 = 0.5, allocator := context.allocator) -> ^Split_Node {
	if target_leaf == nil || target_leaf.kind != .Leaf || incoming == nil || zone == .None do return nil

	old_leaf := new(Split_Node, allocator)
	old_leaf.kind = .Leaf
	old_leaf.pane_id = target_leaf.pane_id
	old_leaf.ratio = 0.5
	old_leaf.rect = target_leaf.rect

	target_leaf.kind = .Horizontal if (zone == .Left || zone == .Right) else .Vertical
	target_leaf.ratio = clamp(_finite_ratio_or_half(initial_ratio), 0.1, 0.9)
	target_leaf.pane_id = 0

	if zone == .Left || zone == .Top {
		target_leaf.left, target_leaf.right = incoming, old_leaf
	} else {
		target_leaf.left, target_leaf.right = old_leaf, incoming
	}
	return target_leaf
}

_finite_ratio_or_half :: proc(ratio: f32) -> f32 {
	if math.is_nan(ratio) || math.is_inf(ratio) do return 0.5
	return ratio
}

split_effective_ratio :: proc(node: ^Split_Node) -> f32 {
	if node == nil do return 0.5
	return clamp(_finite_ratio_or_half(node.ratio), 0.05, 0.95)
}

split_tree_destroy :: proc(node: ^Split_Node, allocator := context.allocator) {
	if node == nil do return
	if node.left != nil do split_tree_destroy(node.left, allocator)
	if node.right != nil do split_tree_destroy(node.right, allocator)
	free(node, allocator)
}

split_tree_collect_pane_ids :: proc(node: ^Split_Node, ids: ^[dynamic]u32) {
	if node == nil || ids == nil do return
	if node.kind == .Leaf {
		append(ids, node.pane_id)
		return
	}
	split_tree_collect_pane_ids(node.left, ids)
	split_tree_collect_pane_ids(node.right, ids)
}

split_tree_find_leaf :: proc(node: ^Split_Node, pane_id: u32) -> ^Split_Node {
	if node == nil do return nil
	if node.kind == .Leaf {
		if node.pane_id == pane_id do return node
		return nil
	}
	if found := split_tree_find_leaf(node.left, pane_id); found != nil do return found
	return split_tree_find_leaf(node.right, pane_id)
}

split_tree_first_leaf :: proc(node: ^Split_Node) -> ^Split_Node {
	if node == nil do return nil
	if node.kind == .Leaf do return node
	if left := split_tree_first_leaf(node.left); left != nil do return left
	return split_tree_first_leaf(node.right)
}

split_tree_pane_count :: proc(node: ^Split_Node) -> int {
	if node == nil do return 0
	if node.kind == .Leaf do return 1
	return split_tree_pane_count(node.left) + split_tree_pane_count(node.right)
}

split_tree_remove_pane :: proc(root: ^^Split_Node, pane_id: u32, allocator := context.allocator) -> bool {
	if root == nil || root^ == nil do return false
	curr := root^
	if curr.kind == .Leaf {
		if curr.pane_id == pane_id {
			split_tree_destroy(curr, allocator)
			root^ = nil
			return true
		}
		return false
	}
	if curr.left != nil && curr.left.kind == .Leaf && curr.left.pane_id == pane_id {
		sibling := curr.right
		free(curr.left, allocator)
		free(curr, allocator)
		root^ = sibling
		return true
	}
	if curr.right != nil && curr.right.kind == .Leaf && curr.right.pane_id == pane_id {
		sibling := curr.left
		free(curr.right, allocator)
		free(curr, allocator)
		root^ = sibling
		return true
	}
	if curr.left != nil && split_tree_remove_pane(&curr.left, pane_id, allocator) do return true
	if curr.right != nil && split_tree_remove_pane(&curr.right, pane_id, allocator) do return true
	return false
}

split_tree_layout :: proc(node: ^Split_Node, target_rect: [4]f32) {
	if node == nil do return
	node.rect = target_rect
	if node.kind == .Leaf do return

	x, y, w, h := target_rect[0], target_rect[1], target_rect[2], target_rect[3]
	ratio := split_effective_ratio(node)

	if node.kind == .Horizontal {
		split_w := w * ratio
		if node.left != nil do split_tree_layout(node.left, {x, y, split_w, h})
		if node.right != nil do split_tree_layout(node.right, {x + split_w, y, w - split_w, h})
	} else if node.kind == .Vertical {
		split_h := h * ratio
		if node.left != nil do split_tree_layout(node.left, {x, y, w, split_h})
		if node.right != nil do split_tree_layout(node.right, {x, y + split_h, w, h - split_h})
	}
}

split_tree_emit_dividers :: proc(
	node: ^Split_Node,
	dl: ^draw_list.Ui_Draw_List,
	divider_thickness: f32 = 1.0,
	color: [4]f32 = {0.25, 0.26, 0.28, 1.0},
) {
	if node == nil || dl == nil || node.kind == .Leaf do return

	x, y, w, h := node.rect[0], node.rect[1], node.rect[2], node.rect[3]
	ratio := split_effective_ratio(node)

	if node.kind == .Horizontal {
		split_x := x + w * ratio - divider_thickness * 0.5
		draw_list.ui_draw_rect(dl, {split_x, y, divider_thickness, h}, color)
	} else if node.kind == .Vertical {
		split_y := y + h * ratio - divider_thickness * 0.5
		draw_list.ui_draw_rect(dl, {x, split_y, w, divider_thickness}, color)
	}

	if node.left != nil do split_tree_emit_dividers(node.left, dl, divider_thickness, color)
	if node.right != nil do split_tree_emit_dividers(node.right, dl, divider_thickness, color)
}

// split_layout_uniform_gaps distributes target_rect recursively ensuring
// the gap between adjacent child panes equals gap.
split_layout_uniform_gaps :: proc(node: ^Split_Node, target_rect: [4]f32, gap: f32 = 8.0) {
	if node == nil do return
	node.rect = target_rect
	if node.kind == .Leaf do return

	x, y, w, h := target_rect[0], target_rect[1], target_rect[2], target_rect[3]
	ratio := split_effective_ratio(node)

	if node.kind == .Horizontal {
		avail_w := max(f32(0), w - gap)
		left_w := avail_w * ratio
		right_w := avail_w - left_w

		if node.left != nil {
			split_layout_uniform_gaps(node.left, {x, y, left_w, h}, gap)
		}
		if node.right != nil {
			split_layout_uniform_gaps(node.right, {x + left_w + gap, y, right_w, h}, gap)
		}
	} else if node.kind == .Vertical {
		avail_h := max(f32(0), h - gap)
		top_h := avail_h * ratio
		bottom_h := avail_h - top_h

		if node.left != nil {
			split_layout_uniform_gaps(node.left, {x, y, w, top_h}, gap)
		}
		if node.right != nil {
			split_layout_uniform_gaps(node.right, {x, y + top_h + gap, w, bottom_h}, gap)
		}
	}
}
