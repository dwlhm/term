package term

// Term Production Coordinator Shell (<260 lines)
// Part of Tier 3 Application Shell (src/app/term/*).
// Invariant: Anti-God Module, Zero Monolithic Logic.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "vendor:sdl3"
import keymap "../../../packages/keymap"

import plat_win "../../platform/window"
import plat_clip "../../platform/clipboard"
import plat_font "../../platform/font"
import proto "../../../packages/session_wire"
import rt "../../features/session_runtime"
import plat_ipc "../../../packages/ipc"
import contract "../../../packages/composer/backend"
import core_terminal "../../../packages/vt"
import damage "../../../packages/vt/damage"
import wgpu_backend "../../../packages/composer/backend/wgpu"
import tabs_feat "../../features/tabs"
import mux_feat "../../features/multiplexer"
import ss "../../../packages/state_sync"
import sess_feat "../../features/session"
import client_feat "../../features/session_client"
import telemetry "../../features/telemetry"
import ctrl_feat "../../features/control"
import core_theme "../../core/theme"

VERSION: string : core_terminal.VERSION

Term_App :: struct {
	config:        App_Config,
	window:        plat_win.Window,
	surface:       rawptr,
	instance:      rawptr,
	device:        contract.Gpu_Device,
	queue:         contract.Gpu_Queue,
	format:        contract.Gpu_Format,
	running:       bool,
	role:          Instance_Role,
	quit_requested: bool, // atomic; set by the signal thread, consumed by app_run
	signals:       Signal_Router,
	control:       plat_ipc.Server, // zero value = closed; Primary only
	time_elapsed:  f32,
	start_time:    time.Time,

	layout:            Layout_State,
	text_atlas:        plat_font.Text_Atlas,
	current_font_size: f32,
	term_view:         Terminal_View,
	gui:               Gui_Host_State, // renders CHROME_LAYER_ID via packages/gui + composer/cmd
	composer:          Composer_View,
	popover_cut:       [4]f32, // what POPUP_LAYER_ID leaves out, in physical pixels; zero = nothing
	mouse:         Mouse_State,
	cursor:        Cursor_State,
	clipboard:     Clipboard_Bridge,
	search:        Search_State,
	cmd_center:    Command_Center_State,
	overview:               Overview_State, // drawn by gui
	peek:                   Peek_State,     // a background session live over the Overview
	startup_overview_check: bool,           // open Overview once on launch if background sessions exist
	km:           keymap.Keymap,
	key_resolver:  keymap.Resolver,

	tabs_mgr:      tabs_feat.Tabs_Manager,
	mux:           mux_feat.Multiplexer,
	diag:          Diagnostics,
	sync_output:   Sync_Output_State,
	pending_redraw: App_Event_Dirty,
	session_reg:   sess_feat.Session_Registry,
	clients:       client_feat.Client_Set, // this machine's core and each linked peer's (term attach --peer)
	quit:          App_Quit_State,
	takeover:      Takeover_Dialog_State, // taking a session back from an automation
	settings:      Settings_State, // Settings modal (Cmd+,)
	icon_picker:   Icon_Picker_State, // async OS file picker for tier-1 program icons
	folder_picker: Folder_Picker_State, // async OS folder picker for Settings Starting Folder
	automation_notice: Automation_Notice,
	last_title_sync: time.Time,
	window_focused:            bool,
	window_visible:            bool, // false: minimized, covered or screen locked (window_visibility.odin)
	wakeup_pending:        bool,
	last_frame_acquire_failed: bool,
	in_event_watch:  bool,
	resize_pending:  bool,
	// Set when a key event was already encoded byte-exactly (Alt/Option combos),
	// so the follow-up TEXT_INPUT for the same keystroke is not sent twice.
	suppress_text_input: bool,
	ime:                 Ime_State,
	scroll_speed:  f32,
	default_cwd:   string,
	hyperlink_openable_bg: [4]f32,
	hyperlink_blocked_bg:  [4]f32,
	drop_effect:           Drop_Effect_State,
	divider_anim:          Divider_Anim_State,
}

// app_window_appearance maps Theme_Mode to the platform window appearance override.
@(private = "file")
_window_appearance_for :: proc(mode: core_theme.Theme_Mode) -> plat_win.Window_Appearance {
	switch mode {
	case .System: return .System
	case .Dark:   return .Dark
	case .Light:  return .Light
	}
	return .System
}

// app_apply_backdrop updates window vibrancy, surface alpha, clear color, and
// default pane opacity. Fullscreen disables behind-window blur so macOS
// fullscreen spaces render a solid crust backdrop instead of bleeding wallpaper.
app_apply_backdrop :: proc(app: ^Term_App, opts: Cli_Options = CLI_OPTIONS_DEFAULT) {
	if app == nil do return
	sys := sdl3.GetSystemTheme() if app.window.handle != nil else sdl3.SystemTheme.DARK
	scheme := config_resolve_color_scheme(&app.config, sys)

	blur_enabled := config_resolve_window_blur(&app.config)
	if opts.blur_override == 1 do blur_enabled = false
	else if opts.blur_override == 2 do blur_enabled = true
	effective_blur := blur_enabled && !app.layout.is_fullscreen

	opacity := config_resolve_window_opacity(&app.config)
	if opts.opacity_override >= 0.0 do opacity = clamp(opts.opacity_override, 0.0, 1.0)

	pane_opacity := config_resolve_pane_opacity(&app.config, opts.opacity_override, effective_blur)
	if opts.pane_opacity_override >= 0.0 do pane_opacity = clamp(opts.pane_opacity_override, 0.0, 1.0)
	app.layout.metrics.pane_opacity = pane_opacity

	win_rgb := core_theme.chrome_palette_for(scheme).window_bg_rgb
	clear_alpha := f64(opacity) if effective_blur else 1.0
	clear_col := [4]f64{f64(win_rgb[0]) / 255.0, f64(win_rgb[1]) / 255.0, f64(win_rgb[2]) / 255.0, clear_alpha}
	composer_view_set_clear_color(&app.composer, clear_col)

	wgpu_backend.surface_set_transparent(app.surface, effective_blur)
	when ODIN_OS == .Darwin {
		plat_win.platform_setup_window_vibrancy(app.window.handle, effective_blur)
	}
}

// app_apply_theme resolves theme.mode + OS appearance, updates chrome & terminal
// palettes, syncs macOS NSAppearance, window clear color, group badge colors,
// and notifies session cores (triggering VT mode 2031).
app_apply_theme :: proc(app: ^Term_App, opts: Cli_Options = CLI_OPTIONS_DEFAULT) {
	if app == nil do return
	mode := config_resolve_theme_mode(&app.config)
	sys := sdl3.GetSystemTheme() if app.window.handle != nil else sdl3.SystemTheme.DARK
	scheme := config_resolve_color_scheme(&app.config, sys)

	app.hyperlink_openable_bg, app.hyperlink_blocked_bg = config_resolve_hyperlink_colors(&app.config, scheme)

	plat_win.platform_set_window_appearance(app.window.handle, _window_appearance_for(mode))
	app_apply_backdrop(app, opts)

	theme, _ := config_resolve_terminal_theme(&app.config, scheme)
	theme_apply(theme, &app.clients, scheme)
	tabs_feat.tabs_manager_refresh_group_colors(&app.tabs_mgr)
	app.cursor.last_color = {}
	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil {
			damage.damage_mark_all(&pane.session.term.damage)
		}
	}
	app_mark_chrome_dirty(app)
}

app_apply_config :: proc(app: ^Term_App, opts: Cli_Options = CLI_OPTIONS_DEFAULT) {
	if app == nil do return

	app.scroll_speed = config_resolve_scroll_multiplier(&app.config)
	if opts.scroll_speed_override > 0.0 {
		app.scroll_speed = opts.scroll_speed_override
	}
	drop_effect_set_enabled(&app.drop_effect, config_resolve_drop_animation(&app.config))

	scale := app.window.pixel_ratio if app.window.pixel_ratio > 0 else 1.0
	pad_x, pad_y := config_resolve_padding(&app.config)
	app.layout.metrics.pane_pad_x = pad_x * scale
	app.layout.metrics.pane_pad_y = pad_y * scale
	app.mouse.pad_x = app.layout.metrics.pane_pad_x
	app.mouse.pad_y = app.layout.metrics.pane_pad_y

	base_font_size := config_resolve_effective_font_size(&app.config)
	app_apply_font_size(app, base_font_size)

	// Theme & backdrop: chrome palette, macOS appearance, vibrancy, clear color, terminal palette, and core V_THEME.
	app_apply_theme(app, opts)

	// Custom Font reload if path changed
	if custom_font, ok := config_resolve_font_path(&app.config); ok {
		if custom_font != app.text_atlas.font_ctx.active_path {
			app_apply_custom_font(app, custom_font, base_font_size)
		}
	}

	app_sync_layout_and_winsize(app)
	if program_icon_sync_user_config(&app.gui.icons, &app.config.program_icons_cfg) {
		app_mark_chrome_dirty(app)
	}
	app.layout.top_bar_reveal_timer = 2.0
}

app_apply_custom_font :: proc(app: ^Term_App, font_path: string, size: f32) -> bool {
	if app == nil || len(font_path) == 0 do return false
	scale := app.window.pixel_ratio if app.window.pixel_ratio > 0 else 1.0
	font_size := size * scale

	if !plat_font.font_context_set_primary_font(&app.text_atlas.font_ctx, font_path, font_size) {
		return false
	}
	if app.text_atlas.font_ctx.metrics.cell_width > 0 {
		app.text_atlas.cell_w = app.text_atlas.font_ctx.metrics.cell_width
		app.text_atlas.cell_h = app.text_atlas.font_ctx.metrics.cell_height
		app.layout.metrics.cell_w = app.text_atlas.cell_w
		app.layout.metrics.cell_h = app.text_atlas.cell_h
		app.mouse.cell_w = app.text_atlas.cell_w
		app.mouse.cell_h = app.text_atlas.cell_h
	}

	plat_font.glyph_atlas_clear_and_prewarm(&app.text_atlas.glyph_atlas)
	_ = plat_font.text_atlas_upload(&app.text_atlas, app.device, app.queue)
	app.layout.metrics.ui_cell_w = app.text_atlas.ui_cell_w
	app.layout.metrics.ui_cell_h = app.text_atlas.ui_cell_h
	app.layout.metrics.ui_atlas = &app.text_atlas.ui_glyph_atlas.atlas

	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil {
			damage.damage_mark_all(&pane.session.term.damage)
		}
	}
	return true
}

app_init :: proc(app: ^Term_App, opts: Cli_Options = {}) -> bool {
	diagnostics_init(&app.diag, opts)
	cfg_err, cfg_msg_tmp := config_load(&app.config)
	cfg_msg: string
	if cfg_err != .None {
		// Clone out of temp_allocator and log immediately so early init
		// failures never lose the diagnostic; the in-window toast is attached
		// once the initial tab and clock are ready below.
		cfg_msg = strings.clone(cfg_msg_tmp)
		fmt.eprintfln("term: config error: %s", cfg_msg if len(cfg_msg) > 0 else "failed to load configuration")
	}
	defer delete(cfg_msg)
	// The resolver answers in temp memory, which every frame frees.
	app.default_cwd = strings.clone(app_resolve_initial_cwd(&app.config, opts))
	win_w, win_h := config_resolve_window_dimensions(&app.config)

	// First initialize window with user-configured bounds (or default 1280x800)
	if !plat_win.window_init(&app.window, "Term", win_w, win_h) {
		return false
	}
	km_problems, km_ok := term_keymap_init(&app.km, keymap.platform_host())
	term_keymap_report_problems(km_problems, km_ok)
	if !km_ok do return false
	app_setup_main_menu(app)
	if opts.window_pos_set && app.window.handle != nil {
		sdl3.SetWindowPosition(app.window.handle, opts.window_pos_x, opts.window_pos_y)
	}

	plat_win.window_update_pixel_size(&app.window)
	scale := app.window.pixel_ratio
	pad_x, pad_y := config_resolve_padding(&app.config)
	blur_enabled := config_resolve_window_blur(&app.config)
	if opts.blur_override == 1 do blur_enabled = false
	else if opts.blur_override == 2 do blur_enabled = true

	pane_opacity := config_resolve_pane_opacity(&app.config, opts.opacity_override, blur_enabled)
	if opts.pane_opacity_override >= 0.0 do pane_opacity = clamp(opts.pane_opacity_override, 0.0, 1.0)
	layout_init(&app.layout, scale, pad_x, pad_y, pane_opacity)

	// In high-DPI (Retina), render surface and composition textures use full backing pixels
	app.layout.screen_w = f32(app.window.pixel_w)
	app.layout.screen_h = f32(app.window.pixel_h)

	wgpu_backend.init_wgpu_driver()
	app.instance = contract.create_instance()
	app.surface = wgpu_backend.create_surface(app.instance, app.window.handle)

	app.device, app.queue = contract.request_device(app.instance, app.surface)
	app.format = contract.get_preferred_format(app.surface, app.device)

	contract.configure_surface(app.surface, app.device, app.format, u32(app.layout.screen_w), u32(app.layout.screen_h))

	// Initialize text atlas with DPI-scaled pixel size
	base_font_size := config_resolve_effective_font_size(&app.config)
	app.current_font_size = base_font_size
	font_size := base_font_size * scale
	if !plat_font.text_atlas_init(&app.text_atlas, font_size) do return false
	if !plat_font.text_atlas_upload(&app.text_atlas, app.device, app.queue) do return false
	app.layout.metrics.cell_w = app.text_atlas.cell_w
	app.layout.metrics.cell_h = app.text_atlas.cell_h
	app.layout.metrics.ui_cell_w = app.text_atlas.ui_cell_w
	app.layout.metrics.ui_cell_h = app.text_atlas.ui_cell_h
	app.layout.metrics.ui_atlas = &app.text_atlas.ui_glyph_atlas.atlas
	plat_font.text_atlas_set_wakeup(&app.text_atlas, app, app_wakeup_callback)

	if !terminal_view_init(&app.term_view, app.device, app.queue, app.format, app.text_atlas.glyph_view, app.text_atlas.emoji_view) do return false
	gui_size, gui_density := app_gui_window(app)
	if !gui_host_init(&app.gui, app.device, app.queue, app.format, gui_size, gui_density) do return false
	if !composer_view_init(&app.composer, app.device, app.queue, app.format, app.layout.screen_w, app.layout.screen_h) do return false

	mouse_init(&app.mouse, app.layout.metrics.cell_w, app.layout.metrics.cell_h, app.layout.metrics.pane_pad_x, app.layout.metrics.pane_pad_y)
	cursor_init(&app.cursor)
	clipboard_init(&app.clipboard, plat_clip.clipboard_set_text, plat_clip.clipboard_get_text, plat_clip.clipboard_has_text)
	command_center_init(&app.cmd_center)
	overview_init(&app.overview)
	app.gui.overview = &app.overview
	app.gui.peek = &app.peek
	app.gui.layout = &app.layout
	app.gui.tabs = &app.tabs_mgr
	app.gui.quit = &app.quit
	app.gui.takeover = &app.takeover
	app.gui.settings = &app.settings
	app.gui.search = &app.search
	app.gui.cmd_center = &app.cmd_center
	app.gui.mux = &app.mux
	app.gui.clients = &app.clients
	app.gui.session_reg = &app.session_reg
	app.gui.automation_notice = &app.automation_notice
	app.gui.term_km = &app.km
	app.gui.mouse = &app.mouse
	app.gui.ime = &app.ime
	app.gui.divider_anim = &app.divider_anim
	app.gui.drop_effect = &app.drop_effect
	app.gui.snapshots = &app.composer.snapshots
	app.gui.window_focused = &app.window_focused
	app.gui.config = &app.config
	drop_effect_init(&app.drop_effect, config_resolve_drop_animation(&app.config))
	divider_anim_reset(&app.divider_anim)

	app_apply_config(app, opts)

	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	if !client_feat.client_set_connect(&app.clients, app_wakeup_callback, app) {
		fmt.eprintln("term: cannot reach or start the session core (see ~/.local/state/term/core.log)")
		return false
	}
	mux_feat.multiplexer_init(&app.mux, client_feat.client_set_provider(&app.clients))
	sess_feat.session_registry_init(&app.session_reg)
	_ = client_feat.client_list(&app.clients.local) // background sessions for the pill
	app.startup_overview_check = app.role == .Primary

	// Create initial terminal pane & tab strictly inside content_area (below top bar!)
	content_area := layout_compute_content_area(&app.layout)
	term_cols := max(20, int((content_area[2] - 2.0 * app.layout.metrics.pane_pad_x) / app.layout.metrics.cell_w))
	term_rows := max(10, int((content_area[3] - 2.0 * app.layout.metrics.pane_pad_y) / app.layout.metrics.cell_h))
	p_term: u32
	ok: bool
	attach_failed := false
	if app.role == .Secondary && opts.attach_session_id > 0 {
		p_term, ok = app_attach_session_pane(app, opts.attach_session_id, term_cols, term_rows, opts.attach_peer)
		attach_failed = !ok
	}
	if !ok {
		p_term, ok = app_spawn_terminal_pane(app, term_rows, term_cols)
	}
	if !ok do return false

	init_title := app_peer_title(app, p_term, app_pane_title(app, p_term, "Shell"))
	init_tab_id, _ := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, init_title, p_term)
	mux_feat.multiplexer_focus_pane(&app.mux, p_term)

	// Partition split tree with content_area immediately so frame 0 has exact geometry
	if len(app.tabs_mgr.entries) > 0 && app.tabs_mgr.entries[0].split_tree != nil {
		layout_split_tree_with_uniform_gaps(app.tabs_mgr.entries[0].split_tree, content_area, app.layout.metrics.pane_gap)
		mux_feat.multiplexer_sync_split_rects(&app.mux, app.tabs_mgr.entries[0].split_tree)
	}

	if len(opts.initial_cmd) > 0 {
		p := mux_feat.multiplexer_get_pane(&app.mux, p_term)
		if p != nil && p.session != nil {
			_ = sess_feat.session_send_input(p.session, 0, ss.Raw_Input{bytes = transmute([]u8)fmt.tprintf("%s\r", opts.initial_cmd)})
		}
	}

	app.running = true
	app.window_focused = true
	app.window_visible = true
	app.start_time = time.now()
	if cfg_err != .None {
		_ = app_note_config_error(app, cfg_err, cfg_msg, init_tab_id, already_logged = true)
	}
	if attach_failed do app_note_attach_fallback(app, init_tab_id, opts.attach_session_id, opts.attach_peer)
	_ = signals_start(&app.signals, app)
	_ = sdl3.AddEventWatch(app_event_watch, app)
	return true
}

app_destroy :: proc(app: ^Term_App) {
	if app == nil do return
	app.running = false
	app_control_stop(app)
	signals_stop(&app.signals)
	sdl3.RemoveEventWatch(app_event_watch, app)

	// Immediately hide the native window so clicking the red traffic light or pressing Cmd+Q
	// gives instant visual closure before GPU and PTY teardown runs.
	if app.window.handle != nil {
		_ = sdl3.HideWindow(app.window.handle)
		sdl3.PumpEvents()
	}

	sess_feat.session_registry_destroy(&app.session_reg)
	diagnostics_shutdown(app)
	mux_feat.multiplexer_destroy(&app.mux, false) // sessions still shown keep running in the core
	client_feat.client_set_disconnect(&app.clients)
	tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	keymap.keymap_destroy(&app.km)
	delete(app.default_cwd)

	// Drain any in-flight GPU work before releasing textures, views, and surface.
	if contract.wait_for_idle != nil && rawptr(app.device) != nil {
		_ = contract.wait_for_idle(app.device)
	}

	composer_view_destroy(&app.composer)
	gui_host_destroy(&app.gui)
	overview_destroy(&app.overview)
	search_destroy(&app.search)
	command_center_destroy(&app.cmd_center)
	terminal_view_destroy(&app.term_view)
	plat_font.text_atlas_destroy(&app.text_atlas)

	// Tear down the GPU backend in reverse acquisition order. The queue is owned
	// by the device and released together with it.
	wgpu_backend.destroy_surface(app.surface)
	app.surface = nil
	if contract.destroy_device != nil && rawptr(app.device) != nil {
		contract.destroy_device(app.device)
		app.device = contract.Gpu_Device(nil)
	}
	if contract.destroy_instance != nil {
		contract.destroy_instance(app.instance)
		app.instance = nil
	}

	plat_win.window_destroy(&app.window)
	app_cleanup_mouse_cursors()
}

// app_sync_resize_increments keeps continuous 1-point window sizing enabled so
// macOS zoom/maximize, fullscreen, and third-party window managers never hit
// AppKit _zoomToScreen constraint loops.
app_sync_resize_increments :: proc(app: ^Term_App) {
	if app == nil || app.window.handle == nil do return
	plat_win.platform_set_resize_increments(app.window.handle, 1.0, 1.0)
}

app_apply_font_size :: proc(app: ^Term_App, new_size: f32) {
	if app == nil || new_size <= 0 do return
	app.current_font_size = new_size
	scale := app.window.pixel_ratio if app.window.pixel_ratio > 0 else 1.0
	font_size := new_size * scale

	if !plat_font.text_atlas_set_pixel_size(&app.text_atlas, font_size, app.device, app.queue) do return
	app.layout.metrics.cell_w = app.text_atlas.cell_w
	app.layout.metrics.cell_h = app.text_atlas.cell_h
	app.layout.metrics.ui_cell_w = app.text_atlas.ui_cell_w
	app.layout.metrics.ui_cell_h = app.text_atlas.ui_cell_h
	app.layout.metrics.ui_atlas = &app.text_atlas.ui_glyph_atlas.atlas
	app.mouse.cell_w = app.text_atlas.cell_w
	app.mouse.cell_h = app.text_atlas.cell_h

	for &pane in app.mux.panes {
		if pane.kind == .Terminal && pane.session != nil {
			if _, d, _ := sess_feat.session_pane_parts(pane.session, pane.surface_id); d != nil {
				damage.damage_mark_all(d)
			}
			damage.damage_mark_all(&pane.session.term.damage)
		}
	}
	_ = app_sync_layout_and_winsize(app, false)
	app_sync_resize_increments(app)
	app_mark_chrome_dirty(app)
	app.layout.top_bar_reveal_timer = 2.0
}

app_adjust_font_size :: proc(app: ^Term_App, delta: f32) {
	if app == nil do return
	new_size := clamp(app.current_font_size + delta, 8.0, 32.0)
	if new_size == app.current_font_size do return
	app_apply_font_size(app, new_size)
}

app_reset_font_size :: proc(app: ^Term_App) {
	if app == nil do return
	base_size := config_resolve_effective_font_size(&app.config)
	app_apply_font_size(app, base_size)
}

app_run :: proc(app: ^Term_App) {
	app_reveal_window(app)

	last_time := time.now()
	for app.running {
		if intrinsics.atomic_load(&app.quit_requested) {
			app_request_quit(app)
			break
		}
		has_pending := mux_feat.multiplexer_has_pending_data(&app.mux)
		events_dirty := app_process_events(app, has_pending)
		if !app.running do break

		now := time.now()
		dt := f32(time.duration_seconds(time.diff(last_time, now)))
		last_time = now
		app.time_elapsed = f32(time.duration_seconds(time.diff(app.start_time, now)))
		term_dirty := events_dirty.term
		chrome_dirty := events_dirty.chrome
		if app_run_gui_actions(app) {
			term_dirty = true
			chrome_dirty = true
		}
		if !app.running do break

		// Never integrate an idle WaitEventTimeout sleep duration into UI animations.
		anim_dt := dt if dt <= 0.05 else f32(1.0 / 60.0)
		layout_update(&app.layout, anim_dt)
		drop_effect_update(&app.drop_effect, anim_dt)
		_ = command_center_update(&app.cmd_center, anim_dt)
		_ = quit_dialog_update(&app.quit.dialog, anim_dt)
		_ = modal_anim_update(&app.takeover.anim, anim_dt)
		if divider_anim_update(&app.divider_anim, anim_dt) do chrome_dirty = true

		for &p in app.mux.panes do if p.session != nil do sess_feat.session_set_pixel_requests_paused(p.session, !app.window_visible)
		drained, shown := mux_feat.multiplexer_drain_all(&app.mux)
		app_see_active_tab(app)
		telemetry.telemetry_add_drain(&app.diag.tel, drained)
		if shown do term_dirty = true
		if drained > 0 {
			term_dirty = true
			cursor_reset_blink(&app.cursor, u64(time.duration_nanoseconds(time.diff(app.start_time, now))))
		}
		if plat_font.text_atlas_has_completions(&app.text_atlas) do term_dirty = true

		reaped := app_reap_dead_sessions(app)
		if reaped {
			term_dirty = true
			chrome_dirty = true
		}
		if !app.running do break

		if app_sync_layout_and_winsize(app, drained > 0) {
			term_dirty = true
			chrome_dirty = true
		}
		diagnostics_poll(app)

		if app_sessions_poll(app) {
			term_dirty = true
			chrome_dirty = true
		}
		app_quit_tick(app)
		if !app.running do break

		if app_control_poll(app) {
			term_dirty = true
			chrome_dirty = true
		}

		now_ns := u64(time.duration_nanoseconds(time.diff(app.start_time, now)))
		now_unix_ms := time.to_unix_nanoseconds(now) / 1_000_000
		cursor_damaged := app_sync_cursor_layer(app, now_ns)
		anim_damaged := app_sync_kitty_anim_deadline(app, now_ns, now_unix_ms)
		gui_host_sync(&app.gui, drop_effect_has_waves(&app.drop_effect))
		other_damage := cursor_damaged || anim_damaged || app_needs_animation(app) || app_gui_wait_ms(app) == 0 || app.composer.sched.force_next || app.composer.sched.damage_pending
		draw, ready := app_frame_ready(app, now, {term = term_dirty, chrome = chrome_dirty}, other_damage)

		// Render only on real change, cursor toggle, or active animation; stay parked otherwise.
		// A window nobody sees waits one frame instead (its damage stays pending for the expose).
		if !app.window_visible && (term_dirty || chrome_dirty || other_damage) {
			time.sleep(HIDDEN_FRAME_MS * time.Millisecond)
		} else if ready {
			frame_start := time.tick_now()
			app_render_frame(app, draw.term, draw.chrome)
			telemetry.telemetry_end_frame(&app.diag.tel, u64(time.tick_since(frame_start)))
			// No target came (surface occluded before or without a window event): pace like a
			// presented frame, and keep trying so the window is drawn as soon as it shows.
			if app.last_frame_acquire_failed do time.sleep(HIDDEN_FRAME_MS * time.Millisecond)
		}

		free_all(context.temp_allocator)
	}
}

// app_attach_session_pane shows session id of peer ("" = this machine) in a
// new pane.
app_attach_session_pane :: proc(app: ^Term_App, id: u32, cols, rows: int, peer := "") -> (u32, bool) {
	if app == nil || id == 0 do return 0, false
	c := &app.clients.local
	if peer != "" {
		if c = client_feat.client_set_open_peer(&app.clients, peer); c == nil {
			fmt.eprintfln("term: no link to peer %s", peer)
			return 0, false
		}
	}
	size := proto.Size_Msg{
		cols   = u16(cols),
		rows   = u16(rows),
		xpixel = u16(f32(cols) * app.layout.metrics.cell_w),
		ypixel = u16(f32(rows) * app.layout.metrics.cell_h),
	}
	sess := client_feat.client_attach(c, {id = id, size = size})
	if sess == nil do return 0, false
	p_term := mux_feat.multiplexer_add_terminal_pane(&app.mux, sess)
	if p_term == 0 {
		client_feat.client_release(c, sess, false)
		return 0, false
	}
	app_bind_session_extensions(app, p_term)
	_ = sess_feat.session_registry_remove(&app.session_reg, id, peer)
	damage.damage_mark_all(&sess.term.damage)
	return p_term, true
}

_main_start_control :: proc(app: ^Term_App) {
	err := app_control_start(app)
	#partial switch err.kind {
	case .None:
	case .Already_Running:
		buf: [256]u8
		at, aerr := rt.control_endpoint(buf[:])
		if aerr.kind != .None {
			fmt.eprintf("term: control socket unavailable (%s)\n", plat_ipc.error_message(aerr))
			os.exit(1)
		}
		reply_buf: [rt.CONTROL_MAX_REPLY]u8
		_, cerr := ctrl_feat.control_request(at, "tab new", reply_buf[:])
		os.exit(0 if cerr.kind == .None else 1)
	case .Unsafe_Path: // $TERM_SESSION_DIR (or the shared dir) is unusable: no other dir to fall back to
		fmt.eprintf("term: cannot use this session dir (%s)\n", err.reason if len(err.reason) > 0 else plat_ipc.error_message(err))
		os.exit(1)
	case:
		reason := err.reason if len(err.reason) > 0 else plat_ipc.error_message(err)
		fmt.eprintf("term: control socket unavailable (%s); running standalone\n", reason)
		app.role = .Standalone
	}
}

main :: proc() {
	if handled, code := client_feat.client_tier_main(os.args); handled do os.exit(code)
	// CLI verbs keep default signals: ^C/SIGTERM end a `termctl read|tell`.
	if handled, code := app_run_control_cli(os.args); handled {
		os.exit(code)
	}
	opts, should_continue := app_parse_cli_args(os.args)
	if !should_continue do return
	_ = signals_block_quit_set() // before SDL or any thread exists

	app := new(Term_App)
	defer free(app)

	app.role = app_resolve_role(opts)
	if app.role == .Primary {
		_main_start_control(app)
	}

	if app.role == .Standalone && !client_feat.client_use_private_session() {
		fmt.eprintln("term: cannot create a private session directory")
		os.exit(1)
	}
	if !app_init(app, opts) {
		fmt.eprintln("Failed to initialize Term application")
		app_destroy(app) // Release whatever was initialized before the failure.
		os.exit(1)
	}
	defer app_destroy(app)

	if opts.window_pos_set && app.window.handle != nil {
		sdl3.SetWindowPosition(app.window.handle, opts.window_pos_x, opts.window_pos_y)
	}

	app_onboarding_check(app)
	app_run(app)
}
