package term

// Native macOS main menu bar (M3): populates App extras (Settings, Reload) and
// File / Edit / View menus while keeping SDL's native App and Window menus intact.
// Menu key equivalents derive from the active keymap (single source of truth).

import "vendor:sdl3"
import keymap "../../../packages/keymap"
import plat_win "../../platform/window"

@(private = "file")
MAIN_MENU_TAG_NEW_POPUP :: 10001

@(private = "file")
_menu_item_for :: proc(km: ^keymap.Keymap, path: []keymap.Scope, title: string, act: Action_Id) -> plat_win.Platform_Menu_Item {
	seq, _ := term_action_first_binding(km, act, path)
	return plat_win.Platform_Menu_Item {
		title      = title,
		binding    = seq,
		enabled    = true,
		action_tag = int(act),
	}
}

@(private = "file")
_menu_sep :: proc() -> plat_win.Platform_Menu_Item {
	return {is_separator = true}
}

// app_setup_main_menu installs Term's native menu bar items (File, Edit, View, plus
// Settings & Reload Configuration in the App menu). Safe to re-run after config reload.
app_setup_main_menu :: proc(app: ^Term_App) {
	if app == nil do return
	path_buf: [3]keymap.Scope
	path := term_focus_path(false, &path_buf)
	km := &app.km

	app_items := [?]plat_win.Platform_Menu_Item {
		_menu_item_for(km, path, "Settings…", .Settings_Toggle),
		_menu_item_for(km, path, "Reload Configuration", .App_Reload_Config),
		_menu_sep(),
	}

	file_items := [?]plat_win.Platform_Menu_Item {
		_menu_item_for(km, path, "New Tab", .Tab_New),
		{title = "New Popup", enabled = true, action_tag = MAIN_MENU_TAG_NEW_POPUP},
		_menu_sep(),
		_menu_item_for(km, path, "Split Right", .Pane_Split_Right),
		_menu_item_for(km, path, "Split Down", .Pane_Split_Down),
		_menu_sep(),
		_menu_item_for(km, path, "Close Pane", .Pane_Close),
		_menu_item_for(km, path, "Close Tab", .Tab_Close),
	}

	edit_items := [?]plat_win.Platform_Menu_Item {
		_menu_item_for(km, path, "Copy", .Clipboard_Copy),
		_menu_item_for(km, path, "Paste", .Clipboard_Paste),
		_menu_item_for(km, path, "Select All", .Select_All),
		_menu_sep(),
		_menu_item_for(km, path, "Find…", .Search_Toggle),
		_menu_item_for(km, path, "Clear Scrollback", .Scroll_Clear),
	}

	// Note: Theme_Use_System has no default Mac shortcut (B5: ⌥⌘M conflicts with Minimize All).
	view_items := [?]plat_win.Platform_Menu_Item {
		_menu_item_for(km, path, "Zoom In", .Font_Zoom_In),
		_menu_item_for(km, path, "Zoom Out", .Font_Zoom_Out),
		_menu_item_for(km, path, "Actual Size", .Font_Zoom_Reset),
		_menu_sep(),
		_menu_item_for(km, path, "Toggle Dark / Light Mode", .Theme_Toggle_Mode),
		_menu_item_for(km, path, "Use System Appearance", .Theme_Use_System),
		_menu_sep(),
		_menu_item_for(km, path, "Overview", .Tab_Overview_Toggle),
		_menu_item_for(km, path, "Background Sessions", .Sessions_Toggle),
		_menu_item_for(km, path, "Command Center…", .Command_Center_Toggle),
		_menu_sep(),
		_menu_item_for(km, path, "Toggle Fullscreen", .Toggle_Fullscreen),
	}

	sections := [?]plat_win.Platform_Main_Menu_Section {
		{title = "File", items = file_items[:]},
		{title = "Edit", items = edit_items[:]},
		{title = "View", items = view_items[:]},
	}
	plat_win.platform_setup_main_menu(app_items[:], sections[:])
}

// app_dispatch_main_menu_tag executes one native menu bar selection, routing
// Edit commands to any focused GUI text field (Search, Rename, Filter) first.
app_dispatch_main_menu_tag :: proc(app: ^Term_App, tag: int) -> bool {
	if app == nil || tag == 0 do return false
	if tag == MAIN_MENU_TAG_NEW_POPUP {
		_ = app_open_popup_for_pane(app, app.mux.focused_pane_id)
		overview_close(&app.overview)
		return true
	}
	if tag < 0 || tag >= len(Action_Id) do return false
	act := Action_Id(tag)

	// When a GUI text input (Search bar, Overview filter/rename, Command Center) holds focus,
	// route Copy/Paste/Select_All to it instead of the terminal pane underneath.
	if gui_host_takes_keys(&app.gui) {
		synth_key: sdl3.Keycode = 0
		#partial switch act {
		case .Clipboard_Copy:  synth_key = sdl3.K_C
		case .Clipboard_Paste: synth_key = sdl3.K_V
		case .Select_All:      synth_key = sdl3.K_A
		}
		if synth_key != 0 {
			ev: sdl3.Event
			ev.type = .KEY_DOWN
			ev.key.key = synth_key
			ev.key.mod = sdl3.KMOD_GUI
			ev.key.down = true
			if gui_host_event(&app.gui, &ev, false) {
				app_mark_chrome_dirty(app)
				return true
			}
		}
	}

	app_execute_action(app, act)
	return true
}

// app_poll_main_menu drains pending native macOS menu bar clicks/shortcuts.
app_poll_main_menu :: proc(app: ^Term_App) -> (ran: bool) {
	if app == nil do return false
	for {
		tag := plat_win.platform_poll_main_menu_action()
		if tag == 0 do break
		if app_dispatch_main_menu_tag(app, tag) do ran = true
	}
	return ran
}
