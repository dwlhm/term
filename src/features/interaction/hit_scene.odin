package feature_interaction

import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import chrome_splits "../../../packages/ui/splits"
import terminal_grid "../../../packages/vt/grid"
import multiplexer "../multiplexer"
import tabs "../tabs"

@(private)
_push_pane_hits :: proc(scene: ^ui.Ui_Scene, node: ^chrome_splits.Split_Node) {
	if node == nil do return
	if node.kind == .Leaf {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind   = .Pane_Content,
			id     = node.pane_id,
			box    = ui.box_from_rect(node.rect),
			cursor = .Text,
		})
		return
	}
	_push_pane_hits(scene, node.left)
	_push_pane_hits(scene, node.right)
}

@(private)
_build_hit_scene :: proc(
	scene: ^ui.Ui_Scene,
	tm: ^tabs.Tabs_Manager,
	split_root: ^chrome_splits.Split_Node,
) -> comp.Resolved_Dividers {
	screen_w := tm.bar_rect[2]
	screen_h := tm.bar_rect[1] + tm.bar_rect[3]
	if split_root != nil {
		screen_w = max(screen_w, split_root.rect[0] + split_root.rect[2])
		screen_h = max(screen_h, split_root.rect[1] + split_root.rect[3])
	}
	ui.ui_scene_reset(scene, screen_w, screen_h)
	_push_pane_hits(scene, split_root)
	dividers := comp.divider_resolve_tree(scene, split_root)
	items_buf: [comp.MAX_RESOLVED_TABS]comp.Tab_Item_Props
	if props, ok := tabs.tabs_manager_tab_bar_props(tm, &items_buf); ok {
		_ = comp.tab_bar_resolve(scene, props)
	}
	return dividers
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
