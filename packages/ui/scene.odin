package ui

// Two-pass immediate scene graph for hit testing and geometric verification.
// Uses fixed-size buffers so steady-state frame construction performs zero heap allocations.

MAX_UI_HITS :: 256
MAX_UI_VISUALS :: 512

Ui_Cursor :: enum u8 {
	Default,
	Pointer,
	Text,
	Col_Resize,
	Row_Resize,
	Not_Allowed,
}

Ui_Target_Kind :: enum u8 {
	None,
	Pane_Content,
	Split_Divider,
	Pane_Scrollbar,
	Floating_Surface_Header,
	Search_Input,
	Search_Close,
	Tab_Bar_Background,
	Tab_Item,
	Tab_Close,
	Tab_New,
	Tab_Overview,
	Group_Label,
	Session_Pill,
	Modal_Backdrop,
	Modal_Chip,
	Modal_Search,
	Modal_Row,
	Modal_Button,
}

Ui_Hit_Box :: struct {
	kind:        Ui_Target_Kind,
	index:       int,
	id:          u32,
	box:         Ui_Box,
	cursor:      Ui_Cursor,
	is_backdrop: bool,
}

Ui_Visual_Instance :: struct {
	kind:       Ui_Target_Kind,
	index:      int,
	id:         u32,
	box:        Ui_Box,
	parent_box: Ui_Box,
	has_parent: bool,
}

Ui_Scene :: struct {
	screen_w:     f32,
	screen_h:     f32,
	hits:         [MAX_UI_HITS]Ui_Hit_Box,
	hit_count:    int,
	visuals:      [MAX_UI_VISUALS]Ui_Visual_Instance,
	visual_count: int,
}

ui_scene_reset :: proc "contextless" (s: ^Ui_Scene, screen_w, screen_h: f32) {
	if s == nil do return
	s.screen_w = screen_w
	s.screen_h = screen_h
	s.hit_count = 0
	s.visual_count = 0
}

ui_scene_push_hit :: proc "contextless" (s: ^Ui_Scene, hit: Ui_Hit_Box) -> bool {
	if s == nil || s.hit_count >= MAX_UI_HITS do return false
	s.hits[s.hit_count] = hit
	s.hit_count += 1
	return true
}

ui_scene_push_visual :: proc "contextless" (s: ^Ui_Scene, vis: Ui_Visual_Instance) -> bool {
	if s == nil || s.visual_count >= MAX_UI_VISUALS do return false
	s.visuals[s.visual_count] = vis
	s.visual_count += 1
	return true
}

// ui_scene_hit_test scans in reverse Z-order so topmost elements (including modal backdrops) win.
ui_scene_hit_test :: proc "contextless" (s: ^Ui_Scene, mx, my: f32) -> (Ui_Hit_Box, bool) {
	if s == nil do return {}, false
	for i := s.hit_count - 1; i >= 0; i -= 1 {
		h := s.hits[i]
		r := h.box.rect
		if mx >= r[0] && mx < r[0] + r[2] && my >= r[1] && my < r[1] + r[3] {
			return h, true
		}
	}
	return {}, false
}
