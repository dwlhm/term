package term

// Behavioral tests for theme color config parsing & resolution.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import ui "../../core/theme"

@test
test_config_parse_hex_color :: proc(t: ^testing.T) {
	c, ok := _config_parse_hex_color("#245238")
	testing.expect(t, ok, "valid #RRGGBB must parse")
	testing.expect(t, abs(c[0] - 0.141) < 0.005, "red channel")
	testing.expect(t, abs(c[1] - 0.322) < 0.005, "green channel")
	testing.expect(t, abs(c[2] - 0.220) < 0.005, "blue channel")

	// Without the leading '#' and with surrounding whitespace.
	c2, ok2 := _config_parse_hex_color("  612926 ")
	testing.expect(t, ok2, "bare RRGGBB must parse")
	testing.expect(t, abs(c2[0] - 0.380) < 0.005)
	testing.expect(t, abs(c2[1] - 0.161) < 0.005)
	testing.expect(t, abs(c2[2] - 0.149) < 0.005)

	_, ok_bad := _config_parse_hex_color("not-a-color")
	testing.expect(t, !ok_bad, "malformed strings must be rejected")
}

@test
test_config_resolve_hyperlink_colors :: proc(t: ^testing.T) {
	// No config -> built-in theme tokens.
	openable, blocked := config_resolve_hyperlink_colors(nil)
	testing.expect_value(t, openable, ui.COLOR_HYPERLINK_OPENABLE_BG)
	testing.expect_value(t, blocked, ui.COLOR_HYPERLINK_BLOCKED_BG)

	// Configured colors win.
	cfg: App_Config
	config_init_default(&cfg)
	cfg.theme.hyperlink_openable_bg = "#010203"
	cfg.theme.hyperlink_blocked_bg = "#0A0B0C"
	openable, blocked = config_resolve_hyperlink_colors(&cfg)
	testing.expect(t, abs(openable[0] - 1.0/255.0) < 0.005)
	testing.expect(t, abs(blocked[2] - 12.0/255.0) < 0.005)

	// Malformed value falls back to the theme token.
	cfg.theme.hyperlink_openable_bg = "bogus"
	openable, _ = config_resolve_hyperlink_colors(&cfg)
	testing.expect_value(t, openable, ui.COLOR_HYPERLINK_OPENABLE_BG)
}

@test
test_config_json5_comments_and_trailing_commas :: proc(t: ^testing.T) {
	json5_content := `
	// Term Configuration File with JSON5 extensions
	{
		window: {
			width: 1400,
			height: 900,
			blur: true, // trailing comma allowed
		},
		font: {
			family: "Menlo",
			size: 15.5,
		},
		theme: {
			background: "#1e1e2e",
			foreground: "#cdd6f4",
			palette: [
				"#000000", "#f38ba8", "#a6e3a1", "#f9e2af",
				"#89b4fa", "#f5c2e7", "#94e2d5", "#bac2de",
				"#585b70", "#f38ba8", "#a6e3a1", "#f9e2af",
				"#89b4fa", "#f5c2e7", "#94e2d5", "#a6adc8",
			],
		},
	}
	`
	cfg: App_Config
	ok := config_parse_json5(&cfg, transmute([]byte)json5_content)
	testing.expect(t, ok, "JSON5 config with comments and trailing commas must parse successfully")
	testing.expect_value(t, cfg.window.width, 1400)
	testing.expect_value(t, cfg.window.height, 900)
	testing.expect_value(t, cfg.font.size, 15.5)
	testing.expect_value(t, cfg.font.family, "Menlo")
	testing.expect_value(t, cfg.theme.background, "#1e1e2e")
	testing.expect_value(t, cfg.theme.foreground, "#cdd6f4")

	// Verify theme palette resolution
	theme, changed := config_resolve_terminal_theme(&cfg)
	testing.expect(t, changed, "theme overrides must be detected")
	testing.expect_value(t, theme.background, [3]u8{0x1e, 0x1e, 0x2e})
	testing.expect_value(t, theme.foreground, [3]u8{0xcd, 0xd6, 0xf4})
}

@test
test_config_font_resolution :: proc(t: ^testing.T) {
	cfg: App_Config
	config_init_default(&cfg)
	cfg.font.family = "Menlo"
	path, ok := config_resolve_font_path(&cfg)
	when ODIN_OS == .Darwin {
		testing.expect(t, ok, "Menlo must resolve to file path on macOS")
		testing.expect(t, len(path) > 0)
	}
}

@test
test_config_drop_animation_resolution :: proc(t: ^testing.T) {
	// 1. Nil config falls back to default disabled (false)
	testing.expect(t, !config_resolve_drop_animation(nil), "nil config must default to disabled drop animation")

	// 2. Default config is disabled (false)
	cfg_def: App_Config
	config_init_default(&cfg_def)
	testing.expect(t, !config_resolve_drop_animation(&cfg_def), "config_init_default must have drop animation disabled")

	// 3. Flat drop_animation: true in JSON5
	json_flat_true := `{ drop_animation: true }`
	cfg_flat_true: App_Config
	ok1 := config_parse_json5(&cfg_flat_true, transmute([]byte)json_flat_true)
	testing.expect(t, ok1, "flat JSON5 must parse")
	testing.expect(t, config_resolve_drop_animation(&cfg_flat_true), "flat drop_animation: true must resolve enabled")

	// 4. Flat drop_animation: false in JSON5
	json_flat_false := `{ drop_animation: false }`
	cfg_flat_false: App_Config
	ok2 := config_parse_json5(&cfg_flat_false, transmute([]byte)json_flat_false)
	testing.expect(t, ok2, "flat JSON5 must parse")
	testing.expect(t, !config_resolve_drop_animation(&cfg_flat_false), "flat drop_animation: false must resolve disabled")

	// 5. Nested drop: { animation: true } in JSON5
	json_nested_true := `{ drop: { animation: true } }`
	cfg_nested_true: App_Config
	ok3 := config_parse_json5(&cfg_nested_true, transmute([]byte)json_nested_true)
	testing.expect(t, ok3, "nested JSON5 must parse")
	testing.expect(t, config_resolve_drop_animation(&cfg_nested_true), "nested drop.animation: true must resolve enabled")

	// 6. Nested drop: { animation: false } in JSON5
	json_nested_false := `{ drop: { animation: false } }`
	cfg_nested_false: App_Config
	ok4 := config_parse_json5(&cfg_nested_false, transmute([]byte)json_nested_false)
	testing.expect(t, ok4, "nested JSON5 must parse")
	testing.expect(t, !config_resolve_drop_animation(&cfg_nested_false), "nested drop.animation: false must resolve disabled")

	// 7. Empty JSON5 config
	json_empty := `{}`
	cfg_empty: App_Config
	ok5 := config_parse_json5(&cfg_empty, transmute([]byte)json_empty)
	testing.expect(t, ok5, "empty JSON5 must parse")
	testing.expect(t, !config_resolve_drop_animation(&cfg_empty), "empty JSON5 config must default to disabled drop animation")
}

@test
test_config_pane_opacity_resolution :: proc(t: ^testing.T) {
	// 1. Nil config falls back to default based on blur
	testing.expect_value(t, config_resolve_pane_opacity(nil, -1.0, false), DEFAULT_PANE_OPACITY_SOLID)
	testing.expect_value(t, config_resolve_pane_opacity(nil, -1.0, true), DEFAULT_PANE_OPACITY_BLUR)

	// 2. Fall back to window_opacity if pane_opacity is unset
	testing.expect_value(t, config_resolve_pane_opacity(nil, 0.65, false), f32(0.65))

	// 3. Flat pane_opacity in JSON5
	json_flat := `{ pane_opacity: 0.72 }`
	cfg_flat: App_Config
	ok1 := config_parse_json5(&cfg_flat, transmute([]byte)json_flat)
	testing.expect(t, ok1, "flat JSON5 must parse")
	testing.expect(t, abs(config_resolve_pane_opacity(&cfg_flat) - 0.72) < 0.001, "flat pane_opacity must resolve to 0.72")

	// 4. Nested pane: { opacity: 0.88 } in JSON5
	json_nested := `{ pane: { opacity: 0.88 } }`
	cfg_nested: App_Config
	ok2 := config_parse_json5(&cfg_nested, transmute([]byte)json_nested)
	testing.expect(t, ok2, "nested JSON5 must parse")
	testing.expect(t, abs(config_resolve_pane_opacity(&cfg_nested) - 0.88) < 0.001, "nested pane.opacity must resolve to 0.88")

	// 5. Nested pane.opacity takes precedence over flat pane_opacity
	json_both := `{ pane_opacity: 0.50, pane: { opacity: 0.85 } }`
	cfg_both: App_Config
	ok3 := config_parse_json5(&cfg_both, transmute([]byte)json_both)
	testing.expect(t, ok3, "both JSON5 must parse")
	testing.expect(t, abs(config_resolve_pane_opacity(&cfg_both) - 0.85) < 0.001, "nested pane.opacity must take precedence")

	// 6. CLI argument parsing for --pane-opacity
	args := []string{"term", "--pane-opacity", "0.78"}
	opts, cont := app_parse_cli_args(args)
	testing.expect(t, cont, "cli parse must continue")
	testing.expect(t, abs(opts.pane_opacity_override - 0.78) < 0.001, "CLI --pane-opacity must parse to 0.78")

	// 7. Fallback to config window.opacity when pane.opacity is unset
	json_win := `{ window: { opacity: 0.60 } }`
	cfg_win: App_Config
	ok_win := config_parse_json5(&cfg_win, transmute([]byte)json_win)
	testing.expect(t, ok_win, "window.opacity JSON5 must parse")
	testing.expect(t, abs(config_resolve_pane_opacity(&cfg_win) - 0.60) < 0.001, "must fall back to window.opacity when pane.opacity unset")
}

@test
test_default_config_template_parsing :: proc(t: ^testing.T) {
	cfg: App_Config
	ok := config_parse_json5(&cfg, transmute([]byte)DEFAULT_CONFIG_JSON5)
	testing.expect(t, ok, "default config template must parse as valid JSON5")

	w, h := config_resolve_window_dimensions(&cfg)
	testing.expect_value(t, w, 1280)
	testing.expect_value(t, h, 800)

	pad_x, pad_y := config_resolve_padding(&cfg)
	testing.expect(t, abs(pad_x - 4.0) < 0.001, "pad_x must be 4.0")
	testing.expect(t, abs(pad_y - 4.0) < 0.001, "pad_y must be 4.0")

	pane_op := config_resolve_pane_opacity(&cfg, -1.0, true)
	testing.expect(t, abs(pane_op - 0.45) < 0.001, "pane_opacity must resolve to 0.45")

	font_sz := config_resolve_font_size(&cfg)
	testing.expect(t, abs(font_sz - 13.0) < 0.001, "font_size must resolve to 13.0")

	testing.expect_value(t, config_resolve_scroll_multiplier(&cfg), 1.0)
	testing.expect_value(t, config_resolve_drop_animation(&cfg), false)
	testing.expect_value(t, config_resolve_shell_integration(&cfg), true)
	testing.expect_value(t, config_resolve_kitty_super_keys(&cfg), false)
}

@test
test_config_kitty_super_keys_resolution :: proc(t: ^testing.T) {
	testing.expect(t, !config_resolve_kitty_super_keys(nil), "nil config defaults to false")
	cfg_def: App_Config
	config_init_default(&cfg_def)
	testing.expect(t, !config_resolve_kitty_super_keys(&cfg_def), "default config disables kitty_super_keys")

	cfg_on: App_Config
	ok1 := config_parse_json5(&cfg_on, transmute([]byte)string(`{ kitty_super_keys: true }`))
	testing.expect(t, ok1, "JSON5 kitty_super_keys: true parses")
	testing.expect(t, config_resolve_kitty_super_keys(&cfg_on), "kitty_super_keys: true enables it")

	cfg_empty: App_Config
	ok2 := config_parse_json5(&cfg_empty, transmute([]byte)string(`{}`))
	testing.expect(t, ok2, "empty JSON5 parses")
	testing.expect(t, !config_resolve_kitty_super_keys(&cfg_empty), "omitted kitty_super_keys defaults to false")
}

@test
test_config_shell_integration_resolution :: proc(t: ^testing.T) {
	testing.expect(t, config_resolve_shell_integration(nil), "nil config defaults to enabled")
	cfg_def: App_Config
	config_init_default(&cfg_def)
	testing.expect(t, config_resolve_shell_integration(&cfg_def), "default config enables shell_integration")

	cfg_off: App_Config
	ok1 := config_parse_json5(&cfg_off, transmute([]byte)string(`{ shell_integration: false }`))
	testing.expect(t, ok1, "JSON5 shell_integration: false parses")
	testing.expect(t, !config_resolve_shell_integration(&cfg_off), "shell_integration: false disables it")

	cfg_empty: App_Config
	ok2 := config_parse_json5(&cfg_empty, transmute([]byte)string(`{}`))
	testing.expect(t, ok2, "empty JSON5 parses")
	testing.expect(t, config_resolve_shell_integration(&cfg_empty), "omitted shell_integration defaults to true")
}

@test
test_config_ensure_default_file :: proc(t: ^testing.T) {
	test_dir := fmt.tprintf("/tmp/test_term_config_auto_init-%d", os.get_pid())
	test_file := fmt.tprintf("%s/config.json5", test_dir)
	_ = os.remove(test_file)
	_ = os.remove(test_dir)

	path, ok := config_ensure_default_file(test_dir)
	testing.expect(t, ok, "config_ensure_default_file must succeed")
	testing.expect_value(t, path, test_file)
	testing.expect(t, os.is_file(test_file), "config.json5 must exist on disk")

	// Verify idempotency: calling again should succeed without error
	path2, ok2 := config_ensure_default_file(test_dir)
	testing.expect(t, ok2, "second call must succeed")
	testing.expect_value(t, path2, test_file)

	// Clean up
	_ = os.remove(test_file)
	_ = os.remove(test_dir)
}

@test
test_config_load_reports_parse_and_read_errors :: proc(t: ^testing.T) {
	prev_env, had_env := os.lookup_env("TERM_CONFIG", context.temp_allocator)
	defer {
		if had_env {
			_ = os.set_env("TERM_CONFIG", prev_env)
		} else {
			_ = os.unset_env("TERM_CONFIG")
		}
	}

	// 0. Nil target fails cleanly without crashing.
	testing.expect(t, !config_parse_json5(nil, transmute([]byte)string(`{}`)))
	nil_err, _ := config_load(nil)
	testing.expect(t, nil_err != .None)

	// 1. Invalid JSON5 returns Parse_Failed with a diagnostic naming the file and resets cfg to defaults.
	bad_path := fmt.tprintf("/tmp/test_term_bad_cfg-%d.json5", os.get_pid())
	_ = os.write_entire_file(bad_path, "{ font: { size: [unterminated ")
	defer _ = os.remove(bad_path)
	_ = os.set_env("TERM_CONFIG", bad_path)

	bad_cfg: App_Config
	bad_cfg.font.size = 99
	err, msg := config_load(&bad_cfg)
	testing.expect_value(t, err, Config_Load_Error.Parse_Failed)
	testing.expect(t, strings.contains(msg, bad_path), "parse error message must name the config path")
	testing.expect_value(t, bad_cfg.font.size, f32(0))

	// 2. Valid JSON5 returns None and empty message.
	ok_path := fmt.tprintf("/tmp/test_term_ok_cfg-%d.json5", os.get_pid())
	_ = os.write_entire_file(ok_path, "{ font: { size: 18 } }\n")
	defer _ = os.remove(ok_path)
	_ = os.set_env("TERM_CONFIG", ok_path)

	cfg: App_Config
	ok_err, ok_msg := config_load(&cfg)
	testing.expect_value(t, ok_err, Config_Load_Error.None)
	testing.expect_value(t, ok_msg, "")
	testing.expect_value(t, cfg.font.size, f32(18))
}
