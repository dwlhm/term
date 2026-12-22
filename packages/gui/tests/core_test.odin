package gui_tests

import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

// Every byte is 10 px wide and 10 px tall, like the Ahem font.
@(private = "file")
fixed_measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 10, 10}
}

@(private = "file")
test_ui :: proc(ui: ^gui.Ui, max_nodes := 256) {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = max_nodes
	cfg.measure_text = fixed_measure
	_ = gui.init(ui, cfg)
}

@(private = "file")
dump_string :: proc(ui: ^gui.Ui) -> string {
	b := strings.builder_make(context.temp_allocator)
	gui.dump(ui, &b)
	return strings.to_string(b)
}

@(private = "file")
Demo :: struct {
	label:   string,
	clicked: int,
}

@(private = "file")
demo_frame :: proc(ui: ^gui.Ui, d: ^Demo) {
	gui.frame_begin(ui, 200, 100, 0)
	if w.column(ui, gap = 4) {
		w.text(ui, "Hello")
		if .Clicked in w.button(ui, d.label) do d.clicked += 1
	}
	gui.frame_end(ui)
}

@(test)
dump_shows_tree_layout_and_state :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	d := Demo{label = "Save"}
	demo_frame(&ui, &d)
	gui.input_mouse_move(&ui, 10, 20)
	demo_frame(&ui, &d)
	want := `root [0,0 200x100]
  column [0,0 64x100]
    text "Hello" [0,0 64x10]
    button "Save" [0,14 64x22] hovered
`
	testing.expect_value(t, dump_string(&ui), want)
}

@(test)
click_is_reported_from_the_layout_on_screen :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	d := Demo{label = "Save"}
	demo_frame(&ui, &d)
	gui.input_mouse_move(&ui, 10, 20)
	gui.input_mouse_button(&ui, true)
	demo_frame(&ui, &d)
	testing.expect_value(t, d.clicked, 0)
	gui.input_mouse_button(&ui, false)
	demo_frame(&ui, &d)
	testing.expect_value(t, d.clicked, 1)
	testing.expect_value(t, ui.cursor, gui.Cursor.Pointer)

	// Releasing outside the button is not a click.
	gui.input_mouse_button(&ui, true)
	demo_frame(&ui, &d)
	gui.input_mouse_move(&ui, 150, 90)
	gui.input_mouse_button(&ui, false)
	demo_frame(&ui, &d)
	testing.expect_value(t, d.clicked, 1)
}

@(private = "file")
Counter :: struct {
	count: int,
}

// counter_frame draws the count above the button that changes it, so the
// click lands after the text was built, like a "Clear" button under a field.
@(private = "file")
counter_frame :: proc(ui: ^gui.Ui, c: ^Counter) {
	gui.frame_begin(ui, 200, 100, 0)
	if w.column(ui, gap = 4) {
		w.text(ui, "one" if c.count == 1 else "zero")
		if .Clicked in w.button(ui, "Add") do c.count += 1
	}
	gui.frame_end(ui)
}

@(test)
a_click_asks_for_a_frame_that_shows_its_effect :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	c: Counter
	counter_frame(&ui, &c)
	gui.input_mouse_move(&ui, 10, 20)
	counter_frame(&ui, &c)
	gui.input_mouse_button(&ui, true)
	counter_frame(&ui, &c)
	gui.input_mouse_button(&ui, false)
	counter_frame(&ui, &c)
	testing.expect_value(t, c.count, 1)
	testing.expect(t, strings.contains(dump_string(&ui), `text "zero"`), "the click frame built the text before the click")
	testing.expect(t, gui.wants_frame(&ui, 0), "a frame that handled a click asks for one more frame")
	counter_frame(&ui, &c)
	testing.expect(t, strings.contains(dump_string(&ui), `text "one"`), "the follow-up frame shows the click's effect")
	testing.expect(t, !gui.wants_frame(&ui, 0), "the follow-up frame handled no input, so the Ui goes idle")
}

@(test)
state_survives_a_label_change :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	labels := [?]string{"Save", "Simpan", "Speichern"}
	for label, i in labels {
		gui.frame_begin(&ui, 200, 100, 0)
		n := gui.node_open(&ui, "counter", {}, {}, label)
		v := gui.state(&ui, n, int)
		testing.expect_value(t, v^, i)
		v^ += 1
		gui.node_close(&ui)
		gui.frame_end(&ui)
	}
}

@(test)
duplicate_id_names_both_call_sites :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	gui.frame_begin(&ui, 200, 100, 0)
	for _ in 0 ..< 2 do w.text(&ui, "same site, no key")
	errs := gui.errors_take(&ui)
	gui.frame_end(&ui)
	testing.expect_value(t, len(errs), 1)
	if len(errs) == 1 {
		testing.expect(t, strings.contains(errs[0], "share an id"), errs[0])
		testing.expect(t, strings.count(errs[0], "core_test.odin:") == 2, errs[0])
	}

	// Both call sites survive a long path, as in a deep worktree.
	long := runtime.Source_Code_Location {
		file_path = strings.repeat("/deep", 120, context.temp_allocator),
		line      = 7,
	}
	gui.frame_begin(&ui, 200, 100, 0)
	for _ in 0 ..< 2 {
		gui.node_open(&ui, "dup", {}, {}, loc = long)
		gui.node_close(&ui)
	}
	errs = gui.errors_take(&ui)
	gui.frame_end(&ui)
	testing.expect(t, len(errs) == 1 && strings.count(errs[0], "/deep:7") == 2, "both long call sites in the report")

	// A key per item fixes it.
	gui.frame_begin(&ui, 200, 100, 0)
	for i in 0 ..< 2 do w.text(&ui, "keyed", key = u64(i))
	testing.expect_value(t, len(gui.errors_take(&ui)), 0)
	gui.frame_end(&ui)
}

@(private = "file")
memo_frame :: proc(ui: ^gui.Ui, key: u64, width: f32, runs: ^int) {
	gui.frame_begin(ui, width, 100, 0)
	if w.column(ui) {
		if gui.memo(ui, key) {
			runs^ += 1
			w.text(ui, "row")
			w.button(ui, "Go")
		}
	}
	gui.frame_end(ui)
}

@(test)
memo_skips_an_unchanged_body :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	runs := 0
	memo_frame(&ui, 1, 200, &runs)
	first := strings.clone(dump_string(&ui), context.temp_allocator)
	memo_frame(&ui, 1, 200, &runs)
	testing.expect_value(t, runs, 1)
	testing.expect_value(t, dump_string(&ui), first)
	testing.expect(t, !ui.has_damage, "an unchanged frame has no damage")

	memo_frame(&ui, 2, 200, &runs)
	testing.expect_value(t, runs, 2)
}

@(test)
memo_copy_is_relaid_when_its_box_resizes :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	runs := 0
	frame :: proc(ui: ^gui.Ui, style: gui.Style, runs: ^int) {
		gui.frame_begin(ui, 200, 100, 0)
		if gui.memo(ui, 7, style) {
			runs^ += 1
			w.text(ui, "x")
		}
		gui.frame_end(ui)
	}
	frame(&ui, {width = gui.px(100)}, &runs)
	frame(&ui, {width = gui.px(150), direction = .Column}, &runs)
	testing.expect_value(t, runs, 1)
	want := `root [0,0 200x100]
  memo [0,0 150x100]
    text "x" [0,0 150x10]
`
	testing.expect_value(t, dump_string(&ui), want)
}

@(test)
damage_covers_only_what_changed :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	d := Demo{label = "Save"}
	demo_frame(&ui, &d)
	testing.expect(t, ui.has_damage, "the first frame is all damage")
	demo_frame(&ui, &d)
	testing.expect(t, !ui.has_damage, "an identical frame has no damage")
	d.label = "Go"
	demo_frame(&ui, &d)
	// The column shrinks from 64 to 50 wide, so it and its children repaint.
	testing.expect_value(t, ui.damage, gui.Layout_Rect{0, 0, 64, 100})
}

@(test)
state_is_freed_after_ttl_builds_unseen :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	build :: proc(ui: ^gui.Ui, show: bool) -> ^int {
		gui.frame_begin(ui, 200, 100, 0)
		v: ^int
		if show {
			n := gui.node_open(ui, "keeper", {}, {})
			v = gui.state(ui, n, int)
			gui.node_close(ui)
		}
		gui.frame_end(ui)
		return v
	}
	build(&ui, true)^ = 5
	for _ in 0 ..< 100 do build(&ui, false)
	testing.expect_value(t, build(&ui, true)^, 5)
	for _ in 0 ..< 2 * gui.DEFAULT_CONFIG.state_ttl + 2 do build(&ui, false)
	testing.expect_value(t, build(&ui, true)^, 0)
}

@(test)
a_full_frame_reports_and_keeps_going :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui, max_nodes = 8)
	defer gui.destroy(&ui)
	gui.frame_begin(&ui, 200, 100, 0)
	if w.column(&ui) {
		for i in 0 ..< 20 do w.text(&ui, "t", key = u64(i))
	}
	errs := gui.errors_take(&ui)
	gui.frame_end(&ui)
	testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "node limit 8"), "expected a node limit report")
	testing.expect_value(t, ui.depth, 0)
}

@(test)
errors_take_accumulates_clears_and_reports_overflow :: proc(t: ^testing.T) {
	// 1. Errors accumulate across multiple frames until errors_take drains them.
	{
		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.max_errors = 4
		cfg.measure_text = fixed_measure
		testing.expect_value(t, gui.init(&ui, cfg), nil)
		defer gui.destroy(&ui)

		gui.frame_begin(&ui, 200, 100, 0)
		gui.report_error(&ui, "err frame 1")
		gui.frame_end(&ui)

		gui.frame_begin(&ui, 200, 100, 0)
		gui.report_error(&ui, "err frame 2a")
		gui.report_error(&ui, "err frame 2b")
		gui.frame_end(&ui)

		// A clean frame does not erase previously accumulated errors.
		gui.frame_begin(&ui, 200, 100, 0)
		gui.frame_end(&ui)

		errs := gui.errors_take(&ui)
		testing.expect_value(t, len(errs), 3)
		if len(errs) == 3 {
			testing.expect_value(t, errs[0], "err frame 1")
			testing.expect_value(t, errs[1], "err frame 2a")
			testing.expect_value(t, errs[2], "err frame 2b")
		}
		// Taking clears the queue.
		testing.expect_value(t, len(gui.errors_take(&ui)), 0)
	}

	// 2. Overflow beyond Config.max_errors is counted and reported as one final line.
	{
		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.max_errors = 2
		cfg.measure_text = fixed_measure
		testing.expect_value(t, gui.init(&ui, cfg), nil)
		defer gui.destroy(&ui)

		gui.frame_begin(&ui, 200, 100, 0)
		gui.report_error(&ui, "first")
		gui.report_error(&ui, "second")
		gui.frame_end(&ui)

		gui.frame_begin(&ui, 200, 100, 0)
		gui.report_error(&ui, "third")
		gui.report_error(&ui, "fourth")
		gui.report_error(&ui, "fifth")
		gui.frame_end(&ui)

		errs := gui.errors_take(&ui)
		testing.expect_value(t, len(errs), 3)
		if len(errs) == 3 {
			testing.expect_value(t, errs[0], "first")
			testing.expect_value(t, errs[1], "second")
			testing.expect(t, strings.contains(errs[2], "3") && strings.contains(errs[2], "dropped"), errs[2])
		}
		testing.expect_value(t, len(gui.errors_take(&ui)), 0)
	}

	// 3. Even with max_errors = 0, errors are still counted and reported, never dropped silently.
	{
		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.max_errors = 0
		cfg.measure_text = fixed_measure
		testing.expect_value(t, gui.init(&ui, cfg), nil)
		defer gui.destroy(&ui)

		gui.report_error(&ui, "one")
		gui.report_error(&ui, "two")
		errs := gui.errors_take(&ui)
		testing.expect_value(t, len(errs), 1)
		if len(errs) == 1 {
			testing.expect(t, strings.contains(errs[0], "2") && strings.contains(errs[0], "dropped"), errs[0])
		}
		testing.expect_value(t, len(gui.errors_take(&ui)), 0)
	}
}

@(test)
steady_frames_allocate_nothing :: proc(t: ^testing.T) {
	ui: gui.Ui
	test_ui(&ui)
	defer gui.destroy(&ui)
	d := Demo{label = "Save"}
	runs := 0
	for _ in 0 ..< 3 {
		demo_frame(&ui, &d)
		memo_frame(&ui, 1, 200, &runs)
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	for i in 0 ..< 20 {
		gui.input_mouse_move(&ui, f32(i), 20)
		gui.input_key(&ui, keymap.K_TAB, true, {.Shift} if i % 3 == 0 else {})
		gui.input_key(&ui, keymap.K_ENTER, i % 2 == 0, {})
		demo_frame(&ui, &d)
		memo_frame(&ui, u64(i % 2), 200, &runs)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}

// The library may import only Odin's core and base packages, itself, ../keymap, and ../text/segment.
// Examples may also import vendor: packages and ../text/{core,linebreak} (text stack wired by the app).
@(test)
imports_stay_inside_the_library :: proc(t: ^testing.T) {
	root, _ := os.split_path(strings.trim_right(#directory, "/"))
	root = strings.trim_right(root, "/")
	pkgs_dir, _ := os.split_path(root)
	pkgs_dir = strings.trim_right(pkgs_dir, "/")
	keymap_dir := strings.concatenate({pkgs_dir, "/keymap"}, context.temp_allocator)
	segment_dir := strings.concatenate({pkgs_dir, "/text/segment"}, context.temp_allocator)
	text_core_dir := strings.concatenate({pkgs_dir, "/text/core"}, context.temp_allocator)
	text_linebreak_dir := strings.concatenate({pkgs_dir, "/text/linebreak"}, context.temp_allocator)

	files: [dynamic]string
	files.allocator = context.temp_allocator
	collect_odin_files(root, &files)
	testing.expect(t, len(files) > 4, "found no source files")
	for path in files {
		is_example := strings.contains(path, "/examples/")
		file_dir, _ := os.split_path(path)
		data, err := os.read_entire_file(path, context.temp_allocator)
		if err != nil do continue
		src := string(data)
		for line in strings.split_lines_iterator(&src) {
			l := strings.trim_space(line)
			if !strings.has_prefix(l, "import ") do continue
			q := strings.index_byte(l, '"')
			if q < 0 do continue
			target := l[q + 1:]
			target = target[:strings.index_byte(target, '"')]
			ok := strings.has_prefix(target, "core:") || strings.has_prefix(target, "base:")
			if is_example && strings.has_prefix(target, "vendor:") {
				ok = true
			}
			if !ok && !strings.contains_rune(target, ':') {
				resolved := resolve_rel_path(file_dir, target, context.temp_allocator)
				in_gui := resolved == root || (strings.has_prefix(resolved, root) && len(resolved) > len(root) && resolved[len(root)] == '/')
				is_keymap := resolved == keymap_dir
				is_segment := resolved == segment_dir
				is_example_text := is_example && (resolved == text_core_dir || resolved == text_linebreak_dir)
				ok = in_gui || is_keymap || is_segment || is_example_text
			}
			testing.expectf(t, ok, "%s imports %q", path, target)
		}
	}
}

@(private = "file")
resolve_rel_path :: proc(base_dir, rel: string, allocator: mem.Allocator) -> string {
	parts: [dynamic]string
	parts.allocator = allocator
	bd := base_dir
	for seg in strings.split_iterator(&bd, "/") {
		if len(seg) > 0 && seg != "." do append(&parts, seg)
	}
	r := rel
	for seg in strings.split_iterator(&r, "/") {
		if len(seg) == 0 || seg == "." do continue
		if seg == ".." {
			if len(parts) > 0 do pop(&parts)
		} else {
			append(&parts, seg)
		}
	}
	b := strings.builder_make(allocator)
	for seg in parts {
		strings.write_byte(&b, '/')
		strings.write_string(&b, seg)
	}
	return strings.to_string(b)
}

@(private = "file")
collect_odin_files :: proc(dir: string, out: ^[dynamic]string) {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil do return
	for e in entries {
		if e.type == .Directory {
			collect_odin_files(e.fullpath, out)
		} else if strings.has_suffix(e.name, ".odin") {
			append(out, e.fullpath)
		}
	}
}
