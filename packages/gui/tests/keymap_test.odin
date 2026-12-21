package gui_tests

// Integration tests for packages/gui using packages/keymap (slice K2):
// scope precedence, ROOT User override, Unhandled/release routing, multi-chord
// sequences across frames and reset on focus change, Disable/Unbound status,
// IME preedit (L10), Config.keymap ownership and init error handling, held-key
// overflow reporting, event ordering (L7), and zero steady-state allocations.

import "core:mem"
import "core:strings"
import "core:testing"
import gui ".."
import w "../widgets"
import keymap "../../keymap"

@(private = "file")
SCOPE_OUTER :: keymap.Scope(0x1001)
@(private = "file")
SCOPE_INNER :: keymap.Scope(0x1002)

@(private = "file")
CMD_OUTER :: keymap.Command(0x1001)
@(private = "file")
CMD_INNER :: keymap.Command(0x1002)
@(private = "file")
CMD_ROOT_USER :: keymap.Command(0x1003)
@(private = "file")
CMD_CHORD :: keymap.Command(0x1004)
@(private = "file")
CMD_NO_REPEAT :: keymap.Command(0x1005)

@(private = "file")
km_measure :: proc(user: rawptr, text: string, size: f32) -> [2]f32 {
	return {f32(len(text)) * 10, 10}
}

@(private = "file")
build_test_keymap :: proc(t: ^testing.T, km: ^keymap.Keymap, layers: []keymap.Layer) {
	err := keymap.keymap_init(km, keymap.DEFAULT_CONFIG)
	testing.expect_value(t, err, mem.Allocator_Error.None)
	gui.commands_register(km)
	keymap.command_register(km, CMD_OUTER, {name = "test.outer", repeat = true})
	keymap.command_register(km, CMD_INNER, {name = "test.inner", repeat = true})
	keymap.command_register(km, CMD_ROOT_USER, {name = "test.root_user", repeat = false})
	keymap.command_register(km, CMD_CHORD, {name = "test.chord", repeat = false})
	keymap.command_register(km, CMD_NO_REPEAT, {name = "test.no_repeat", repeat = false})
	keymap.scope_register(km, SCOPE_OUTER, "test.outer")
	keymap.scope_register(km, SCOPE_INNER, "test.inner")
	problems := keymap.keymap_build(km, keymap.platform_host(), layers)
	for p in problems {
		testing.expectf(t, p.severity != .Error, "unexpected build error: %s", p.message)
	}
}

@(private = "file")
init_with_km :: proc(t: ^testing.T, ui: ^gui.Ui, km: ^keymap.Keymap) {
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 256
	cfg.measure_text = km_measure
	cfg.keymap = km
	testing.expect_value(t, gui.init(ui, cfg), nil)
}

@(test)
focus_keys_build_cleanly_on_all_platforms :: proc(t: ^testing.T) {
	for plat in keymap.Platform {
		km: keymap.Keymap
		testing.expect_value(t, keymap.keymap_init(&km), mem.Allocator_Error.None)
		defer keymap.keymap_destroy(&km)
		gui.commands_register(&km)
		layers := [?]keymap.Layer {
			{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		}
		problems := keymap.keymap_build(&km, plat, layers[:])
		testing.expectf(t, len(problems) == 0, "platform %v had %d problems", plat, len(problems))
	}
}

@(test)
text_keys_build_cleanly_on_all_platforms :: proc(t: ^testing.T) {
	for plat in keymap.Platform {
		km: keymap.Keymap
		testing.expect_value(t, keymap.keymap_init(&km), mem.Allocator_Error.None)
		defer keymap.keymap_destroy(&km)
		gui.commands_register(&km)
		w.text_commands_register(&km)
		layers := [?]keymap.Layer {
			{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
			{source = .Default, name = "gui text", bindings = w.text_keys(plat)},
		}
		problems := keymap.keymap_build(&km, plat, layers[:])
		for p in problems {
			testing.expectf(t, false, "platform %v problem (%v): %s", plat, p.severity, p.message)
		}
		testing.expectf(t, len(problems) == 0, "platform %v had %d problems", plat, len(problems))
	}
}

@(test)
scope_precedence_and_root_user_override :: proc(t: ^testing.T) {
	// Default bindings: Ctrl+E at SCOPE_OUTER -> CMD_OUTER, Ctrl+E at SCOPE_INNER -> CMD_INNER.
	// Ctrl+U at SCOPE_INNER (Default) -> CMD_INNER, overridden by Ctrl+U at ROOT (User) -> CMD_ROOT_USER.
	km: keymap.Keymap
	def_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+e", command = CMD_OUTER, scope = SCOPE_OUTER},
		{seq = "ctrl+e", command = CMD_INNER, scope = SCOPE_INNER},
		{seq = "ctrl+u", command = CMD_INNER, scope = SCOPE_INNER},
	}
	user_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+u", command = CMD_ROOT_USER, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "app default", bindings = def_bindings[:]},
		{source = .User, name = "user", bindings = user_bindings[:]},
	}
	build_test_keymap(t, &km, layers[:])
	defer keymap.keymap_destroy(&km)

	ui: gui.Ui
	init_with_km(t, &ui, &km)
	defer gui.destroy(&ui)

	Counts :: struct {
		root_user: int,
		outer_cmd: int,
		inner_cmd: int,
		leaf_keys: int,
	}
	frame :: proc(ui: ^gui.Ui, c: ^Counts) {
		gui.frame_begin(ui, 300, 100, 0)
		if gui.command_received(ui, 0, CMD_ROOT_USER) do c.root_user += 1
		outer := gui.node_open(ui, "outer", {width = gui.px(200), height = gui.px(80)}, {}, scope = SCOPE_OUTER)
		if gui.command_received(ui, outer, CMD_OUTER) do c.outer_cmd += 1
		if gui.command_received(ui, outer, CMD_INNER) do c.inner_cmd += 100 // must never land on outer

		inner := gui.node_open(ui, "inner", {width = gui.px(100), height = gui.px(60)}, {}, scope = SCOPE_INNER)
		if gui.command_received(ui, inner, CMD_INNER) do c.inner_cmd += 1

		leaf := gui.node_open(ui, "leaf", {width = gui.px(50), height = gui.px(20)}, {flags = {.Hit, .Focusable}})
		for ev in gui.node_events(ui, leaf) {
			if _, ok := ev.(keymap.Key_Event); ok do c.leaf_keys += 1
		}
		gui.node_close(ui) // leaf
		gui.node_close(ui) // inner
		gui.node_close(ui) // outer
		gui.frame_end(ui)
	}

	c: Counts
	frame(&ui, &c)
	// Focus leaf via Tab.
	gui.input_key(&ui, keymap.K_TAB, true, {})
	frame(&ui, &c)
	frame(&ui, &c)

	// Deeper scope (SCOPE_INNER) beats SCOPE_OUTER and lands on inner node only.
	gui.input_key(&ui, keymap.K_E, true, {.Ctrl})
	frame(&ui, &c)
	testing.expect_value(t, c.inner_cmd, 1)
	testing.expect_value(t, c.outer_cmd, 0)
	testing.expect_value(t, c.leaf_keys, 0)

	// ROOT User override beats scoped Default and lands on root node (0).
	gui.input_key(&ui, keymap.K_U, true, {.Ctrl})
	frame(&ui, &c)
	testing.expect_value(t, c.root_user, 1)
	testing.expect_value(t, c.inner_cmd, 1)
}

@(test)
repeated_scope_lands_on_deepest_owner :: proc(t: ^testing.T) {
	km: keymap.Keymap
	def_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+e", command = CMD_OUTER, scope = SCOPE_OUTER},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "app", bindings = def_bindings[:]},
	}
	build_test_keymap(t, &km, layers[:])
	defer keymap.keymap_destroy(&km)

	ui: gui.Ui
	init_with_km(t, &ui, &km)
	defer gui.destroy(&ui)

	hits: [2]int
	frame :: proc(ui: ^gui.Ui, hits: ^[2]int) {
		gui.frame_begin(ui, 300, 100, 0)
		a := gui.node_open(ui, "outer_a", {width = gui.px(200), height = gui.px(80)}, {}, scope = SCOPE_OUTER)
		if gui.command_received(ui, a, CMD_OUTER) do hits[0] += 1
		b := gui.node_open(ui, "outer_b", {width = gui.px(100), height = gui.px(40)}, {flags = {.Hit, .Focusable}}, scope = SCOPE_OUTER)
		if gui.command_received(ui, b, CMD_OUTER) do hits[1] += 1
		gui.node_close(ui)
		gui.node_close(ui)
		gui.frame_end(ui)
	}

	frame(&ui, &hits)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	frame(&ui, &hits)
	frame(&ui, &hits)

	gui.input_key(&ui, keymap.K_E, true, {.Ctrl})
	frame(&ui, &hits)
	testing.expect_value(t, hits[0], 0)
	testing.expect_value(t, hits[1], 1)
}

@(test)
unhandled_and_release_reach_focused_node_in_order :: proc(t: ^testing.T) {
	km: keymap.Keymap
	def_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+e", command = CMD_INNER, scope = SCOPE_INNER},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "app", bindings = def_bindings[:]},
	}
	build_test_keymap(t, &km, layers[:])
	defer keymap.keymap_destroy(&km)

	ui: gui.Ui
	init_with_km(t, &ui, &km)
	defer gui.destroy(&ui)

	recorded: [8]gui.Node_Event
	rec_len := 0
	frame :: proc(ui: ^gui.Ui, recorded: ^[8]gui.Node_Event, rec_len: ^int) {
		gui.frame_begin(ui, 300, 100, 0)
		n := gui.node_open(ui, "editor", {width = gui.px(100), height = gui.px(40)}, {flags = {.Hit, .Focusable}}, scope = SCOPE_INNER)
		for ev in gui.node_events(ui, n) {
			if rec_len^ < len(recorded) {
				recorded[rec_len^] = ev
				rec_len^ += 1
			}
		}
		gui.node_close(ui)
		gui.frame_end(ui)
	}

	frame(&ui, &recorded, &rec_len)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	frame(&ui, &recorded, &rec_len)
	rec_len = 0

	// Mix raw key down, bound command, and raw key release in one batch (L7).
	gui.input_key(&ui, keymap.K_A, true, {})
	gui.input_key(&ui, keymap.K_E, true, {.Ctrl})
	gui.input_key(&ui, keymap.K_E, false, {.Ctrl})
	gui.input_key(&ui, keymap.K_A, false, {})
	frame(&ui, &recorded, &rec_len)

	testing.expect_value(t, rec_len, 4)
	e0, ok0 := recorded[0].(keymap.Key_Event)
	testing.expect(t, ok0 && e0.key == keymap.K_A && e0.down, "event 0: K_A down")
	c1, ok1 := recorded[1].(keymap.Command)
	testing.expect(t, ok1 && c1 == CMD_INNER, "event 1: CMD_INNER")
	e2, ok2 := recorded[2].(keymap.Key_Event)
	testing.expect(t, ok2 && e2.key == keymap.K_E && !e2.down, "event 2: K_E release")
	e3, ok3 := recorded[3].(keymap.Key_Event)
	testing.expect(t, ok3 && e3.key == keymap.K_A && !e3.down, "event 3: K_A release")
}

@(test)
two_chord_sequence_across_frames_and_focus_reset :: proc(t: ^testing.T) {
	km: keymap.Keymap
	def_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+k ctrl+s", command = CMD_CHORD, scope = keymap.ROOT},
		{seq = "ctrl+r", command = CMD_NO_REPEAT, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "app", bindings = def_bindings[:]},
	}
	build_test_keymap(t, &km, layers[:])
	defer keymap.keymap_destroy(&km)

	ui: gui.Ui
	init_with_km(t, &ui, &km)
	defer gui.destroy(&ui)

	chord_hits := 0
	no_rep_hits := 0
	show_b := true
	frame :: proc(ui: ^gui.Ui, chord_hits, no_rep_hits: ^int, show_b: bool) {
		gui.frame_begin(ui, 300, 100, 0)
		if gui.command_received(ui, 0, CMD_CHORD) do chord_hits^ += 1
		if gui.command_received(ui, 0, CMD_NO_REPEAT) do no_rep_hits^ += 1
		if w.row(ui, gap = 4) {
			w.button(ui, "A")
			if show_b do w.button(ui, "B")
		}
		gui.frame_end(ui)
	}

	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	frame(&ui, &chord_hits, &no_rep_hits, show_b)

	// Chord 1 on frame N -> Pending, nothing delivered.
	gui.input_key(&ui, keymap.K_K, true, {.Ctrl})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, chord_hits, 0)
	testing.expect_value(t, gui.key_status(&ui).kind, keymap.Result_Kind.Pending)

	// Chord 2 on frame N+1 -> Command delivered.
	gui.input_key(&ui, keymap.K_S, true, {.Ctrl})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, chord_hits, 1)
	testing.expect_value(t, gui.key_status(&ui).kind, keymap.Result_Kind.Command)
	testing.expect_value(t, gui.key_status(&ui).command, CMD_CHORD)

	// Start Pending again, then move focus via pointer click -> resolver resets.
	gui.input_key(&ui, keymap.K_K, true, {.Ctrl})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, gui.key_status(&ui).kind, keymap.Result_Kind.Pending)

	// Click button B (button A is at x=0..34, gap 4, B starts at x=38).
	gui.input_mouse_move(&ui, 45, 10)
	gui.input_mouse_button(&ui, true)
	gui.input_mouse_button(&ui, false)
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect(t, gui.key_status(&ui).kind != .Pending, "focus change cleared Pending")

	// Pressing Ctrl+S now must NOT complete the old Ctrl+K Ctrl+S sequence.
	gui.input_key(&ui, keymap.K_S, true, {.Ctrl})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, chord_hits, 1)

	// Start Pending on B, then make B vanish -> resolver resets.
	gui.input_key(&ui, keymap.K_K, true, {.Ctrl})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, gui.key_status(&ui).kind, keymap.Result_Kind.Pending)
	show_b = false
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect(t, gui.key_status(&ui).kind != .Pending, "vanished focus cleared Pending")
	gui.input_key(&ui, keymap.K_S, true, {.Ctrl})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, chord_hits, 1)

	// Wrong second chord -> Discarded.
	gui.input_key(&ui, keymap.K_K, true, {.Ctrl})
	gui.input_key(&ui, keymap.K_X, true, {.Ctrl})
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, chord_hits, 1)
	testing.expect_value(t, gui.key_status(&ui).kind, keymap.Result_Kind.Discarded)

	// Repeat on non-repeatable command -> Ignored_Repeat, nothing delivered.
	gui.input_key(&ui, keymap.K_R, true, {.Ctrl}, repeat = true)
	frame(&ui, &chord_hits, &no_rep_hits, show_b)
	testing.expect_value(t, no_rep_hits, 0)
	testing.expect_value(t, gui.key_status(&ui).kind, keymap.Result_Kind.Ignored_Repeat)
}

@(test)
disable_swallows_key_and_reports_unbound_status :: proc(t: ^testing.T) {
	km: keymap.Keymap
	def_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+e", command = CMD_OUTER, scope = keymap.ROOT},
	}
	user_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+e", kind = .Disable, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "app", bindings = def_bindings[:]},
		{source = .User, name = "user", bindings = user_bindings[:]},
	}
	build_test_keymap(t, &km, layers[:])
	defer keymap.keymap_destroy(&km)

	ui: gui.Ui
	init_with_km(t, &ui, &km)
	defer gui.destroy(&ui)

	root_cmds := 0
	node_evs := 0
	frame :: proc(ui: ^gui.Ui, root_cmds, node_evs: ^int) {
		gui.frame_begin(ui, 300, 100, 0)
		if gui.command_received(ui, 0, CMD_OUTER) do root_cmds^ += 1
		n := gui.node_open(ui, "box", {width = gui.px(40), height = gui.px(20)}, {flags = {.Hit, .Focusable}})
		node_evs^ += len(gui.node_events(ui, n))
		gui.node_close(ui)
		gui.frame_end(ui)
	}

	frame(&ui, &root_cmds, &node_evs)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	frame(&ui, &root_cmds, &node_evs)
	node_evs = 0

	gui.input_key(&ui, keymap.K_E, true, {.Ctrl})
	frame(&ui, &root_cmds, &node_evs)
	testing.expect_value(t, root_cmds, 0)
	testing.expect_value(t, node_evs, 0)
	testing.expect_value(t, gui.key_status(&ui).kind, keymap.Result_Kind.Unbound)
}

@(test)
ime_preedit_skips_resolve_and_delivers_raw :: proc(t: ^testing.T) {
	km: keymap.Keymap
	def_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+e", command = CMD_OUTER, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "app", bindings = def_bindings[:]},
	}
	build_test_keymap(t, &km, layers[:])
	defer keymap.keymap_destroy(&km)

	ui: gui.Ui
	init_with_km(t, &ui, &km)
	defer gui.destroy(&ui)

	root_cmds := 0
	raw_tabs := 0
	raw_ctrl_e := 0
	a_focused := false
	frame :: proc(ui: ^gui.Ui, root_cmds, raw_tabs, raw_ctrl_e: ^int, a_focused: ^bool) {
		gui.frame_begin(ui, 300, 100, 0)
		if gui.command_received(ui, 0, CMD_OUTER) do root_cmds^ += 1
		if w.row(ui) {
			a := gui.node_open(ui, "a", {width = gui.px(40), height = gui.px(20)}, {flags = {.Hit, .Focusable}})
			a_focused^ = .Focused in gui.response(ui, a)
			if gui.key_pressed(ui, a, keymap.K_TAB) do raw_tabs^ += 1
			if gui.key_pressed(ui, a, keymap.K_E, {.Ctrl}) do raw_ctrl_e^ += 1
			gui.node_close(ui)
			b := gui.node_open(ui, "b", {width = gui.px(40), height = gui.px(20)}, {flags = {.Hit, .Focusable}})
			gui.node_close(ui)
			_ = b
		}
		gui.frame_end(ui)
	}

	frame(&ui, &root_cmds, &raw_tabs, &raw_ctrl_e, &a_focused)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	frame(&ui, &root_cmds, &raw_tabs, &raw_ctrl_e, &a_focused)
	frame(&ui, &root_cmds, &raw_tabs, &raw_ctrl_e, &a_focused)
	testing.expect(t, a_focused, "A is focused")

	// Enable IME preedit: Tab and Ctrl+E must bypass resolve and reach A raw.
	gui.input_preedit(&ui, "ka", 2)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	gui.input_key(&ui, keymap.K_E, true, {.Ctrl})
	frame(&ui, &root_cmds, &raw_tabs, &raw_ctrl_e, &a_focused)
	testing.expect(t, a_focused, "Tab did not move focus during IME preedit")
	testing.expect_value(t, root_cmds, 0)
	testing.expect_value(t, raw_tabs, 1)
	testing.expect_value(t, raw_ctrl_e, 1)

	// End IME preedit: normal resolution resumes.
	gui.input_preedit(&ui, "", 0)
	gui.input_key(&ui, keymap.K_E, true, {.Ctrl})
	frame(&ui, &root_cmds, &raw_tabs, &raw_ctrl_e, &a_focused)
	testing.expect_value(t, root_cmds, 1)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	frame(&ui, &root_cmds, &raw_tabs, &raw_ctrl_e, &a_focused)
	frame(&ui, &root_cmds, &raw_tabs, &raw_ctrl_e, &a_focused)
	testing.expect(t, !a_focused, "Tab moves focus once preedit ends")
}

@(test)
init_default_keymap_and_app_keymap_error_handling :: proc(t: ^testing.T) {
	// 1. Config.keymap == nil builds gui's default keymap and works.
	{
		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.measure_text = km_measure
		testing.expect_value(t, gui.init(&ui, cfg), nil)
		defer gui.destroy(&ui)
		frame :: proc(ui: ^gui.Ui) -> gui.Response {
			gui.frame_begin(ui, 200, 100, 0)
			r := w.button(ui, "A")
			gui.frame_end(ui)
			return r
		}
		_ = frame(&ui)
		gui.input_key(&ui, keymap.K_TAB, true, {})
		r := frame(&ui)
		testing.expect(t, .Focused in r, "default keymap navigates focus with Tab")
	}

	// 2. An app keymap with a build Error makes gui.init fail loudly.
	{
		km: keymap.Keymap
		testing.expect_value(t, keymap.keymap_init(&km), mem.Allocator_Error.None)
		defer keymap.keymap_destroy(&km)
		gui.commands_register(&km)
		keymap.command_register(&km, CMD_OUTER, {name = "test.outer"})
		bad := [?]keymap.Binding_Spec {
			{seq = "shift+a", command = CMD_OUTER, scope = keymap.ROOT}, // L5 Printable Error
		}
		layers := [?]keymap.Layer {
			{source = .Default, name = "bad", bindings = bad[:]},
		}
		problems := keymap.keymap_build(&km, keymap.platform_host(), layers[:])
		testing.expect(t, len(problems) > 0 && problems[0].severity == .Error, "expected Printable Error")

		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.keymap = &km
		err := gui.init(&ui, cfg)
		testing.expect_value(t, err, gui.Keymap_Error.Build_Failed)
	}

	// 3. An app keymap with only a Warning succeeds in gui.init.
	{
		km: keymap.Keymap
		testing.expect_value(t, keymap.keymap_init(&km), mem.Allocator_Error.None)
		defer keymap.keymap_destroy(&km)
		gui.commands_register(&km)
		keymap.command_register(&km, CMD_OUTER, {name = "test.outer"})
		warn := [?]keymap.Binding_Spec {
			{seq = "ctrl+[", command = CMD_OUTER, scope = keymap.ROOT}, // Layout_Sensitive Warning
		}
		layers := [?]keymap.Layer {
			{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
			{source = .Default, name = "warn", bindings = warn[:]},
		}
		problems := keymap.keymap_build(&km, keymap.platform_host(), layers[:])
		testing.expect(t, len(problems) > 0 && problems[0].severity == .Warning, "expected Warning")

		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.keymap = &km
		testing.expect_value(t, gui.init(&ui, cfg), nil)
		gui.destroy(&ui)
	}

	// 4. An unbuilt or empty app keymap makes gui.init fail loudly with Build_Failed.
	{
		empty_km: keymap.Keymap
		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.keymap = &empty_km
		testing.expect_value(t, gui.init(&ui, cfg), gui.Keymap_Error.Build_Failed)
	}
	{
		unbuilt_km: keymap.Keymap
		testing.expect_value(t, keymap.keymap_init(&unbuilt_km), mem.Allocator_Error.None)
		defer keymap.keymap_destroy(&unbuilt_km)
		gui.commands_register(&unbuilt_km)
		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.keymap = &unbuilt_km
		testing.expect_value(t, gui.init(&ui, cfg), gui.Keymap_Error.Build_Failed)
	}

	// 5. A built app keymap that forgot gui.commands_register makes gui.init fail loudly.
	{
		km: keymap.Keymap
		testing.expect_value(t, keymap.keymap_init(&km), mem.Allocator_Error.None)
		defer keymap.keymap_destroy(&km)
		keymap.command_register(&km, CMD_OUTER, {name = "test.outer"})
		app_only := [?]keymap.Binding_Spec {
			{seq = "ctrl+e", command = CMD_OUTER, scope = keymap.ROOT},
		}
		layers := [?]keymap.Layer {
			{source = .App, name = "app", bindings = app_only[:]},
		}
		problems := keymap.keymap_build(&km, keymap.platform_host(), layers[:])
		testing.expect_value(t, len(problems), 0)

		ui: gui.Ui
		cfg := gui.DEFAULT_CONFIG
		cfg.max_nodes = 64
		cfg.keymap = &km
		testing.expect_value(t, gui.init(&ui, cfg), gui.Keymap_Error.Missing_Gui_Commands)
	}
}

@(test)
deep_scope_path_over_capacity_reports_instead_of_dropping_silently :: proc(t: ^testing.T) {
	ui: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 256
	cfg.max_depth = gui.MAX_SCOPE_PATH + 16
	cfg.measure_text = km_measure
	testing.expect_value(t, gui.init(&ui, cfg), nil)
	defer gui.destroy(&ui)

	// Nest MAX_SCOPE_PATH + 2 non-ROOT scopes; MAX_SCOPE_PATH - 1 fit alongside ROOT,
	// so 3 scopes must be reported as dropped.
	depth :: gui.MAX_SCOPE_PATH + 2
	frame :: proc(ui: ^gui.Ui) -> []string {
		gui.frame_begin(ui, 200, 100, 0)
		errs := gui.errors_take(ui)
		for i in 0 ..< depth {
			flags: gui.Node_Flags = {.Hit, .Focusable} if i == depth - 1 else {}
			gui.node_open(ui, "s", {width = gui.px(40), height = gui.px(20)}, {flags = flags}, key = u64(i), scope = keymap.Scope(0x2000 + u32(i)))
		}
		for _ in 0 ..< depth do gui.node_close(ui)
		gui.frame_end(ui)
		return errs
	}

	_ = frame(&ui)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	_ = frame(&ui) // Tab focuses the deepest node; next frame syncs its scope path
	errs := frame(&ui)
	testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "3 scopes dropped"), "expected dropped-scopes report")
}

@(test)
held_keys_over_capacity_reports_instead_of_dropping_silently :: proc(t: ^testing.T) {
	ui: gui.Ui
	cfg := gui.DEFAULT_CONFIG
	cfg.max_nodes = 64
	cfg.measure_text = km_measure
	testing.expect_value(t, gui.init(&ui, cfg), nil)
	defer gui.destroy(&ui)

	gui.frame_begin(&ui, 200, 100, 0)
	w.button(&ui, "A")
	gui.frame_end(&ui)

	// Press MAX_KEYS_HELD + 2 distinct keys without releasing.
	for i in 0 ..< gui.MAX_KEYS_HELD + 2 {
		gui.input_key(&ui, keymap.Key(u32(keymap.K_A) + u32(i)), true, {})
	}
	gui.frame_begin(&ui, 200, 100, 0)
	errs := gui.errors_take(&ui)
	gui.frame_end(&ui)
	testing.expect(t, len(errs) > 0 && strings.contains(errs[0], "2 held keys dropped"), "expected held-keys overflow report")

	// Release one held key; adding a new key now fits without error.
	gui.input_key(&ui, keymap.K_A, false, {})
	gui.input_key(&ui, keymap.K_Z, true, {})
	gui.frame_begin(&ui, 200, 100, 0)
	testing.expect_value(t, len(gui.errors_take(&ui)), 0)
	testing.expect(t, gui.key_down(&ui, keymap.K_Z), "K_Z fits after releasing K_A")
	testing.expect(t, !gui.key_down(&ui, keymap.K_A), "K_A released")
	gui.frame_end(&ui)
}

@(test)
keymap_resolution_allocates_nothing_per_frame :: proc(t: ^testing.T) {
	km: keymap.Keymap
	def_bindings := [?]keymap.Binding_Spec {
		{seq = "ctrl+e", command = CMD_INNER, scope = SCOPE_INNER},
		{seq = "ctrl+k ctrl+s", command = CMD_CHORD, scope = keymap.ROOT},
	}
	layers := [?]keymap.Layer {
		{source = .Default, name = "gui focus", bindings = gui.FOCUS_KEYS},
		{source = .Default, name = "app", bindings = def_bindings[:]},
	}
	build_test_keymap(t, &km, layers[:])
	defer keymap.keymap_destroy(&km)

	ui: gui.Ui
	init_with_km(t, &ui, &km)
	defer gui.destroy(&ui)

	step :: proc(ui: ^gui.Ui) {
		gui.frame_begin(ui, 300, 100, 0)
		_ = gui.command_received(ui, 0, CMD_CHORD)
		n := gui.node_open(ui, "ed", {width = gui.px(80), height = gui.px(20)}, {flags = {.Hit, .Focusable}}, scope = SCOPE_INNER)
		_ = gui.command_received(ui, n, CMD_INNER)
		_ = gui.key_pressed(ui, n, keymap.K_A)
		gui.node_close(ui)
		gui.frame_end(ui)
	}

	// Warm up frame buffers.
	step(&ui)
	gui.input_key(&ui, keymap.K_TAB, true, {})
	step(&ui)
	step(&ui)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)

	for _ in 0 ..< 10 {
		gui.input_key(&ui, keymap.K_A, true, {})
		gui.input_key(&ui, keymap.K_E, true, {.Ctrl})
		gui.input_key(&ui, keymap.K_K, true, {.Ctrl})
		step(&ui)
		gui.input_key(&ui, keymap.K_S, true, {.Ctrl})
		gui.input_key(&ui, keymap.K_A, false, {})
		gui.input_key(&ui, keymap.K_E, false, {.Ctrl})
		step(&ui)
	}
	testing.expect_value(t, track.total_allocation_count, 0)
}
