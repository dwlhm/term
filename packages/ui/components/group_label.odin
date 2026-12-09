package ui_components

// Group labels ("ruang", SS-29 G1): a color swatch, the group name and one status glyph,
// placed in the tab strip right before the first tab of the group.
// group_leads is the one offset contract: a tab's slot is its index step plus group_leads[i].

import ui ".."
import dl "../draw_list"

GROUP_LABEL_PAD      :: f32(8.0)
GROUP_LABEL_GAP      :: f32(6.0)
GROUP_LABEL_SWATCH   :: f32(8.0)
GROUP_LABEL_GLYPH    :: f32(10.0)
GROUP_LABEL_NAME_MAX :: f32(120.0)

Group_Label_Status :: enum u8 {
	Idle,
	Done,
	Running,
	Waiting,
	Failed,
}

Group_Label_Props :: struct {
	id:        u32,
	first_tab: int,
	name:      string,
	color:     [4]f32,
	status:    Group_Label_Status,
	active:    bool,
}

Resolved_Group_Label :: struct {
	id:         u32,
	first_tab:  int,
	name:       string,
	color:      [4]f32,
	box:        ui.Ui_Box,
	swatch_box: ui.Ui_Box,
	name_box:   ui.Ui_Box,
	glyph_box:  ui.Ui_Box,
	status:     Group_Label_Status,
	active:     bool,
}

@(private = "file")
_glyph_width :: proc(status: Group_Label_Status, s: f32) -> f32 {
	if status == .Idle do return 0
	return GROUP_LABEL_GLYPH * s + GROUP_LABEL_GAP * s
}

// group_label_width is the strip room a label takes, including the gap before its first tab.
group_label_width :: proc(p: Group_Label_Props, s: f32, measure: Text_Measure) -> f32 {
	name_w := min(measure_text(measure, p.name, ui.FONT_CHROME_BODY * s), GROUP_LABEL_NAME_MAX * s)
	return 2 * GROUP_LABEL_PAD * s + GROUP_LABEL_SWATCH * s + GROUP_LABEL_GAP * s + name_w + _glyph_width(p.status, s) + GROUP_LABEL_GAP * s
}

// group_leads sets out[i] to the total width of the labels placed before tab i.
group_leads :: proc(labels: []Group_Label_Props, count: int, s: f32, measure: Text_Measure, out: ^[MAX_RESOLVED_TABS]f32) {
	lead: f32 = 0
	for i in 0..<count {
		for p in labels do if p.first_tab == i do lead += group_label_width(p, s, measure)
		out[i] = lead
	}
}

// group_labels_resolve places each label whose tab slot lies fully inside the strip and pushes its
// hit and visual. A label scrolled partly out of the strip is not placed.
group_labels_resolve :: proc(scene: ^ui.Ui_Scene, res: ^Resolved_Tab_Bar, props: Tab_Bar_Props, s, strip_x, strip_end_x: f32) {
	res.label_count = 0
	for p in props.groups {
		if p.first_tab < 0 || p.first_tab >= res.item_count do continue
		width := group_label_width(p, s, props.measure)
		slot_x := strip_x + f32(p.first_tab) * (res.tab_w + res.tab_gap) + res.leads[p.first_tab] - props.scroll_offset
		box := ui.box_from_rect({slot_x - width, res.tab_y, width - GROUP_LABEL_GAP * s, res.tab_h})
		if rect := ui.box_rect(box); rect[0] < strip_x || rect[0] + rect[2] > strip_end_x do continue
		if res.label_count >= MAX_RESOLVED_TABS do break
		item := _resolve_label(p, box, s, props.measure)
		res.labels[res.label_count] = item
		res.label_count += 1
		if scene != nil do _push_label_scene(scene, item, props.interactive)
	}
}

@(private = "file")
_resolve_label :: proc(p: Group_Label_Props, box: ui.Ui_Box, s: f32, measure: Text_Measure) -> Resolved_Group_Label {
	inner := ui.box_inset(box, GROUP_LABEL_PAD * s, 0)
	swatch := ui.box_center_y(ui.box_cut_left(&inner, GROUP_LABEL_SWATCH * s, GROUP_LABEL_GAP * s), GROUP_LABEL_SWATCH * s)
	glyph_w := GROUP_LABEL_GLYPH * s
	glyph_box: ui.Ui_Box
	if p.status != .Idle {
		glyph_box = ui.box_center_y(ui.box_cut_right(&inner, glyph_w), glyph_w)
		_ = ui.box_cut_right(&inner, GROUP_LABEL_GAP * s)
	}
	name_w := min(measure_text(measure, p.name, ui.FONT_CHROME_BODY * s), GROUP_LABEL_NAME_MAX * s)
	name_box := ui.box_center_y(ui.box_cut_left(&inner, name_w), ui.FONT_CHROME_BODY * s)
	return Resolved_Group_Label{
		id        = p.id,
		first_tab = p.first_tab,
		name      = p.name,
		color     = p.color,
		box       = box,
		swatch_box = swatch,
		name_box  = name_box,
		glyph_box = glyph_box,
		status    = p.status,
		active    = p.active,
	}
}

@(private = "file")
_push_label_scene :: proc(scene: ^ui.Ui_Scene, item: Resolved_Group_Label, interactive: bool) {
	index := item.first_tab
	if interactive {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Group_Label, index = index, id = item.id, box = item.box, cursor = .Pointer})
	}
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{kind = .Group_Label, index = index, id = item.id, box = item.box})
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{box = item.name_box, index = index, id = item.id, parent_box = item.box, has_parent = true})
	if ui.box_rect(item.glyph_box)[2] > 0 {
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{box = item.glyph_box, index = index, id = item.id, parent_box = item.box, has_parent = true})
	}
}

group_label_emit :: proc(draw_list: ^dl.Ui_Draw_List, item: Resolved_Group_Label, s, alpha: f32) {
	sr := ui.box_rect(item.swatch_box)
	dl.ui_draw_rounded_rect(draw_list, sr, ui.color_with_alpha(item.color, alpha), 2.0 * s)

	nr := ui.box_rect(item.name_box)
	clip := [4]f32{nr[0], nr[1], nr[0] + nr[2], nr[1] + nr[3]}
	txt_col := ui.COLOR_TAB_TEXT_ACTIVE if item.active else ui.COLOR_TAB_TEXT_INACT
	dl.ui_draw_text(draw_list, nr, item.name, ui.color_with_alpha(txt_col, alpha), clip)

	status_glyph_emit(draw_list, ui.box_rect(item.glyph_box), item.status, s, alpha)
}

@(private)
status_word :: proc(status: Group_Label_Status) -> string {
	switch status {
	case .Idle:    return ""
	case .Done:    return "done"
	case .Running: return "running"
	case .Waiting: return "needs you"
	case .Failed:  return "failed"
	}
	return ""
}

@(private)
status_color :: proc(status: Group_Label_Status) -> [4]f32 {
	switch status {
	case .Idle:    return {}
	case .Done:    return ui.COLOR_CHROME_SUCCESS
	case .Running: return ui.COLOR_CHROME_ACCENT
	case .Waiting: return ui.COLOR_CHROME_WARNING
	case .Failed:  return ui.COLOR_CHROME_DANGER
	}
	return {}
}

@(private)
status_glyph_emit :: proc(draw_list: ^dl.Ui_Draw_List, rect: [4]f32, status: Group_Label_Status, s, alpha: f32) {
	switch status {
	case .Idle:
	case .Done:    status_glyph_dot_emit(draw_list, rect, ui.COLOR_CHROME_SUCCESS, s, alpha)
	case .Running: status_glyph_dot_emit(draw_list, rect, ui.COLOR_CHROME_ACCENT, s, alpha)
	case .Failed:  status_glyph_dot_emit(draw_list, rect, ui.COLOR_CHROME_DANGER, s, alpha)
	case .Waiting: status_glyph_bell_emit(draw_list, rect, s, alpha)
	}
}

@(private)
status_glyph_dot_emit :: proc(draw_list: ^dl.Ui_Draw_List, r: [4]f32, col: [4]f32, s, alpha: f32) {
	d := 6.0 * s
	dot := [4]f32{r[0] + (r[2] - d) * 0.5, r[1] + (r[3] - d) * 0.5, d, d}
	dl.ui_draw_rounded_rect(draw_list, dot, ui.color_with_alpha(col, alpha), d * 0.5)
}

// status_glyph_bell_emit draws the SS-12 bell from three rounded rects: body, rim and clapper.
@(private)
status_glyph_bell_emit :: proc(draw_list: ^dl.Ui_Draw_List, r: [4]f32, s, alpha: f32) {
	col := ui.color_with_alpha(ui.COLOR_CHROME_WARNING, alpha)
	dl.ui_draw_rounded_rect(draw_list, {r[0] + 2.0 * s, r[1] + 1.0 * s, 6.0 * s, 6.0 * s}, col, 3.0 * s)
	dl.ui_draw_rounded_rect(draw_list, {r[0] + 1.0 * s, r[1] + 6.5 * s, 8.0 * s, 1.5 * s}, col, 0.75 * s)
	dl.ui_draw_rounded_rect(draw_list, {r[0] + 4.0 * s, r[1] + 8.0 * s, 2.0 * s, 2.0 * s}, col, 1.0 * s)
}
