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
_pill_props :: proc(group: string = "web", title: string = "api", fullscreen := false, screen_w: f32 = 1280) -> comp.Identity_Pill_Props {
	return comp.Identity_Pill_Props{
		screen_w          = screen_w,
		bar_h             = 40,
		alpha             = 1.0,
		scale             = 1.0,
		interactive       = true,
		is_fullscreen     = fullscreen,
		traffic_clearance = 78,
		window_margin     = 8,
		title             = title,
		group_name        = group,
		group_color       = {0.96, 0.76, 0.91, 1},
		measure           = _test_measure(),
	}
}

@(test)
test_identity_pill_windowed_with_group :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	props := _pill_props()
	res := comp.identity_pill_resolve(&scene, props)
	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "pill verify failed: %s", string(rep.first_error[:rep.first_error_len]))

	pr := ui.box_rect(res.pill_box)
	br := ui.box_rect(res.badge_box)
	tr := ui.box_rect(res.title_box)
	testing.expect_value(t, pr[0], f32(8))
	dr := ui.box_rect(res.divider_box)
	testing.expect_value(t, dr[0], f32(78 + comp.IDENTITY_PILL_GAP))
	testing.expect_value(t, br[0], dr[0] + dr[2] + comp.IDENTITY_PILL_GAP)
	testing.expect(t, br[0] + br[2] <= tr[0], "badge must end before the title starts")
	testing.expect(t, tr[0] + tr[2] <= pr[0] + pr[2], "title must stay inside the pill")
	testing.expect_value(t, comp.identity_badge_text(&res), "WEB")

	hit, ok := ui.ui_scene_hit_test(&scene, br[0] + 2, br[1] + 2)
	testing.expect(t, ok && hit.kind == .Identity_Group, "badge click must hit Identity_Group")
	hit, ok = ui.ui_scene_hit_test(&scene, tr[0] + 2, tr[1] + 2)
	testing.expect(t, ok && hit.kind == .Identity_Title, "title click must hit Identity_Title")
	hit, ok = ui.ui_scene_hit_test(&scene, 1000, 20)
	testing.expect(t, ok && hit.kind == .Top_Bar_Background, "empty bar must hit Top_Bar_Background")

	draw_list: dl.Ui_Draw_List
	dl.ui_draw_list_init(&draw_list)
	defer dl.ui_draw_list_destroy(&draw_list)
	comp.identity_pill_emit(&draw_list, &res, props)
	testing.expect(t, len(draw_list.commands) > 0, "identity_pill_emit should emit commands")
}

@(test)
test_identity_pill_fullscreen_and_no_group :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	res := comp.identity_pill_resolve(&scene, _pill_props(group = "", fullscreen = true))
	testing.expect(t, ui.ui_verify_scene(&scene).ok, "fullscreen pill must verify")
	testing.expect(t, !res.has_badge, "a tab without a group has no badge")
	testing.expect(t, ui.box_rect(res.divider_box)[2] == 0, "no traffic lights, no divider")
	tr := ui.box_rect(res.title_box)
	testing.expect(t, tr[0] < 78, "fullscreen pill must not reserve traffic-light room")

	// No badge: a click anywhere on the pill is the title.
	pr := ui.box_rect(res.pill_box)
	hit, ok := ui.ui_scene_hit_test(&scene, pr[0] + 2, pr[1] + 2)
	testing.expect(t, ok && hit.kind == .Identity_Title, "pill without badge must hit Identity_Title")
}

@(test)
test_identity_pill_sliding_in_keeps_hits_on_screen :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	p := _pill_props(fullscreen = true)
	p.offset_y = -12 // bar partly above the window, already clickable
	res := comp.identity_pill_resolve(&scene, p)
	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "sliding pill verify failed: %s", string(rep.first_error[:rep.first_error_len]))
	for i in 0..<scene.hit_count do testing.expect(t, scene.hits[i].box.rect[1] >= 0, "no hit box above the window")
	testing.expect(t, ui.box_rect(res.pill_box)[1] < 0, "the drawn pill still slides from above")

	// Fully above the window: nothing left to click on the pill.
	ui.ui_scene_reset(&scene, 1280, 800)
	p.offset_y = -60
	_ = comp.identity_pill_resolve(&scene, p)
	for i in 0..<scene.hit_count do testing.expect(t, scene.hits[i].kind == .Top_Bar_Background, "an off-screen pill takes no clicks")
}

@(test)
test_identity_pill_long_title_and_narrow_window :: proc(t: ^testing.T) {
	long := "a very long tab title that keeps going far past any sensible width for the pill"
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 300, 800)
	res := comp.identity_pill_resolve(&scene, _pill_props(title = long, screen_w = 300))
	rep := ui.ui_verify_scene(&scene)
	testing.expectf(t, rep.ok, "narrow pill verify failed: %s", string(rep.first_error[:rep.first_error_len]))
	pr := ui.box_rect(res.pill_box)
	testing.expect(t, pr[0] + pr[2] <= 300 - 8, "pill must stay inside the window margin")

	// Wide window: the title is capped, so the pill does not run across the bar.
	ui.ui_scene_reset(&scene, 4000, 800)
	wide := comp.identity_pill_resolve(&scene, _pill_props(title = long, screen_w = 4000))
	testing.expect(t, ui.box_rect(wide.title_box)[2] <= comp.IDENTITY_TITLE_MAX, "title width must be capped")
}

@(test)
test_identity_pill_rejects_empty_input :: proc(t: ^testing.T) {
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	p := _pill_props()
	p.alpha = 0
	testing.expect(t, !comp.identity_pill_resolve(&scene, p).visible, "alpha 0 hides the pill")
	p = _pill_props(screen_w = 0)
	testing.expect(t, !comp.identity_pill_resolve(&scene, p).visible, "zero width hides the pill")
	testing.expect_value(t, scene.hit_count, 0)

	// Empty title falls back to "Shell" instead of a zero-width title box.
	res := comp.identity_pill_resolve(&scene, _pill_props(title = ""))
	testing.expect(t, ui.box_rect(res.title_box)[2] > 0, "empty title must fall back to Shell")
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
	// 1. Confirm dialog (Takeover)
	scene: ui.Ui_Scene
	ui.ui_scene_reset(&scene, 1280, 800)
	pill_res := comp.identity_pill_resolve(&scene, _pill_props(title = "main"))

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

	// (c) Modal_Backdrop blocks the underlying identity pill
	tr := ui.box_rect(pill_res.title_box)
	hit, ok := ui.ui_scene_hit_test(&scene, tr[0] + 2, tr[1] + 2)
	testing.expect(t, ok && hit.kind == .Modal_Backdrop && hit.is_backdrop, "Modal_Backdrop must block underlying pill hit")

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

	pill_res := comp.identity_pill_resolve(&scene, _pill_props(title = "main"))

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

	// (c) Modal_Backdrop blocks the underlying identity pill
	tr := ui.box_rect(pill_res.title_box)
	hit, ok := ui.ui_scene_hit_test(&scene, tr[0] + 2, tr[1] + 2)
	testing.expect(t, ok && hit.kind == .Modal_Backdrop, "command palette backdrop must block pill hits")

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
