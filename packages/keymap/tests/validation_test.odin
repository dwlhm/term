package keymap_tests

import km ".."
import "core:mem"
import "core:strings"
import "core:testing"

@(test)
validation_all_problem_codes_and_diagnostics :: proc(t: ^testing.T) {
	CMD_A :: km.Command(1)
	CMD_B :: km.Command(2)
	CMD_UNREG :: km.Command(999)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_A, {name = "cmd.a"})
	km.command_register(&k, CMD_B, {name = "cmd.b"})

	// 1) Printable (L5) across all 3 platforms.
	{
		// Shift+A is printable on all platforms; message includes source, layer, index, and file:line only when loc is set.
		loc_here := #location()
		specs := []km.Binding_Spec {
			{seq = "shift+a", command = CMD_A, scope = km.ROOT, loc = loc_here},
			{seq = "space", command = CMD_A, scope = km.ROOT}, // no loc
		}
		for plat in km.Platform {
			probs := km.keymap_build(&k, plat, {{source = .App, name = "my_app", bindings = specs}})
			testing.expect_value(t, len(probs), 2)
			testing.expect_value(t, probs[0].code, km.Problem_Code.Printable)
			testing.expect_value(t, probs[0].severity, km.Severity.Error)
			testing.expect(t, strings.contains(probs[0].message, "App"), probs[0].message)
			testing.expect(t, strings.contains(probs[0].message, "my_app"), probs[0].message)
			testing.expect(t, strings.contains(probs[0].message, "#0"), probs[0].message)
			testing.expect(t, strings.contains(probs[0].message, "validation_test.odin:"), probs[0].message)

			testing.expect_value(t, probs[1].code, km.Problem_Code.Printable)
			testing.expect(t, strings.contains(probs[1].message, "#1"), probs[1].message)
			testing.expect(t, !strings.contains(probs[1].message, "validation_test.odin:"), probs[1].message)
		}

		// Alt+A / Shift+Alt+A: printable on Mac, NOT printable on Windows/Linux (Alt+A is Alt_Letter warning on Win/Linux).
		alt_a := []km.Binding_Spec{{seq = "alt+a", command = CMD_A, scope = km.ROOT}}
		p_mac := km.keymap_build(&k, .Mac, {{source = .Default, name = "d", bindings = alt_a}})
		testing.expect_value(t, len(p_mac), 1)
		testing.expect_value(t, p_mac[0].code, km.Problem_Code.Printable)

		p_lin := km.keymap_build(&k, .Linux, {{source = .Default, name = "d", bindings = alt_a}})
		testing.expect_value(t, len(p_lin), 1)
		testing.expect_value(t, p_lin[0].code, km.Problem_Code.Alt_Letter)
		testing.expect_value(t, p_lin[0].severity, km.Severity.Warning)

		// Ctrl+Alt+A / Ctrl+Alt+Shift+A: printable on Windows (AltGr), NOT printable on Mac/Linux.
		ctrl_alt_a := []km.Binding_Spec{{seq = "ctrl+alt+a", command = CMD_A, scope = km.ROOT}}
		p_win := km.keymap_build(&k, .Windows, {{source = .User, name = "u", bindings = ctrl_alt_a}})
		testing.expect_value(t, len(p_win), 1)
		testing.expect_value(t, p_win[0].code, km.Problem_Code.Printable)

		p_lin_ca := km.keymap_build(&k, .Linux, {{source = .User, name = "u", bindings = ctrl_alt_a}})
		testing.expect_value(t, len(p_lin_ca), 0)

		p_mac_ca := km.keymap_build(&k, .Mac, {{source = .User, name = "u", bindings = ctrl_alt_a}})
		testing.expect_value(t, len(p_mac_ca), 0)
	}

	// 2) Duplicate & Prefix within same (scope, source), allowed across sources.
	{
		dup := []km.Binding_Spec {
			{seq = "ctrl+k", command = CMD_A, scope = km.ROOT},
			{seq = "ctrl+k", command = CMD_B, scope = km.ROOT},
		}
		probs := km.keymap_build(&k, .Linux, {{source = .Default, name = "d", bindings = dup}})
		testing.expect_value(t, len(probs), 1)
		testing.expect_value(t, probs[0].code, km.Problem_Code.Duplicate)
		testing.expect_value(t, probs[0].severity, km.Severity.Error)

		pref := []km.Binding_Spec {
			{seq = "ctrl+k", command = CMD_A, scope = km.ROOT},
			{seq = "ctrl+k ctrl+s", command = CMD_B, scope = km.ROOT},
		}
		probs = km.keymap_build(&k, .Linux, {{source = .Default, name = "d", bindings = pref}})
		testing.expect_value(t, len(probs), 1)
		testing.expect_value(t, probs[0].code, km.Problem_Code.Prefix)
		testing.expect_value(t, probs[0].severity, km.Severity.Error)

		// Across sources: both duplicate and prefix are allowed (L9).
		probs = km.keymap_build(&k, .Linux, {
			{source = .Default, name = "d", bindings = {{seq = "ctrl+k", command = CMD_A, scope = km.ROOT}}},
			{source = .App, name = "a", bindings = {{seq = "ctrl+k ctrl+s", command = CMD_B, scope = km.ROOT}}},
			{source = .User, name = "u", bindings = {{seq = "ctrl+k", command = CMD_B, scope = km.ROOT}}},
		})
		testing.expect_value(t, len(probs), 0)
	}

	// 3) Too_Long, Parse, Unknown_Command.
	{
		bad := []km.Binding_Spec {
			{seq = "ctrl+a ctrl+b ctrl+c ctrl+d ctrl+e", command = CMD_A, scope = km.ROOT},
			{seq = "ctrl+shft+p", command = CMD_A, scope = km.ROOT},
			{seq = "ctrl+a", command = CMD_UNREG, scope = km.ROOT},
		}
		probs := km.keymap_build(&k, .Linux, {{source = .User, name = "u", bindings = bad}})
		testing.expect_value(t, len(probs), 3)
		testing.expect_value(t, probs[0].code, km.Problem_Code.Too_Long)
		testing.expect_value(t, probs[1].code, km.Problem_Code.Parse)
		testing.expect_value(t, probs[2].code, km.Problem_Code.Unknown_Command)
	}

	// 4) Warnings: Reserved, Layout_Sensitive, Alt_Letter (never on User).
	{
		warns := []km.Binding_Spec {
			{seq = "alt+f4", command = CMD_A, scope = km.ROOT},
			{seq = "ctrl+[", command = CMD_B, scope = km.ROOT},
			{seq = "alt+f", command = CMD_A, scope = km.ROOT},
		}
		p_win := km.keymap_build(&k, .Windows, {{source = .App, name = "app", bindings = warns}})
		testing.expect_value(t, len(p_win), 3)
		testing.expect_value(t, p_win[0].code, km.Problem_Code.Reserved)
		testing.expect_value(t, p_win[0].severity, km.Severity.Warning)
		testing.expect_value(t, p_win[1].code, km.Problem_Code.Layout_Sensitive)
		testing.expect_value(t, p_win[1].severity, km.Severity.Warning)
		testing.expect_value(t, p_win[2].code, km.Problem_Code.Alt_Letter)
		testing.expect_value(t, p_win[2].severity, km.Severity.Warning)

		// Build still succeeded despite warnings: alt+f4 resolves!
		r: km.Resolver
		path := [?]km.Scope{km.ROOT}
		res := km.resolve(&k, &r, path[:], {key = km.K_F4, mods = {.Alt}, down = true})
		testing.expect_value(t, res.kind, km.Result_Kind.Command)
		testing.expect_value(t, res.command, CMD_A)

		// Same bindings in User layer produce 0 warnings.
		p_user := km.keymap_build(&k, .Windows, {{source = .User, name = "user", bindings = warns}})
		testing.expect_value(t, len(p_user), 0)

		// Alt+F4 is NOT reserved on Mac.
		p_mac := km.keymap_build(&k, .Mac, {{source = .App, name = "app", bindings = {{seq = "alt+f4", command = CMD_A, scope = km.ROOT}}}})
		testing.expect_value(t, len(p_mac), 0)

		// macOS app menu items (Cmd+H, Cmd+M, Cmd+Q) are NOT system-reserved;
		// Spotlight (Cmd+Space) and App Switcher (Cmd+Tab) ARE system-reserved.
		p_mac_app_menu := km.keymap_build(&k, .Mac, {
			{
				source = .App,
				name = "app",
				bindings = {
					{seq = "cmd+h", command = CMD_A, scope = km.ROOT},
					{seq = "cmd+m", command = CMD_B, scope = km.ROOT},
					{seq = "cmd+q", command = CMD_A, scope = km.ROOT},
				},
			},
		})
		testing.expect_value(t, len(p_mac_app_menu), 0)

		p_mac_sys := km.keymap_build(&k, .Mac, {
			{
				source = .App,
				name = "app",
				bindings = {
					{seq = "cmd+space", command = CMD_A, scope = km.ROOT},
					{seq = "cmd+tab", command = CMD_B, scope = km.ROOT},
				},
			},
		})
		testing.expect_value(t, len(p_mac_sys), 2)
		testing.expect_value(t, p_mac_sys[0].code, km.Problem_Code.Reserved)
		testing.expect_value(t, p_mac_sys[1].code, km.Problem_Code.Reserved)
	}

	// 5) Rejected build installs 0 bindings (clears any previous valid build).
	{
		probs := km.keymap_build(&k, .Linux, {{source = .User, name = "u", bindings = {{seq = "shift+a", command = CMD_A, scope = km.ROOT}}}})
		testing.expect_value(t, len(probs), 1)
		r: km.Resolver
		path := [?]km.Scope{km.ROOT}
		res := km.resolve(&k, &r, path[:], {key = km.K_F4, mods = {.Alt}, down = true})
		testing.expect_value(t, res.kind, km.Result_Kind.Unhandled)
	}
}

@(test)
init_rejects_non_positive_config :: proc(t: ^testing.T) {
	k: km.Keymap
	base := km.DEFAULT_CONFIG

	bad_configs := [?]km.Config {
		{}, // all zeros
		{max_commands = 0, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = -1, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_bindings = 0, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_bindings = -5, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_bindings = base.max_bindings, max_problems = 0, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_bindings = base.max_bindings, max_problems = -1, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = 0},
		{max_commands = base.max_commands, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = -16},
	}

	for cfg in bad_configs {
		err := km.keymap_init(&k, cfg)
		testing.expect_value(t, err, mem.Allocator_Error.Invalid_Argument)
	}
}

@(test)
validation_capacity_and_duplicate_command_id :: proc(t: ^testing.T) {
	k: km.Keymap
	cfg := km.Config{max_commands = 2, max_bindings = 2, max_problems = 16, message_buf_bytes = 4096}
	testing.expect_value(t, km.keymap_init(&k, cfg), nil)
	defer km.keymap_destroy(&k)

	km.command_register(&k, km.Command(1), {name = "c1"})
	km.command_register(&k, km.Command(1), {name = "c1_dup"}) // Duplicate command id
	km.command_register(&k, km.Command(2), {name = "c2"})
	km.command_register(&k, km.Command(3), {name = "c3_overflow"}) // Over max_commands

	specs := []km.Binding_Spec {
		{seq = "ctrl+a", command = km.Command(1), scope = km.ROOT},
		{seq = "ctrl+b", command = km.Command(2), scope = km.ROOT},
		{seq = "ctrl+c", command = km.Command(1), scope = km.ROOT}, // Over max_bindings
	}
	probs := km.keymap_build(&k, .Linux, {{source = .Default, name = "d", bindings = specs}})
	has_dup := false
	cap_count := 0
	for p in probs {
		testing.expect_value(t, p.severity, km.Severity.Error)
		if p.code == .Duplicate do has_dup = true
		if p.code == .Capacity do cap_count += 1
	}
	testing.expect(t, has_dup, "expected Duplicate problem for reused command id")
	testing.expect_value(t, cap_count, 2) // 1 for commands, 1 for bindings
}

@(test)
spec_example_tables_zero_errors_zero_warnings_and_section_4 :: proc(t: ^testing.T) {
	SCOPE_TEXT_FIELD :: km.Scope(0x0201)

	FOCUS_NEXT :: km.Command(0x0101)
	FOCUS_PREV :: km.Command(0x0102)

	TEXT_MOVE_WORD_START_LEFT   :: km.Command(0x0201)
	TEXT_MOVE_WORD_START_RIGHT  :: km.Command(0x0202)
	TEXT_MOVE_WORD_END_RIGHT    :: km.Command(0x0203)
	TEXT_MOVE_LINE_START        :: km.Command(0x0204)
	TEXT_MOVE_LINE_END          :: km.Command(0x0205)
	TEXT_MOVE_UP                :: km.Command(0x0206)
	TEXT_MOVE_DOWN              :: km.Command(0x0207)
	TEXT_SCROLL_TO_START        :: km.Command(0x0208)
	TEXT_DELETE_WORD_START_LEFT :: km.Command(0x0209)
	TEXT_DELETE_WORD_START_RIGHT :: km.Command(0x020A)
	TEXT_DELETE_WORD_END_RIGHT  :: km.Command(0x020B)
	TEXT_DELETE_TO_LINE_START   :: km.Command(0x020C)
	TEXT_UNDO                   :: km.Command(0x020D)
	TEXT_REDO                   :: km.Command(0x020E)

	APP_SAVE        :: km.Command(0x1001)
	APP_KEYMAP_EDIT :: km.Command(0x1002)

	FOCUS_KEYS := []km.Binding_Spec {
		{seq = "tab", command = FOCUS_NEXT, scope = km.ROOT},
		{seq = "shift+tab", command = FOCUS_PREV, scope = km.ROOT},
	}

	TEXT_KEYS_MAC := []km.Binding_Spec {
		{seq = "alt+left", command = TEXT_MOVE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD},
		{seq = "alt+right", command = TEXT_MOVE_WORD_END_RIGHT, scope = SCOPE_TEXT_FIELD},
		{seq = "cmd+right", command = TEXT_MOVE_LINE_END, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+right", command = TEXT_MOVE_LINE_END, scope = SCOPE_TEXT_FIELD},
		{seq = "up", command = TEXT_MOVE_UP, scope = SCOPE_TEXT_FIELD},
		{seq = "down", command = TEXT_MOVE_DOWN, scope = SCOPE_TEXT_FIELD},
		{seq = "home", command = TEXT_SCROLL_TO_START, scope = SCOPE_TEXT_FIELD},
		{seq = "alt+backspace", command = TEXT_DELETE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD},
		{seq = "alt+delete", command = TEXT_DELETE_WORD_END_RIGHT, scope = SCOPE_TEXT_FIELD},
		{seq = "cmd+backspace", command = TEXT_DELETE_TO_LINE_START, scope = SCOPE_TEXT_FIELD},
		{seq = "cmd+z", command = TEXT_UNDO, scope = SCOPE_TEXT_FIELD},
		{seq = "shift+cmd+z", command = TEXT_REDO, scope = SCOPE_TEXT_FIELD},
	}

	TEXT_KEYS_WINDOWS := []km.Binding_Spec {
		{seq = "ctrl+left", command = TEXT_MOVE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+right", command = TEXT_MOVE_WORD_START_RIGHT, scope = SCOPE_TEXT_FIELD},
		{seq = "home", command = TEXT_MOVE_LINE_START, scope = SCOPE_TEXT_FIELD},
		{seq = "end", command = TEXT_MOVE_LINE_END, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+backspace", command = TEXT_DELETE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+delete", command = TEXT_DELETE_WORD_START_RIGHT, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+z", command = TEXT_UNDO, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+y", command = TEXT_REDO, scope = SCOPE_TEXT_FIELD},
	}

	TEXT_KEYS_LINUX := []km.Binding_Spec {
		{seq = "ctrl+left", command = TEXT_MOVE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+right", command = TEXT_MOVE_WORD_END_RIGHT, scope = SCOPE_TEXT_FIELD},
		{seq = "home", command = TEXT_MOVE_LINE_START, scope = SCOPE_TEXT_FIELD},
		{seq = "end", command = TEXT_MOVE_LINE_END, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+backspace", command = TEXT_DELETE_WORD_START_LEFT, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+delete", command = TEXT_DELETE_WORD_END_RIGHT, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+z", command = TEXT_UNDO, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+y", command = TEXT_REDO, scope = SCOPE_TEXT_FIELD},
		{seq = "ctrl+shift+z", command = TEXT_REDO, scope = SCOPE_TEXT_FIELD},
	}

	APP_KEYS := []km.Binding_Spec {
		{seq = "primary+s", command = APP_SAVE, scope = km.ROOT},
		{seq = "primary+k primary+s", command = APP_KEYMAP_EDIT, scope = km.ROOT},
	}

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)

	all_cmds := [?]km.Command {
		FOCUS_NEXT, FOCUS_PREV,
		TEXT_MOVE_WORD_START_LEFT, TEXT_MOVE_WORD_START_RIGHT, TEXT_MOVE_WORD_END_RIGHT,
		TEXT_MOVE_LINE_START, TEXT_MOVE_LINE_END, TEXT_MOVE_UP, TEXT_MOVE_DOWN,
		TEXT_SCROLL_TO_START, TEXT_DELETE_WORD_START_LEFT, TEXT_DELETE_WORD_START_RIGHT,
		TEXT_DELETE_WORD_END_RIGHT, TEXT_DELETE_TO_LINE_START, TEXT_UNDO, TEXT_REDO,
		APP_SAVE, APP_KEYMAP_EDIT,
	}
	for c in all_cmds {
		km.command_register(&k, c, {name = "cmd", repeat = true})
	}

	path := [?]km.Scope{km.ROOT, SCOPE_TEXT_FIELD}

	// Mac: 0 Error, 0 Warning, and spot-check §4 table.
	{
		probs := km.keymap_build(&k, .Mac, {
			{source = .Default, name = "gui focus", bindings = FOCUS_KEYS},
			{source = .Default, name = "gui text", bindings = TEXT_KEYS_MAC},
			{source = .App, name = "app", bindings = APP_KEYS},
		})
		testing.expect_value(t, len(probs), 0)

		r: km.Resolver
		res := km.resolve(&k, &r, path[:], {key = km.K_RIGHT, mods = {.Alt}, down = true})
		testing.expect_value(t, res, km.Result{kind = .Command, command = TEXT_MOVE_WORD_END_RIGHT, scope = SCOPE_TEXT_FIELD})

		res = km.resolve(&k, &r, path[:], {key = km.K_HOME, down = true})
		testing.expect_value(t, res, km.Result{kind = .Command, command = TEXT_SCROLL_TO_START, scope = SCOPE_TEXT_FIELD})

		res = km.resolve(&k, &r, path[:], {key = km.K_K, mods = {.Super}, down = true})
		testing.expect_value(t, res.kind, km.Result_Kind.Pending)
		res = km.resolve(&k, &r, path[:], {key = km.K_S, mods = {.Super}, down = true})
		testing.expect_value(t, res, km.Result{kind = .Command, command = APP_KEYMAP_EDIT, scope = km.ROOT})
	}

	// Windows: 0 Error, 0 Warning.
	{
		probs := km.keymap_build(&k, .Windows, {
			{source = .Default, name = "gui focus", bindings = FOCUS_KEYS},
			{source = .Default, name = "gui text", bindings = TEXT_KEYS_WINDOWS},
			{source = .App, name = "app", bindings = APP_KEYS},
		})
		testing.expect_value(t, len(probs), 0)

		r: km.Resolver
		res := km.resolve(&k, &r, path[:], {key = km.K_RIGHT, mods = {.Ctrl}, down = true})
		testing.expect_value(t, res, km.Result{kind = .Command, command = TEXT_MOVE_WORD_START_RIGHT, scope = SCOPE_TEXT_FIELD})
	}

	// Linux: 0 Error, 0 Warning.
	{
		probs := km.keymap_build(&k, .Linux, {
			{source = .Default, name = "gui focus", bindings = FOCUS_KEYS},
			{source = .Default, name = "gui text", bindings = TEXT_KEYS_LINUX},
			{source = .App, name = "app", bindings = APP_KEYS},
		})
		testing.expect_value(t, len(probs), 0)

		r: km.Resolver
		res := km.resolve(&k, &r, path[:], {key = km.K_RIGHT, mods = {.Ctrl}, down = true})
		testing.expect_value(t, res, km.Result{kind = .Command, command = TEXT_MOVE_WORD_END_RIGHT, scope = SCOPE_TEXT_FIELD})
	}
}

@(test)
zero_allocations_after_init :: proc(t: ^testing.T) {
	CMD_SAVE :: km.Command(1)
	CMD_CHORD :: km.Command(2)
	SCOPE_ED :: km.Scope(10)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)

	km.command_register(&k, CMD_SAVE, {name = "app.save", repeat = false})
	km.command_register(&k, CMD_CHORD, {name = "app.chord", repeat = true})

	layers := [?]km.Layer {
		{
			source = .Default,
			name = "default",
			bindings = {
				{seq = "primary+s", command = CMD_SAVE, scope = km.ROOT},
				{seq = "primary+k primary+s", command = CMD_CHORD, scope = SCOPE_ED},
			},
		},
	}
	path := [?]km.Scope{km.ROOT, SCOPE_ED}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)

	for _ in 0 ..< 10 {
		probs := km.keymap_build(&k, .Linux, layers[:])
		testing.expect_value(t, len(probs), 0)

		r: km.Resolver
		res := km.resolve(&k, &r, path[:], {key = km.K_S, mods = {.Ctrl}, down = true})
		testing.expect_value(t, res.kind, km.Result_Kind.Command)

		res = km.resolve(&k, &r, path[:], {key = km.K_K, mods = {.Ctrl}, down = true})
		testing.expect_value(t, res.kind, km.Result_Kind.Pending)

		res = km.resolve(&k, &r, path[:], {key = km.K_S, mods = {.Ctrl}, down = true})
		testing.expect_value(t, res.kind, km.Result_Kind.Command)

		out: [4]km.Sequence
		n := km.bindings_of(&k, CMD_CHORD, path[:], out[:])
		testing.expect_value(t, n, 1)

		buf: [64]u8
		_ = km.sequence_format(out[0], .Linux, buf[:])
	}

	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
test_command_registered :: proc(t: ^testing.T) {
	// Zero/uninitialized keymap safely reports false.
	empty: km.Keymap
	testing.expect(t, !km.command_registered(&empty, km.COMMAND_NONE), "COMMAND_NONE is never registered")
	testing.expect(t, !km.command_registered(&empty, km.Command(1)), "uninitialized keymap has no commands")

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), mem.Allocator_Error.None)
	defer km.keymap_destroy(&k)

	CMD_A :: km.Command(10)
	CMD_B :: km.Command(11)
	testing.expect(t, !km.command_registered(&k, CMD_A), "not yet registered")
	km.command_register(&k, CMD_A, {name = "a"})
	testing.expect(t, km.command_registered(&k, CMD_A), "CMD_A registered")
	testing.expect(t, !km.command_registered(&k, CMD_B), "CMD_B not registered")
	testing.expect(t, !km.command_registered(&k, km.COMMAND_NONE), "COMMAND_NONE still false")
}
