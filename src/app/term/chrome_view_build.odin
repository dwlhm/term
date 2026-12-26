package term

// Chrome Draw List & Two-Pass Ui_Scene Frame Builder
// All chrome widgets have migrated to packages/gui (gui_host.odin); this stub
// remains only until G4.7 deletes legacy chrome_view + packages/ui.

import keymap "../../../packages/keymap"
import ui "../../../packages/ui"
import chrome_dl "../../../packages/ui/draw_list"
import chrome_splits "../../../packages/ui/splits"
import chrome_render "../../../packages/composer/cmd"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"

chrome_view_build_draw_list :: proc(
	cv: ^Chrome_View,
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	cursor_state: ^Cursor_State,
	time_elapsed: f32,
	hovered_divider: ^chrome_splits.Split_Node = nil,
	dragged_divider: ^chrome_splits.Split_Node = nil,
	hovered_scrollbar: u32 = 0,
	dragged_scrollbar: u32 = 0,
	drop_effect: ^Drop_Effect_State = nil,
	divider_anim: ^Divider_Anim_State = nil,
	km: ^keymap.Keymap = nil,
	platform: keymap.Platform = TERM_HOST_PLATFORM,
	top_bar_bg: [4]f32 = {}, // no alpha = none
) -> (dirty: bool) {
	if cv == nil do return false

	screen_w := layout.screen_w if layout != nil else f32(cv.rend.width)
	screen_h := layout.screen_h if layout != nil else f32(cv.rend.height)
	ui.ui_scene_reset(&cv.scene, screen_w, screen_h)
	chrome_dl.ui_draw_list_clear(&cv.draw_list)

	cv.resolved_pill = {}
	cv.resolved_dividers = {}

	dl_hash := chrome_dl.ui_draw_list_hash(&cv.draw_list, screen_w, screen_h)
	if !cv.has_dl_hash || dl_hash != cv.last_dl_hash {
		cv.last_dl_hash = dl_hash
		cv.has_dl_hash = true
		chrome_render.chrome_renderer_mark_dirty(&cv.rend, true)
		return true
	}
	return chrome_render.chrome_renderer_is_dirty(&cv.rend)
}
