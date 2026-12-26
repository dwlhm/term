package feature_interaction

import chrome_splits "../../../packages/splits"
import terminal_grid "../../../packages/vt/grid"
import multiplexer "../multiplexer"

@(private = "file")
INTERACTION_DIVIDER_TOL :: f32(6.0)

@(private)
Hit_Kind :: enum u8 {
	None,
	Split_Divider,
	Pane_Content,
}

@(private)
Hit_Result :: struct {
	kind:    Hit_Kind,
	pane_id: u32,
	divider: ^chrome_splits.Split_Node,
}

@(private = "file")
_divider_bounds :: proc(node: ^chrome_splits.Split_Node) -> (min_p, max_p: f32) {
	if node.kind == .Horizontal {
		if node.left != nil && node.right != nil {
			return node.left.rect[0] + node.left.rect[2], node.right.rect[0]
		}
		p := node.rect[0] + node.rect[2] * chrome_splits.split_effective_ratio(node)
		return p, p
	}
	if node.left != nil && node.right != nil {
		return node.left.rect[1] + node.left.rect[3], node.right.rect[1]
	}
	p := node.rect[1] + node.rect[3] * chrome_splits.split_effective_ratio(node)
	return p, p
}

@(private = "file")
_hit_divider :: proc(node: ^chrome_splits.Split_Node, x, y: f32) -> ^chrome_splits.Split_Node {
	if node == nil || node.kind == .Leaf do return nil
	min_p, max_p := _divider_bounds(node)
	if node.kind == .Horizontal {
		if x >= min_p - INTERACTION_DIVIDER_TOL && x <= max_p + INTERACTION_DIVIDER_TOL &&
		   y >= node.rect[1] && y <= node.rect[1] + node.rect[3] {
			return node
		}
	} else if node.kind == .Vertical {
		if y >= min_p - INTERACTION_DIVIDER_TOL && y <= max_p + INTERACTION_DIVIDER_TOL &&
		   x >= node.rect[0] && x <= node.rect[0] + node.rect[2] {
			return node
		}
	}
	if d := _hit_divider(node.left, x, y); d != nil do return d
	return _hit_divider(node.right, x, y)
}

@(private = "file")
_hit_pane :: proc(node: ^chrome_splits.Split_Node, x, y: f32) -> (u32, bool) {
	if node == nil do return 0, false
	if node.kind == .Leaf {
		r := node.rect
		if x >= r[0] && x < r[0] + r[2] && y >= r[1] && y < r[1] + r[3] {
			return node.pane_id, true
		}
		return 0, false
	}
	if id, ok := _hit_pane(node.left, x, y); ok do return id, true
	return _hit_pane(node.right, x, y)
}

@(private)
_hit_test_splits :: proc(split_root: ^chrome_splits.Split_Node, x, y: f32) -> Hit_Result {
	if split_root == nil do return {}
	if d := _hit_divider(split_root, x, y); d != nil {
		return {kind = .Split_Divider, divider = d}
	}
	if id, ok := _hit_pane(split_root, x, y); ok {
		return {kind = .Pane_Content, pane_id = id}
	}
	return {}
}

@(private)
_begin_pane_selection :: proc(
	s: ^Interaction_State,
	pane: ^multiplexer.Pane_Entry,
	pane_id: u32,
	pos: [2]f32,
	clicks: int,
) {
	if pane == nil || pane.kind != .Terminal do return
	s.mode = .Selecting_Text
	s.selection.active = true
	s.selection.pane_id = pane_id
	scroll_off := pane.session.scroll_offset if pane.session != nil else 0
	c_r, c_c := pixel_to_cell(pos, pane.rect, s.cell_width, s.cell_height, 0.0, 0.0)
	c_r -= scroll_off

	if clicks >= 3 {
		cols := pane.session.term.cols if pane.session != nil else 80
		start_c, end_c := line_find_bounds(cols)
		s.selection.mode = .Line
		s.selection.start_cell = {row = c_r, col = start_c}
		s.selection.end_cell = {row = c_r, col = end_c}
		return
	}
	if clicks == 2 {
		start_c, end_c := max(0, c_c), max(0, c_c)
		if pane.session != nil {
			if row := terminal_grid.grid_get_row(&pane.session.term.grid, c_r); row != nil {
				start_c, end_c = word_find_bounds(row, max(0, c_c))
			}
		}
		s.selection.mode = .Word
		s.selection.start_cell = {row = c_r, col = start_c}
		s.selection.end_cell = {row = c_r, col = end_c}
		return
	}
	s.selection.mode = .Stream
	s.selection.start_cell = {row = c_r, col = max(0, c_c)}
	s.selection.end_cell = s.selection.start_cell
}
