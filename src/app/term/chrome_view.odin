package term

// Auto-Hide Floating Tab Bar, Detached Rounded Pills & Pane Card Overlays
// Part of Tier 3 Application Shell (src/app/term/*).

import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import chrome_dl "../../../packages/ui/draw_list"
import chrome_render "../../../packages/composer/chrome_gpu"
import cursor "../../../packages/vt/cursor"
import atlas "../../core/render/atlas"
import contract "../../core/render/contract"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

Chrome_View :: struct {
	rend:              chrome_render.Chrome_Renderer,
	draw_list:         chrome_dl.Ui_Draw_List,
	scene:             ui.Ui_Scene,
	resolved_tabs:     comp.Resolved_Tab_Bar,
	resolved_dividers: comp.Resolved_Dividers,
	resolved_search:   comp.Resolved_Search_Bar,
	resolved_cc:       comp.Resolved_Command_Palette,
	resolved_quit:     comp.Resolved_List_Dialog,
	resolved_takeover: comp.Resolved_Confirm_Dialog,
	device:            contract.Gpu_Device,
	queue:             contract.Gpu_Queue,
	format:            contract.Gpu_Format,
	last_dl_hash:      u64,
	has_dl_hash:       bool,
}

chrome_view_init :: proc(
	cv: ^Chrome_View,
	device: contract.Gpu_Device,
	queue: contract.Gpu_Queue,
	format: contract.Gpu_Format,
	screen_w, screen_h: u32,
) -> bool {
	if cv == nil do return false
	cv.device = device
	cv.queue = queue
	cv.format = format
	cv.last_dl_hash = 0
	cv.has_dl_hash = false

	chrome_render.chrome_renderer_init(&cv.rend, device, queue, screen_w, screen_h, format)
	chrome_dl.ui_draw_list_init(&cv.draw_list)
	ui.ui_scene_reset(&cv.scene, f32(screen_w), f32(screen_h))
	return true
}

chrome_view_set_atlas :: proc(
	cv: ^Chrome_View,
	atlas_view: contract.Gpu_TextureView,
	cell_w, cell_h: f32,
	slots: ^[atlas.ATLAS_SLOT_COUNT]atlas.Atlas_Slot = nil,
) {
	if cv == nil do return
	chrome_render.chrome_renderer_set_atlas(&cv.rend, atlas_view, cell_w, cell_h, slots)
	cv.has_dl_hash = false
	chrome_render.chrome_renderer_mark_dirty(&cv.rend, true)
}

chrome_view_destroy :: proc(cv: ^Chrome_View) {
	if cv == nil do return
	chrome_dl.ui_draw_list_destroy(&cv.draw_list)
	chrome_render.chrome_renderer_destroy(&cv.rend)
}

chrome_view_resize :: proc(cv: ^Chrome_View, screen_w, screen_h: u32) {
	if cv == nil do return
	cv.has_dl_hash = false
	chrome_render.chrome_renderer_set_viewport(&cv.rend, screen_w, screen_h)
	chrome_render.chrome_renderer_mark_dirty(&cv.rend, true)
}

chrome_view_encode :: proc(
	cv: ^Chrome_View,
	enc: contract.Gpu_CommandEncoder,
	target_view: contract.Gpu_TextureView,
	load_op: contract.Gpu_Load_Op = .Clear,
) -> bool {
	if cv == nil || rawptr(enc) == nil || rawptr(target_view) == nil do return false
	return chrome_render.chrome_renderer_encode(&cv.rend, enc, &cv.draw_list, target_view, load_op)
}

chrome_view_build_and_render :: proc(
	cv: ^Chrome_View,
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	cmd_center: ^Command_Center_State,
	cursor_state: ^Cursor_State,
	time_elapsed: f32,
	target_view: contract.Gpu_TextureView,
) {
	if cv == nil || rawptr(target_view) == nil do return
	_ = chrome_view_build_draw_list(cv, layout, tabs, mux, cmd_center, nil, cursor_state, time_elapsed)
	_ = chrome_render.chrome_renderer_render(&cv.rend, &cv.draw_list, target_view)
}

@(private = "file")
_map_ui_cursor :: proc(c: ui.Ui_Cursor) -> cursor.Mouse_Cursor {
	switch c {
	case .Default:     return .Default
	case .Pointer:     return .Pointer
	case .Text:        return .Text
	case .Col_Resize:  return .Col_Resize
	case .Row_Resize:  return .Row_Resize
	case .Not_Allowed: return .Not_Allowed
	}
	return .Default
}

// chrome_view_cursor determines the mouse cursor shape for all chrome elements via Ui_Scene.
chrome_view_cursor :: proc(
	cv: ^Chrome_View,
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	cmd_center: ^Command_Center_State,
	pt: [2]f32,
	sessions: ^sess_feat.Session_Registry = nil,
) -> (cursor_shape: cursor.Mouse_Cursor, handled: bool) {
	if cv == nil || layout == nil do return .Default, false

	hit, ok := ui.ui_scene_hit_test(&cv.scene, pt.x, pt.y)
	if !ok do return .Default, false

	if hit.kind == .Pane_Content || hit.kind == .None {
		return .Default, false
	}
	return _map_ui_cursor(hit.cursor), true
}
