package ui_components

import "core:strings"
import ui ".."

@(private)
_palette_split_keycaps :: proc(seg: string, out: ^[8]string) -> int {
	if len(seg) == 0 do return 0
	s := seg
	if i := strings.index(s, " / "); i >= 0 do s = s[:i]
	n := 0
	outer: for len(s) > 0 && n < len(out) {
		for m in ([]string{"⌘", "⌥", "⇧", "⌃", "^"}) {
			if strings.has_prefix(s, m) {
				out[n] = m
				n += 1
				s = s[len(m):]
				continue outer
			}
		}
		out[n] = s
		n += 1
		break
	}
	return n
}

// Design values, from the top of the palette to its list, and below the list.
@(private = "file")
PALETTE_LIST_TOP :: f32(56)
@(private = "file")
PALETTE_BOTTOM :: f32(42)

@(private = "file")
_palette_row_height :: proc(kind: Command_Palette_Row_Kind, s: f32) -> f32 {
	switch kind {
	case .Header: return 30.0 * s
	case .Action: return 48.0 * s
	}
	return 48.0 * s
}

command_palette_resolve :: proc(scene: ^ui.Ui_Scene, props: Command_Palette_Props) -> Resolved_Command_Palette {
	if !modal_anim_shown(props.anim) do return {}
	s := max(f32(1.0), props.scale)
	e := modal_ease(props.anim.t)

	mw := min(clamp(props.screen_w * 0.46, 560.0 * s, 720.0 * s), max(f32(200.0), props.screen_w - 32.0 * s))
	cap_h := props.screen_h * 0.55
	visible_cap := props.visible_cap if props.visible_cap > 0 else MAX_PALETTE_ROWS

	list_h: f32 = 0
	row_fit := 0
	for r in 0..<min(len(props.rows), min(visible_cap, MAX_PALETTE_ROWS)) {
		rh := _palette_row_height(props.rows[r].kind, s)
		if list_h + rh > cap_h && list_h > 0 do break
		list_h += rh
		row_fit += 1
	}
	list_h = max(40.0 * s, list_h)
	mh := (PALETTE_LIST_TOP + PALETTE_BOTTOM) * s + list_h
	mx := (props.screen_w - mw) * 0.5
	my := max(72.0 * s, props.screen_h * 0.16) + (1.0 - e) * 8.0 * s

	modal_box := ui.box_from_rect({mx, my, mw, mh})
	work := modal_box
	P := 6.0 * s

	_ = ui.box_cut_top(&work, P)
	search_area := ui.box_cut_top(&work, 46.0 * s, 4.0 * s)
	footer_area := ui.box_cut_bottom(&work, 38.0 * s)
	list_box := ui.box_from_rect({mx + P, my + PALETTE_LIST_TOP * s, max(f32(0), mw - 2.0 * P), list_h})

	search_box := ui.box_inset(search_area, P, 0)
	search_in_box := ui.box_center_y(ui.box_inset(search_box, 12.0 * s, 0), ui.FONT_CHROME_TITLE * s)

	res := Resolved_Command_Palette{
		visible       = true,
		ease          = e,
		modal_box     = modal_box,
		search_box    = search_box,
		search_in_box = search_in_box,
		list_box      = list_box,
		row_count     = row_fit,
		footer_box    = footer_area,
	}

	if scene != nil {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind        = .Modal_Backdrop,
			box         = ui.box_root(props.screen_w, props.screen_h),
			cursor      = .Default,
			is_backdrop = true,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind = .None,
			box  = modal_box,
		})
	}

	if scene != nil {
		ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
			kind   = .Modal_Search,
			box    = search_box,
			cursor = .Text,
		})
		ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
			kind       = .Modal_Search,
			box        = search_box,
			parent_box = modal_box,
			has_parent = true,
		})
	}

	rows_cursor := list_box
	for k in 0..<row_fit {
		row := props.rows[k]
		rh := _palette_row_height(row.kind, s)
		rbox := ui.box_cut_top(&rows_cursor, rh)
		inner := ui.box_inset(rbox, 14.0 * s, 0)

		rrow := Resolved_Palette_Row{
			index   = row.index,
			row_box = rbox,
		}

		switch row.kind {
		case .Header:
			rrow.title_box = inner
		case .Action:
			var_caps: [8]string
			cap_n := _palette_split_keycaps(row.shortcut, &var_caps)
			if cap_n > 0 {
				total: f32 = 0
				for ci in 0..<cap_n {
					total += keycap_width(props.measure, var_caps[ci], s)
				}
				if cap_n > 1 do total += 3.0 * s * f32(cap_n - 1)
				rrow.right_box = ui.box_cut_right(&inner, total, 10.0 * s)
				rrow.has_right = true
			}
			rrow.title_box = inner
		}

		res.rows[k] = rrow
		if scene != nil {
			if row.kind != .Header {
				ui.ui_scene_push_hit(scene, ui.Ui_Hit_Box{
					kind   = .Modal_Row,
					index  = row.index,
					box    = rbox,
					cursor = .Pointer,
				})
			}
			ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
				kind       = .Modal_Row,
				index      = row.index,
				box        = rbox,
				parent_box = modal_box,
				has_parent = true,
			})
			ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
				kind       = .None,
				index      = row.index,
				box        = rrow.title_box,
				parent_box = rbox,
				has_parent = true,
			})
			if rrow.has_right {
				ui.ui_scene_push_visual(scene, ui.Ui_Visual_Instance{
					kind       = .None,
					index      = row.index,
					box        = rrow.right_box,
					parent_box = rbox,
					has_parent = true,
				})
			}
		}
	}

	if props.total_rows > visible_cap {
		th := max(24.0 * s, list_h * (f32(visible_cap) / f32(props.total_rows)))
		max_s := f32(props.total_rows - visible_cap)
		t := f32(props.scroll_offset) / max_s if max_s > 0 else f32(0)
		res.scrollbar_box = ui.box_from_rect({mx + mw - 5.0 * s, my + PALETTE_LIST_TOP * s + (list_h - th) * clamp(t, f32(0), f32(1)), 3.0 * s, th})
		res.has_scrollbar = true
	}

	return res
}
