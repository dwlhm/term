package feature_interaction

import ui "../../../packages/ui"
import chrome_splits "../../../packages/ui/splits"
import ss "../../../packages/state_sync"
import multiplexer "../multiplexer"
import session "../session"
import tabs "../tabs"

Modifier_Flags :: bit_set[Modifier_Key]
Modifier_Key :: enum {
	Shift,
	Ctrl,
	Alt,
	Cmd,
}

Interaction_Mode :: enum {
	Idle,
	Dragging_Divider,
	Selecting_Text,
}

Action_Kind :: enum {
	None,
	Tab_Selected,
	Tab_Closed,
	Tab_New_Requested,
	Pane_Focused,
	Pane_Split_Requested,
	Text_Copied,
	Text_Selected_All,
}

Interaction_Action :: struct {
	kind:    Action_Kind,
	index:   int,
	pane_id: u32,
}

Interaction_State :: struct {
	mode:           Interaction_Mode,
	selection:      Text_Selection,
	dragged_node:   ^chrome_splits.Split_Node,
	cell_width:     f32,
	cell_height:    f32,
	last_mouse_pos: [2]f32,
	clipboard_buf:  [4096]u8,
	clipboard_len:  int,
}

interaction_init :: proc(s: ^Interaction_State, cell_w: f32 = 8.5, cell_h: f32 = 17.0) {
	if s == nil do return
	s.mode = .Idle
	s.selection.active = false
	s.dragged_node = nil
	s.cell_width = max(1.0, cell_w)
	s.cell_height = max(1.0, cell_h)
	s.last_mouse_pos = {0.0, 0.0}
	s.clipboard_len = 0
}

interaction_on_mouse_down :: proc(
	s: ^Interaction_State,
	tm: ^tabs.Tabs_Manager,
	mux: ^multiplexer.Multiplexer,
	pos: [2]f32,
	button: int,
	mods: Modifier_Flags,
	clicks: int = 1,
) -> Interaction_Action {
	if s == nil || tm == nil || mux == nil do return {kind = .None}
	s.last_mouse_pos = pos

	_, active_tab := tabs.tabs_manager_get_active(tm)
	split_root: ^chrome_splits.Split_Node = active_tab.split_tree if active_tab != nil else nil

	scene: ui.Ui_Scene
	dividers := _build_hit_scene(&scene, tm, split_root)
	hit, ok := ui.ui_scene_hit_test(&scene, pos.x, pos.y)
	if !ok do return {kind = .None}

	#partial switch hit.kind {
	case .Tab_Item:
		tabs.tabs_manager_select_tab(tm, hit.index)
		return {kind = .Tab_Selected, index = hit.index}
	case .Tab_Close:
		tabs.tabs_manager_close_tab(tm, hit.index)
		return {kind = .Tab_Closed, index = hit.index}
	case .Split_Divider:
		if hit.index >= 0 && hit.index < dividers.count {
			s.mode = .Dragging_Divider
			s.dragged_node = dividers.nodes[hit.index]
		}
		return {kind = .None}
	case .Pane_Content:
		multiplexer.multiplexer_focus_pane(mux, hit.id)
		_begin_pane_selection(s, multiplexer.multiplexer_get_pane(mux, hit.id), hit.id, pos, clicks)
		return {kind = .Pane_Focused, pane_id = hit.id}
	}
	return {kind = .None}
}

interaction_on_mouse_move :: proc(
	s: ^Interaction_State,
	mux: ^multiplexer.Multiplexer,
	pos: [2]f32,
	mods: Modifier_Flags,
) {
	if s == nil || mux == nil do return
	s.last_mouse_pos = pos

	switch s.mode {
	case .Dragging_Divider:
		node := s.dragged_node
		if node == nil || node.kind == .Leaf do return
		if node.kind == .Horizontal {
			node.ratio = clamp((pos.x - node.rect[0]) / max(1.0, node.rect[2]), 0.1, 0.9)
		} else if node.kind == .Vertical {
			node.ratio = clamp((pos.y - node.rect[1]) / max(1.0, node.rect[3]), 0.1, 0.9)
		}
	case .Selecting_Text:
		pane := multiplexer.multiplexer_get_pane(mux, s.selection.pane_id)
		if pane == nil do return
		scroll_off := pane.session.scroll_offset if pane.session != nil else 0
		c_r, c_c := pixel_to_cell(pos, pane.rect, s.cell_width, s.cell_height, 0.0, 0.0)
		s.selection.end_cell = {row = c_r - scroll_off, col = max(0, c_c)}
	case .Idle:
	}
}

interaction_on_mouse_up :: proc(
	s: ^Interaction_State,
	mux: ^multiplexer.Multiplexer,
	button: int,
) {
	if s == nil || mux == nil do return
	switch s.mode {
	case .Dragging_Divider:
		s.mode = .Idle
		s.dragged_node = nil
	case .Selecting_Text:
		s.mode = .Idle
	case .Idle:
	}
}

@(private = "file")
_handle_shortcut :: proc(
	s: ^Interaction_State,
	tm: ^tabs.Tabs_Manager,
	mux: ^multiplexer.Multiplexer,
	key_char: rune,
) -> (Interaction_Action, bool) {
	switch key_char {
	case 't', 'T':
		return {kind = .Tab_New_Requested}, true
	case 'w', 'W':
		if act_idx, _ := tabs.tabs_manager_get_active(tm); act_idx >= 0 {
			tabs.tabs_manager_close_tab(tm, act_idx)
			return {kind = .Tab_Closed, index = act_idx}, true
		}
	case 'd':
		return {kind = .Pane_Split_Requested}, true
	case 'a', 'A':
		pane := multiplexer.multiplexer_get_focused_pane(mux)
		if pane == nil || pane.session == nil do return {}, false
		g := &pane.session.term.grid
		s.selection = {true, .Stream, pane.id, {-g.history_count, 0}, {pane.session.term.rows - 1, max(0, pane.session.term.cols - 1)}}
		return {kind = .Text_Selected_All, pane_id = pane.id}, true
	case 'c', 'C':
		if !s.selection.active do return {}, false
		pane := multiplexer.multiplexer_get_pane(mux, s.selection.pane_id)
		if pane == nil || pane.session == nil do return {}, false
		if text, ok := session_extract_selection(pane.session, s.selection, context.temp_allocator); ok {
			s.clipboard_len = copy(s.clipboard_buf[:], text)
			return {kind = .Text_Copied}, true
		}
	}
	return {}, false
}

interaction_on_key_press :: proc(
	s: ^Interaction_State,
	tm: ^tabs.Tabs_Manager,
	mux: ^multiplexer.Multiplexer,
	key_char: rune,
	mods: Modifier_Flags,
) -> Interaction_Action {
	if s == nil || tm == nil || mux == nil do return {kind = .None}

	if .Cmd in mods || .Ctrl in mods {
		if act, handled := _handle_shortcut(s, tm, mux, key_char); handled do return act
	}

	pane := multiplexer.multiplexer_get_focused_pane(mux)
	if pane != nil && pane.kind == .Terminal && pane.session != nil {
		s.selection.active = false
		if key_char >= 0 && key_char <= 127 {
			buf := [1]u8{u8(key_char)}
			_ = session.session_send_input(pane.session, pane.surface_id, ss.Raw_Input{bytes = buf[:]})
		}
	}
	return {kind = .None}
}
