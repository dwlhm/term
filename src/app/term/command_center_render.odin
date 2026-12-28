package term

import "core:strings"
import gui "../../../packages/gui"
import gui_widgets "../../../packages/gui/widgets"
import keymap "../../../packages/keymap"

command_center_props :: proc(
	cc: ^Command_Center_State,
	rows_buf: ^[COMMAND_CENTER_MAX_ROWS]gui_widgets.Palette_Row,
	hints_buf: ^[2]gui_widgets.Palette_Hint,
	km: ^keymap.Keymap = nil,
	path: []keymap.Scope = nil,
	platform: keymap.Platform = TERM_HOST_PLATFORM,
) -> (props: gui_widgets.Palette_Props, ok: bool) {
	if cc == nil || rows_buf == nil || hints_buf == nil || (!cc.visible && !cc.closing) {
		return {}, false
	}

	out_rows := 0
	for idx in 0 ..< min(cc.row_count, COMMAND_CENTER_MAX_ROWS) {
		row := &cc.rows[idx]
		switch row.kind {
		case .Header:
			rows_buf[out_rows] = gui_widgets.Palette_Row{
				kind  = .Header,
				title = ACTION_CATEGORY_TITLES[row.category],
			}
			out_rows += 1
		case .Action:
			meta, found := action_get_metadata(row.action)
			if found {
				lbl_buf: [64]u8
				lbl := term_action_label(km, row.action, path, platform, lbl_buf[:])
				shortcut := strings.clone(lbl, context.temp_allocator) if len(lbl) > 0 else ""
				rows_buf[out_rows] = gui_widgets.Palette_Row{
					kind     = .Item,
					id       = u64(row.action),
					title    = meta.title,
					subtitle = meta.description,
					shortcut = shortcut,
				}
				out_rows += 1
			}
		}
	}

	hints_buf^ = {{key = "↵", label = "Run"}, {key = "esc", label = "Close Search"}}
	return gui_widgets.Palette_Props{
		query       = &cc.query_buf,
		placeholder = "Search commands",
		rows        = rows_buf[:out_rows],
		selected    = cc.selected_idx,
		empty_text  = "No matching command",
		hints       = hints_buf[:],
		opacity     = chrome_modal_ease(cc.anim_t),
		focus_query = cc.focus_requested,
		theme       = term_palette_theme(term_palette()),
	}, true
}

gui_command_center_build :: proc(
	ui: ^gui.Ui,
	cc: ^Command_Center_State,
	km: ^keymap.Keymap = nil,
	path: []keymap.Scope = nil,
	platform: keymap.Platform = TERM_HOST_PLATFORM,
) -> (res: gui_widgets.Palette_Result, shown: bool) {
	if ui == nil || cc == nil || (!cc.visible && !cc.closing) do return {}, false
	rows_buf: [COMMAND_CENTER_MAX_ROWS]gui_widgets.Palette_Row
	hints_buf: [2]gui_widgets.Palette_Hint
	props, ok := command_center_props(cc, &rows_buf, &hints_buf, km, path, platform)
	if !ok do return {}, false
	res = gui_widgets.palette(ui, props, key = 1)
	cc.focus_requested = false
	return res, true
}
