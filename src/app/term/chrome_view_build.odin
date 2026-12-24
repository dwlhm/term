package term

// Chrome Draw List & Two-Pass Ui_Scene Frame Builder
// Part of Tier 3 Application Shell (src/app/term/*).

import keymap "../../../packages/keymap"
import ui "../../../packages/ui"
import comp "../../../packages/ui/components"
import chrome_dl "../../../packages/ui/draw_list"
import chrome_splits "../../../packages/ui/splits"
import chrome_render "../../../packages/composer/chrome_gpu"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import sess_feat "../../features/session"

chrome_view_build_draw_list :: proc(
	cv: ^Chrome_View,
	layout: ^Layout_State,
	tabs: ^tabs_feat.Tabs_Manager,
	mux: ^mux_feat.Multiplexer,
	cmd_center: ^Command_Center_State,
	search: ^Search_State,
	cursor_state: ^Cursor_State,
	time_elapsed: f32,
	hovered_divider: ^chrome_splits.Split_Node = nil,
	dragged_divider: ^chrome_splits.Split_Node = nil,
	hovered_scrollbar: u32 = 0,
	dragged_scrollbar: u32 = 0,
	drop_effect: ^Drop_Effect_State = nil,
	sessions: ^sess_feat.Session_Registry = nil,
	quit: ^App_Quit_State = nil,
	takeover: ^Takeover_Dialog_State = nil,
	notice: Automation_Notice = {},
	divider_anim: ^Divider_Anim_State = nil,
	km: ^keymap.Keymap = nil,
	platform: keymap.Platform = TERM_HOST_PLATFORM,
	lost_peers: []Peer_Lost_Pane = nil,
) -> (dirty: bool) {
	if cv == nil do return false

	screen_w := layout.screen_w if layout != nil else f32(cv.rend.width)
	screen_h := layout.screen_h if layout != nil else f32(cv.rend.height)
	ui.ui_scene_reset(&cv.scene, screen_w, screen_h)
	chrome_dl.ui_draw_list_clear(&cv.draw_list)

	cv.resolved_tabs = {}
	cv.resolved_dividers = {}
	cv.resolved_search = {}
	cv.resolved_cc = {}
	cv.resolved_quit = {}
	cv.resolved_takeover = {}

	path_buf: [3]keymap.Scope
	key_path := term_focus_path(term_focused_in_alt_screen(mux), &path_buf)
	takeover_lbl_buf: [64]u8
	takeover_shortcut := term_action_label(km, .Automation_Takeover, key_path, platform, takeover_lbl_buf[:])

	// 1. Draw Pane Components & Cursor
	if mux != nil {
		for &pane, pane_idx in mux.panes {
			if pane.rect[2] <= 0 || pane.rect[3] <= 0 do continue

			if pane.is_floating {
				if fprops, fok := surface_view_chrome_props(layout, &pane); fok {
					cbox, hbox, cok := comp.floating_surface_chrome_resolve(&cv.scene, fprops)
					if cok do comp.floating_surface_chrome_emit(&cv.draw_list, fprops, cbox, hbox)
				}
			}

			// A pane whose peer is unreachable says so first: nothing typed there arrives.
			notice_kind: Maybe(Automation_Notice_Kind) = notice.kind if automation_notice_active(notice, pane.session) else nil
			if lprops, lok := peer_lost_banner_props(layout, &pane, lost_peers); lok {
				_, _ = comp.notice_banner_resolve_emit(&cv.scene, &cv.draw_list, lprops)
			} else if bprops, bok := automation_banner_props(layout, &pane, notice_kind, takeover_shortcut); bok {
				_, _ = comp.notice_banner_resolve_emit(&cv.scene, &cv.draw_list, bprops)
			}

			// 2. Draw Cursor for inactive split panes (focused pane cursor lives on dedicated CURSOR_LAYER_ID)
			if pane.session != nil {
				g, _, p := sess_feat.session_pane_parts(pane.session, pane.surface_id)
				scroll_off := sess_feat.session_pane_scroll_offset(pane.session, pane.surface_id)
				if !pane.is_focused && g != nil && p != nil && scroll_off != nil && p.cursor.visible && layout != nil {
					cur_c := p.cursor.col
					cur_r := p.cursor.row + scroll_off^
					cur_pad_x, cur_pad_y := pane_grid_pad(
						pane.rect,
						g.row_count,
						g.col_count,
						layout.metrics.cell_w,
						layout.metrics.cell_h,
						layout.metrics.pane_pad_x,
						layout.metrics.pane_pad_y,
					)
					rows_visible := int((pane.rect[3] - 2.0 * cur_pad_y) / layout.metrics.cell_h)

					if cur_r >= 0 && cur_r < rows_visible {
						cur_shape: Cursor_Shape = .Block
						switch p.cursor.shape {
						case .Block:     cur_shape = .Block
						case .Beam:      cur_shape = .Beam
						case .Underline: cur_shape = .Underline
						}

						cur_rect := cursor_compute_rect(cur_c, cur_r, pane.rect, layout.metrics.cell_w, layout.metrics.cell_h, cur_pad_x, cur_pad_y, cur_shape)

						if cur_rect[0] + cur_rect[2] <= pane.rect[0] + pane.rect[2] &&
						   cur_rect[1] + cur_rect[3] <= pane.rect[1] + pane.rect[3] {
							switch cur_shape {
							case .Block:
								chrome_dl.ui_draw_border(&cv.draw_list, cur_rect, ui.COLOR_CHROME_TEXT_FAINT, 0.0, 1.0 * layout.metrics.scale)
							case .Beam, .Underline:
								chrome_dl.ui_draw_rounded_rect(&cv.draw_list, cur_rect, ui.COLOR_CHROME_TEXT_FAINT, 0.0)
							}
						}
					}
				}

				// 2b. Scrollback thumb (resolved into scene + emitted)
				scale := layout.metrics.scale if layout != nil else f32(1.0)
				if sprops, sok := scrollbar_props_for_pane(&pane, pane_idx, scale, hovered_scrollbar == pane.id, dragged_scrollbar == pane.id); sok {
					sb_geom := comp.scrollbar_resolve(&cv.scene, sprops)
					comp.scrollbar_emit(&cv.draw_list, sb_geom, sprops)
				}
			}
		}
	}

	// 2. Resolve & Render Split Dividers + Center Drag Handle Grip Buttons
	if tabs != nil {
		_, active_tab := tabs_feat.tabs_manager_get_active(tabs)
		if active_tab != nil && active_tab.split_tree != nil {
			s := layout.metrics.scale if layout != nil else 1.0
			cv.resolved_dividers = comp.divider_resolve_tree(&cv.scene, active_tab.split_tree, s)
			comp.divider_emit_tree(&cv.draw_list, active_tab.split_tree, hovered_divider, dragged_divider, divider_anim, s)
		}
	}

	// 2b. Drag & Drop Tactile Feedback & Crystal 3D Water Ripple
	if drop_effect != nil && drop_effect.enabled && drop_effect_is_active(drop_effect) && layout != nil {
		fade := drop_effect.exit_fade_t if drop_effect.is_exiting else 1.0
		if (drop_effect.is_dragging || drop_effect.is_exiting) && drop_effect.target_rect[2] > 20.0 && fade > 0.001 {
			p_rect := drop_effect.target_rect
			r := layout.metrics.border_radius
			chrome_dl.ui_draw_rounded_rect(&cv.draw_list, p_rect, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, 0.035 * fade), r)
			chrome_dl.ui_draw_border(&cv.draw_list, p_rect, ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, 0.35 * fade), r, 1.5 * layout.metrics.scale)
		}
		drop_effect_emit_draw_list(drop_effect, &cv.draw_list, layout.screen_w, layout.screen_h, layout.metrics.scale)
	}

	// 3. Render Modern Integrated Top Bar & Tabs (Two-Pass Immediate Scene)
	tab_items_buf: [comp.MAX_RESOLVED_TABS]comp.Tab_Item_Props
	tab_groups_buf: [comp.MAX_RESOLVED_TABS]comp.Group_Label_Props
	pill_buf: [64]u8
	close_lbl_buf: [64]u8
	close_shortcut := term_action_label(km, .Tab_Close, key_path, platform, close_lbl_buf[:])
	if tprops, tok := tab_bar_view_props(layout, tabs, cmd_center, sessions, &tab_items_buf, &tab_groups_buf, &pill_buf, mux, close_shortcut); tok {
		cv.resolved_tabs = comp.tab_bar_resolve(&cv.scene, tprops)
		comp.tab_bar_emit(&cv.draw_list, &cv.resolved_tabs, tprops)
	}

	// 3b. Search bar (Cmd+F)
	if search != nil && search.active && layout != nil {
		sel_s, sel_e, has_sel := text_input_selection_range(&search.input)
		sprops := comp.Search_Bar_Props{
			active      = true,
			screen_w    = layout.screen_w,
			top_y       = layout.metrics.tab_bar_height,
			scale       = layout.metrics.scale,
			query       = text_input_as_string(&search.input),
			cursor      = search.input.cursor,
			sel_start   = sel_s,
			sel_end     = sel_e,
			has_sel     = has_sel,
			has_match   = search.has_match,
			placeholder = "Find in scrollback…",
			measure     = metrics_text_measure(&layout.metrics),
		}
		cv.resolved_search = comp.search_bar_resolve(&cv.scene, sprops)
		comp.search_bar_emit(&cv.draw_list, cv.resolved_search, sprops)
	}

	// 4. Modal Overlays (Command Center, Quit Dialog, Takeover Dialog)
	if cmd_center != nil && (cmd_center.visible || cmd_center.closing) {
		cc_src := Command_Center_Sources{tabs = tabs, sessions = sessions, mux = mux}
		chips_buf: [len(Command_Center_Mode)]comp.Command_Palette_Chip
		rows_buf: [comp.MAX_PALETTE_ROWS]comp.Command_Palette_Row
		hints_buf: [4][2]string
		if cc_props, cc_ok := command_center_props(cmd_center, cc_src, layout, &chips_buf, &rows_buf, &hints_buf, km, key_path, platform); cc_ok {
			cv.resolved_cc = comp.command_palette_resolve(&cv.scene, cc_props)
			comp.command_palette_emit(&cv.draw_list, cv.resolved_cc, cc_props)
		}
	}
	if quit != nil {
		qrows_buf: [comp.MAX_LIST_DIALOG_ROWS]comp.List_Dialog_Row
		qbtns_buf: [len(Quit_Button)]comp.List_Dialog_Button
		qhints_buf: [2][2]string
		qtitle, qaction := end_dialog_words(quit)
		if qprops, qok := quit_dialog_props(&quit.dialog, quit.candidates[:quit.count], layout, &qrows_buf, &qbtns_buf, &qhints_buf, qtitle, qaction); qok {
			cv.resolved_quit = comp.list_dialog_resolve(&cv.scene, qprops)
			comp.list_dialog_emit(&cv.draw_list, cv.resolved_quit, qprops)
		}
	}
	if takeover != nil {
		thints_buf: [2][2]string
		if tk_props, tk_ok := takeover_dialog_props(takeover, layout, &thints_buf); tk_ok {
			cv.resolved_takeover = comp.confirm_dialog_resolve(&cv.scene, tk_props)
			comp.confirm_dialog_emit(&cv.draw_list, cv.resolved_takeover, tk_props)
		}
	}

	dl_hash := chrome_dl.ui_draw_list_hash(&cv.draw_list, screen_w, screen_h)
	if !cv.has_dl_hash || dl_hash != cv.last_dl_hash {
		cv.last_dl_hash = dl_hash
		cv.has_dl_hash = true
		chrome_render.chrome_renderer_mark_dirty(&cv.rend, true)
		return true
	}
	return chrome_render.chrome_renderer_is_dirty(&cv.rend)
}
