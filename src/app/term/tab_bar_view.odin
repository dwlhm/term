package term

// Top Bar & Tab Strip Props Builder
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:fmt"
import "core:os"
import "core:strings"
import comp "../../../packages/ui/components"
import tabs_feat "../../features/tabs"
import sess_feat "../../features/session"
import mux_feat "../../features/multiplexer"
import hl "../../../packages/headless"

@(private = "file", rodata)
_TAB_KEYCAPS := [9]string{"1", "2", "3", "4", "5", "6", "7", "8", "9"}

// tab_where_abbreviate shortens a session cwd by replacing a leading $HOME with "~".
// Always returns a literal or a string allocated in `allocator` so callers may pass stack buffers.
tab_where_abbreviate :: proc(cwd, home: string, allocator := context.temp_allocator) -> string {
	if len(cwd) == 0 do return ""
	h := home
	for len(h) > 1 && h[len(h) - 1] == '/' {
		h = h[:len(h) - 1]
	}
	if len(h) > 0 {
		if cwd == h do return "~"
		if strings.has_prefix(cwd, h) && len(cwd) > len(h) && cwd[len(h)] == '/' {
			rest := cwd[len(h):]
			if rest == "/" do return "~"
			return strings.concatenate({"~", rest}, allocator)
		}
	}
	return strings.clone(cwd, allocator)
}

// _home_dir is $HOME, read once: the tab bar asks for it per tab on every frame.
@(private = "file")
_home_dir :: proc() -> string {
	@(static) home: string
	@(static) read: bool
	if !read {
		home, read = os.get_env("HOME", context.allocator), true
	}
	return home
}

@(private = "file")
_tab_item_meta :: proc(entry: ^tabs_feat.Tab_Entry, mux: ^mux_feat.Multiplexer, facts: Tab_Facts) -> (icon: string, where_dir: string, tooltip: string) {
	pane_id := facts.first_pane_id if facts.first_pane_id != 0 else entry.active_pane_id

	icon = ">"
	cwd_full := "~"
	proc_name := "shell"
	pane_count := facts.pane_count if facts.pane_count > 0 else 1
	pane_str := fmt.tprintf("%d panes", pane_count) if pane_count > 1 else "1 pane"

	if mux != nil {
		if p := mux_feat.multiplexer_get_pane(mux, pane_id); p != nil && p.session != nil {
			icon = sess_feat.session_get_tab_icon(p.session)
			scratch_cwd: [1024]u8
			raw_cwd := hl.session_current_cwd(p.session, scratch_cwd[:])
			if len(raw_cwd) > 0 {
				cwd_full = raw_cwd
				where_dir = tab_where_abbreviate(raw_cwd, _home_dir())
			}
			scratch_proc: [128]u8
			raw_proc := hl.session_foreground_process(p.session, scratch_proc[:])
			if len(raw_proc) > 0 do proc_name = hl.clean_process_name(raw_proc)
		}
	}
	tooltip = fmt.tprintf("%s · %s · local · %s", cwd_full, proc_name, pane_str)
	return
}

@(private = "file")
_resolve_tab_item_props :: proc(
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	items_buf: ^[comp.MAX_RESOLVED_TABS]comp.Tab_Item_Props,
	facts_buf: ^[comp.MAX_RESOLVED_TABS]Tab_Facts,
) -> int {
	count := min(len(tabs.entries), comp.MAX_RESOLVED_TABS)
	for i in 0..<count {
		entry := &tabs.entries[i]
		title := string(entry.title_buf[:entry.title_len]) if entry.title_len > 0 else "Shell"
		is_renaming := layout.tab_rename.active && layout.tab_rename.tab_idx == i
		rename_text := ""
		rename_cursor, sel_s, sel_e := 0, 0, 0
		has_sel := false
		if is_renaming {
			rename_text = text_input_as_string(&layout.tab_rename.input)
			rename_cursor = layout.tab_rename.input.cursor
			sel_s, sel_e, has_sel = text_input_selection_range(&layout.tab_rename.input)
		}
		is_tab_hovered := (layout.tab_bar_hover.kind == .Tab || layout.tab_bar_hover.kind == .Tab_Close) && layout.tab_bar_hover.tab_idx == i
		is_close_hovered := layout.tab_bar_hover.kind == .Tab_Close && layout.tab_bar_hover.tab_idx == i

		facts := app_tab_facts(entry, mux)
		facts_buf[i] = facts
		icon, where_dir, tooltip := _tab_item_meta(entry, mux, facts)
		keycap_str := _TAB_KEYCAPS[i] if i < len(_TAB_KEYCAPS) else ""

		items_buf[i] = comp.Tab_Item_Props{
			id               = entry.id,
			title            = title,
			cwd              = where_dir,
			icon             = icon,
			keycap           = keycap_str,
			tooltip          = tooltip,
			active           = (i == tabs.active_idx),
			hovered          = is_tab_hovered,
			close_hovered    = is_close_hovered,
			renaming         = is_renaming,
			rename_text      = rename_text,
			rename_cursor    = rename_cursor,
			rename_sel_start = sel_s,
			rename_sel_end   = sel_e,
			rename_has_sel   = has_sel,
			slot_offset_x    = layout.tab_drag.slot_offsets[i].val,
			status           = tab_group_label_status(facts.status),
			progress         = facts.progress,
			unread           = facts.unread,
			blocked          = facts.blocked,
		}
	}
	return count
}

tab_bar_view_props :: proc(
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	cmd_center: ^Command_Center_State,
	sessions: ^sess_feat.Session_Registry,
	items_buf: ^[comp.MAX_RESOLVED_TABS]comp.Tab_Item_Props,
	groups_buf: ^[comp.MAX_RESOLVED_TABS]comp.Group_Label_Props,
	pill_buf: ^[64]u8,
	mux: ^mux_feat.Multiplexer = nil,
	close_shortcut: string = "",
) -> (props: comp.Tab_Bar_Props, ok: bool) {
	if layout == nil || tabs == nil || items_buf == nil || groups_buf == nil || layout.tab_bar_anim_t <= 0.001 do return {}, false

	pill_w := session_pill_width(layout, sessions)
	g := tab_bar_geometry(layout, pill_w)
	tab_facts: [comp.MAX_RESOLVED_TABS]Tab_Facts
	count := _resolve_tab_item_props(layout, tabs, mux, items_buf, &tab_facts)
	group_count := tab_group_label_props(tabs, tab_facts[:count], groups_buf)
	comp.group_leads(groups_buf[:group_count], count, layout.metrics.scale, metrics_text_measure(&layout.metrics), &layout.tab_leads)
	layout.tab_trailing_pad = comp.group_trailing_pad(groups_buf[:group_count], count, layout.metrics.scale)
	layout_tab_bar_clamp_scroll(layout, len(tabs.entries), pill_w)

	pill_label := session_pill_label(sessions, pill_buf[:]) if pill_buf != nil else ""
	pill_att := sess_feat.session_registry_attention_count(sessions)
	pill_busy := false
	if sessions != nil do for entry in sessions.entries do pill_busy ||= entry.state == .Running || entry.state == .Blocked

	d := &layout.tab_drag
	drag_props := comp.Tab_Drag_Props{
		phase          = d.phase,
		tab_idx        = d.tab_idx,
		drop_animating = d.drop_animating,
		drop_tab_idx   = d.drop_tab_idx,
		drop_offset_x  = d.drop_offset_x,
		offset_x       = d.offset_x,
		card_x         = d.card_x.val,
		card_y         = d.card_y.val,
		lift           = d.lift_spring.val,
		gap_scale      = d.gap_spring.val,
		drop_zone      = d.drop_zone,
		preview_rect   = {d.preview_rect.x.val, d.preview_rect.y.val, d.preview_rect.w.val, d.preview_rect.h.val},
		preview_alpha  = d.preview_alpha.val,
	}

	is_ov_open := cmd_center != nil && cmd_center.visible && cmd_center.mode == .Tabs
	is_sessions_open := cmd_center != nil && cmd_center.visible && cmd_center.mode == .Sessions

	return comp.Tab_Bar_Props{
		screen_w          = layout.screen_w,
		bar_h             = g.bar_h,
		offset_y          = g.offset_y,
		alpha             = g.alpha,
		scale             = layout.metrics.scale,
		interactive       = g.interactive,
		is_fullscreen     = layout.is_fullscreen,
		traffic_clearance = layout.metrics.traffic_clearance,
		window_margin     = layout.metrics.window_margin,
		scroll_offset     = layout.tab_scroll_offset,
		cmd_held          = layout.cmd_held,
		tabs              = items_buf[:count],
		groups            = groups_buf[:group_count],
		drag              = drag_props,
		new_tab_hovered   = layout.tab_bar_hover.kind == .New_Tab,
		overview_open     = is_ov_open,
		overview_hovered  = layout.tab_bar_hover.kind == .Overview,
		pill_label        = pill_label,
		pill_attention    = pill_att,
		pill_busy         = pill_busy,
		pill_active       = is_sessions_open,
		pill_hovered      = layout.tab_bar_hover.kind == .Session_Pill,
		close_shortcut    = close_shortcut,
		measure           = metrics_text_measure(&layout.metrics),
	}, true
}
