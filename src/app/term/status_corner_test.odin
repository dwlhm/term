package term

// Status corners per program: lookup, set, reset, and their place in config.json5.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import gui_widgets "../../../packages/gui/widgets"

@(private = "file")
_parse :: proc(t: ^testing.T, source: string, loc := #caller_location) -> ^App_Config {
	cfg := new(App_Config, context.temp_allocator)
	ok := config_parse_json5(cfg, transmute([]byte)source)
	testing.expectf(t, ok, "must parse:\n%s", source, loc = loc)
	return cfg
}

@(private = "file")
_temp_file :: proc(name: string) -> string {
	return fmt.tprintf("/tmp/test_term_status_corner_%s-%d.json5", name, os.get_pid())
}

@(private = "file")
_read :: proc(t: ^testing.T, path: string, loc := #caller_location) -> string {
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, err == nil, "read back", loc = loc)
	return string(data)
}

@(test)
test_status_corner_lookup_set_and_reset :: proc(t: ^testing.T) {
	testing.expect_value(t, status_corner_for_program(nil, "tmux"), Status_Corner.Top_Right)
	cfg: App_Config
	config_init_default(&cfg)
	testing.expect_value(t, status_corner_for_program(&cfg, "tmux"), Status_Corner.Top_Right)

	testing.expect(t, status_corner_set_program(&cfg, "tmux", .Bottom_Right))
	testing.expect(t, status_corner_set_program(&cfg, "nvim", .Bottom_Left))
	testing.expect(t, status_corner_set_program(&cfg, "htop", .Hidden))
	testing.expect_value(t, status_corner_for_program(&cfg, "tmux"), Status_Corner.Bottom_Right)
	testing.expect_value(t, status_corner_for_program(&cfg, "nvim"), Status_Corner.Bottom_Left)
	testing.expect_value(t, status_corner_for_program(&cfg, "htop"), Status_Corner.Hidden)
	testing.expect_value(t, status_corner_for_program(&cfg, "tmu"), Status_Corner.Top_Right)
	testing.expect_value(t, status_corner_for_program(&cfg, ""), Status_Corner.Top_Right)

	testing.expect(t, status_corner_set_program(&cfg, "tmux", .Top_Left), "a second choice replaces the first")
	testing.expect_value(t, cfg.status_corner_programs.count, 3)
	testing.expect_value(t, status_corner_for_program(&cfg, "tmux"), Status_Corner.Top_Left)

	cfg.status_corner_default = .Bottom_Left
	testing.expect(t, status_corner_reset_program(&cfg, "htop"))
	testing.expect(t, !status_corner_reset_program(&cfg, "htop"), "there is nothing left to reset")
	testing.expect_value(t, status_corner_for_program(&cfg, "htop"), Status_Corner.Bottom_Left)
	testing.expect_value(t, status_corner_for_program(&cfg, "tmux"), Status_Corner.Top_Left)
	testing.expect_value(t, cfg.status_corner_programs.count, 2)
}

@(test)
test_status_corner_rejects_names_it_cannot_keep :: proc(t: ^testing.T) {
	cfg: App_Config
	config_init_default(&cfg)
	testing.expect(t, !status_corner_set_program(nil, "tmux", .Top_Left))
	testing.expect(t, !status_corner_set_program(&cfg, "", .Top_Left))
	testing.expect(t, !status_corner_set_program(&cfg, "\xff", .Top_Left), "not UTF-8")
	longest := strings.repeat("x", STATUS_CORNER_NAME_BYTES, context.temp_allocator)
	testing.expect(t, status_corner_set_program(&cfg, longest, .Top_Left))
	testing.expect(t, !status_corner_set_program(&cfg, strings.concatenate({longest, "x"}, context.temp_allocator), .Top_Left))

	for i in 1 ..< STATUS_CORNER_MAX_PROGRAMS {
		testing.expect(t, status_corner_set_program(&cfg, fmt.tprintf("p%d", i), .Hidden))
	}
	testing.expect(t, !status_corner_set_program(&cfg, "one more", .Top_Left), "the list is full")
	testing.expect(t, status_corner_set_program(&cfg, "p1", .Top_Left), "but a known name still changes")
	testing.expect_value(t, status_corner_for_program(&cfg, "p1"), Status_Corner.Top_Left)
	testing.expect_value(t, status_corner_for_program(&cfg, longest), Status_Corner.Top_Left)
}

@(test)
test_status_corner_anchor_is_always_visible :: proc(t: ^testing.T) {
	cfg: App_Config
	config_init_default(&cfg)
	cfg.status_corner_default = .Bottom_Left
	testing.expect_value(t, status_corner_anchor(&cfg, .Top_Left), gui_widgets.Corner.Top_Left)
	testing.expect_value(t, status_corner_anchor(&cfg, .Hidden), gui_widgets.Corner.Bottom_Left)
	cfg.status_corner_default = .Hidden
	testing.expect_value(t, status_corner_anchor(&cfg, .Hidden), gui_widgets.Corner.Top_Right)
	testing.expect_value(t, status_corner_anchor(nil, .Hidden), gui_widgets.Corner.Top_Right)
	for corner in gui_widgets.Corner {
		testing.expect_value(t, status_corner_anchor(&cfg, status_corner_from_anchor(corner)), corner)
	}
}

@(test)
test_status_corner_reads_the_config :: proc(t: ^testing.T) {
	cfg := _parse(t, `{ font: { size: 15 }, status_corner: { default: "top-left", programs: { tmux: "bottom-right", "nvim": "bottom-left", htop: "hidden" } } }`)
	testing.expect_value(t, cfg.status_corner_default, Status_Corner.Top_Left)
	testing.expect_value(t, status_corner_for_program(cfg, "tmux"), Status_Corner.Bottom_Right)
	testing.expect_value(t, status_corner_for_program(cfg, "nvim"), Status_Corner.Bottom_Left)
	testing.expect_value(t, status_corner_for_program(cfg, "htop"), Status_Corner.Hidden)
	testing.expect_value(t, status_corner_for_program(cfg, "zsh"), Status_Corner.Top_Left)
	testing.expect(t, cfg.status_corner.programs == nil, "nothing points to the parser's memory")

	// A corner that does not exist costs only itself.
	cfg = _parse(t, `{ font: { size: 15 }, status_corner: { default: "middle", programs: { tmux: "bottom", nvim: "top-left" } } }`)
	testing.expect_value(t, cfg.font.size, f32(15))
	testing.expect_value(t, cfg.status_corner_default, Status_Corner.Top_Right)
	testing.expect_value(t, status_corner_for_program(cfg, "tmux"), Status_Corner.Top_Right)
	testing.expect_value(t, status_corner_for_program(cfg, "nvim"), Status_Corner.Top_Left)

	cfg = _parse(t, `{}`)
	testing.expect_value(t, cfg.status_corner_default, Status_Corner.Top_Right)
	testing.expect_value(t, cfg.status_corner_programs.count, 0)
}

@(test)
test_status_corner_config_edit_round_trips :: proc(t: ^testing.T) {
	want: App_Config
	config_init_default(&want)
	want.status_corner_default = .Bottom_Left
	NAMES :: [?]string{"tmux", `we"ird\name`, "café", "a b"}
	for name in NAMES do testing.expect(t, status_corner_set_program(&want, name, .Hidden))

	sources := [?]string {
		"",
		"{}",
		"{ font: { size: 15 } }",
		"{ font: { size: 15 }, }",
		"{\n  font: { size: 15 } // no comma, and a } here\n}\n",
		"// status_corner: { }\n{\n  font: { size: 15 },\n  /* end */\n}\n// after\n",
		"{\n  status_corner: { default: \"hidden\", programs: { old: \"top-left\" } }, // mine\n  font: { size: 15 },\n}\n",
		"{ font: { size: 15 }, \"status_corner\": {} }",
		"{ drop: { status_corner: { default: \"hidden\" } }, font: { size: 15 } }",
	}
	for source in sources {
		edited, ok := status_corner_config_edit(source, &want)
		if !testing.expectf(t, ok, "edit:\n%s", source) do continue
		got := _parse(t, edited)
		testing.expect_value(t, got.status_corner_default, Status_Corner.Bottom_Left)
		testing.expect_value(t, got.status_corner_programs, want.status_corner_programs)
		if strings.contains(source, "size: 15") do testing.expect_value(t, got.font.size, f32(15))
		again, _ := status_corner_config_edit(edited, &want)
		testing.expect_value(t, again, edited)
	}
	for source in ([?]string{"[1]", "{ font: ", "nonsense"}) {
		_, ok := status_corner_config_edit(source, &want)
		testing.expectf(t, !ok, "%q is not a config", source)
	}
}

@(test)
test_status_corner_save_keeps_the_rest_of_the_file :: proc(t: ^testing.T) {
	path := _temp_file("save")
	defer _ = os.remove(path)
	original := DEFAULT_CONFIG_JSON5
	testing.expect(t, os.write_entire_file(path, original) == nil)
	block := strings.index(original, "status_corner: {")
	block_end := strings.index(original, "  // Optional theme overrides")
	testing.expect(t, block > 0 && block_end > block, "the template has the setting")

	testing.expect_value(t, status_corner_save(path, "tmux", .Bottom_Right), "")
	testing.expect_value(t, status_corner_save(path, "htop", .Hidden), "")
	testing.expect_value(t, status_corner_save(path, "", .Top_Left), "")
	saved := _read(t, path)
	testing.expect(t, strings.has_prefix(saved, original[:block]), "what is before it stays, comments too")
	testing.expect(t, strings.has_suffix(saved, original[block_end:]), "and what is after it")
	cfg := _parse(t, saved)
	testing.expect_value(t, cfg.status_corner_default, Status_Corner.Top_Left)
	testing.expect_value(t, status_corner_for_program(cfg, "tmux"), Status_Corner.Bottom_Right)
	testing.expect_value(t, status_corner_for_program(cfg, "htop"), Status_Corner.Hidden)

	testing.expect_value(t, status_corner_save(path, "tmux", nil), "")
	testing.expect_value(t, status_corner_save(path, "htop", nil), "")
	testing.expect_value(t, status_corner_save(path, "", nil), "")
	testing.expect_value(t, _read(t, path), original)
}

@(test)
test_status_corner_save_writes_through_a_link :: proc(t: ^testing.T) {
	path, link := _temp_file("real"), _temp_file("link")
	defer _ = os.remove(path)
	defer _ = os.remove(link)
	_ = os.remove(link)
	testing.expect(t, os.write_entire_file(path, "{}") == nil)
	testing.expect(t, os.symlink(path, link) == nil)
	testing.expect_value(t, status_corner_save(link, "tmux", .Top_Left), "")
	_, err := os.read_link(link, context.temp_allocator)
	testing.expect(t, err == nil, "it is still a link")
	cfg := _parse(t, _read(t, path))
	testing.expect_value(t, status_corner_for_program(cfg, "tmux"), Status_Corner.Top_Left)
}

@(test)
test_status_corner_save_leaves_a_broken_config_alone :: proc(t: ^testing.T) {
	path := _temp_file("broken")
	defer _ = os.remove(path)
	BROKEN :: "{ font: { size: [unterminated "
	testing.expect(t, os.write_entire_file(path, BROKEN) == nil)
	failure := status_corner_save(path, "tmux", .Top_Left)
	testing.expect(t, strings.contains(failure, path), "the failure names the file")
	testing.expect_value(t, _read(t, path), BROKEN)

	missing := _temp_file("missing")
	testing.expect(t, status_corner_save(missing, "tmux", .Top_Left) != "")
	testing.expect(t, !os.exists(missing))
}
