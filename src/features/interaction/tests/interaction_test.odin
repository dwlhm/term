package feature_interaction_tests

import "core:testing"
import "base:runtime"
import feature ".."
import tabs "../../tabs"
import multiplexer "../../multiplexer"
import session "../../session"
import chrome_splits "../../../../packages/splits"
import terminal "../../../../packages/vt"
import terminal_grid "../../../../packages/vt/grid"
import cell "../../../../packages/vt/cell"


// test_provider gives panes Terminal-only sessions: no program behind them.
test_provider :: proc() -> session.Session_Provider {
	return {spawn = proc(user: rawptr, config: session.Session_Config) -> ^session.Terminal_Session {
		return session.session_create(session.session_config_size(config), 0, {})
	}}
}

@test
test_interaction_lifecycle :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	mux: multiplexer.Multiplexer
	inter: feature.Interaction_State

	tabs.tabs_manager_init(&tm)
	multiplexer.multiplexer_init(&mux, test_provider())
	feature.interaction_init(&inter)

	defer {
		tabs.tabs_manager_destroy(&tm)
		multiplexer.multiplexer_destroy(&mux, true)
	}

	cfg := session.Session_Config{
		shell = "/bin/sh",
		rows  = 24,
		cols  = 80,
	}

	// 1. Create a terminal pane and tab
	pane_id := multiplexer.multiplexer_create_terminal_pane(&mux, cfg)
	testing.expect(t, pane_id != 0, "Create terminal pane failed")
	tabs.tabs_manager_create_tab(&tm, "Shell", pane_id)

	content_rect: [4]f32 = {0.0, 36.0, 800.0, 564.0}
	tabs.tabs_manager_update_layout(&tm, content_rect)
	multiplexer.multiplexer_sync_split_rects(&mux, tm.entries[0].split_tree)

	// 2. Mouse click inside pane
	click_pos: [2]f32 = {100.0, 100.0}
	action := feature.interaction_on_mouse_down(&inter, &tm, &mux, click_pos, 1, {})
	testing.expect_value(t, action.kind, feature.Action_Kind.Pane_Focused)
	testing.expect_value(t, action.pane_id, pane_id)
	testing.expect_value(t, inter.mode, feature.Interaction_Mode.Selecting_Text)

	// 3. Mouse drag text selection
	drag_pos: [2]f32 = {150.0, 120.0}
	feature.interaction_on_mouse_move(&inter, &mux, drag_pos, {})
	testing.expect(t, inter.selection.active, "Selection should be active")

	feature.interaction_on_mouse_up(&inter, &mux, 1)
	testing.expect_value(t, inter.mode, feature.Interaction_Mode.Idle)

	// 4. Keyboard shortcut: Cmd+T -> Tab_New_Requested
	key_act := feature.interaction_on_key_press(&inter, &tm, &mux, 't', {.Cmd})
	testing.expect_value(t, key_act.kind, feature.Action_Kind.Tab_New_Requested)
}

@test
test_selection_and_clipboard_bridge :: proc(t: ^testing.T) {
	// 1. Selection normalize & containment
	sel := feature.Mouse_Selection{
		active     = true,
		mode       = .Stream,
		pane_id    = 1,
		start_cell = {row = 2, col = 5},
		end_cell   = {row = 1, col = 2}, // Reversed coords to test sorting
	}

	norm, ok := feature.selection_normalize(sel)
	testing.expect(t, ok, "selection_normalize failed")
	testing.expect_value(t, norm.start_row, 1)
	testing.expect_value(t, norm.start_col, 2)
	testing.expect_value(t, norm.end_row, 2)
	testing.expect_value(t, norm.end_col, 5)

	testing.expect(t, feature.selection_contains_cell(sel, 1, 2), "Cell (1, 2) should be in selection")
	testing.expect(t, feature.selection_contains_cell(sel, 1, 10), "Cell (1, 10) should be in selection")
	testing.expect(t, feature.selection_contains_cell(sel, 2, 4), "Cell (2, 4) should be in selection")
	testing.expect(t, !feature.selection_contains_cell(sel, 0, 0), "Cell (0, 0) should not be in selection")
	testing.expect(t, !feature.selection_contains_cell(sel, 2, 6), "Cell (2, 6) should not be in selection")

	// 2. Clipboard Bridge & Paste
	mock_clip_content: string = "hello world"
	cb: feature.Clipboard_Bridge
	feature.clipboard_init(&cb,
		proc(text: string, user_data: rawptr) -> bool {
			s := (^string)(user_data)
			s^ = text
			return true
		},
		proc(allocator: runtime.Allocator, user_data: rawptr) -> (string, bool) {
			s := (^string)(user_data)
			return s^, true
		},
		proc(user_data: rawptr) -> bool {
			s := (^string)(user_data)
			return len(s^) > 0
		},
		&mock_clip_content,
	)

	text, get_ok := feature.clipboard_get_text(&cb)
	testing.expect(t, get_ok, "clipboard_get_text failed")
	testing.expect_value(t, text, "hello world")

	set_ok := feature.clipboard_set_text(&cb, "updated text")
	testing.expect(t, set_ok, "clipboard_set_text failed")
	testing.expect_value(t, mock_clip_content, "updated text")
}

@test
test_word_find_bounds :: proc(t: ^testing.T) {
	cells: [30]cell.Semantic_Cell
	sample := "foo bar_baz (qux)   end"
	for ch, i in sample {
		cells[i] = cell.Semantic_Cell{char = ch}
	}
	row := terminal_grid.Row{
		cells = cells[:len(sample)],
	}

	// 1. Click on 'o' in "foo"
	s0, e0 := feature.word_find_bounds(&row, 1)
	testing.expect_value(t, s0, 0)
	testing.expect_value(t, e0, 2)

	// 2. Click on 'b' in "bar_baz"
	s1, e1 := feature.word_find_bounds(&row, 5)
	testing.expect_value(t, s1, 4)
	testing.expect_value(t, e1, 10)

	// 3. Click on '('
	s2, e2 := feature.word_find_bounds(&row, 12)
	testing.expect_value(t, s2, 12)
	testing.expect_value(t, e2, 12)

	// 4. Click in whitespace between "qux)" and "end"
	s3, e3 := feature.word_find_bounds(&row, 18)
	testing.expect_value(t, s3, 17)
	testing.expect_value(t, e3, 19)
}

@test
test_double_triple_click_and_select_all :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	mux: multiplexer.Multiplexer
	inter: feature.Interaction_State

	tabs.tabs_manager_init(&tm)
	multiplexer.multiplexer_init(&mux, test_provider())
	feature.interaction_init(&inter)

	defer {
		tabs.tabs_manager_destroy(&tm)
		multiplexer.multiplexer_destroy(&mux, true)
	}

	cfg := session.Session_Config{
		shell = "/bin/sh",
		rows  = 24,
		cols  = 80,
	}

	pane_id := multiplexer.multiplexer_create_terminal_pane(&mux, cfg)
	testing.expect(t, pane_id != 0, "Create terminal pane failed")
	tabs.tabs_manager_create_tab(&tm, "Shell", pane_id)

	content_rect: [4]f32 = {0.0, 36.0, 800.0, 564.0}
	tabs.tabs_manager_update_layout(&tm, content_rect)
	multiplexer.multiplexer_sync_split_rects(&mux, tm.entries[0].split_tree)

	// Write known text to session grid
	p := multiplexer.multiplexer_get_pane(&mux, pane_id)
	terminal.terminal_feed_string(&p.session.term, "hello_world 12345\r\n")

	// Double-click test: clicks = 2 -> .Word mode
	click_pos: [2]f32 = {20.0, 45.0} // Inside pane, col ~2, row 0
	cell_check := terminal.terminal_get_cell(&p.session.term, 0, 2)
	testing.expect_value(t, cell_check.char, 'l') // 'h', 'e', 'l', 'l', 'o'

	cr, cc := feature.pixel_to_cell(click_pos, p.rect, inter.cell_width, inter.cell_height, 0.0, 0.0)
	testing.expect_value(t, cr, 0)
	testing.expect_value(t, cc, 2)

	phy_0 := terminal_grid.grid_physical_row(&p.session.term.grid, cr)
	wb_s, wb_e := feature.word_find_bounds(&p.session.term.grid.rows[phy_0], cc)
	testing.expect_value(t, wb_s, 0)
	testing.expect_value(t, wb_e, 10)

	act2 := feature.interaction_on_mouse_down(&inter, &tm, &mux, click_pos, 1, {}, clicks = 2)
	testing.expect_value(t, act2.kind, feature.Action_Kind.Pane_Focused)
	testing.expect(t, inter.selection.active, "Selection must be active on double click")
	testing.expect_value(t, inter.selection.mode, feature.Selection_Mode.Word)
	testing.expect_value(t, inter.selection.start_cell.col, 0)
	testing.expect_value(t, inter.selection.end_cell.col, 10) // "hello_world" is cols 0..10

	// Triple-click test: clicks = 3 -> .Line mode
	act3 := feature.interaction_on_mouse_down(&inter, &tm, &mux, click_pos, 1, {}, clicks = 3)
	testing.expect_value(t, act3.kind, feature.Action_Kind.Pane_Focused)
	testing.expect(t, inter.selection.active, "Selection must be active on triple click")
	testing.expect_value(t, inter.selection.mode, feature.Selection_Mode.Line)
	testing.expect_value(t, inter.selection.start_cell.col, 0)
	testing.expect_value(t, inter.selection.end_cell.col, 79) // entire line cols 0..79

	// Cmd+A test -> Text_Selected_All
	act_a := feature.interaction_on_key_press(&inter, &tm, &mux, 'a', {.Cmd})
	testing.expect_value(t, act_a.kind, feature.Action_Kind.Text_Selected_All)
	testing.expect(t, inter.selection.active, "Selection must be active on Cmd+A")
	testing.expect_value(t, inter.selection.start_cell.row, 0)
	testing.expect_value(t, inter.selection.end_cell.row, 23)
}

@test
test_clipboard_osc_52_guard :: proc(t: ^testing.T) {
	guard := feature.Clipboard_Guard{
		allow_remote_write = true,
		max_payload_bytes  = 100,
	}

	// Normal payload under limit
	testing.expect(t, feature.clipboard_guard_check(&guard, "hello world"), "Payload under limit must pass guard")

	// Oversized payload
	oversized := "0123456789012345678901234567890123456789012345678901234567890123456789012345678901234567890123456789 extra"
	testing.expect(t, !feature.clipboard_guard_check(&guard, oversized), "Oversized payload must be blocked by guard")

	// Disabled remote write
	guard.allow_remote_write = false
	testing.expect(t, !feature.clipboard_guard_check(&guard, "short text"), "Disabled remote write must block payload")
}

@test
test_selection_canceled_on_user_input :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	mux: multiplexer.Multiplexer
	inter: feature.Interaction_State

	tabs.tabs_manager_init(&tm)
	multiplexer.multiplexer_init(&mux, test_provider())
	feature.interaction_init(&inter)

	defer {
		tabs.tabs_manager_destroy(&tm)
		multiplexer.multiplexer_destroy(&mux, true)
	}

	cfg := session.Session_Config{
		shell = "/bin/sh",
		rows  = 24,
		cols  = 80,
	}

	pane_id := multiplexer.multiplexer_create_terminal_pane(&mux, cfg)
	testing.expect(t, pane_id != 0, "Create terminal pane failed")
	tabs.tabs_manager_create_tab(&tm, "Shell", pane_id)

	content_rect: [4]f32 = {0.0, 36.0, 800.0, 564.0}
	tabs.tabs_manager_update_layout(&tm, content_rect)
	multiplexer.multiplexer_sync_split_rects(&mux, tm.entries[0].split_tree)

	// User selects text via Cmd+A
	_ = feature.interaction_on_key_press(&inter, &tm, &mux, 'a', {.Cmd})
	testing.expect(t, inter.selection.active, "Selection must be active before user input")

	// User types a command character 'l'
	_ = feature.interaction_on_key_press(&inter, &tm, &mux, 'l', {})
	testing.expect(t, !inter.selection.active, "Selection must be canceled/cleared on user input command")
}

@test
test_interaction_tab_and_divider_scene_hits :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	mux: multiplexer.Multiplexer
	inter: feature.Interaction_State

	tabs.tabs_manager_init(&tm)
	multiplexer.multiplexer_init(&mux, test_provider())
	feature.interaction_init(&inter)
	defer {
		tabs.tabs_manager_destroy(&tm)
		multiplexer.multiplexer_destroy(&mux, true)
	}

	cfg := session.Session_Config{shell = "/bin/sh", rows = 24, cols = 80}
	p1 := multiplexer.multiplexer_create_terminal_pane(&mux, cfg)
	p2 := multiplexer.multiplexer_create_terminal_pane(&mux, cfg)
	p3 := multiplexer.multiplexer_create_terminal_pane(&mux, cfg)
	tabs.tabs_manager_create_tab(&tm, "Tab 1", p1)
	chrome_splits.split_node_split(tm.entries[0].split_tree, .Horizontal, 0.5, p2)
	tabs.tabs_manager_create_tab(&tm, "Tab 2", p3)

	content_rect: [4]f32 = {0.0, 36.0, 800.0, 564.0}
	tabs.tabs_manager_update_layout(&tm, content_rect)
	multiplexer.multiplexer_sync_split_rects(&mux, tm.entries[0].split_tree)

	// Hit split divider via Ui_Scene
	div_act := feature.interaction_on_mouse_down(&inter, &tm, &mux, {400.0, 200.0}, 1, {})
	testing.expect_value(t, div_act.kind, feature.Action_Kind.None)
	testing.expect_value(t, inter.mode, feature.Interaction_Mode.Dragging_Divider)
	feature.interaction_on_mouse_up(&inter, &mux, 1)

	// The top bar holds no tabs any more (chrome-on-demand 9a): a click there selects or closes nothing.
	bar_act := feature.interaction_on_mouse_down(&inter, &tm, &mux, {120.0, 18.0}, 1, {})
	testing.expect_value(t, bar_act.kind, feature.Action_Kind.None)
	testing.expect_value(t, tm.active_idx, 0)
	testing.expect_value(t, tabs.tabs_manager_tab_count(&tm), 2)
}

@test
test_double_click_selects_full_path :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	mux: multiplexer.Multiplexer
	inter: feature.Interaction_State

	tabs.tabs_manager_init(&tm)
	multiplexer.multiplexer_init(&mux, test_provider())
	feature.interaction_init(&inter)
	defer {
		tabs.tabs_manager_destroy(&tm)
		multiplexer.multiplexer_destroy(&mux, true)
	}

	pane_id := multiplexer.multiplexer_create_terminal_pane(&mux, {shell = "/bin/sh", rows = 24, cols = 80})
	tabs.tabs_manager_create_tab(&tm, "Shell", pane_id)
	tabs.tabs_manager_update_layout(&tm, {0, 36, 800, 564})
	multiplexer.multiplexer_sync_split_rects(&mux, tm.entries[0].split_tree)

	p := multiplexer.multiplexer_get_pane(&mux, pane_id)
	terminal.terminal_feed_string(&p.session.term, "open /tmp/x.log done\r\n")
	phy_0 := terminal_grid.grid_physical_row(&p.session.term.grid, 0)

	// M5: Double-clicking anywhere inside /tmp/x.log (including '/') selects the entire path.
	for col in ([?]int{5, 6, 9, 11}) {
		s, e := feature.word_find_bounds(&p.session.term.grid.rows[phy_0], col)
		testing.expect_value(t, s, 5)
		testing.expect_value(t, e, 14)
	}
}

@test
test_search_multi_match_forward_backward_wrap_and_count :: proc(t: ^testing.T) {
	tm: tabs.Tabs_Manager
	mux: multiplexer.Multiplexer
	tabs.tabs_manager_init(&tm)
	multiplexer.multiplexer_init(&mux, test_provider())
	defer {
		tabs.tabs_manager_destroy(&tm)
		multiplexer.multiplexer_destroy(&mux, true)
	}

	pane_id := multiplexer.multiplexer_create_terminal_pane(&mux, {shell = "/bin/sh", rows = 10, cols = 40})
	p := multiplexer.multiplexer_get_pane(&mux, pane_id)
	term := &p.session.term
	terminal.terminal_feed_string(term, "baris needle 1\r\nbaris needle 2\r\nbaris needle 3\r\nbaris needle 4\r\nbaris needle 5")

	// B3: Initial backward search from bottom finds newest match (row 4 = needle 5).
	m := feature.search_find(term, "needle", 9, 39, false)
	testing.expect(t, m.found, "initial backward search must find newest match")
	testing.expect_value(t, m.row, 4)
	testing.expect_value(t, m.col_start, 6)

	idx, total := feature.search_count_matches(term, "needle", m)
	testing.expect_value(t, total, 5)
	testing.expect_value(t, idx, 5)

	// Backward steps through 4 -> 3 -> 2 -> 1 -> 0 -> wraps to 4 without false "No results".
	want_back := [5]int{3, 2, 1, 0, 4}
	cur := m
	for want_row in want_back {
		next := feature.search_find(term, "needle", cur.row, cur.col_start - 1, false)
		testing.expect(t, next.found, "backward step must always find match")
		testing.expect_value(t, next.row, want_row)
		cur = next
	}

	// Forward wraps cleanly across rows (4 -> 0 -> 1 -> 2 -> 3 -> 4), never stuck on same row.
	want_fwd := [5]int{0, 1, 2, 3, 4}
	for want_row in want_fwd {
		next := feature.search_find(term, "needle", cur.row, cur.col_start + 1, true)
		testing.expect(t, next.found, "forward step must always find match")
		testing.expect_value(t, next.row, want_row)
		cur = next
	}
}




