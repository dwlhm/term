package ui_components

// Group trays and badges ("ruang", concept A): each tab group is a tinted tray with a solid
// uppercased badge placed before its first tab, 10px spacing inside the tray and 16px outside.
// group_leads is the one offset contract: a tab's slot is its index step plus group_leads[i],
// and group_trailing_pad supplies the tray's right padding when the last tab is grouped.

import ui ".."
import dl "../draw_list"

GROUP_LABEL_GAP           :: f32(6.0)
GROUP_LABEL_GLYPH         :: f32(10.0)
GROUP_LABEL_NAME_MAX      :: f32(120.0)

GROUP_TRAY_H              :: f32(34.0)
GROUP_TRAY_PAD_X          :: f32(6.0)
GROUP_TRAY_RADIUS         :: f32(10.0)
GROUP_TRAY_BG_ALPHA       :: f32(0.16)
GROUP_TRAY_BORDER_ALPHA   :: f32(0.35) // the tray edge: a 10% tint alone was lost on the blurred bar
GROUP_TRAY_ITEM_GAP       :: f32(10.0)
GROUP_STRIP_GAP           :: f32(16.0)
GROUP_ACTIVE_TAB_BG_ALPHA :: f32(0.24)

GROUP_BADGE_H             :: f32(18.0)
GROUP_BADGE_PAD_X         :: f32(6.0)
GROUP_BADGE_RADIUS        :: f32(5.0)
GROUP_BADGE_FONT_H        :: f32(10.0)
GROUP_BADGE_NAME_BUF      :: 128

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
	last_tab:  int,
	name:      string,
	color:     [4]f32,
	status:    Group_Label_Status,
	active:    bool,
}

Resolved_Group_Tray :: struct {
	id:        u32,
	first_tab: int,
	last_tab:  int,
	color:     [4]f32,
	box:       ui.Ui_Box,
}

Resolved_Group_Label :: struct {
	id:        u32,
	first_tab: int,
	last_tab:  int,
	name_buf:  [GROUP_BADGE_NAME_BUF]u8,
	name_len:  int,
	color:     [4]f32,
	box:       ui.Ui_Box,
	name_box:  ui.Ui_Box,
	status:    Group_Label_Status,
	active:    bool,
}

@(private = "file")
_group_last_tab :: proc "contextless" (p: Group_Label_Props, count: int) -> int {
	last := max(p.first_tab, p.last_tab)
	return min(last, count - 1)
}

@(private = "file")
_uppercase_into :: proc "contextless" (dst: []u8, src: string) -> string {
	n := min(len(src), len(dst))
	if n < len(src) {
		for n > 0 && (src[n] & 0xC0) == 0x80 {
			n -= 1
		}
	}
	for i in 0..<n {
		c := src[i]
		dst[i] = c - ('a' - 'A') if (c >= 'a' && c <= 'z') else c
	}
	return string(dst[:n])
}

// group_label_text returns the uppercased badge text stored on a resolved label.
group_label_text :: proc "contextless" (item: ^Resolved_Group_Label) -> string {
	if item == nil do return ""
	return string(item.name_buf[:item.name_len])
}

// group_badge_text_color returns the dark ink color of the same hue for text on a solid badge.
group_badge_text_color :: proc "contextless" (group_color: [4]f32) -> [4]f32 {
	return {group_color[0] * 0.18, group_color[1] * 0.18, group_color[2] * 0.18, 1.0}
}

// group_badge_width is the width of the solid badge pill (padding + uppercased name at 10px).
group_badge_width :: proc(p: Group_Label_Props, s: f32, measure: Text_Measure) -> f32 {
	buf: [GROUP_BADGE_NAME_BUF]u8
	upper := _uppercase_into(buf[:], p.name)
	name_w := min(measure_text(measure, upper, GROUP_BADGE_FONT_H * s), GROUP_LABEL_NAME_MAX * s)
	return 2 * GROUP_BADGE_PAD_X * s + name_w
}

// group_label_width is the strip room a group takes before its first tab:
// tray left padding + badge width + in-tray item gap.
group_label_width :: proc(p: Group_Label_Props, s: f32, measure: Text_Measure) -> f32 {
	return GROUP_TRAY_PAD_X * s + group_badge_width(p, s, measure) + GROUP_TRAY_ITEM_GAP * s
}

// group_leads sets out[i] to the cumulative extra x offset before tab i so that
// tab_x(i) = strip_x + i*(tab_w + TAB_BAR_ITEM_GAP*s) + out[i] accounts for every
// tray's left pad + badge + 10px gap, the 10px in-group tab gap, tray right pad,
// and the 16px strip gap separating trays from neighbours.
group_leads :: proc(labels: []Group_Label_Props, count: int, s: f32, measure: Text_Measure, out: ^[MAX_RESOLVED_TABS]f32) {
	n := min(count, MAX_RESOLVED_TABS)
	lead: f32 = 0
	for i in 0..<n {
		prev_ended := false
		if i > 0 {
			for p in labels {
				if p.first_tab < 0 || p.first_tab >= n do continue
				if _group_last_tab(p, n) == i - 1 {
					lead += GROUP_TRAY_PAD_X * s + (GROUP_STRIP_GAP - TAB_BAR_ITEM_GAP) * s
					prev_ended = true
					break
				}
			}
		}

		for p in labels {
			if p.first_tab < 0 || p.first_tab >= n do continue
			last := _group_last_tab(p, n)
			if p.first_tab == i {
				if i > 0 && !prev_ended {
					lead += (GROUP_STRIP_GAP - TAB_BAR_ITEM_GAP) * s
				}
				lead += group_label_width(p, s, measure)
				break
			}
			if i > p.first_tab && i <= last {
				lead += (GROUP_TRAY_ITEM_GAP - TAB_BAR_ITEM_GAP) * s
				break
			}
		}
		out[i] = lead
	}
}

// group_trailing_pad returns the trailing tray right padding after the last tab when
// that tab belongs to a group, or 0 otherwise. Used to compute total scrollable strip width.
group_trailing_pad :: proc(labels: []Group_Label_Props, count: int, s: f32) -> f32 {
	n := min(count, MAX_RESOLVED_TABS)
	if n <= 0 do return 0
	last_idx := n - 1
	for p in labels {
		if p.first_tab < 0 || p.first_tab >= n do continue
		if last_idx >= p.first_tab && last_idx <= _group_last_tab(p, n) {
			return GROUP_TRAY_PAD_X * s
		}
	}
	return 0
}

// group_trays_resolve places each group's tinted tray box (clipped to the strip) and pushes
// its passive visual before tab cards so z-order is tray < tab cards < badge.
group_trays_resolve :: proc(scene: ^ui.Ui_Scene, res: ^Resolved_Tab_Bar, props: Tab_Bar_Props, s, strip_x, strip_end_x: f32) {
	res.tray_count = 0
	tray_h := GROUP_TRAY_H * s
	tray_y := res.tab_y + (res.tab_h - tray_h) * 0.5
	for p in props.groups {
		if p.first_tab < 0 || p.first_tab >= res.item_count do continue
		last := _group_last_tab(p, res.item_count)
		first_slot_x := strip_x + f32(p.first_tab) * (res.tab_w + res.tab_gap) + res.leads[p.first_tab] - props.scroll_offset
		last_slot_x := strip_x + f32(last) * (res.tab_w + res.tab_gap) + res.leads[last] - props.scroll_offset
		raw_left := first_slot_x - group_label_width(p, s, props.measure)
		raw_right := last_slot_x + res.tab_w + GROUP_TRAY_PAD_X * s
		draw_x := max(strip_x, raw_left)
		draw_r := min(strip_end_x, raw_right)
		draw_w := draw_r - draw_x
		if draw_w <= 2.0 * s do continue
		if res.tray_count >= MAX_RESOLVED_TABS do break
		tray := Resolved_Group_Tray{
			id        = p.id,
			first_tab = p.first_tab,
			last_tab  = last,
			color     = p.color,
			box       = ui.box_from_rect({draw_x, tray_y, draw_w, tray_h}),
		}
		res.trays[res.tray_count] = tray
		res.tray_count += 1
		if scene != nil {
			ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
				kind  = .None,
				index = tray.first_tab,
				id    = tray.id,
				box   = tray.box,
			})
		}
	}
}

// group_labels_resolve places each group badge whose box lies fully inside the strip and pushes its
// hit and visual. A badge scrolled partly out of the strip is not placed.
group_labels_resolve :: proc(scene: ^ui.Ui_Scene, res: ^Resolved_Tab_Bar, props: Tab_Bar_Props, s, strip_x, strip_end_x: f32) {
	res.label_count = 0
	badge_h := GROUP_BADGE_H * s
	badge_y := res.tab_y + (res.tab_h - badge_h) * 0.5
	for p in props.groups {
		if p.first_tab < 0 || p.first_tab >= res.item_count do continue
		badge_w := group_badge_width(p, s, props.measure)
		slot_x := strip_x + f32(p.first_tab) * (res.tab_w + res.tab_gap) + res.leads[p.first_tab] - props.scroll_offset
		badge_x := slot_x - GROUP_TRAY_ITEM_GAP * s - badge_w
		box := ui.box_from_rect({badge_x, badge_y, badge_w, badge_h})
		if rect := ui.box_rect(box); rect[0] < strip_x || rect[0] + rect[2] > strip_end_x do continue
		if res.label_count >= MAX_RESOLVED_TABS do break
		item := _resolve_label(p, _group_last_tab(p, res.item_count), box, s, props.measure)
		res.labels[res.label_count] = item
		res.label_count += 1
		if scene != nil do _push_label_scene(scene, item, props.interactive)
	}
}

@(private = "file")
_resolve_label :: proc(p: Group_Label_Props, last_tab: int, box: ui.Ui_Box, s: f32, measure: Text_Measure) -> Resolved_Group_Label {
	item := Resolved_Group_Label{
		id        = p.id,
		first_tab = p.first_tab,
		last_tab  = last_tab,
		color     = p.color,
		box       = box,
		status    = p.status,
		active    = p.active,
	}
	upper := _uppercase_into(item.name_buf[:], p.name)
	item.name_len = len(upper)
	inner := ui.box_inset(box, GROUP_BADGE_PAD_X * s, 0)
	name_w := min(measure_text(measure, upper, GROUP_BADGE_FONT_H * s), GROUP_LABEL_NAME_MAX * s)
	item.name_box = ui.box_center_y(ui.box_cut_left(&inner, name_w), GROUP_BADGE_FONT_H * s)
	return item
}

@(private = "file")
_push_label_scene :: proc(scene: ^ui.Ui_Scene, item: Resolved_Group_Label, interactive: bool) {
	index := item.first_tab
	if interactive {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{kind = .Group_Label, index = index, id = item.id, box = item.box, cursor = .Pointer})
	}
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{kind = .Group_Label, index = index, id = item.id, box = item.box})
	ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{box = item.name_box, index = index, id = item.id, parent_box = item.box, has_parent = true})
}

group_tray_emit :: proc(draw_list: ^dl.Ui_Draw_List, tray: Resolved_Group_Tray, s, alpha: f32) {
	tr := ui.box_rect(tray.box)
	if tr[2] <= 0 || tr[3] <= 0 do return
	fill := [4]f32{tray.color[0], tray.color[1], tray.color[2], GROUP_TRAY_BG_ALPHA}
	dl.ui_draw_rounded_rect(draw_list, tr, ui.color_with_alpha(fill, alpha), GROUP_TRAY_RADIUS * s)
	edge := [4]f32{tray.color[0], tray.color[1], tray.color[2], GROUP_TRAY_BORDER_ALPHA}
	dl.ui_draw_border(draw_list, tr, ui.color_with_alpha(edge, alpha), GROUP_TRAY_RADIUS * s, {}, 1.0 * s)
}

group_label_emit :: proc(draw_list: ^dl.Ui_Draw_List, item: ^Resolved_Group_Label, s, alpha: f32) {
	if item == nil do return
	br := ui.box_rect(item.box)
	if br[2] <= 0 || br[3] <= 0 do return
	fill := [4]f32{item.color[0], item.color[1], item.color[2], 1.0}
	dl.ui_draw_rounded_rect(draw_list, br, ui.color_with_alpha(fill, alpha), GROUP_BADGE_RADIUS * s)

	nr := ui.box_rect(item.name_box)
	clip := [4]f32{nr[0], nr[1], nr[0] + nr[2], nr[1] + nr[3]}
	txt_col := group_badge_text_color(item.color)
	dl.ui_draw_text_bold(draw_list, nr, group_label_text(item), ui.color_with_alpha(txt_col, alpha), clip)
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
