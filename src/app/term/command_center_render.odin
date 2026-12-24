package term

import "core:fmt"
import "core:strings"
import keymap "../../../packages/keymap"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import chrome_splits "../../../packages/ui/splits"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"
import tabs_feat "../../features/tabs"
import hl "../../../packages/headless"
import "core:os"
import rt "../../features/session_runtime"

@(private = "file")
_format_tab_palette_row :: proc(src: Command_Center_Sources, tab_index, idx: int, sel, hov: bool) -> comp.Command_Palette_Row {
	is_active := src.tabs != nil && tab_index == src.tabs.active_idx
	title := tabs_feat.tabs_manager_display_title(src.tabs, tab_index)
	sub := ""
	if src.tabs != nil && tab_index >= 0 && tab_index < len(src.tabs.entries) {
		e := &src.tabs.entries[tab_index]

		pane_id: u32 = 0
		if e.split_tree != nil {
			if leaf := chrome_splits.split_tree_first_leaf(e.split_tree); leaf != nil {
				pane_id = leaf.pane_id
			}
		}
		if pane_id == 0 do pane_id = e.active_pane_id

		pane_count := chrome_splits.split_tree_pane_count(e.split_tree) if e.split_tree != nil else 1
		if pane_count <= 0 do pane_count = 1
		pane_str := fmt.tprintf("%d panes", pane_count) if pane_count > 1 else "1 pane"

		cwd_short := "~"
		proc_name := "shell"
		if src.mux != nil {
			if p := mux_feat.multiplexer_get_pane(src.mux, pane_id); p != nil && p.session != nil {
				scratch_cwd: [512]u8
				raw_cwd := hl.session_current_cwd(p.session, scratch_cwd[:])
				cwd_short = hl.folder_name(raw_cwd, os.get_env(rt.HOME_ENV, context.temp_allocator))
				if len(cwd_short) == 0 do cwd_short = "~"

				scratch_proc: [128]u8
				raw_proc := hl.session_foreground_process(p.session, scratch_proc[:])
				if len(raw_proc) > 0 do proc_name = hl.clean_process_name(raw_proc)
			}
		}
		sub = fmt.tprintf("%s · %s · %s", cwd_short, proc_name, pane_str)
	}
	return comp.Command_Palette_Row{
		kind        = .Tab,
		index       = idx,
		title       = title,
		subtitle    = sub,
		badge_left  = fmt.tprintf("%d", tab_index + 1),
		right_text  = "current" if is_active else "",
		right_color = ui.COLOR_CHROME_SUCCESS,
		selected    = sel,
		hovered     = hov,
	}
}

@(private = "file") CC_LABELS := [Command_Center_Mode]string{.Commands = "Commands", .Tabs = "Tabs", .Sessions = "Sessions"}
@(private = "file") CC_PLACEHOLDERS := [Command_Center_Mode]string{.Commands = "Search commands…", .Tabs = "Switch to tab…", .Sessions = "Filter background sessions…"}

command_center_props :: proc(
	cc: ^Command_Center_State,
	src: Command_Center_Sources,
	layout: ^Layout_State,
	chips_buf: ^[len(Command_Center_Mode)]comp.Command_Palette_Chip,
	rows_buf: ^[comp.MAX_PALETTE_ROWS]comp.Command_Palette_Row,
	hints_buf: ^[4][2]string,
	km: ^keymap.Keymap = nil,
	path: []keymap.Scope = nil,
	platform: keymap.Platform = TERM_HOST_PLATFORM,
) -> (props: comp.Command_Palette_Props, ok: bool) {
	if cc == nil || layout == nil || chips_buf == nil || rows_buf == nil || hints_buf == nil || (!cc.visible && !cc.closing) {
		return {}, false
	}

	n_sess := len(src.sessions.entries) if src.sessions != nil else 0
	for mode, mi in Command_Center_Mode {
		lbl := fmt.tprintf("%s · %d", CC_LABELS[mode], n_sess) if mode == .Sessions && n_sess > 0 else CC_LABELS[mode]
		chips_buf[mi] = comp.Command_Palette_Chip{
			label  = lbl,
			active = (cc.mode == mode),
			index  = int(mode),
		}
	}

	row_n := min(COMMAND_CENTER_VISIBLE_CAP, comp.MAX_PALETTE_ROWS)
	out_rows := 0
	for r in 0..<row_n {
		idx := cc.scroll_offset + r
		if idx >= cc.row_count do break
		row := &cc.rows[idx]
		sel := (idx == cc.selected_idx)
		hov := (idx == cc.hover_idx)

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
					selected = sel,
					hovered  = hov,
				}
			}
		case .Tab:
			rows_buf[out_rows] = _format_tab_palette_row(src, row.tab_index, idx, sel, hov)
		case .Session:
			peer := sess_feat.registry_text(&row.session_peer)
			entry := sess_feat.session_registry_find(src.sessions, row.session_id, peer)
			title, state_str, dot_col := "shell", "prompt", ui.COLOR_CHROME_TEXT_FAINT
			sub := ""
			if entry != nil {
				if tt := sess_feat.registry_text(&entry.title); len(tt) > 0 do title = tt
				switch entry.state {
				case .Blocked: state_str, dot_col = "blocked", ui.COLOR_CHROME_WARNING
				case .Running: state_str, dot_col = "running", ui.COLOR_CHROME_ACCENT
				case .Prompt:  state_str, dot_col = "prompt", ui.COLOR_CHROME_TEXT_FAINT
				case .Idle:    state_str, dot_col = "idle", ui.COLOR_CHROME_WARNING
				case .Exit:    state_str, dot_col = "exit", ui.COLOR_CHROME_DANGER
				}
				if entry.attention do dot_col = ui.COLOR_CHROME_WARNING

				parts := make([dynamic]string, context.temp_allocator)
				if peer != "" do append(&parts, fmt.tprintf("peer %s", peer)) // it runs on that machine
				append(&parts, fmt.tprintf("#%d", row.session_id))
				if entry.pid > 0 do append(&parts, fmt.tprintf("pid %d", entry.pid))
				if b := sess_feat.registry_text(&entry.cwd); len(b) > 0 {
					if li := strings.last_index_byte(b, '/'); li >= 0 && li + 1 < len(b) do b = b[li+1:]
					append(&parts, b)
				}
				if st := sess_feat.registry_text(&entry.status); len(st) > 0 do append(&parts, st)
				sub = strings.join(parts[:], " · ", context.temp_allocator)
			}
			rows_buf[out_rows] = comp.Command_Palette_Row{
				kind        = .Session,
				index       = idx,
				title       = title,
				subtitle    = sub,
				right_text  = state_str,
				right_color = ui.COLOR_CHROME_TEXT_MUTED,
				dot_color   = dot_col,
				selected    = sel,
				hovered     = hov,
			}
		}
		out_rows += 1
	}

	empty_text: string
	switch cc.mode {
	case .Commands: empty_text = "No matching commands"
	case .Tabs:     empty_text = "No matching tabs"
	case .Sessions:
		detach_buf: [64]u8
		detach_lbl := term_action_label(km, .Tab_Detach, path, platform, detach_buf[:])
		if len(detach_lbl) > 0 {
			empty_text = fmt.tprintf("No background sessions. Keep Running in Background (%s) moves the focused pane here.", detach_lbl)
		} else {
			empty_text = "No background sessions. Keep Running in Background moves the focused pane here."
		}
	}

	hint_count := 3
	if cc.mode == .Sessions {
		kill_seq := keymap.Sequence{
			chords = {0 = {key = keymap.K_BACKSPACE, mods = {.Super} if platform == .Mac else {.Ctrl}}},
			len    = 1,
		}
		kill_buf: [32]u8
		kill_lbl := strings.clone(keymap.sequence_format(kill_seq, platform, kill_buf[:]), context.temp_allocator)
		hints_buf^ = {{"↵", "Open"}, {"⇥", "Mode"}, {kill_lbl, "Kill"}, {"esc", "Close"}}
		hint_count = 4
	} else {
		hints_buf[0] = {"↵", "Open"}
		hints_buf[1] = {"⇥", "Mode"}
		hints_buf[2] = {"esc", "Close"}
	}

	sel_s, sel_e, has_sel := text_input_selection_range(&cc.input)
	anim := comp.Modal_Anim{visible = cc.visible, closing = cc.closing, t = cc.anim_t}

	return comp.Command_Palette_Props{
		screen_w      = layout.screen_w,
		screen_h      = layout.screen_h,
		scale         = max(1.0, layout.metrics.scale),
		anim          = anim,
		chips         = chips_buf[:],
		query         = text_input_as_string(&cc.input),
		cursor        = cc.input.cursor,
		sel_start     = sel_s,
		sel_end       = sel_e,
		has_sel       = has_sel,
		placeholder   = CC_PLACEHOLDERS[cc.mode],
		rows          = rows_buf[:out_rows],
		total_rows    = cc.row_count,
		visible_cap   = COMMAND_CENTER_VISIBLE_CAP,
		scroll_offset = cc.scroll_offset,
		empty_text    = empty_text,
		hints         = hints_buf[:hint_count],
		measure       = metrics_text_measure(&layout.metrics),
	}, true
}
