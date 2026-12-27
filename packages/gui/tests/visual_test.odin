package gui_tests

// Shadow, image, custom, font weight and opacity in commands and damage, the
// command budget, modal trapping, and pointer_over_ui.

import "core:mem"
import "core:strings"
import "core:testing"
import gui ".."
import keymap "../../keymap"

@(private = "file")
RED :: gui.Color(0xFF0000FF)
@(private = "file")
BLACK :: gui.Color(0x000000FF)

@(private = "file")
measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 10, 10}
}

@(private = "file")
visual_ui :: proc(ui: ^gui.Ui) {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 64
	cfg.measure_text = measure
	_ = gui.init(ui, cfg)
}

// at places a node at a fixed spot in its parent.
@(private = "file")
at :: proc(x, y, w, h: f32) -> gui.Style {
	return {position = .Absolute, inset = {left = gui.px(x), top = gui.px(y)}, width = gui.px(w), height = gui.px(h)}
}

// one_frame builds a 400x400 frame with a single node at 100,100 50x40.
@(private = "file")
one_frame :: proc(ui: ^gui.Ui, v: gui.Visual, show := true, x: f32 = 100, text := "") {
	gui.frame_begin(ui, 400, 400, 0)
	if show {
		gui.node_open(ui, "one", at(x, 100, 50, 40), v, text)
		gui.node_close(ui)
	}
	gui.frame_end(ui)
}

@(private = "file")
expect_kinds :: proc(t: ^testing.T, ui: ^gui.Ui, want: []gui.Cmd_Kind, loc := #caller_location) {
	cmds := gui.commands(ui)
	testing.expect_value(t, len(cmds), len(want), loc)
	if len(cmds) != len(want) do return
	for c, i in cmds do testing.expect_value(t, c.kind, want[i], loc)
}

@(test)
a_node_emits_every_kind_in_paint_order :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	v := gui.Visual {
		bg           = RED,
		border_color = BLACK,
		border_width = 1,
		radius       = 6,
		text_color   = BLACK,
		font_weight  = .Semi_Bold,
		flags        = {.Clip},
		shadow       = {offset = {1, 2}, blur = 4, spread = 3, color = BLACK},
		image        = {key = 9, version = 2, uv = {0, 0.25, 1, 0.75}},
		custom       = 77,
	}
	one_frame(&ui, v, text = "hi")
	expect_kinds(t, &ui, {.Shadow, .Rect, .Image, .Border, .Custom, .Text, .Clip_Push, .Clip_Pop})
	cmds := gui.commands(&ui)
	if len(cmds) != 8 do return
	box := gui.Layout_Rect{100, 100, 50, 40}
	for c in cmds[:7] do testing.expect_value(t, c.rect, box)
	for c in cmds do testing.expect_value(t, c.opacity, 1)
	testing.expect_value(t, cmds[0].shadow, v.shadow)
	testing.expect_value(t, cmds[0].color, BLACK)
	testing.expect_value(t, cmds[0].radius, 6)
	testing.expect_value(t, cmds[2].image, v.image)
	testing.expect_value(t, cmds[2].radius, 6)
	testing.expect_value(t, cmds[4].custom, 77)
	testing.expect_value(t, cmds[5].font_weight, gui.Font_Weight.Semi_Bold)
	testing.expect_value(t, cmds[6].radius, 6)
	testing.expect(t, !gui.cmd_overflow(&ui), "eight commands fit")
}

@(test)
a_bevel_goes_to_the_rect_command :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	light, shade := gui.Color(0xFFFFFF1A), gui.Color(0x00000059)
	flat := gui.Visual{bg = RED, border_color = BLACK, border_width = 1, image = {key = 1}, opacity = 0.5}
	bevelled := flat
	bevelled.top_highlight, bevelled.bottom_shade = light, shade

	one_frame(&ui, flat)
	one_frame(&ui, bevelled)
	testing.expect_value(t, ui.damage, gui.Layout_Rect{100, 100, 50, 40}) // a new bevel repaints its node
	expect_kinds(t, &ui, {.Rect, .Image, .Border})
	for c in gui.commands(&ui) {
		testing.expect_value(t, c.top_highlight, light if c.kind == .Rect else 0)
		testing.expect_value(t, c.bottom_shade, shade if c.kind == .Rect else 0)
		testing.expect_value(t, c.opacity, 0.5)
	}
	one_frame(&ui, bevelled)
	testing.expect(t, !ui.has_damage, "an unchanged bevel has no damage")

	// Either side alone is a box too; without alpha there is none.
	one_frame(&ui, {top_highlight = light})
	expect_kinds(t, &ui, {.Rect})
	one_frame(&ui, {bottom_shade = shade})
	expect_kinds(t, &ui, {.Rect})
	one_frame(&ui, {top_highlight = 0xFFFFFF00, bottom_shade = 0x11223300})
	expect_kinds(t, &ui, {})
}

@(test)
a_gradient_goes_to_the_rect_command :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	clear :: gui.Color(0xFF000000) // RED without alpha

	// Solid to transparent, transparent to solid, and between two solids.
	Case :: struct {
		from, to: gui.Color,
		dir:      gui.Gradient_Dir,
	}
	cases := [?]Case{{RED, clear, .Vertical}, {clear, RED, .Vertical}, {RED, BLACK, .Horizontal}, {clear, RED, .Horizontal}}
	for c in cases {
		one_frame(&ui, {bg = c.from, bg_end = c.to, bg_gradient = c.dir, opacity = 0.5})
		expect_kinds(t, &ui, {.Rect})
		for cmd in gui.commands(&ui) {
			testing.expect_value(t, cmd.color, c.from)
			testing.expect_value(t, cmd.bg_end, c.to)
			testing.expect_value(t, cmd.gradient_dir, c.dir)
			testing.expect_value(t, cmd.opacity, 0.5)
		}
	}

	// Only the box itself has the gradient, not what is drawn over it.
	one_frame(&ui, {bg = RED, bg_end = clear, bg_gradient = .Vertical, border_color = BLACK, border_width = 1, image = {key = 1}})
	expect_kinds(t, &ui, {.Rect, .Image, .Border})
	for cmd in gui.commands(&ui) {
		testing.expect_value(t, cmd.gradient_dir, gui.Gradient_Dir.Vertical if cmd.kind == .Rect else .None)
		testing.expect_value(t, cmd.bg_end, clear if cmd.kind == .Rect else 0)
	}

	// No alpha at either end, or an end without a gradient, is no box.
	one_frame(&ui, {bg = clear, bg_end = clear, bg_gradient = .Vertical})
	expect_kinds(t, &ui, {})
	one_frame(&ui, {bg_end = RED})
	expect_kinds(t, &ui, {})
	one_frame(&ui, {bg = RED})
	expect_kinds(t, &ui, {.Rect})
	for cmd in gui.commands(&ui) do testing.expect_value(t, cmd.gradient_dir, gui.Gradient_Dir.None)

	// Either field alone repaints the node; an unchanged gradient does not.
	box := gui.Layout_Rect{100, 100, 50, 40}
	one_frame(&ui, {bg = RED, bg_end = clear, bg_gradient = .Vertical})
	testing.expect_value(t, ui.damage, box)
	one_frame(&ui, {bg = RED, bg_end = clear, bg_gradient = .Horizontal})
	testing.expect_value(t, ui.damage, box)
	one_frame(&ui, {bg = RED, bg_end = BLACK, bg_gradient = .Horizontal})
	testing.expect_value(t, ui.damage, box)
	one_frame(&ui, {bg = RED, bg_end = BLACK, bg_gradient = .Horizontal})
	testing.expect(t, !ui.has_damage, "an unchanged gradient has no damage")
}

@(test)
empty_visuals_emit_nothing :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	// No alpha, no image key, no custom id.
	one_frame(&ui, {shadow = {blur = 10, color = 0x11223300}, image = {version = 3, uv = {0, 0, 1, 1}}})
	expect_kinds(t, &ui, {})

	// A hidden node has no size, so its shadow must not show as a blob.
	gui.frame_begin(&ui, 400, 400, 0)
	gui.node_open(&ui, "ghost", {hidden = true}, {shadow = {blur = 10, spread = 5, color = BLACK}})
	gui.node_close(&ui)
	gui.frame_end(&ui)
	expect_kinds(t, &ui, {})
}

@(test)
opacity_multiplies_down_the_tree_and_clamps :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	nan := transmute(f32)u32(0x7FC00000)
	Case :: struct {
		outer, inner: Maybe(f32),
		want:         [2]f32,
	}
	cases := [?]Case {
		{nil, nil, {1, 1}},
		{0.5, nil, {0.5, 0.5}},
		{0.5, 0.5, {0.5, 0.25}},
		{nil, 0.25, {1, 0.25}},
		{f32(3), 0.5, {1, 0.5}},
		{f32(-1), f32(1), {0, 0}},
		{nan, nil, {0, 0}},
	}
	for c in cases {
		gui.frame_begin(&ui, 400, 400, 0)
		gui.node_open(&ui, "outer", at(0, 0, 100, 100), {bg = RED, opacity = c.outer})
		gui.node_open(&ui, "inner", at(0, 0, 10, 10), {bg = RED, opacity = c.inner})
		gui.node_close(&ui)
		gui.node_close(&ui)
		// A later sibling does not inherit it.
		gui.node_open(&ui, "after", at(0, 0, 10, 10), {bg = RED})
		gui.node_close(&ui)
		gui.frame_end(&ui)
		cmds := gui.commands(&ui)
		testing.expect_value(t, len(cmds), 3)
		if len(cmds) != 3 do continue
		testing.expect_value(t, cmds[0].opacity, c.want[0])
		testing.expect_value(t, cmds[1].opacity, c.want[1])
		testing.expect_value(t, cmds[2].opacity, 1)
	}
}

@(test)
opacity_change_reaches_a_memo_copy_and_its_overflow :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	frame :: proc(ui: ^gui.Ui, opacity: f32) {
		gui.frame_begin(ui, 400, 400, 0)
		gui.node_open(ui, "fade", at(0, 0, 20, 20), {opacity = opacity})
		if gui.memo(ui, 1) {
			// Sticks out of the faded node.
			gui.node_open(ui, "far", at(100, 100, 30, 30), {bg = RED})
			gui.node_close(ui)
		}
		gui.node_close(ui)
		gui.frame_end(ui)
	}
	frame(&ui, 1)
	frame(&ui, 1)
	testing.expect(t, !ui.has_damage, "same opacity, no damage")
	frame(&ui, 0.5)
	testing.expect_value(t, ui.damage, gui.Layout_Rect{0, 0, 130, 130})
	cmds := gui.commands(&ui)
	testing.expect(t, len(cmds) == 1 && cmds[0].opacity == 0.5, "the copied child fades")
}

@(test)
damage_covers_the_shadow_in_both_frames :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	// Reach: |offset| + max(spread, 0) + ceil(1.5 * 5 = 7.5) + 2 = 3+4+8+2 by 6+4+8+2.
	shadowed := gui.Visual{bg = RED, shadow = {offset = {-3, 6}, blur = 5, spread = 4, color = BLACK}}
	plain := gui.Visual{bg = RED}
	wide := gui.Layout_Rect{100 - 17, 100 - 20, 50 + 34, 40 + 40}

	one_frame(&ui, plain)
	one_frame(&ui, shadowed)
	testing.expect_value(t, ui.damage, wide) // appears: new frame's reach
	one_frame(&ui, shadowed)
	testing.expect(t, !ui.has_damage, "an unchanged shadow has no damage")
	one_frame(&ui, shadowed, x = 110)
	testing.expect_value(t, ui.damage, gui.Layout_Rect{wide.x, wide.y, wide.w + 10, wide.h}) // moves: both
	one_frame(&ui, shadowed)
	one_frame(&ui, plain)
	testing.expect_value(t, ui.damage, wide) // goes: old frame's reach
	one_frame(&ui, shadowed)
	one_frame(&ui, {}, show = false)
	testing.expect_value(t, ui.damage, wide) // its node vanishes
	one_frame(&ui, shadowed)
	testing.expect_value(t, ui.damage, wide) // and comes back

	// A negative spread does not shrink the reach.
	one_frame(&ui, {})
	one_frame(&ui, {shadow = {spread = -8, color = BLACK}})
	testing.expect_value(t, ui.damage, gui.Layout_Rect{98, 98, 54, 44})
}

@(test)
new_visual_fields_dirty_only_their_node :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	base := gui.Visual{image = {key = 1, version = 1, uv = {0, 0, 1, 1}}, custom = 1}
	version, custom, weight := base, base, base
	version.image.version = 2
	custom.custom = 2
	weight.font_weight = .Bold
	for changed in ([]gui.Visual{version, custom, weight}) {
		one_frame(&ui, base)
		one_frame(&ui, base)
		testing.expect(t, !ui.has_damage, "an unchanged visual has no damage")
		one_frame(&ui, changed)
		testing.expect_value(t, ui.damage, gui.Layout_Rect{100, 100, 50, 40})
	}
}

@(test)
dropped_commands_are_counted_and_reported :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)

	// The budget covers a frame full of nodes that use every command.
	gui.frame_begin(&ui, 400, 400, 0)
	for i in 1 ..< 64 {
		gui.node_open(
			&ui,
			"full",
			at(0, 0, 10, 10),
			{bg = RED, border_color = RED, border_width = 1, flags = {.Clip}, shadow = {color = RED}, image = {key = 1}, custom = 1},
			"x",
			key = u64(i),
		)
		gui.node_close(&ui)
	}
	gui.frame_end(&ui)
	testing.expect_value(t, len(gui.commands(&ui)), 63 * 8)
	testing.expect(t, !gui.cmd_overflow(&ui), "a full frame fits")
	testing.expect_value(t, len(gui.errors_take(&ui)), 0)

	// No tree can exceed the budget, so shrink the buffers to reach the guard.
	saved := [2][]gui.Cmd{ui.frames[0].cmds, ui.frames[1].cmds}
	for &f in ui.frames do f.cmds = f.cmds[:2]
	v := gui.Visual{bg = RED, custom = 1, flags = {.Clip}}
	one_frame(&ui, v)
	testing.expect(t, gui.cmd_overflow(&ui), "four commands do not fit two slots")
	testing.expect_value(t, ui.frames[ui.cur].cmd_dropped, 2)
	testing.expect_value(t, len(gui.commands(&ui)), 2)
	errs := gui.errors_take(&ui)
	testing.expect(t, len(errs) == 1 && strings.contains(errs[0], "2 drawing commands dropped"), "expected an overflow report")

	// The next frame that fits clears it.
	for &f, i in ui.frames do f.cmds = saved[i]
	one_frame(&ui, v)
	testing.expect(t, !gui.cmd_overflow(&ui), "overflow is per frame")
	testing.expect_value(t, ui.frames[ui.cur].cmd_dropped, 0)
}

// ---------------------------------------------------------------------------
// Modal

@(private = "file")
Modal_Kind :: enum {
	None,
	One,
	Two, // a second modal, later in the tree
	Nested, // a second modal inside the first
	Hidden,
	No_Focusable,
}

@(private = "file")
target :: proc(ui: ^gui.Ui, name: string, x, y: f32) {
	gui.node_open(ui, name, at(x, y, 20, 20), {flags = {.Hit, .Focusable}}, key = u64(x) << 16 | u64(y))
	gui.node_close(ui)
}

// modal_frame: "a" at 0,0 and "z" at 60,0 lie outside, before and after the
// modal box at 100,100 100x100, which holds "m1" and "m2".
@(private = "file")
modal_frame :: proc(ui: ^gui.Ui, kind: Modal_Kind) {
	gui.frame_begin(ui, 400, 400, 0)
	target(ui, "a", 0, 0)
	if kind != .None {
		style := at(100, 100, 100, 100)
		style.hidden = kind == .Hidden
		gui.node_open(ui, "modal", style, {flags = {.Modal}})
		if kind != .No_Focusable {
			target(ui, "m1", 0, 0)
			target(ui, "m2", 30, 0)
		}
		if kind == .Nested {
			gui.node_open(ui, "inner", at(0, 50, 50, 50), {flags = {.Modal}})
			target(ui, "n1", 0, 0)
			gui.node_close(ui)
		}
		gui.node_close(ui)
	}
	if kind == .Two {
		gui.node_open(ui, "top", at(300, 300, 50, 50), {flags = {.Modal}})
		target(ui, "t1", 0, 0)
		gui.node_close(ui)
	}
	target(ui, "z", 60, 0)
	gui.frame_end(ui)
}

@(private = "file")
name_with :: proc(ui: ^gui.Ui, word: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	gui.dump(ui, &b)
	s := strings.to_string(b)
	for line in strings.split_lines_iterator(&s) {
		if !strings.contains(line, word) do continue
		l := strings.trim_space(line)
		return l[:strings.index_byte(l, ' ')]
	}
	return ""
}

@(private = "file")
expect_tabs :: proc(t: ^testing.T, ui: ^gui.Ui, kind: Modal_Kind, mods: keymap.Mods, want: []string, loc := #caller_location) {
	for name in want {
		gui.input_key(ui, keymap.K_TAB, true, mods)
		gui.input_key(ui, keymap.K_TAB, false, mods)
		modal_frame(ui, kind)
		testing.expect_value(t, name_with(ui, " focused"), name, loc)
	}
}

@(test)
tab_stays_inside_the_topmost_modal :: proc(t: ^testing.T) {
	Case :: struct {
		kind:      Modal_Kind,
		next, prev: []string,
	}
	// Every case starts with "a", outside the modal, focused.
	cases := []Case {
		{.None, {"z", "a"}, {"z", "a"}},
		{.One, {"m1", "m2", "m1"}, {"m2", "m1", "m2"}},
		{.Two, {"t1", "t1"}, {"t1", "t1"}},
		{.Nested, {"n1", "n1"}, {"n1", "n1"}},
		{.Hidden, {"z", "a"}, {"z", "a"}},
		{.No_Focusable, {"a", "a"}, {"a", "a"}},
	}
	for c in cases {
		for back in ([]bool{false, true}) {
			ui: gui.Ui
			visual_ui(&ui)
			defer gui.destroy(&ui)
			modal_frame(&ui, .None)
			expect_tabs(t, &ui, .None, {}, {"a"})
			modal_frame(&ui, c.kind)
			expect_tabs(t, &ui, c.kind, {.Shift} if back else {}, c.prev if back else c.next)
		}
	}

	// Focus after the modal enters it from either side too, and closing the
	// modal frees Tab again.
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	modal_frame(&ui, .None)
	expect_tabs(t, &ui, .None, {.Shift}, {"z"})
	modal_frame(&ui, .One)
	expect_tabs(t, &ui, .One, {}, {"m1"})
	modal_frame(&ui, .None)
	expect_tabs(t, &ui, .None, {}, {"a", "z"})
}

@(test)
pointer_input_stays_inside_the_topmost_modal :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	hover :: proc(ui: ^gui.Ui, kind: Modal_Kind, x, y: f32) -> string {
		modal_frame(ui, kind)
		gui.input_mouse_move(ui, x, y)
		modal_frame(ui, kind)
		return name_with(ui, " hovered")
	}
	testing.expect_value(t, hover(&ui, .None, 5, 5), "a")
	testing.expect_value(t, hover(&ui, .One, 5, 5), "")
	testing.expect_value(t, hover(&ui, .One, 65, 5), "")
	testing.expect_value(t, hover(&ui, .One, 105, 105), "m1")
	testing.expect_value(t, hover(&ui, .Two, 105, 105), "")
	testing.expect_value(t, hover(&ui, .Two, 305, 305), "t1")
	testing.expect_value(t, hover(&ui, .Nested, 105, 105), "")
	testing.expect_value(t, hover(&ui, .Nested, 105, 155), "n1")
	testing.expect_value(t, hover(&ui, .Hidden, 5, 5), "a")

	// A press outside reaches nothing.
	modal_frame(&ui, .One)
	gui.input_mouse_move(&ui, 5, 5)
	gui.input_mouse_button(&ui, true)
	modal_frame(&ui, .One)
	testing.expect_value(t, name_with(&ui, " pressed"), "")
	testing.expect_value(t, name_with(&ui, " focused"), "")
}

@(test)
wheel_stays_inside_the_modal :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	frame :: proc(ui: ^gui.Ui, modal: bool) -> (outside, inside: f32) {
		gui.frame_begin(ui, 400, 400, 0)
		scroller := at(0, 0, 200, 200)
		scroller.overflow = {.Hidden, .Hidden}
		n := gui.node_open(ui, "outside", scroller, {})
		outside = gui.scroll_delta(ui, n).y
		gui.node_close(ui)
		if modal {
			gui.node_open(ui, "modal", at(0, 0, 100, 100), {flags = {.Modal}})
			inner := at(0, 0, 50, 50)
			inner.overflow = {.Hidden, .Hidden}
			m := gui.node_open(ui, "inside", inner, {})
			inside = gui.scroll_delta(ui, m).y
			gui.node_close(ui)
			gui.node_close(ui)
		}
		gui.frame_end(ui)
		return
	}
	for c in ([][4]f32{{0, 80, 7, 0}, {1, 80, 0, 0}, {1, 20, 0, 7}}) {
		frame(&ui, c[0] == 1)
		gui.input_mouse_move(&ui, c[1], c[1])
		gui.input_scroll(&ui, 0, 7)
		outside, inside := frame(&ui, c[0] == 1)
		testing.expect_value(t, outside, c[2])
		testing.expect_value(t, inside, c[3])
	}
}

@(test)
pointer_over_ui_tells_the_host_whose_mouse_it_is :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	testing.expect(t, !gui.pointer_over_ui(&ui, {5, 5}), "nothing is on screen before the first frame")

	modal_frame(&ui, .None)
	testing.expect(t, gui.pointer_over_ui(&ui, {5, 5}), "a Hit node")
	testing.expect(t, !gui.pointer_over_ui(&ui, {20, 5}), "the right edge is outside")
	testing.expect(t, !gui.pointer_over_ui(&ui, {190, 190}), "root is not Hit")
	testing.expect(t, !gui.pointer_over_ui(&ui, {-1, -1}), "outside the window")

	modal_frame(&ui, .One)
	testing.expect(t, gui.pointer_over_ui(&ui, {190, 190}), "the modal box itself, though not Hit")
	testing.expect(t, gui.pointer_over_ui(&ui, {5, 5}), "a Hit node the modal blocks is still ui")
	testing.expect(t, !gui.pointer_over_ui(&ui, {250, 250}), "beside the modal")

	// During a build it answers from the frame on screen.
	gui.frame_begin(&ui, 400, 400, 0)
	testing.expect(t, gui.pointer_over_ui(&ui, {190, 190}), "the last finished frame")
	gui.frame_end(&ui)
	testing.expect(t, !gui.pointer_over_ui(&ui, {190, 190}), "the modal is gone")

	testing.expect(t, !gui.modal_active(&ui), "no modal in the last frame")
	modal_frame(&ui, .One)
	testing.expect(t, gui.modal_active(&ui), "a modal on screen")
	modal_frame(&ui, .Hidden)
	testing.expect(t, !gui.modal_active(&ui), "a modal without a size is not on screen")

	// A Hit node counts only where its Clip ancestor shows it.
	gui.frame_begin(&ui, 400, 400, 0)
	gui.node_open(&ui, "clip", at(0, 0, 50, 50), {flags = {.Clip}})
	gui.node_open(&ui, "big", at(0, 0, 100, 100), {flags = {.Hit}})
	gui.node_close(&ui)
	gui.node_close(&ui)
	gui.frame_end(&ui)
	testing.expect(t, gui.pointer_over_ui(&ui, {40, 40}), "inside the clip")
	testing.expect(t, !gui.pointer_over_ui(&ui, {60, 60}), "clipped away")
}

@(test)
host_input_gives_the_pointer_back_to_the_host :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)

	// A backdrop, a host window in it, and a button over the window's corner.
	frame :: proc(ui: ^gui.Ui, modal: bool) -> (backdrop, button: gui.Response) {
		gui.frame_begin(ui, 400, 400, 0)
		b := gui.node_open(ui, "backdrop", at(0, 0, 200, 200), {flags = {.Hit}})
		backdrop = gui.response(ui, b)
		gui.node_close(ui)
		gui.node_open(ui, "window", at(50, 50, 100, 100), {flags = {.Host_Input, .Clip}})
		gui.node_open(ui, "clipped", at(0, 0, 300, 300), {flags = {.Hit}})
		gui.node_close(ui)
		gui.node_close(ui)
		n := gui.node_open(ui, "button", at(140, 140, 20, 20), {flags = {.Hit}})
		button = gui.response(ui, n)
		gui.node_close(ui)
		if modal {
			gui.node_open(ui, "modal", at(0, 0, 400, 400), {flags = {.Hit, .Modal}})
			gui.node_close(ui)
		}
		gui.frame_end(ui)
		return
	}
	_, _ = frame(&ui, false)
	testing.expect(t, gui.pointer_over_ui(&ui, {10, 10}), "beside the window")
	testing.expect(t, gui.pointer_over_ui(&ui, {60, 60}), "a child of the window is above it")
	testing.expect(t, gui.pointer_over_ui(&ui, {155, 155}), "the button")
	testing.expect(t, !gui.pointer_over_ui(&ui, {250, 250}), "the window still clips its children")
	gui.input_mouse_move(&ui, 155, 155)
	backdrop, button := frame(&ui, false)
	testing.expect(t, .Hovered in button && .Hovered not_in backdrop, "the button is above both")

	gui.frame_begin(&ui, 400, 400, 0)
	gui.node_open(&ui, "backdrop", at(0, 0, 200, 200), {flags = {.Hit}})
	gui.node_close(&ui)
	gui.node_open(&ui, "window", at(50, 50, 100, 100), {flags = {.Host_Input}})
	gui.node_close(&ui)
	gui.frame_end(&ui)
	testing.expect(t, !gui.pointer_over_ui(&ui, {60, 60}), "the window is the host's")
	testing.expect(t, gui.pointer_over_ui(&ui, {10, 10}), "the rest of the backdrop is not")

	_, _ = frame(&ui, true)
	testing.expect(t, gui.pointer_over_ui(&ui, {60, 60}), "a modal over it takes the pointer")
}

@(test)
visuals_and_modals_allocate_nothing :: proc(t: ^testing.T) {
	ui: gui.Ui
	visual_ui(&ui)
	defer gui.destroy(&ui)
	v := gui.Visual {
		bg      = RED,
		shadow  = {blur = 8, color = BLACK},
		image   = {key = 1, uv = {0, 0, 1, 1}},
		custom  = 1,
		opacity = 0.5,
	}
	one_frame(&ui, v)
	modal_frame(&ui, .Two)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	for i in 0 ..< 20 {
		v.image.version += 1
		gui.input_mouse_move(&ui, f32(i * 10), 105)
		gui.input_key(&ui, keymap.K_TAB, true, {})
		one_frame(&ui, v)
		modal_frame(&ui, .Two if i % 2 == 0 else .None)
		_ = gui.pointer_over_ui(&ui, {5, 5})
		_ = gui.cmd_overflow(&ui)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}
