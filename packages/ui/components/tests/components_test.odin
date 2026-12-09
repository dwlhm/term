package ui_components_tests

import "core:testing"
import ui "../.."
import dl "../../draw_list"
import "../../splits"
import comp ".."

@(private = "file")
_test_measure_proc :: proc(ctx: rawptr, text: string, height: f32) -> f32 {
	return f32(len(text)) * height * 0.5
}

@(private = "file")
_test_measure :: proc() -> comp.Text_Measure {
	return comp.Text_Measure{width = _test_measure_proc}
}

@(private = "file")
_count_tab_item_visuals :: proc(scene: ^ui.Ui_Scene, tab_idx: int) -> int {
	count := 0
	for i in 0..<scene.visual_count {
		v := scene.visuals[i]
		if v.kind == .Tab_Item && v.index == tab_idx {
			count += 1
		}
	}
	return count
}

@(test)
test_tab_bar_idle_and_drag_phases :: proc(t: ^testing.T) {
	tabs := [3]comp.Tab_Item_Props{
		{id = 1, title = "zsh", active = true, hovered = true, close_hovered = true},
		{id = 2, title = "vim"},
		{id = 3, title = "logs"},
	}

	phases := [4]comp.Tab_Drag_Phase{.Idle, .Reorder, .Dock_Split, .Fly_Back}
	drag_ys := [4]f32{5.0, 220.0, 480.0, 60.0}

	for phase in phases {
		for dy in drag_ys {
			scene: ui.Ui_Scene
			ui.ui_scene_reset(&scene, 1280, 800)

			draw_list: dl.Ui_Draw_List
			dl.ui_draw_list_init(&draw_list)
			defer dl.ui_draw_list_destroy(&draw_list)

			props := comp.Tab_Bar_Props{
				screen_w          = 1280,
				bar_h             = 38,
				alpha             = 1.0,
				scale             = 1.0,
				interactive       = true,
				traffic_clearance = 76,
				window_margin     = 8,
				tabs              = tabs[:],
				drag              = comp.Tab_Drag_Props{
					phase         = phase,
					tab_idx       = 1,
					card_x        = 260,
					card_y        = dy,
					lift          = 1.0,
					drop_zone     = .Right,
					preview_rect  = {640, 40, 620, 740},
					preview_alpha = 0.8 if phase == .Dock_Split else 0.0,
				},
				pill_label = "2 background",
				measure    = _test_measure(),
			}

			resolved := comp.tab_bar_resolve(&scene, props)
			rep := ui.ui_verify_scene(&scene)
			testing.expectf(t, rep.ok, "tab_bar phase=%v dy=%.1f verify failed: %s", phase, dy, string(rep.first_error[:rep.first_error_len]))

			// (a) No duplicate .Tab_Item visual instances during drag
			for i in 0..<len(tabs) {
				testing.expectf(t, _count_tab_item_visuals(&scene, i) == 1, "expected 1 visual for tab %d in phase %v", i, phase)
			}

			// (b) close_box ⊆ card_box at all drag Y positions & Reorder clamps card_box.y to tab_y
			for i in 0..<resolved.item_count {
				item := resolved.items[i]
				if item.show_close {
					testing.expect(t, ui.box_contains(item.card_box, item.close_box), "close_box must be inside card_box")
				}
				if item.show_badge {
					testing.expect(t, ui.box_contains(item.card_box, item.badge_box), "badge_box must be inside card_box")
				}
			}
			if phase == .Reorder {
				testing.expect_value(t, ui.box_rect(resolved.items[1].card_box)[1], resolved.tab_y)
			}

			comp.tab_bar_emit(&draw_list, &resolved, props)
			testing.expect(t, len(draw_list.commands) > 0, "tab_bar_emit should produce draw commands")
		}
	}

	// Hit test idle controls
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	idle_props := comp.Tab_Bar_Props{
		screen_w          = 1280,
		bar_h             = 38,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		traffic_clearance = 76,
		window_margin     = 8,
		tabs              = tabs[:],
		pill_label        = "1 background",
		measure           = _test_measure(),
	}
	resolved := comp.tab_bar_resolve(&scene, idle_props)
	close_r := ui.box_rect(resolved.items[0].close_box)
	hit, ok := ui.ui_scene_hit_test(&scene, close_r[0] + 2, close_r[1] + 2)
	testing.expect(t, ok && hit.kind == .Tab_Close && hit.index == 0, "expected Tab_Close hit on active tab")

	pill_r := ui.box_rect(resolved.pill_box)
	hit, ok = ui.ui_scene_hit_test(&scene, pill_r[0] + 4, pill_r[1] + 4)
	testing.expect(t, ok && hit.kind == .Session_Pill, "expected Session_Pill hit")
}

@(test)
test_search_bar_resolve_and_emit :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	props := comp.Search_Bar_Props{
		active    = true,
		screen_w  = 1280,
		top_y     = 38,
		scale     = 1.0,
		query     = "error",
		cursor    = 5,
		has_match = true,
		measure   = _test_measure(),
	}
	res := comp.search_bar_resolve(&scene, props)
	testing.expect(t, res.visible, "search bar should be visible")
	testing.expect(t, !ui.box_overlaps(res.input_box, res.status_box), "input_box and status_box must not overlap")

	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "search bar scene must verify")

	br := ui.box_rect(res.bar_box)
	hit, ok := ui.ui_scene_hit_test(&scene, br[0] + 10, br[1] + 10)
	testing.expect(t, ok && hit.kind == .Search_Input && hit.cursor == .Text, "expected Search_Input text cursor hit")

	comp.search_bar_emit(&draw_list, res, props)
	testing.expect(t, len(draw_list.commands) >= 4, "search_bar_emit should emit shadow, bg, cursor, text, status")
}

@(test)
test_dialogs_block_underlying_tabs_and_avoid_overlap :: proc(t: ^testing.T) {
	tabs := [1]comp.Tab_Item_Props{{id = 1, title = "main", active = true}}

	// 1. Confirm dialog (Takeover)
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	tab_res := comp.tab_bar_resolve(&scene, comp.Tab_Bar_Props{
		screen_w          = 1280,
		bar_h             = 38,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		traffic_clearance = 76,
		window_margin     = 8,
		tabs              = tabs[:],
		measure           = _test_measure(),
	})

	anim: comp.Modal_Anim
	comp.modal_anim_open(&anim)
	anim.t = 1.0

	cprops := comp.Confirm_Dialog_Props{
		screen_w       = 1280,
		screen_h       = 800,
		scale          = 1.0,
		anim           = anim,
		title          = "Take this session back?",
		highlight_text = "codex",
		body_text      = "drives it. Taking it back stops that automation.",
		cancel_label   = "Cancel",
		confirm_label  = "Take over",
		confirm_kind   = .Danger,
		hints          = {{"esc", "Cancel"}, {"↵", "Take over"}},
		measure        = _test_measure(),
	}
	cres := comp.confirm_dialog_resolve(&scene, cprops)
	testing.expect(t, !ui.box_overlaps(cres.cancel_box, cres.confirm_box), "confirm buttons must not overlap")

	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "confirm dialog scene must verify")

	// (c) Modal_Backdrop blocks underlying .Tab_Item hits
	tr := ui.box_rect(tab_res.items[0].card_box)
	hit, ok := ui.ui_scene_hit_test(&scene, tr[0] + 10, tr[1] + 10)
	testing.expect(t, ok && hit.kind == .Modal_Backdrop && hit.is_backdrop, "Modal_Backdrop must block underlying tab hit")

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)
	comp.confirm_dialog_emit(&draw_list, cres, cprops)
	testing.expect(t, len(draw_list.commands) > 0, "confirm_dialog_emit should emit commands")

	// 2. List dialog (Quit)
	ui.ui_scene_reset(&scene, 1280, 800)
	lrows := [2]comp.List_Dialog_Row{
		{index = 0, title = "nvim", detail = "pid 123", badge = "Keep running", badge_color = ui.COLOR_CHROME_SUCCESS, selected = true},
		{index = 1, title = "python", detail = "pid 456", badge = "Kill", badge_color = ui.COLOR_CHROME_DANGER},
	}
	lbtns := [3]comp.List_Dialog_Button{
		{label = "Cancel", kind = .Normal},
		{label = "Kill all", kind = .Danger},
		{label = "Quit", kind = .Primary},
	}
	lprops := comp.List_Dialog_Props{
		screen_w = 1280,
		screen_h = 800,
		scale    = 1.0,
		anim     = anim,
		title    = "Quit Term?",
		subtitle = "2 programs are still running.",
		rows     = lrows[:],
		buttons  = lbtns[:],
		hints    = {{"space", "Toggle"}, {"esc", "Cancel"}},
		measure  = _test_measure(),
	}
	lres := comp.list_dialog_resolve(&scene, lprops)
	rep = ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "list dialog scene must verify")

	for i in 0..<lres.row_count {
		testing.expect(t, !ui.box_overlaps(lres.rows[i].title_box, lres.rows[i].badge_box), "list row title and badge must not overlap")
	}
	for i in 0..<lres.button_count - 1 {
		testing.expect(t, !ui.box_overlaps(lres.button_boxes[i], lres.button_boxes[i + 1]), "list dialog buttons must not overlap")
	}
	dl.ui_draw_list_clear(&draw_list)
	comp.list_dialog_emit(&draw_list, lres, lprops)
	testing.expect(t, len(draw_list.commands) > 0, "list_dialog_emit should emit commands")
}

@(test)
test_command_palette_resolve_and_emit :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	tabs := [1]comp.Tab_Item_Props{{id = 1, title = "main", active = true}}
	tab_res := comp.tab_bar_resolve(&scene, comp.Tab_Bar_Props{
		screen_w          = 1280,
		bar_h             = 38,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		traffic_clearance = 76,
		window_margin     = 8,
		tabs              = tabs[:],
		measure           = _test_measure(),
	})

	anim: comp.Modal_Anim
	comp.modal_anim_open(&anim)
	anim.t = 1.0

	chips := [3]comp.Command_Palette_Chip{
		{label = "Commands", active = true, index = 0},
		{label = "Tabs", index = 1},
		{label = "Sessions · 2", index = 2},
	}
	rows := [4]comp.Command_Palette_Row{
		{kind = .Header, index = 0, title = "Panes"},
		{kind = .Action, index = 1, title = "Split Right", subtitle = "Create vertical split", shortcut = "⌘D", selected = true},
		{kind = .Tab, index = 2, title = "zsh", badge_left = "1", right_text = "current"},
		{kind = .Session, index = 3, title = "build", subtitle = "#12 · pid 99", right_text = "running"},
	}

	props := comp.Command_Palette_Props{
		screen_w    = 1280,
		screen_h    = 800,
		scale       = 1.0,
		anim        = anim,
		chips       = chips[:],
		placeholder = "Search commands…",
		rows        = rows[:],
		total_rows  = 4,
		visible_cap = 9,
		hints       = {{"↵", "Open"}, {"⇥", "Mode"}, {"esc", "Close"}},
		measure     = _test_measure(),
	}
	res := comp.command_palette_resolve(&scene, props)
	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "command palette scene must verify")

	// (c) Modal_Backdrop blocks underlying tab
	tr := ui.box_rect(tab_res.items[0].card_box)
	hit, ok := ui.ui_scene_hit_test(&scene, tr[0] + 5, tr[1] + 5)
	testing.expect(t, ok && hit.kind == .Modal_Backdrop, "command palette backdrop must block tab hits")

	// (d) Zero overlap between row title and right-side keycaps/current/status
	for i in 0..<res.row_count {
		r := res.rows[i]
		if r.has_right {
			testing.expect(t, !ui.box_overlaps(r.title_box, r.right_box), "palette row title and right_box must not overlap")
		}
		if r.has_badge {
			testing.expect(t, !ui.box_overlaps(r.badge_box, r.title_box), "palette row badge_box and title_box must not overlap")
		}
	}

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)
	comp.command_palette_emit(&draw_list, res, props)
	testing.expect(t, len(draw_list.commands) > 0, "command_palette_emit should emit commands")
}

@(test)
test_text_input_caret_clear_of_placeholder :: proc(t: ^testing.T) {
	// 1. Command Palette empty query: caret sits in front of placeholder with no overlap.
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	anim: comp.Modal_Anim
	comp.modal_anim_open(&anim)
	anim.t = 1.0

	pprops := comp.Command_Palette_Props{
		screen_w    = 1280,
		screen_h    = 800,
		scale       = 2.0,
		anim        = anim,
		placeholder = "Switch to tab…",
		measure     = _test_measure(),
	}
	pres := comp.command_palette_resolve(&scene, pprops)
	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "command palette scene must verify")

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)
	comp.command_palette_emit(&draw_list, pres, pprops)

	caret_rect, ph_rect: [4]f32
	found_caret, found_ph: bool
	for cmd in draw_list.commands {
		if cmd.kind == .Rect && cmd.rect[2] == 4.0 && cmd.color == ui.color_with_alpha(ui.COLOR_CHROME_ACCENT, 1.0) {
			caret_rect = cmd.rect
			found_caret = true
		}
		if cmd.kind == .Text_Run && cmd.text == "Switch to tab…" {
			ph_rect = cmd.rect
			found_ph = true
		}
	}
	testing.expect(t, found_caret && found_ph, "both caret and intact placeholder must be emitted")
	testing.expect(t, !ui.box_overlaps(ui.box_from_rect(caret_rect), ui.box_from_rect(ph_rect)), "caret and placeholder rects must not overlap")
	testing.expect(t, caret_rect[0] + caret_rect[2] < ph_rect[0], "caret must precede placeholder with positive optical gap")

	// 2. Search Bar empty query: same invariant + scene verification.
	ui.ui_scene_reset(&scene, 1280, 800)
	sprops := comp.Search_Bar_Props{
		active      = true,
		screen_w    = 1280,
		top_y       = 38,
		scale       = 1.0,
		placeholder = "Find in scrollback…",
		measure     = _test_measure(),
	}
	sres := comp.search_bar_resolve(&scene, sprops)
	rep = ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "search bar scene must verify")

	layout := comp.text_input_layout(comp.Text_Input_Props{
		box         = sres.input_box,
		placeholder = sprops.placeholder,
		font_h      = ui.FONT_CHROME_BODY,
		scale       = 1.0,
		measure     = _test_measure(),
	})
	testing.expect(t, layout.has_caret && layout.has_text, "search bar layout must have caret and placeholder")
	testing.expect(t, !ui.box_overlaps(ui.box_from_rect(layout.caret_rect), ui.box_from_rect(layout.text_rect)), "search bar caret and placeholder must not overlap")
	testing.expect(t, layout.caret_rect[0] + layout.caret_rect[2] < layout.text_rect[0], "search bar caret must precede placeholder")
}

@(test)
test_pill_banner_and_scroll_divider :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)

	pane_box := ui.box_from_rect({20, 50, 600, 400})
	banner_box, banner_ok := comp.notice_banner_resolve_emit(&scene, &draw_list, comp.Notice_Banner_Props{
		pane_box     = pane_box,
		text         = "codex drives this session · ⇧⌘. take over",
		dot_color    = ui.COLOR_CHROME_ACCENT,
		highlight_bg = true,
		scale        = 1.0,
		alpha        = 1.0,
		measure      = _test_measure(),
	})
	testing.expect(t, banner_ok, "notice banner should be visible")
	testing.expect(t, ui.box_contains(pane_box, banner_box), "notice banner must stay inside pane_box")

	fprops := comp.Floating_Surface_Chrome_Props{
		pane_box = ui.box_from_rect({200, 150, 400, 300}),
		kind     = .Modal,
		title    = "Inspector",
		id       = 7,
		scale    = 1.0,
		alpha    = 1.0,
		screen_w = 1280,
		screen_h = 800,
	}
	cbox, hbox, fok := comp.floating_surface_chrome_resolve(&scene, fprops)
	testing.expect(t, fok, "floating surface chrome should resolve")
	comp.floating_surface_chrome_emit(&draw_list, fprops, cbox, hbox)

	sb_props := comp.Scrollbar_Props{
		pane_id       = 1,
		pane_index    = 0,
		pane_rect     = {20, 50, 600, 400},
		rows_visible  = 24,
		history       = 200,
		scroll_offset = 50,
		scale         = 1.0,
		hovered       = true,
	}
	sb := comp.scrollbar_resolve(&scene, sb_props)
	testing.expect(t, sb.valid, "scrollbar should be valid")
	comp.scrollbar_emit(&draw_list, sb, sb_props)

	rep := ui.ui_verify_scene(&scene)
	testing.expect(t, rep.ok, "pill_banner + scrollbar scene must verify")

	// Divider tree + spring animation
	root := splits.split_node_create_leaf(1)
	defer splits.split_tree_destroy(root)
	_, _ = splits.split_node_split(root, .Horizontal, 0.5, 2)
	splits.split_layout_uniform_gaps(root, {0, 0, 1280, 800}, 8.0)

	anim: comp.Divider_Anim_State
	comp.divider_anim_reset(&anim)
	comp.divider_anim_on_mouse_move(&anim, root, {640, 400}, root, 1.0)
	_ = comp.divider_anim_update(&anim, 0.016)
	comp.divider_emit_tree(&draw_list, root, root, nil, &anim, 1.0)
	testing.expect(t, len(draw_list.commands) > 0, "divider_emit_tree should emit jelly capsule")
}
