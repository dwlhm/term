package term

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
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
	cfg, parsed := config_parse_json5(transmute([]byte)edited)
	testing.expect(t, parsed)
	testing.expect_value(t, cfg.font.size, f32(16))

	// Insert a missing nested key inside an existing object.
	edited2, ok2 := config_edit_key_path(edited, []string{"font", "family"}, "\"JetBrains Mono\"")
	testing.expect(t, ok2)
	cfg2, parsed2 := config_parse_json5(transmute([]byte)edited2)
	testing.expect(t, parsed2)
	testing.expect_value(t, cfg2.font.family, "JetBrains Mono")
	testing.expect_value(t, cfg2.font.size, f32(16))

	// Insert a missing parent object cleanly.
	edited3, ok3 := config_edit_key_path(edited2, []string{"drop", "animation"}, "true")
	testing.expect(t, ok3)
	cfg3, parsed3 := config_parse_json5(transmute([]byte)edited3)
	testing.expect(t, parsed3)
	testing.expect(t, cfg3.drop.animation)
	testing.expect(t, strings.contains(edited3, "// User header comment"))

	// Edit a top-level key.
	edited4, ok4 := config_edit_key_path(edited3, []string{"scroll_speed"}, "2.50")
	testing.expect(t, ok4)
	cfg4, parsed4 := config_parse_json5(transmute([]byte)edited4)
	testing.expect(t, parsed4)
	testing.expect_value(t, cfg4.scroll_speed, f32(2.5))

	// Empty file.
	edited5, ok5 := config_edit_key_path("", []string{"kitty_super_keys"}, "true")
	testing.expect(t, ok5)
	cfg5, parsed5 := config_parse_json5(transmute([]byte)edited5)
	testing.expect(t, parsed5)
	testing.expect(t, cfg5.kitty_super_keys)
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
	cfg, err, _ := config_load()
	testing.expect_value(t, err, Config_Load_Error.None)
	app.config = cfg

	// Change font size via Settings result -> persists and preserves comment.
	settings_apply_result(app, {row_id = u64(Settings_Row_Id.Font_Size), step_delta = 2}, persist = true)
	testing.expect_value(t, app.config.font.size, f32(15))
	raw, rerr := os.read_entire_file(path, context.temp_allocator)
	testing.expect_value(t, rerr, nil)
	testing.expect(t, strings.contains(string(raw), "// keep me"))
	reloaded, r_err, _ := config_load()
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
test_settings_allowed_from_overview_and_peek :: proc(t: ^testing.T) {
	testing.expect(t, .Settings_Toggle in OVERVIEW_SHORTCUTS)
	testing.expect(t, .Settings_Toggle in PEEK_ACTIONS)
}
