package term

// Command Center: the palette of Term's commands (state + input). Tabs, groups and
// background sessions are found in the Overview (overview.odin).
// Part of Tier 3 Application Shell (src/app/term/*).
// Invariant: fixed-size row storage; rows are rebuilt only on open and on a
// query change (command_center_rank.odin).

import "vendor:sdl3"
import ui "../../../packages/ui"

COMMAND_CENTER_MAX_ROWS     :: 160
COMMAND_CENTER_VISIBLE_CAP :: 9

Command_Center_Row_Kind :: enum u8 { Header, Action }
Command_Center_Row :: struct {
	kind:     Command_Center_Row_Kind,
	category: Action_Category,
	action:   Action_Id,
	score:    int,
}

Command_Center_Outcome :: enum u8 { None, Run_Action }

Command_Center_Result :: struct {
	outcome: Command_Center_Outcome,
	action:  Action_Id,
	handled: bool,
}

Command_Center_State :: struct {
	visible:       bool,
	input:         Text_Input,
	rows:          [COMMAND_CENTER_MAX_ROWS]Command_Center_Row,
	row_count:     int,
	selected_idx:  int,
	hover_idx:     int, // -1 when no row is hovered
	scroll_offset: int,
	accum_wheel:   f32,
	anim_t:        f32,
	closing:       bool,
}

// _first_selectable returns the first non-header row (0 when none).
@(private = "file")
_first_selectable :: proc(cc: ^Command_Center_State) -> int {
	for i in 0..<cc.row_count do if cc.rows[i].kind != .Header do return i
	return 0
}

@(private = "file")
_adjust_scroll :: proc(cc: ^Command_Center_State) {
	if cc.selected_idx < cc.scroll_offset do cc.scroll_offset = cc.selected_idx
	if cc.selected_idx >= cc.scroll_offset + COMMAND_CENTER_VISIBLE_CAP {
		cc.scroll_offset = cc.selected_idx - (COMMAND_CENTER_VISIBLE_CAP - 1)
	}
	cc.scroll_offset = clamp(cc.scroll_offset, 0, max(0, cc.row_count - COMMAND_CENTER_VISIBLE_CAP))
}

// _select_row selects idx, or the first selectable row when idx is a header or out of range.
@(private = "file")
_select_row :: proc(cc: ^Command_Center_State, idx: int) {
	valid := idx >= 0 && idx < cc.row_count && cc.rows[idx].kind != .Header
	cc.selected_idx = idx if valid else _first_selectable(cc)
	cc.hover_idx = -1
	_adjust_scroll(cc)
}

@(private = "file")
_same_row :: proc(a, b: Command_Center_Row) -> bool {
	return a.kind == b.kind && a.action == b.action
}

@(private = "file")
_activate_row :: proc(cc: ^Command_Center_State, idx: int) -> Command_Center_Result {
	if idx < 0 || idx >= cc.row_count || cc.rows[idx].kind == .Header do return {handled = true}
	command_center_close(cc)
	return {outcome = .Run_Action, action = cc.rows[idx].action, handled = true}
}

// _step moves the selection by dir (±1) to the next non-header row, wrapping.
@(private = "file")
_step :: proc(cc: ^Command_Center_State, dir: int) {
	if cc.row_count == 0 do return
	idx := cc.selected_idx
	for _ in 0..<cc.row_count {
		idx = (idx + dir + cc.row_count) % cc.row_count
		if cc.rows[idx].kind != .Header do break
	}
	_select_row(cc, idx)
}

command_center_init :: proc(cc: ^Command_Center_State) {
	if cc == nil do return
	cc^ = {}
	cc.hover_idx = -1
	text_input_init(&cc.input)
}

command_center_open :: proc(cc: ^Command_Center_State) {
	if cc == nil do return
	cc.visible = true
	cc.closing = false
	cc.anim_t = 0
	text_input_clear(&cc.input)
	command_center_build_rows(cc)
	cc.scroll_offset, cc.accum_wheel = 0, 0
	_select_row(cc, -1)
}

command_center_toggle :: proc(cc: ^Command_Center_State) {
	if cc == nil do return
	if cc.visible do command_center_close(cc)
	else do command_center_open(cc)
}

command_center_close :: proc(cc: ^Command_Center_State) {
	if cc == nil do return
	cc.visible = false
	cc.closing = true
}

command_center_update :: proc(cc: ^Command_Center_State, dt: f32) -> (animating: bool) {
	if cc == nil do return false
	if cc.visible {
		cc.anim_t = min(1.0, cc.anim_t + dt / 0.12)
	} else if cc.closing {
		cc.anim_t = max(0.0, cc.anim_t - dt / 0.09)
		cc.closing = cc.anim_t > 0
	}
	animating = (cc.anim_t > 0 && cc.anim_t < 1) || cc.closing
	return
}

// _refresh rebuilds rows keeping the selected row when it survives.
@(private = "file")
_refresh :: proc(cc: ^Command_Center_State) {
	had := cc.selected_idx < cc.row_count
	prev := cc.rows[cc.selected_idx] if had else Command_Center_Row{}
	command_center_build_rows(cc)
	target := -1
	for i in 0..<cc.row_count do if had && _same_row(cc.rows[i], prev) do target = i
	_select_row(cc, target)
}

command_center_handle_wheel :: proc(cc: ^Command_Center_State, dy: f32) {
	if cc == nil || !cc.visible || cc.row_count <= COMMAND_CENTER_VISIBLE_CAP do return
	cc.accum_wheel += dy
	step := int(cc.accum_wheel)
	if step == 0 do return
	cc.accum_wheel -= f32(step)
	cc.scroll_offset = clamp(cc.scroll_offset - step, 0, cc.row_count - COMMAND_CENTER_VISIBLE_CAP)
}

command_center_handle_key :: proc(cc: ^Command_Center_State, key: sdl3.Keycode, mod: sdl3.Keymod) -> Command_Center_Result {
	if cc == nil || !cc.visible do return {}
	switch key {
	case sdl3.K_ESCAPE:
		command_center_close(cc)
		return {handled = true}
	case sdl3.K_TAB:
		return {handled = true} // modal: it never reaches a pane
	case sdl3.K_DOWN, sdl3.K_UP:
		_step(cc, 1 if key == sdl3.K_DOWN else -1)
		return {handled = true}
	case sdl3.K_RETURN, sdl3.K_KP_ENTER:
		return _activate_row(cc, cc.selected_idx)
	}
	changed, handled := text_input_handle_key(&cc.input, key, mod)
	if changed do _refresh(cc)
	return {handled = handled}
}

command_center_handle_text :: proc(cc: ^Command_Center_State, text: string) {
	if cc == nil || !cc.visible do return
	if text_input_insert(&cc.input, text) do _refresh(cc)
}

command_center_handle_click :: proc(
	cc: ^Command_Center_State,
	scene: ^ui.Ui_Scene,
	modal_box: ui.Ui_Box,
	mx, my: f32,
) -> Command_Center_Result {
	if cc == nil || !cc.visible do return {}
	hit, ok := ui.ui_scene_hit_test(scene, mx, my)
	if ok && hit.kind == .Modal_Row && hit.index >= 0 && hit.index < cc.row_count {
		return _activate_row(cc, hit.index)
	}
	if !ui.box_contains_point(modal_box, mx, my) do command_center_close(cc)
	return {handled = true}
}

command_center_handle_motion :: proc(cc: ^Command_Center_State, scene: ^ui.Ui_Scene, mx, my: f32) -> (changed: bool) {
	if cc == nil || !cc.visible do return false
	idx := -1
	hit, ok := ui.ui_scene_hit_test(scene, mx, my)
	if ok && hit.kind == .Modal_Row && hit.index >= 0 && hit.index < cc.row_count {
		if cc.rows[hit.index].kind != .Header do idx = hit.index
	}
	changed = idx != cc.hover_idx
	cc.hover_idx = idx
	return
}
