package term

// Command Center: Commands / Tabs / Sessions palette (state + input).
// Part of Tier 3 Application Shell (src/app/term/*).
// Invariant: fixed-size row storage; rows are rebuilt only on open, mode
// switch, query change or refresh (command_center_rank.odin).

import "vendor:sdl3"
import ui "../../../packages/ui"
import tabs_feat "../../features/tabs"
import sess_feat "../../features/session"
import mux_feat "../../features/multiplexer"

COMMAND_CENTER_MAX_ROWS     :: 160
COMMAND_CENTER_VISIBLE_CAP :: 9

Command_Center_Mode :: enum u8 { Commands, Tabs, Sessions }
Command_Center_Row_Kind :: enum u8 { Header, Action, Tab, Session }
Command_Center_Row :: struct {
	kind:       Command_Center_Row_Kind,
	category:   Action_Category,
	action:     Action_Id,
	tab_index:  int,
	session_id: u32,
	// session_peer: the peer whose core runs session_id ("" = this machine);
	// a copy, as registry entries move.
	session_peer: sess_feat.Registry_Text,
	score:      int,
}

Command_Center_Outcome :: enum u8 { None, Run_Action, Select_Tab, Attach_Session, Kill_Session }

Command_Center_Result :: struct {
	outcome:      Command_Center_Outcome,
	action:       Action_Id,
	tab_index:    int,
	session_id:   u32,
	session_peer: sess_feat.Registry_Text,
	handled:      bool,
}

Command_Center_Sources :: struct {
	tabs:     ^tabs_feat.Tabs_Manager,
	sessions: ^sess_feat.Session_Registry,
	mux:      ^mux_feat.Multiplexer,
}

Command_Center_State :: struct {
	visible:       bool,
	mode:          Command_Center_Mode,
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

// _rebuild rebuilds rows for the current mode/query and selects the initial row
// (the active tab in .Tabs, otherwise the first selectable row).
@(private = "file")
_rebuild :: proc(cc: ^Command_Center_State, src: Command_Center_Sources) {
	command_center_build_rows(cc, src)
	cc.scroll_offset, cc.accum_wheel = 0, 0
	target := -1
	if cc.mode == .Tabs && src.tabs != nil {
		for i in 0..<cc.row_count do if cc.rows[i].tab_index == src.tabs.active_idx do target = i
	}
	_select_row(cc, target)
}

@(private = "file")
_same_row :: proc(a, b: Command_Center_Row) -> bool {
	a_peer, b_peer := a.session_peer, b.session_peer
	return a.kind == b.kind && a.action == b.action && a.tab_index == b.tab_index && a.session_id == b.session_id &&
	       sess_feat.registry_text(&a_peer) == sess_feat.registry_text(&b_peer)
}

@(private = "file")
_activate_row :: proc(cc: ^Command_Center_State, src: Command_Center_Sources, idx: int) -> Command_Center_Result {
	if idx < 0 || idx >= cc.row_count do return {handled = true}
	row := &cc.rows[idx]
	res := Command_Center_Result{handled = true, action = row.action, tab_index = row.tab_index, session_id = row.session_id, session_peer = row.session_peer}
	switch row.kind {
	case .Header:  return res
	case .Action:  res.outcome = .Run_Action
	case .Tab:     res.outcome = .Select_Tab
	case .Session:
		entry := sess_feat.session_registry_find(src.sessions, row.session_id, sess_feat.registry_text(&row.session_peer))
		if entry == nil || entry.state == .Exit do return res
		res.outcome = .Attach_Session
	}
	command_center_close(cc)
	return res
}

@(private = "file")
_switch_mode :: proc(cc: ^Command_Center_State, src: Command_Center_Sources, back: bool) {
	n := len(Command_Center_Mode)
	cc.mode = Command_Center_Mode((int(cc.mode) + (n - 1 if back else 1)) % n)
	text_input_clear(&cc.input)
	_rebuild(cc, src)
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

command_center_open :: proc(cc: ^Command_Center_State, mode: Command_Center_Mode, src: Command_Center_Sources) {
	if cc == nil do return
	cc.visible = true
	cc.closing = false
	cc.anim_t = 0
	cc.mode = mode
	text_input_clear(&cc.input)
	_rebuild(cc, src)
}

command_center_toggle :: proc(cc: ^Command_Center_State, mode: Command_Center_Mode, src: Command_Center_Sources) {
	if cc == nil do return
	if cc.visible && cc.mode == mode do command_center_close(cc)
	else do command_center_open(cc, mode, src)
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

// command_center_refresh rebuilds rows keeping the selected row when it survives.
command_center_refresh :: proc(cc: ^Command_Center_State, src: Command_Center_Sources) {
	if cc == nil do return
	had := cc.selected_idx < cc.row_count
	prev := cc.rows[cc.selected_idx] if had else Command_Center_Row{}
	command_center_build_rows(cc, src)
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

command_center_handle_key :: proc(cc: ^Command_Center_State, key: sdl3.Keycode, mod: sdl3.Keymod, src: Command_Center_Sources) -> Command_Center_Result {
	if cc == nil || !cc.visible do return {}
	switch key {
	case sdl3.K_ESCAPE:
		command_center_close(cc)
		return {handled = true}
	case sdl3.K_TAB:
		_switch_mode(cc, src, (mod & sdl3.KMOD_SHIFT) != sdl3.KMOD_NONE)
		return {handled = true}
	case sdl3.K_DOWN, sdl3.K_UP:
		_step(cc, 1 if key == sdl3.K_DOWN else -1)
		return {handled = true}
	case sdl3.K_RETURN, sdl3.K_KP_ENTER:
		return _activate_row(cc, src, cc.selected_idx)
	}
	if cc.mode == .Sessions && key == sdl3.K_BACKSPACE && (mod & sdl3.KMOD_GUI) != sdl3.KMOD_NONE {
		// A peer's session is never ended from here (it runs on another
		// machine, maybe someone else's): only this machine's are killed.
		if cc.selected_idx >= 0 && cc.selected_idx < cc.row_count {
			if row := &cc.rows[cc.selected_idx]; row.kind == .Session && row.session_peer.len == 0 {
				return {outcome = .Kill_Session, session_id = row.session_id, handled = true}
			}
		}
		return {handled = true}
	}
	changed, handled := text_input_handle_key(&cc.input, key, mod)
	if changed do command_center_refresh(cc, src)
	return {handled = handled}
}

command_center_handle_text :: proc(cc: ^Command_Center_State, text: string, src: Command_Center_Sources) {
	if cc == nil || !cc.visible do return
	if text_input_insert(&cc.input, text) do command_center_refresh(cc, src)
}

command_center_handle_click :: proc(
	cc: ^Command_Center_State,
	scene: ^ui.Ui_Scene,
	modal_box: ui.Ui_Box,
	mx, my: f32,
	src: Command_Center_Sources,
) -> Command_Center_Result {
	if cc == nil || !cc.visible do return {}
	hit, ok := ui.ui_scene_hit_test(scene, mx, my)
	if ok {
		if hit.kind == .Modal_Chip && hit.index >= 0 && hit.index < len(Command_Center_Mode) {
			cc.mode = Command_Center_Mode(hit.index)
			text_input_clear(&cc.input)
			_rebuild(cc, src)
			return {handled = true}
		}
		if hit.kind == .Modal_Row && hit.index >= 0 && hit.index < cc.row_count {
			return _activate_row(cc, src, hit.index)
		}
	}
	if !tab_bar_point_in(ui.box_rect(modal_box), mx, my) do command_center_close(cc)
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
