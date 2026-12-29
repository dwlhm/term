package term

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import "vendor:sdl3"
import contract "../../../packages/composer/backend"
import gui "../../../packages/gui"
import ui "../../core/theme"
import tabs_feat "../../features/tabs"

@(test)
test_config_edit_preserves_comments_and_inserts_nested_keys :: proc(t: ^testing.T) {
	source := `// User header comment
{
  // Font comment
  font: {
    size: 13.0, // keep this comment
  },
  scroll_speed: 1.0,
}
`
	edited, ok := config_edit_key_path(source, []string{"font", "size"}, "16.00")
	testing.expect(t, ok)
	testing.expect(t, strings.contains(edited, "// User header comment"))
	testing.expect(t, strings.contains(edited, "// Font comment"))
	testing.expect(t, strings.contains(edited, "16.00, // keep this comment"))
	cfg := new(App_Config, context.temp_allocator)
	parsed := config_parse_json5(cfg, transmute([]byte)edited)
	testing.expect(t, parsed)
	testing.expect_value(t, cfg.font.size, f32(16))

	// Insert a missing nested key inside an existing object.
	edited2, ok2 := config_edit_key_path(edited, []string{"font", "family"}, "\"JetBrains Mono\"")
	testing.expect(t, ok2)
	parsed2 := config_parse_json5(cfg, transmute([]byte)edited2)
	testing.expect(t, parsed2)
	testing.expect_value(t, cfg.font.family, "JetBrains Mono")
	testing.expect_value(t, cfg.font.size, f32(16))

	// Insert a missing parent object cleanly.
	edited3, ok3 := config_edit_key_path(edited2, []string{"drop", "animation"}, "true")
	testing.expect(t, ok3)
	parsed3 := config_parse_json5(cfg, transmute([]byte)edited3)
	testing.expect(t, parsed3)
	testing.expect(t, cfg.drop.animation)
	testing.expect(t, strings.contains(edited3, "// User header comment"))

	// Edit a top-level key.
	edited4, ok4 := config_edit_key_path(edited3, []string{"scroll_speed"}, "2.50")
	testing.expect(t, ok4)
	parsed4 := config_parse_json5(cfg, transmute([]byte)edited4)
	testing.expect(t, parsed4)
	testing.expect_value(t, cfg.scroll_speed, f32(2.5))

	// Empty file.
	edited5, ok5 := config_edit_key_path("", []string{"kitty_super_keys"}, "true")
	testing.expect(t, ok5)
	parsed5 := config_parse_json5(cfg, transmute([]byte)edited5)
	testing.expect(t, parsed5)
	testing.expect(t, cfg.kitty_super_keys)
}

@(test)
test_config_parse_error_line_reports_exact_line :: proc(t: ^testing.T) {
	valid := transmute([]byte)string("{\n  font: { size: 13 },\n}\n")
	testing.expect_value(t, config_parse_error_line(valid), 0)

	broken := transmute([]byte)string("{\n  font: {\n    size: 13,\n    bad: @@@,\n  },\n}\n")
	testing.expect_value(t, config_parse_error_line(broken), 4)
}

@(test)
test_settings_apply_and_reload_toast :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/term-settings-%d.json5", os.get_pid())
	initial := "// keep me\n{\n  font: { size: 13.0 },\n  kitty_super_keys: false,\n}\n"
	testing.expect_value(t, os.write_entire_file(path, initial), nil)
	defer _ = os.remove(path)

	old_env, had_env := os.lookup_env("TERM_CONFIG", context.temp_allocator)
	_ = os.set_env("TERM_CONFIG", path)
	defer {
		if had_env do _ = os.set_env("TERM_CONFIG", old_env)
		else do _ = os.unset_env("TERM_CONFIG")
	}

	app := new(Term_App)
	defer free(app)
	app.start_time = time.now()
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	_, _ = tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "zsh", 1)
	err, _ := config_load(&app.config)
	testing.expect_value(t, err, Config_Load_Error.None)

	// Change font size via Settings result -> persists and preserves comment.
	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Font_Size), step_delta = 2}, persist = true)
	testing.expect_value(t, app.config.font.size, f32(15))
	raw, rerr := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, rerr, nil)
	testing.expect(t, strings.contains(string(raw), "// keep me"))
	reloaded := new(App_Config, context.temp_allocator)
	r_err, _ := config_load(reloaded)
	testing.expect_value(t, r_err, Config_Load_Error.None)
	testing.expect_value(t, reloaded.font.size, f32(15))

	// Valid reload sets "config.json5 reloaded" toast.
	testing.expect(t, app_reload_config(app))
	testing.expect_value(t, string(app.gui.notice.title_buf[:app.gui.notice.title_len]), "config.json5 reloaded")

	// Broken config keeps previous valid config and surfaces line-numbered error toast.
	bad := "{\n  font: { size: 15 },\n  broken: @@@,\n}\n"
	testing.expect_value(t, os.write_entire_file(path, bad), nil)
	testing.expect(t, !app_reload_config(app))
	testing.expect_value(t, app.config.font.size, f32(15))
	testing.expect_value(t, string(app.gui.notice.title_buf[:app.gui.notice.title_len]), "config.json5 error on line 3")
}

@(test)
test_startup_config_error_toast :: proc(t: ^testing.T) {
	// Toast title formatting boundary cases.
	testing.expect_value(t, config_error_toast_title(""), "failed to load configuration")
	testing.expect_value(
		t,
		config_error_toast_title(`config.json5 error on line 14 ("/tmp/config.json5")`),
		"config.json5 error on line 14",
	)
	testing.expect_value(
		t,
		config_error_toast_title("could not create default config file; using built-in defaults"),
		"could not create default config file; using built-in defaults",
	)

	app := new(Term_App)
	defer free(app)
	app.start_time = time.now()
	tabs_feat.tabs_manager_init(&app.tabs_mgr)
	defer tabs_feat.tabs_manager_destroy(&app.tabs_mgr)
	init_tab_id, _ := tabs_feat.tabs_manager_create_tab(&app.tabs_mgr, "Shell", 1)

	// .None is a no-op.
	testing.expect(t, !app_note_config_error(app, .None, "ignored", init_tab_id, already_logged = true))
	testing.expect_value(t, app.gui.notice.seq, u32(0))

	// Startup path attaches a non-blocking in-window toast to init_tab_id.
	shown := app_note_config_error(
		app,
		.Parse_Failed,
		`config.json5 error on line 7 ("/Users/u/.config/term/config.json5")`,
		init_tab_id,
		already_logged = true,
	)
	testing.expect(t, shown)
	testing.expect_value(t, app.gui.notice.tab_id, init_tab_id)
	testing.expect_value(t, string(app.gui.notice.title_buf[:app.gui.notice.title_len]), "config.json5 error on line 7")
	testing.expect(t, app.gui.notice.until >= TAB_NOTICE_TIME)

	// Empty message falls back to default message via active tab lookup (target_tab_id = 0).
	shown_empty := app_note_config_error(app, .Read_Failed, "", already_logged = true)
	testing.expect(t, shown_empty)
	testing.expect_value(t, app.gui.notice.tab_id, init_tab_id)
	testing.expect_value(t, string(app.gui.notice.title_buf[:app.gui.notice.title_len]), "failed to load configuration")
}

@(test)
test_settings_allowed_from_overview_and_peek :: proc(t: ^testing.T) {
	testing.expect(t, .Settings_Toggle in OVERVIEW_SHORTCUTS)
	testing.expect(t, .Settings_Toggle in PEEK_ACTIONS)
}

@(test)
test_settings_program_icons_persist_preview_and_reset :: proc(t: ^testing.T) {
	saved := _save_backend()
	_bind_fake()
	defer _restore_backend(saved)

	pid := os.get_pid()
	cfg_path := fmt.tprintf("/tmp/term-settings-icons-%d.json5", pid)
	png_path := fmt.tprintf("/tmp/term-settings-icon-%d.png", pid)
	bad_path := fmt.tprintf("/tmp/term-settings-bad-%d.png", pid)
	defer {
		_ = os.remove(cfg_path)
		_ = os.remove(png_path)
		_ = os.remove(bad_path)
	}

	initial := "// keep icon comment\n{\n  font: { size: 13.0 },\n}\n"
	testing.expect_value(t, os.write_entire_file(cfg_path, initial), nil)
	valid_png := [?]u8{
		0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
		0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
		0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
		0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89,
		0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, 0x54,
		0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, 0x05,
		0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4,
		0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
		0xAE, 0x42, 0x60, 0x82,
	}
	testing.expect_value(t, os.write_entire_file(png_path, valid_png[:]), nil)
	testing.expect_value(t, os.write_entire_file(bad_path, []u8{0, 1, 2}), nil)

	old_env, had_env := os.lookup_env("TERM_CONFIG", context.temp_allocator)
	_ = os.set_env("TERM_CONFIG", cfg_path)
	defer {
		if had_env do _ = os.set_env("TERM_CONFIG", old_env)
		else do _ = os.unset_env("TERM_CONFIG")
	}

	app := new(Term_App)
	defer free(app)
	testing.expect(t, program_icon_store_init(&app.gui.icons, contract.Gpu_Device(rawptr(uintptr(1))), contract.Gpu_Queue(rawptr(uintptr(2)))))
	defer program_icon_store_destroy(&app.gui.icons)
	err, _ := config_load(&app.config)
	testing.expect_value(t, err, Config_Load_Error.None)

	// Before override: preview resolves to Tier 3 built-in icon.
	builtin_ref := program_icon_preview_for_name(&app.gui.icons, "nvim")
	testing.expect_value(t, builtin_ref.key, ICON_KEY_BIT | (BUILTIN_ICON_KEY_BASE + u64(Builtin_Icon_Kind.Neovim)))

	// Invalid image is rejected without touching config.
	bad_ok, _ := icon_picker_apply(app, "nvim", bad_path, persist = true)
	testing.expect(t, !bad_ok, "reject corrupt image")
	testing.expect_value(t, app.config.program_icons_cfg.count, 0)

	// Valid pick updates config, preserves comments in config.json5, and switches preview to Tier 1.
	pick_ok, pick_err := icon_picker_apply(app, "nvim", png_path, persist = true)
	testing.expectf(t, pick_ok, "valid pick failed: %s", pick_err)
	user_ref := program_icon_preview_for_name(&app.gui.icons, "nvim")
	testing.expect_value(t, user_ref.key, ICON_KEY_BIT | USER_ICON_KEY_BASE)

	raw, rerr := os.read_entire_file(cfg_path, context.temp_allocator)
	testing.expect_value(t, rerr, nil)
	testing.expect(t, strings.contains(string(raw), "// keep icon comment"))
	reloaded := new(App_Config, context.temp_allocator)
	r_err, _ := config_load(reloaded)
	testing.expect_value(t, r_err, Config_Load_Error.None)
	got_p, got_ok := user_icon_path_for(&reloaded.program_icons_cfg, "nvim")
	testing.expect(t, got_ok && got_p == png_path, "persisted path reloads cleanly")

	// Render Settings modal on section 4 (Program Icons): shows Change… for nvim + Choose… for presets + image previews.
	u: gui.Ui
	ui_cfg := gui.DEFAULT_CONFIG
	ui_cfg.measure_text = proc(_: rawptr, text: string, size: f32) -> [2]f32 { return {f32(len(text)) * 7, size * 1.2} }
	testing.expect_value(t, gui.init(&u, ui_cfg), nil)
	defer gui.destroy(&u)
	app.settings.open = true
	app.settings.anim.t = 1
	app.settings.active_section = 4
	gui.frame_begin(&u, 1000, 700, 0)
	_, shown := gui_settings_build(&u, &app.settings, &app.config, &app.gui.icons)
	gui.frame_end(&u)
	testing.expect(t, shown)
	saw_change, saw_choose, saw_user_img, saw_builtin_img := false, false, false, false
	for c in gui.commands(&u) {
		if c.kind == .Text {
			if c.text == "Change…" do saw_change = true
			if c.text == "Choose…" do saw_choose = true
		}
		if c.kind == .Image {
			if c.image == user_ref do saw_user_img = true
			if (c.image.key & ~ICON_KEY_BIT) >= BUILTIN_ICON_KEY_BASE do saw_builtin_img = true
		}
	}
	testing.expect(t, saw_change && saw_choose, "shows Change… for override and Choose… for presets")
	testing.expect(t, saw_user_img && saw_builtin_img, "previews both user and built-in icons")

	// Clicking Reset on nvim removes override from config.json5 and restores Tier 3 preview.
	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Icon_User_Base), reset_clicked = true}, persist = true)
	testing.expect_value(t, app.config.program_icons_cfg.count, 0)
	testing.expect_value(t, program_icon_preview_for_name(&app.gui.icons, "nvim"), builtin_ref)
	r_err2, _ := config_load(reloaded)
	testing.expect_value(t, r_err2, Config_Load_Error.None)
	testing.expect_value(t, reloaded.program_icons_cfg.count, 0)
}

@(test)
test_settings_esc_closes_after_icon_pick_and_focus_loss :: proc(t: ^testing.T) {
	saved := _save_backend()
	_bind_fake()
	defer _restore_backend(saved)

	app := new(Term_App)
	defer free(app)
	testing.expect(t, gui_host_init(&app.gui, contract.Gpu_Device(rawptr(uintptr(1))), contract.Gpu_Queue(rawptr(uintptr(2))), .BGRA8_Unorm, {1000, 700}, 1))
	defer gui_host_destroy(&app.gui)
	app.gui.settings = &app.settings
	app.gui.config = &app.config
	app.settings.open = true
	app.settings.anim.t = 1
	app.settings.active_section = 4

	// Render one frame so Settings modal is active in gui.
	_ = gui_host_frame(&app.gui, 0, false)
	testing.expect(t, gui.modal_active(&app.gui.ui), "settings modal active")

	// Simulate focus loss while native NSOpenPanel is open, plus transient ui.focus = 0.
	app.gui.left_sent = true
	app.gui.buttons = {1}
	gui_host_on_focus_lost(&app.gui)
	testing.expect(t, !app.gui.left_sent && app.gui.buttons == {}, "focus loss clears latches")
	app.gui.ui.focus = 0

	// Pressing plain Esc closes Settings immediately even when ui.focus was cleared.
	esc := sdl3.Event{key = {type = .KEY_DOWN, key = sdl3.K_ESCAPE, scancode = .ESCAPE, down = true}}
	testing.expect(t, gui_host_event(&app.gui, &esc, false), "gui consumes Esc")
	testing.expect(t, app.gui.settings_has_res && app.gui.settings_res.close, "settings close queued")
	settings_apply_result(app, app.gui.settings_res, persist = false)
	testing.expect(t, !app.settings.open, "settings closed")
}

@(test)
test_settings_theme_mode_cycle_reset_and_persist :: proc(t: ^testing.T) {
	defer theme_apply(ui.TERMINAL_THEME_DEFAULT)
	tmp_path := fmt.tprintf("/tmp/term-settings-theme-%d.json5", os.get_pid())
	defer _ = os.remove(tmp_path)
	testing.expect(t, os.write_entire_file(tmp_path, "// keep theme comment\n{\n  font: { size: 13.0 },\n}\n") == nil)

	prev_env := os.get_env("TERM_CONFIG", context.temp_allocator)
	_ = os.set_env("TERM_CONFIG", tmp_path)
	defer {
		if len(prev_env) > 0 do _ = os.set_env("TERM_CONFIG", prev_env)
		else do _ = os.unset_env("TERM_CONFIG")
	}

	app := new(Term_App)
	defer free(app)
	config_init_default(&app.config)

	// Cycle System -> Dark -> Light -> System
	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Theme_Mode), choice_cycled = true}, persist = true)
	testing.expect_value(t, app.config.theme.mode, "dark")
	testing.expect_value(t, ui.active_scheme, ui.Color_Scheme.Dark)

	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Theme_Mode), choice_cycled = true}, persist = true)
	testing.expect_value(t, app.config.theme.mode, "light")
	testing.expect_value(t, ui.active_scheme, ui.Color_Scheme.Light)
	testing.expect_value(t, ui.terminal_theme.background, ui.TERMINAL_THEME_LIGHT.background)

	raw, rerr := os.read_entire_file(tmp_path, context.temp_allocator)
	testing.expect_value(t, rerr, nil)
	testing.expect(t, strings.contains(string(raw), "// keep theme comment"), "comments preserved")
	reloaded := new(App_Config, context.temp_allocator)
	r_err, _ := config_load(reloaded)
	testing.expect_value(t, r_err, Config_Load_Error.None)
	testing.expect_value(t, config_resolve_theme_mode(reloaded), ui.Theme_Mode.Light)

	// Reset restores system.
	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Theme_Mode), reset_clicked = true}, persist = true)
	testing.expect_value(t, app.config.theme.mode, "system")
	r_err2, _ := config_load(reloaded)
	testing.expect_value(t, r_err2, Config_Load_Error.None)
	testing.expect_value(t, config_resolve_theme_mode(reloaded), ui.Theme_Mode.System)
}
