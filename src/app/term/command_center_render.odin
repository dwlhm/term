package term

import "core:strings"
import keymap "../../../packages/keymap"
import comp "../../../packages/ui/components"

command_center_props :: proc(
	cc: ^Command_Center_State,
	layout: ^Layout_State,
	rows_buf: ^[comp.MAX_PALETTE_ROWS]comp.Command_Palette_Row,
	hints_buf: ^[2][2]string,
	km: ^keymap.Keymap = nil,
	path: []keymap.Scope = nil,
	platform: keymap.Platform = TERM_HOST_PLATFORM,
) -> (props: comp.Command_Palette_Props, ok: bool) {
	if cc == nil || layout == nil || rows_buf == nil || hints_buf == nil || (!cc.visible && !cc.closing) {
		return {}, false
	}

	row_n := min(COMMAND_CENTER_VISIBLE_CAP, comp.MAX_PALETTE_ROWS)
	out_rows := 0
	for r in 0..<row_n {
		idx := cc.scroll_offset + r
		if idx >= cc.row_count do break
		row := &cc.rows[idx]

		switch row.kind {
		case .Header:
			rows_buf[out_rows] = comp.Command_Palette_Row{
				kind  = .Header,
				index = idx,
				title = ACTION_CATEGORY_TITLES[row.category],
			}
		case .Action:
			meta, found := action_get_metadata(row.action)
			if found {
				lbl_buf: [64]u8
				lbl := term_action_label(km, row.action, path, platform, lbl_buf[:])
				shortcut := strings.clone(lbl, context.temp_allocator) if len(lbl) > 0 else ""
				rows_buf[out_rows] = comp.Command_Palette_Row{
					kind     = .Action,
					index    = idx,
					title    = meta.title,
					subtitle = meta.description,
					shortcut = shortcut,
					selected = idx == cc.selected_idx,
					hovered  = idx == cc.hover_idx,
				}
			}
		}
		out_rows += 1
	}

	hints_buf^ = {{"↵", "Open"}, {"esc", "Close"}}

	sel_s, sel_e, has_sel := text_input_selection_range(&cc.input)
	anim := comp.Modal_Anim{visible = cc.visible, closing = cc.closing, t = cc.anim_t}

	return comp.Command_Palette_Props{
		screen_w      = layout.screen_w,
		screen_h      = layout.screen_h,
		scale         = max(1.0, layout.metrics.scale),
		anim          = anim,
		query         = text_input_as_string(&cc.input),
		cursor        = cc.input.cursor,
		sel_start     = sel_s,
		sel_end       = sel_e,
		has_sel       = has_sel,
		placeholder   = "Search commands…",
		rows          = rows_buf[:out_rows],
		total_rows    = cc.row_count,
		visible_cap   = COMMAND_CENTER_VISIBLE_CAP,
		scroll_offset = cc.scroll_offset,
		empty_text    = "No matching commands",
		hints         = hints_buf[:],
		measure       = metrics_text_measure(&layout.metrics),
	}, true
}
