package term

// Term Action Dispatcher & Pane/Tab Operations
// Part of Tier 3 Application Shell (src/app/term/*).

import "core:c/libc"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

import keymap "../../../packages/keymap"
import plat_win "../../platform/window"
import chrome_splits "../../../packages/splits"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import ss "../../../packages/state_sync"
import sess_feat "../../features/session"
import terminal_grid "../../../packages/vt/grid"
import damage "../../../packages/vt/damage"
import core_terminal "../../../packages/vt"
import telemetry "../../features/telemetry"
import core_theme "../../core/theme"
import hl "../../../packages/headless"

_app_osc_52_sink :: proc(user_data: rawptr, text: string) -> bool {
	cb := (^Clipboard_Bridge)(user_data)
	return clipboard_set_text_guarded(cb, text)
}

// app_bind_session_extensions attaches decoupled clipboard sink to terminal sessions.
app_bind_session_extensions :: proc(app: ^Term_App, p_id: u32) {
	p := mux_feat.multiplexer_get_pane(&app.mux, p_id)
	if p != nil && p.session != nil {
		hl.model_set_clipboard_sink(p.session, _app_osc_52_sink, rawptr(&app.clipboard))
	}
}

// app_spawn_terminal_pane discovers user shell, inherits cwd from focused pane,
// initializes a terminal pane within the multiplexer, and binds session extensions.
app_spawn_terminal_pane :: proc(app: ^Term_App, rows: int = 24, cols: int = 80) -> (u32, bool) {
	shell := os.get_env("SHELL", context.temp_allocator)
	if len(shell) == 0 do shell = "/bin/sh"

	// cwd may point into scratch_cwd, so the buffer lives as long as the proc.
	scratch_cwd: [1024]u8
	cwd := ""
	if focused := mux_feat.multiplexer_get_focused_pane(&app.mux); focused != nil && focused.session != nil {
		cwd = hl.session_current_cwd(focused.session, scratch_cwd[:])
	}
	if len(cwd) == 0 && app != nil {
		cwd = app.default_cwd
	}
	if len(cwd) == 0 || cwd == "/" {
		cwd = os.get_env("HOME", context.temp_allocator)
	}
	cwd = config_expand_path(cwd)

	cw := app.layout.metrics.cell_w if app != nil && app.layout.metrics.cell_w > 0 else 19.0
	ch := app.layout.metrics.cell_h if app != nil && app.layout.metrics.cell_h > 0 else 43.0
	xp := int(f32(cols) * cw)
	yp := int(f32(rows) * ch)
	new_p := mux_feat.multiplexer_create_terminal_pane(&app.mux, {
		shell  = shell,
		cwd    = cwd,
		rows   = rows,
		cols   = cols,
		xpixel = xp,
		ypixel = yp,
	})
	if new_p == 0 do return 0, false

	app_bind_session_extensions(app, new_p)
	return new_p, true
}

// app_split_pane_auto splits pane_id in the active tab along its longer axis
// (left/right when wider than tall, top/bottom otherwise), inheriting its cwd.
app_split_pane_auto :: proc(app: ^Term_App, pane_id: u32) -> bool {
	if app == nil || pane_id == 0 do return false
	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if active_tab == nil || active_tab.split_tree == nil do return false
	target_leaf := chrome_splits.split_tree_find_leaf(active_tab.split_tree, pane_id)
	if target_leaf == nil do return false
	target := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	if target == nil || target.is_floating do return false

	kind: chrome_splits.Split_Kind = .Horizontal if target.rect[2] >= target.rect[3] else .Vertical
	mux_feat.multiplexer_focus_pane(&app.mux, pane_id)
	new_p, ok := app_spawn_terminal_pane(app, 24, 80)
	if !ok do return false
	if app.mux.zoomed_pane_id == pane_id do app.mux.zoomed_pane_id = 0
	chrome_splits.split_node_split(target_leaf, kind, 0.5, new_p, app.tabs_mgr.allocator)
	mux_feat.multiplexer_focus_pane(&app.mux, new_p)
	active_tab.active_pane_id = new_p
	app.last_title_sync = {}
	app_sync_layout_and_winsize(app, true)
	app_mark_chrome_dirty(app)
	return true
}

// app_select_tab activates the requested tab, synchronizes multiplexer focus to the
// tab's active pane, updates geometry & PTY winsize, marks damage on newly visible panes,
// and ensures chrome renderer redraws.
// app_note_config_error surfaces a config_load failure as a non-blocking
// in-window toast (9t) on target_tab_id (or the active tab when 0). Logs to
// stderr unless already_logged is true. Falls back to the native warning dialog
// only when no tab exists to host the toast.
app_note_config_error :: proc(
	app: ^Term_App,
	err: Config_Load_Error,
	message: string,
	target_tab_id: u32 = 0,
	already_logged := false,
) -> bool {
	if err == .None do return false
	msg := message if len(message) > 0 else "failed to load configuration"
	tab_id := target_tab_id
	if tab_id == 0 && app != nil {
		if _, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); tab != nil {
			tab_id = tab.id
		}
	}
	if app != nil && tab_id != 0 {
		if !already_logged {
			fmt.eprintfln("term: config error: %s", msg)
		}
		tab_notice_set(&app.gui.notice, tab_id, config_error_toast_title(msg), "", time.since(app.start_time))
		app_mark_chrome_dirty(app)
		return true
	}
	win := app.window.handle if app != nil else nil
	config_report_load_error(err, msg, win, log_stderr = !already_logged)
	return false
}

// app_reload_config reads config.json5 again and applies it; on a bad file
// the error is logged and surfaced as a non-blocking toast (9t), and the last
// valid config stays active.
app_reload_config :: proc(app: ^Term_App) -> bool {
	new_cfg := new(App_Config, context.temp_allocator)
	cfg_err, cfg_msg := config_load(new_cfg)
	if cfg_err != .None {
		_ = app_note_config_error(app, cfg_err, cfg_msg)
		return false
	}
	app.config = new_cfg^
	app_apply_config(app)
	if program_icon_sync_user_config(&app.gui.icons, &app.config.program_icons_cfg, force = true) {
		app_mark_chrome_dirty(app)
	}
	if _, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); tab != nil {
		tab_notice_set(&app.gui.notice, tab.id, "config.json5 reloaded", "", time.since(app.start_time))
		app_mark_chrome_dirty(app)
	}
	return true
}

app_select_tab :: proc(app: ^Term_App, idx: int) {
	if app == nil || idx < 0 || idx >= len(app.tabs_mgr.entries) do return

	old_p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	if !tabs_feat.tabs_manager_select_tab(&app.tabs_mgr, idx) do return

	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	app_mark_tab_seen(active_tab, &app.mux)
	if active_tab != nil && active_tab.active_pane_id != 0 {
		if old_p != nil && old_p.session != nil && old_p.id != active_tab.active_pane_id {
			mouse_protocol_report_focus(old_p.session, false, old_p.surface_id)
		}
		mux_feat.multiplexer_focus_pane(&app.mux, active_tab.active_pane_id)
		if new_p := mux_feat.multiplexer_get_pane(&app.mux, active_tab.active_pane_id); new_p != nil && new_p.session != nil {
			mouse_protocol_report_focus(new_p.session, true, new_p.surface_id)
		}
	}

	app.last_title_sync = {}
	app_sync_layout_and_winsize(app, true)

	// Mark all visible panes in this tab as damaged so their content renders immediately
	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil && pane.rect[2] > 0 {
			if _, d, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id); d != nil {
				damage.damage_mark_all(d)
			}
		}
	}

	app_mark_chrome_dirty(app)
	app.layout.top_bar_reveal_timer = 2.0
}

// app_close_tab releases every pane referenced by the tab's split tree, and its popup
// sessions, before removing the tab, so no session/PTY is left orphaned in the multiplexer.
app_close_tab :: proc(app: ^Term_App, tab_idx: int) {
	if app == nil || tab_idx < 0 || tab_idx >= len(app.tabs_mgr.entries) do return
	app_drop_tab_popups(app, app.tabs_mgr.entries[tab_idx].id, true)

	pane_ids: [dynamic]u32
	defer delete(pane_ids)
	chrome_splits.split_tree_collect_pane_ids(app.tabs_mgr.entries[tab_idx].split_tree, &pane_ids)

	for pid in pane_ids {
		if cp := mux_feat.multiplexer_get_pane(&app.mux, pid); cp != nil && cp.session != nil && cp.surface_id == 0 {
			core_terminal.terminal_surfaces_reset(&cp.session.term)
		}
	}
	surface_prune_stale_panes(app, &app.tabs_mgr.entries[tab_idx])

	clear(&pane_ids)
	chrome_splits.split_tree_collect_pane_ids(app.tabs_mgr.entries[tab_idx].split_tree, &pane_ids)
	for pid in pane_ids {
		terminal_view_release_pane(&app.term_view, pid)
		mux_feat.multiplexer_close_pane(&app.mux, pid, true)
	}

	tabs_feat.tabs_manager_close_tab(&app.tabs_mgr, tab_idx)
	if len(app.tabs_mgr.entries) == 0 {
		app_request_quit_flow(app) // nothing is shown any more: nothing to ask about
		return
	}

	// Select and focus the newly active tab
	act_idx, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if act_idx >= 0 && active_tab != nil {
		app_mark_tab_seen(active_tab, &app.mux)
		if active_tab.active_pane_id != 0 {
			mux_feat.multiplexer_focus_pane(&app.mux, active_tab.active_pane_id)
		}
		app.last_title_sync = {}
		app_sync_layout_and_winsize(app, true)
		for &pane in app.mux.panes {
			if pane.kind == .Terminal && pane.session != nil && pane.rect[2] > 0 {
				if _, d, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id); d != nil {
					damage.damage_mark_all(d)
				}
			}
		}
	}

	app_mark_chrome_dirty(app)
	app.layout.top_bar_reveal_timer = 2.0
}

// app_close_pane releases an individual pane, collapses the split tree,
// and closes the tab if no panes remain.
app_close_pane :: proc(app: ^Term_App, pane_id: u32) {
	if app == nil || pane_id == 0 do return
	if mux_feat.pane_is_popup_session(mux_feat.multiplexer_get_pane(&app.mux, pane_id)) {
		app_close_popup_session(app, pane_id, true)
		return
	}

	if cp := mux_feat.multiplexer_get_pane(&app.mux, pane_id); cp != nil && cp.session != nil && cp.surface_id == 0 {
		core_terminal.terminal_surfaces_reset(&cp.session.term)
	}

	terminal_view_release_pane(&app.term_view, pane_id)

	found_tab_idx := -1
	for i in 0..<len(app.tabs_mgr.entries) {
		tab := &app.tabs_mgr.entries[i]
		if chrome_splits.split_tree_find_leaf(tab.split_tree, pane_id) != nil {
			found_tab_idx = i
			break
		}
	}

	if found_tab_idx >= 0 {
		tab := &app.tabs_mgr.entries[found_tab_idx]
		surface_prune_stale_panes(app, tab)
		_ = chrome_splits.split_tree_remove_pane(&tab.split_tree, pane_id, app.tabs_mgr.allocator)
		if tab.split_tree == nil {
			mux_feat.multiplexer_close_pane(&app.mux, pane_id, true)
			// The tab ends with its last pane; nobody asked to end the programs in its popups.
			app_drop_tab_popups(app, tab.id, false)
			app_close_tab(app, found_tab_idx)
			return
		}
	} else {
		_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		surface_prune_stale_panes(app, active_tab)
	}

	mux_feat.multiplexer_close_pane(&app.mux, pane_id, true)

	if found_tab_idx >= 0 {
		tab := &app.tabs_mgr.entries[found_tab_idx]
		if tab.active_pane_id == pane_id {
			first_leaf := chrome_splits.split_tree_first_leaf(tab.split_tree)
			if first_leaf != nil {
				tab.active_pane_id = first_leaf.pane_id
				mux_feat.multiplexer_focus_pane(&app.mux, tab.active_pane_id)
			} else {
				tab.active_pane_id = app.mux.focused_pane_id
			}
		}
	} else if _, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); active_tab != nil && active_tab.active_pane_id == pane_id {
		active_tab.active_pane_id = app.mux.focused_pane_id
	}

	app.last_title_sync = {}
	app_sync_layout_and_winsize(app, true)
	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil && pane.rect[2] > 0 {
			if _, d, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id); d != nil {
				damage.damage_mark_all(d)
			}
		}
	}
	app_mark_chrome_dirty(app)
}

// app_reap_dead_sessions checks all terminal panes for terminated child shells
// (e.g. user typed 'exit' or sent EOF/SIGTERM) and closes them cleanly.
app_reap_dead_sessions :: proc(app: ^Term_App) -> (reaped: bool) {
	if app == nil do return false

	dead_ids: [dynamic]u32
	defer delete(dead_ids)

	for &p in app.mux.panes {
		if p.kind == .Terminal && p.surface_id == 0 && p.session != nil {
			alive, _ := sess_feat.session_is_alive(p.session)
			if !alive {
				append(&dead_ids, p.id)
			}
		}
	}

	for pid in dead_ids {
		exit_code := 0
		is_popup := false
		pane_title_buf: [64]u8
		pane_title_len := 0
		if pane := mux_feat.multiplexer_get_pane(&app.mux, pid); pane != nil && pane.kind == .Terminal && pane.session != nil {
			if len(app.diag.grid_dump_dir) > 0 {
				app.diag.dump_seq += 1
				_ = telemetry.grid_dump_write(app.diag.grid_dump_dir, app.diag.dump_seq, pane.id, &pane.session.term)
			}
			_, exit_code = sess_feat.session_is_alive(pane.session)
			is_popup = pane.is_floating
			t := app_pane_title(app, pid, "Popup" if is_popup else "Shell")
			pane_title_len = copy(pane_title_buf[:], _cut_utf8(t, len(pane_title_buf)))
		}
		if app.peek.active && pid == app.peek.pane_id do app_peek_close(app)
		else do app_close_pane(app, pid)
		if exit_code != 0 && app.running {
			msg_buf: [64]u8
			msg := fmt.bprintf(msg_buf[:], "%s exited (code %d)", "Popup" if is_popup else "Shell", exit_code)
			app_show_tab_notice(app, msg, string(pane_title_buf[:pane_title_len]))
		}
		reaped = true
	}

	return reaped
}

// app_cycle_tab_pane moves focus forward or backward among panes in the active tab.
app_cycle_tab_pane :: proc(app: ^Term_App, forward: bool) {
	if app == nil do return
	_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if active_tab != nil && active_tab.split_tree != nil {
		pane_ids: [dynamic]u32
		defer delete(pane_ids)
		chrome_splits.split_tree_collect_pane_ids(active_tab.split_tree, &pane_ids)
		for &fp in app.mux.panes {
			if fp.is_floating && fp.rect[2] > 0 && fp.rect[3] > 0 && mux_feat.multiplexer_pane_takes_input(&fp) {
				append(&pane_ids, fp.id)
			}
		}
		if len(pane_ids) > 1 {
			cur_idx := 0
			for id, i in pane_ids {
				if id == app.mux.focused_pane_id {
					cur_idx = i
					break
				}
			}
			step := 1 if forward else -1
			_focus_tab_pane(app, active_tab, pane_ids[(cur_idx + step + len(pane_ids)) % len(pane_ids)])
		}
	} else {
		mux_feat.multiplexer_cycle_focus(&app.mux, forward)
	}
}

@(private)
_focus_tab_pane :: proc(app: ^Term_App, active_tab: ^tabs_feat.Tab_Entry, pane_id: u32) {
	old_p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	if old_p != nil && old_p.session != nil && old_p.id != pane_id {
		mouse_protocol_report_focus(old_p.session, false, old_p.surface_id)
	}
	mux_feat.multiplexer_focus_pane(&app.mux, pane_id)
	if new_p := mux_feat.multiplexer_get_pane(&app.mux, pane_id); new_p != nil && new_p.session != nil {
		mouse_protocol_report_focus(new_p.session, true, new_p.surface_id)
	}
	active_tab.active_pane_id = pane_id
}

// app_toggle_pane_zoom fills the tab with pane_id, or shows all panes again when it already does.
app_toggle_pane_zoom :: proc(app: ^Term_App, pane_id: u32) {
	_ = mux_feat.multiplexer_toggle_zoom(&app.mux, pane_id)
	app.last_title_sync = {}
	app_sync_layout_and_winsize(app, true)
	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil && pane.rect[2] > 0 {
			if _, d, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id); d != nil {
				damage.damage_mark_all(d)
			}
		}
	}
	app_mark_chrome_dirty(app)
}

// app_unzoom shows all panes of the tab again. The focus may be on another pane than the
// zoomed one, so this is not a toggle of the focused pane.
app_unzoom :: proc(app: ^Term_App) {
	if app.mux.zoomed_pane_id != 0 do app_toggle_pane_zoom(app, app.mux.zoomed_pane_id)
}

// app_zoom_to_pane focuses pane_id of the active tab and fills the tab with it.
app_zoom_to_pane :: proc(app: ^Term_App, pane_id: u32) {
	_, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
	if tab == nil || chrome_splits.split_tree_find_leaf(tab.split_tree, pane_id) == nil do return
	_focus_tab_pane(app, tab, pane_id)
	if app.mux.zoomed_pane_id != pane_id do app_toggle_pane_zoom(app, pane_id)
}

// app_focus_popup shows the tab holding root_pane_id and focuses its popup surface_id. One that
// takes no input only comes to the front.
app_focus_popup :: proc(app: ^Term_App, root_pane_id: u32, surface_id: u16) -> bool {
	if app == nil do return false
	tab_idx := app_tab_of_pane(app, root_pane_id)
	if tab_idx < 0 do return false
	app_select_tab(app, tab_idx)
	_ = surface_sync_split_tree(app) // a popup has a pane only while its tab is shown
	root := mux_feat.multiplexer_get_pane(&app.mux, root_pane_id)
	if root == nil || root.session == nil do return false
	p := mux_feat.multiplexer_find_surface_pane(&app.mux, root.session, surface_id)
	if p == nil do return false
	if mux_feat.multiplexer_pane_takes_input(p) do _focus_tab_pane(app, &app.tabs_mgr.entries[tab_idx], p.id)
	else do mux_feat.multiplexer_show_pane(&app.mux, p)
	_ = app_sync_layout_and_winsize(app, false) // a minimized one gets its rect back
	return true
}

// app_toggle_popup is a click on a popup's chip: it opens the popup, or minimizes the one
// that is open and has the focus.
app_toggle_popup :: proc(app: ^Term_App, root_pane_id: u32, surface_id: u16) -> bool {
	if app == nil do return false
	p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	root := mux_feat.multiplexer_get_pane(&app.mux, root_pane_id)
	if p != nil && root != nil && p.is_floating && !p.is_minimized && p.session == root.session && p.surface_id == surface_id {
		app_minimize_popup(app, p.id)
		return true
	}
	return app_focus_popup(app, root_pane_id, surface_id)
}

// app_minimize_popup puts the popup pane_id away until its chip, the Overview or a focus brings
// it back. Its program does not notice.
app_minimize_popup :: proc(app: ^Term_App, pane_id: u32) {
	p := _popup_pane(app, pane_id)
	if p == nil do return
	p.is_minimized = true
	_popup_yield_focus(app, p)
	_ = app_sync_layout_and_winsize(app, false)
}

// app_close_popup ends surface_id of the session in root_pane_id, or the whole session when that
// is a popup itself.
app_close_popup :: proc(app: ^Term_App, root_pane_id: u32, surface_id: u16) {
	if app == nil do return
	root := mux_feat.multiplexer_get_pane(&app.mux, root_pane_id)
	if root == nil || root.session == nil do return
	if mux_feat.pane_is_popup_session(root) {
		app_close_popup_session(app, root_pane_id, true)
		return
	}
	if p := mux_feat.multiplexer_find_surface_pane(&app.mux, root.session, surface_id); p != nil do _popup_yield_focus(app, p)
	sess_feat.session_close_pane(root.session, surface_id)
	_ = app_sync_layout_and_winsize(app, false)
}

// app_drag_popup moves the popup pane_id by delta, in logical pixels, and brings it to the front.
// started: a new drag, from where the popup is on screen. During one the place is kept unclamped,
// so a popup held against an edge leaves it only when the pointer is back.
app_drag_popup :: proc(app: ^Term_App, pane_id: u32, delta: [2]f32, started: bool) {
	p := _popup_pane(app, pane_id)
	if p == nil || p.rect[2] <= 0 do return
	_popup_take_focus(app, p)
	from, by_user := p.placed.?
	if started || !by_user {
		area := layout_compute_content_area(&app.layout)
		from = (p.rect.xy - area.xy) / max(1, app.layout.metrics.scale)
	}
	if by_user || delta != {} do p.placed = from + delta // a mere press leaves it to its anchor
	_ = app_sync_layout_and_winsize(app, false)
}

// app_resize_popup makes the popup pane_id larger by delta, in logical pixels, and brings it to
// the front. Its top left corner stays where it is on screen, whatever its anchor. started: a new
// resize, from the size on screen. Like a drag it keeps what the pointer asks for past a limit.
// Nothing happens to a popup whose program made it not resizable.
app_resize_popup :: proc(app: ^Term_App, pane_id: u32, delta: [2]f32, started: bool) {
	p := _popup_pane(app, pane_id)
	if p == nil || p.rect[2] <= 0 do return
	if !mux_feat.pane_is_popup_session(p) {
		if s := core_terminal.terminal_surface_find(&p.session.term, p.surface_id); s == nil || !s.resizable do return
	}
	_popup_take_focus(app, p)
	scale := max(1, app.layout.metrics.scale)
	if started {
		mux_feat.multiplexer_raise_pane(&app.mux, p) // it may have the focus and still be behind
		p.resize_want = p.rect.zw / scale
	}
	p.resize_want += delta
	if _, by_user := p.sized.?; by_user || delta != {} { // a mere press leaves it to its program
		area := layout_compute_content_area(&app.layout)
		at := (p.rect.xy - area.xy) / scale
		room := area.zw / scale - at - POPUP_MARGIN
		p.placed = at
		p.sized = [2]f32 {
			clamp(p.resize_want.x, POPUP_MIN_SIZE.x, max(POPUP_MIN_SIZE.x, room.x)),
			clamp(p.resize_want.y, POPUP_MIN_SIZE.y, max(POPUP_MIN_SIZE.y, room.y)),
		}
	}
	_ = app_sync_layout_and_winsize(app, false)
}

// _popup_take_focus focuses popup p, which raises it. One that takes no input is only raised.
@(private = "file")
_popup_take_focus :: proc(app: ^Term_App, p: ^mux_feat.Pane_Entry) {
	if !mux_feat.multiplexer_pane_takes_input(p) {
		mux_feat.multiplexer_raise_pane(&app.mux, p)
		return
	}
	if _, tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr); tab != nil && app.mux.focused_pane_id != p.id {
		_focus_tab_pane(app, tab, p.id)
	}
}

@(private = "file")
_popup_pane :: proc(app: ^Term_App, pane_id: u32) -> ^mux_feat.Pane_Entry {
	if app == nil do return nil
	p := mux_feat.multiplexer_get_pane(&app.mux, pane_id)
	return p if p != nil && p.is_floating && p.session != nil && (p.surface_id != 0 || mux_feat.pane_is_popup_session(p)) else nil
}

// _popup_yield_focus gives the focus of popup p to the pane of its program, or that of a popup
// session to the pane that had it before.
@(private)
_popup_yield_focus :: proc(app: ^Term_App, p: ^mux_feat.Pane_Entry) {
	holder := p
	if !mux_feat.pane_is_popup_session(p) do holder = mux_feat.multiplexer_find_surface_pane(&app.mux, p.session, 0)
	if holder == nil do return
	tab_idx := app_tab_of_pane(app, holder.id)
	if tab_idx < 0 do return
	tab := &app.tabs_mgr.entries[tab_idx]
	if app.mux.focused_pane_id != p.id && tab.active_pane_id != p.id do return
	heir := app_tab_tiled_pane(app, tab) if holder == p else holder.id
	if heir == 0 do return
	if app.mux.focused_pane_id == p.id do _focus_tab_pane(app, tab, heir)
	else do tab.active_pane_id = heir
}

// app_open_in_finder reveals the working directory of the active pane in macOS Finder.
app_open_in_finder :: proc(app: ^Term_App) {
	if app == nil do return
	p := mux_feat.multiplexer_get_focused_pane(&app.mux)
	// cwd may point into scratch_cwd, so the buffer lives as long as the proc.
	scratch_cwd: [1024]u8
	cwd := ""
	if p != nil && p.session != nil {
		cwd = hl.session_current_cwd(p.session, scratch_cwd[:])
	}
	if len(cwd) == 0 && app != nil {
		cwd = app.default_cwd
	}
	if len(cwd) == 0 {
		cwd = os.get_env("PWD", context.temp_allocator)
	}
	if len(cwd) == 0 || cwd == "/" do cwd = os.get_env("HOME", context.temp_allocator)
	if len(cwd) > 0 {
		cmd := fmt.tprintf("open \"%s\"", cwd)
		cstr := strings.clone_to_cstring(cmd, context.temp_allocator)
		libc.system(cstr)
	}
}

// term_focused_in_alt_screen reports whether the focused pane is currently in
// the alternate screen buffer (used to build the active keymap scope path).
term_focused_in_alt_screen :: proc(mux: ^mux_feat.Multiplexer) -> bool {
	if mux == nil do return false
	p := mux_feat.multiplexer_get_focused_pane(mux)
	if p == nil || p.session == nil do return false
	_, _, parser_ptr := sess_feat.session_pane_parts(p.session, p.surface_id)
	return parser_ptr != nil && parser_ptr.in_alt_screen
}

// app_show_pane_context_menu triggers the authentic native macOS AppKit context menu.
app_show_pane_context_menu :: proc(app: ^Term_App, mx, my: f32) {
	if app == nil do return

	path_buf: [3]keymap.Scope
	path := term_focus_path(term_focused_in_alt_screen(&app.mux), &path_buf)
	bind := proc(app: ^Term_App, path: []keymap.Scope, act: Action_Id) -> keymap.Sequence {
		seq, _ := term_action_first_binding(&app.km, act, path)
		return seq
	}

	has_selection := app.mouse.selection.active
	in_tab := !app.peek.active
	ref: Session_Ref
	if app.peek.active {
		ref = peek_session_ref(&app.peek)
	} else if p := mux_feat.multiplexer_get_focused_pane(&app.mux); p != nil {
		ref = session_ref_of(&app.clients, p.session)
	}
	ref = session_ref_menu_ref(ref)
	copy_items := session_ref_menu_items(ref)
	items := []plat_win.Platform_Menu_Item{
		{title = "Open in Finder",   is_separator = false, enabled = true,          action_tag = 1},
		{title = "New Tab",          binding = bind(app, path, .Tab_New),          is_separator = false, enabled = in_tab,        action_tag = 2},
		{title = "Split Pane Right", binding = bind(app, path, .Pane_Split_Right), is_separator = false, enabled = in_tab,        action_tag = 3},
		{title = "Split Pane Down",  binding = bind(app, path, .Pane_Split_Down),  is_separator = false, enabled = in_tab,        action_tag = 4},
		{title = "",                 is_separator = true,  enabled = false,         action_tag = 0},
		{title = "Copy",             binding = bind(app, path, .Clipboard_Copy),   is_separator = false, enabled = has_selection, action_tag = 5},
		{title = "Paste",            binding = bind(app, path, .Clipboard_Paste),  is_separator = false, enabled = true,          action_tag = 6},
		{title = "",                 is_separator = true,  enabled = false,         action_tag = 0},
		copy_items[0],
		copy_items[1],
		{title = "",                 is_separator = true,  enabled = false,         action_tag = 0},
		{title = "Close Pane",       binding = bind(app, path, .Pane_Close),       is_separator = false, enabled = in_tab,        action_tag = 7},
	}

	logical_x := mx / app.window.pixel_ratio
	logical_y := my / app.window.pixel_ratio
	tag := plat_win.platform_show_context_menu(app.window.handle, logical_x, logical_y, items)

	if app_session_ref_menu_dispatch(app, ref, tag) do return
	switch tag {
	case 1: app_open_in_finder(app)
	case 2: app_execute_action(app, .Tab_New)
	case 3: app_execute_action(app, .Pane_Split_Right)
	case 4: app_execute_action(app, .Pane_Split_Down)
	case 5: app_execute_action(app, .Clipboard_Copy)
	case 6: app_execute_action(app, .Clipboard_Paste)
	case 7: app_execute_action(app, .Pane_Close)
	}
}

// app_execute_action dispatches higher-level UI and workspace commands.
app_execute_action :: proc(app: ^Term_App, act: Action_Id) {
	if app_peek_action(app, act) do return
	#partial switch act {
	case .Automation_Takeover:
		app_takeover_open(app)

	case .Command_Center_Toggle:
		overview_close(&app.overview)
		command_center_toggle(&app.cmd_center)

	case .Tab_Overview_Toggle:
		app_overview_toggle(app, app_overview_home(app))

	case .Tab_List_Toggle:
		app_overview_toggle(app, {level = .Tabs})

	case .Tab_New:
		app_new_tab_in_active_group(app)

	case .Tab_Close:
		act_idx, _ := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		if act_idx >= 0 do app_request_close_tabs(app, act_idx)

	case .Tab_Next:
		cnt := len(app.tabs_mgr.entries)
		if cnt > 0 {
			next_idx := (app.tabs_mgr.active_idx + 1) % cnt
			app_select_tab(app, next_idx)
		}

	case .Tab_Prev:
		cnt := len(app.tabs_mgr.entries)
		if cnt > 0 {
			prev_idx := (app.tabs_mgr.active_idx - 1 + cnt) % cnt
			app_select_tab(app, prev_idx)
		}

	case .Tab_Select_1, .Tab_Select_2, .Tab_Select_3, .Tab_Select_4, .Tab_Select_5, .Tab_Select_6, .Tab_Select_7, .Tab_Select_8, .Tab_Select_9:
		idx := int(act) - int(Action_Id.Tab_Select_1)
		app_select_tab(app, idx)

	case .Pane_Split_Right:
		new_p, ok := app_spawn_terminal_pane(app, 24, 80)
		if !ok do return
		_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		if active_tab != nil && active_tab.split_tree != nil {
			target_leaf := chrome_splits.split_tree_find_leaf(active_tab.split_tree, app_tab_tiled_pane(app, active_tab))
			chrome_splits.split_node_split(target_leaf, .Horizontal, 0.5, new_p, app.tabs_mgr.allocator)
			mux_feat.multiplexer_focus_pane(&app.mux, new_p)
			active_tab.active_pane_id = new_p
			app.last_title_sync = {}
	app_sync_layout_and_winsize(app, true)
		}

	case .Pane_Split_Down:
		new_p, ok := app_spawn_terminal_pane(app, 24, 80)
		if !ok do return
		_, active_tab := tabs_feat.tabs_manager_get_active(&app.tabs_mgr)
		if active_tab != nil && active_tab.split_tree != nil {
			target_leaf := chrome_splits.split_tree_find_leaf(active_tab.split_tree, app_tab_tiled_pane(app, active_tab))
			chrome_splits.split_node_split(target_leaf, .Vertical, 0.5, new_p, app.tabs_mgr.allocator)
			mux_feat.multiplexer_focus_pane(&app.mux, new_p)
			active_tab.active_pane_id = new_p
			app.last_title_sync = {}
	app_sync_layout_and_winsize(app, true)
		}

	case .Pane_Close:
		if app.mux.focused_pane_id != 0 {
			app_request_close_pane(app, app.mux.focused_pane_id)
		}

	case .Pane_Focus_Next:
		app_cycle_tab_pane(app, true)

	case .Pane_Focus_Prev:
		app_cycle_tab_pane(app, false)

	case .Pane_Toggle_Zoom:
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil {
			if p.is_floating do app_toggle_popup_maximize(app, p.id)
			else do app_toggle_pane_zoom(app, p.id)
		}

	case .Clipboard_Copy:
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil && p.session != nil {
			_ = clipboard_copy_selection(&app.clipboard, p.session, app.mouse.selection, p.surface_id)
		}

	case .Clipboard_Paste:
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil && p.session != nil {
			if app.mouse.selection.active {
				mouse_clear_selection(&app.mouse)
			}
			_ = clipboard_paste(&app.clipboard, p.session, p.surface_id)
		}

	case .Select_All:
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil && p.session != nil {
			mouse_select_all(&app.mouse, p.id, p.session, p.surface_id)
		}

	case .Select_Left, .Select_Right, .Select_Up, .Select_Down,
	     .Select_Word_Left, .Select_Word_Right, .Select_Line_Start, .Select_Line_End:
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil && p.session != nil {
			mouse_keyboard_select(&app.mouse, p.id, p.session, act, p.surface_id)
		}

	case .Scroll_Page_Up, .Scroll_Page_Down, .Scroll_Line_Up, .Scroll_Line_Down, .Scroll_To_Top, .Scroll_To_Bottom:
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil && p.session != nil {
			g, _, _ := sess_feat.session_pane_parts(p.session, p.surface_id)
			scroll_ptr := sess_feat.session_pane_scroll_offset(p.session, p.surface_id)
			if g != nil && scroll_ptr != nil {
				page := max(1, g.row_count - 2)
				#partial switch act {
				case .Scroll_Page_Up:   scroll_ptr^ = clamp(scroll_ptr^ + page, 0, g.history_count)
				case .Scroll_Page_Down: scroll_ptr^ = clamp(scroll_ptr^ - page, 0, g.history_count)
				case .Scroll_Line_Up:   scroll_ptr^ = clamp(scroll_ptr^ + 3, 0, g.history_count)
				case .Scroll_Line_Down: scroll_ptr^ = clamp(scroll_ptr^ - 3, 0, g.history_count)
				case .Scroll_To_Top:    scroll_ptr^ = g.history_count
				case .Scroll_To_Bottom: scroll_ptr^ = 0
				}
			}
		}

	case .Scroll_Clear:
		p := mux_feat.multiplexer_get_focused_pane(&app.mux)
		if p != nil && p.session != nil {
			_ = sess_feat.session_send_input(p.session, p.surface_id, ss.Clear_History_Input{})
			if g, _, _ := sess_feat.session_pane_parts(p.session, p.surface_id); g != nil {
				terminal_grid.grid_clear_history(g)
			}
			if scroll_ptr := sess_feat.session_pane_scroll_offset(p.session, p.surface_id); scroll_ptr != nil {
				scroll_ptr^ = 0
			}
			_ = sess_feat.session_send_input(p.session, p.surface_id, ss.Raw_Input{bytes = {0x0c}})
		}

	case .Search_Toggle:
		app_search_toggle(app)

	case .Font_Zoom_In:
		app_adjust_font_size(app, 1.0)

	case .Font_Zoom_Out:
		app_adjust_font_size(app, -1.0)

	case .Font_Zoom_Reset:
		app_reset_font_size(app)

	case .Toggle_Fullscreen:
		plat_win.platform_toggle_fullscreen(app.window.handle)
		_ = app_handle_window_resize(app)

	case .Theme_Toggle_Mode:
		next: core_theme.Theme_Mode = .Light if core_theme.active_scheme == .Dark else .Dark
		mode_str := config_theme_mode_string(next)
		app.config.theme.mode = mode_str
		_save_theme_mode(mode_str)
		app_apply_theme(app)

	case .Theme_Use_System:
		app.config.theme.mode = "system"
		_save_theme_mode("system")
		app_apply_theme(app)

	case .App_Reload_Config:
		_ = app_reload_config(app)

	case .Settings_Toggle:
		settings_toggle(&app.settings)
		app_mark_chrome_dirty(app)

	case .Tab_Detach:
		_ = app_detach_focused_pane(app)

	case .Sessions_Toggle:
		app_overview_toggle(app, {level = .Background})

	case .App_Quit:
		app_request_quit_flow(app)
	}
}
