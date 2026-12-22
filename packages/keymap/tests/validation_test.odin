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
		{max_commands = 0, max_scopes = base.max_scopes, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = -1, max_scopes = base.max_scopes, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_scopes = 0, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_scopes = -1, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_scopes = base.max_scopes, max_bindings = 0, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_scopes = base.max_scopes, max_bindings = -5, max_problems = base.max_problems, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_scopes = base.max_scopes, max_bindings = base.max_bindings, max_problems = 0, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_scopes = base.max_scopes, max_bindings = base.max_bindings, max_problems = -1, message_buf_bytes = base.message_buf_bytes},
		{max_commands = base.max_commands, max_scopes = base.max_scopes, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = 0},
		{max_commands = base.max_commands, max_scopes = base.max_scopes, max_bindings = base.max_bindings, max_problems = base.max_problems, message_buf_bytes = -16},
	}

	for cfg in bad_configs {
		err := km.keymap_init(&k, cfg)
		testing.expect_value(t, err, mem.Allocator_Error.Invalid_Argument)
	}
}

@(test)
validation_capacity_and_duplicate_command_id :: proc(t: ^testing.T) {
	k: km.Keymap
	cfg := km.Config{max_commands = 2, max_scopes = 2, max_bindings = 2, max_problems = 16, message_buf_bytes = 4096}
	testing.expect_value(t, km.keymap_init(&k, cfg), nil)
	defer km.keymap_destroy(&k)

	km.command_register(&k, km.Command(1), {name = "c1"})
	km.command_register(&k, km.Command(1), {name = "c1_dup"}) // Duplicate command id
	km.command_register(&k, km.Command(2), {name = "c2"})
	km.command_register(&k, km.Command(3), {name = "c3_overflow"}) // Over max_commands

	km.scope_register(&k, km.Scope(1), "s1")
	km.scope_register(&k, km.Scope(2), "s2_overflow") // Over max_scopes (ROOT + s1 = 2)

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
	testing.expect_value(t, cap_count, 3) // 1 for commands, 1 for scopes, 1 for bindings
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

	Cmd_Spec :: struct {
		id:   km.Command,
		name: string,
	}
	all_cmds := [?]Cmd_Spec {
		{FOCUS_NEXT, "focus.next"},
		{FOCUS_PREV, "focus.prev"},
		{TEXT_MOVE_WORD_START_LEFT, "text.move_word_start_left"},
		{TEXT_MOVE_WORD_START_RIGHT, "text.move_word_start_right"},
		{TEXT_MOVE_WORD_END_RIGHT, "text.move_word_end_right"},
		{TEXT_MOVE_LINE_START, "text.move_line_start"},
		{TEXT_MOVE_LINE_END, "text.move_line_end"},
		{TEXT_MOVE_UP, "text.move_up"},
		{TEXT_MOVE_DOWN, "text.move_down"},
		{TEXT_SCROLL_TO_START, "text.scroll_to_start"},
		{TEXT_DELETE_WORD_START_LEFT, "text.delete_word_start_left"},
		{TEXT_DELETE_WORD_START_RIGHT, "text.delete_word_start_right"},
		{TEXT_DELETE_WORD_END_RIGHT, "text.delete_word_end_right"},
		{TEXT_DELETE_TO_LINE_START, "text.delete_to_line_start"},
		{TEXT_UNDO, "text.undo"},
		{TEXT_REDO, "text.redo"},
		{APP_SAVE, "app.save"},
		{APP_KEYMAP_EDIT, "app.keymap_edit"},
	}
	for c in all_cmds {
		km.command_register(&k, c.id, {name = c.name, repeat = true})
	}
	km.scope_register(&k, SCOPE_TEXT_FIELD, "text_field")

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
	km.scope_register(&k, SCOPE_ED, "editor")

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

		_, _ = km.command_name(&k, CMD_SAVE)
		_, _ = km.scope_name(&k, SCOPE_ED)
		_, _ = km.scope_lookup(&k, "missing_scope")
		cmd_buf: [8]km.Command
		_ = km.command_list(&k, cmd_buf[:])
		_ = km.platform_host()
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

@(test)
names_scopes_lookup_and_ready_problems :: proc(t: ^testing.T) {
	// Zero/uninitialized keymap: not ready, empty problems, lookups return false.
	empty: km.Keymap
	testing.expect(t, !km.keymap_ready(&empty), "zero keymap must not be ready")
	testing.expect_value(t, len(km.keymap_problems(&empty)), 0)
	_, ok_c := km.command_lookup(&empty, "a")
	testing.expect(t, !ok_c, "command_lookup on zero keymap")
	_, ok_s := km.scope_lookup(&empty, "root")
	testing.expect(t, !ok_s, "scope_lookup on zero keymap")

	// Initialized keymap: ROOT pre-registered as "root", not ready before first build.
	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), mem.Allocator_Error.None)
	defer km.keymap_destroy(&k)

	testing.expect(t, !km.keymap_ready(&k), "initialized keymap not ready before build")
	testing.expect_value(t, len(km.keymap_problems(&k)), 0)

	root_sc, root_ok := km.scope_lookup(&k, "root")
	testing.expect(t, root_ok, "ROOT pre-registered as 'root'")
	testing.expect_value(t, root_sc, km.ROOT)

	SCOPE_TEXT :: km.Scope(0x0201)
	CMD_SAVE :: km.Command(0x1001)
	CMD_SAME_NAME :: km.Command(0x1002)

	km.scope_register(&k, SCOPE_TEXT, "text_field")
	km.command_register(&k, CMD_SAVE, {name = "app.save_01"})
	// Command and scope may share the same name ("unique per kind").
	km.command_register(&k, CMD_SAME_NAME, {name = "text_field"})

	sc, sc_ok := km.scope_lookup(&k, "text_field")
	testing.expect(t, sc_ok, "scope_lookup finds registered scope")
	testing.expect_value(t, sc, SCOPE_TEXT)

	c_id, c_ok := km.command_lookup(&k, "app.save_01")
	testing.expect(t, c_ok, "command_lookup finds registered command")
	testing.expect_value(t, c_id, CMD_SAVE)

	c_same, c_same_ok := km.command_lookup(&k, "text_field")
	testing.expect(t, c_same_ok, "command and scope can share a name")
	testing.expect_value(t, c_same, CMD_SAME_NAME)

	// Valid build -> ready = true, problems = empty.
	probs := km.keymap_build(&k, .Linux, {
		{source = .Default, name = "d", bindings = {{seq = "ctrl+s", command = CMD_SAVE, scope = SCOPE_TEXT}}},
	})
	testing.expect_value(t, len(probs), 0)
	testing.expect(t, km.keymap_ready(&k), "valid build sets ready")
	testing.expect_value(t, len(km.keymap_problems(&k)), 0)

	// Warning-only build -> ready = true, keymap_problems returns the warning.
	probs = km.keymap_build(&k, .Linux, {
		{source = .App, name = "a", bindings = {{seq = "ctrl+[", command = CMD_SAVE, scope = SCOPE_TEXT}}},
	})
	testing.expect_value(t, len(probs), 1)
	testing.expect_value(t, probs[0].severity, km.Severity.Warning)
	testing.expect(t, km.keymap_ready(&k), "warning-only build is ready")
	testing.expect_value(t, len(km.keymap_problems(&k)), 1)

	// Error build -> ready = false, messages print scope name ("text_field", "root"), not numbers.
	probs = km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "shift+a", command = CMD_SAVE, scope = SCOPE_TEXT},
				{seq = "ctrl+k", command = CMD_SAVE, scope = km.ROOT},
				{seq = "ctrl+k", command = CMD_SAME_NAME, scope = km.ROOT},
				{seq = "ctrl+x", command = CMD_SAVE, scope = km.Scope(0x9999)}, // Unknown_Scope
			},
		},
	})
	testing.expect(t, !km.keymap_ready(&k), "failed build clears ready")
	testing.expect_value(t, len(km.keymap_problems(&k)), len(probs))

	has_printable_named := false
	has_dup_named := false
	has_unknown_scope := false
	for p in probs {
		if p.code == .Printable {
			testing.expect(t, strings.contains(p.message, "in scope text_field"), p.message)
			has_printable_named = true
		}
		if p.code == .Duplicate {
			testing.expect(t, strings.contains(p.message, "in scope root"), p.message)
			has_dup_named = true
		}
		if p.code == .Unknown_Scope {
			testing.expect_value(t, p.severity, km.Severity.Error)
			has_unknown_scope = true
		}
	}
	testing.expect(t, has_printable_named, "expected Printable error with scope name")
	testing.expect(t, has_dup_named, "expected Duplicate error with scope name 'root'")
	testing.expect(t, has_unknown_scope, "expected Unknown_Scope error")

	// Bad_Name and Duplicate_Name for commands and scopes, plus re-registering ROOT.
	k2: km.Keymap
	testing.expect_value(t, km.keymap_init(&k2), mem.Allocator_Error.None)
	defer km.keymap_destroy(&k2)

	km.command_register(&k2, km.Command(1), {name = ""})              // Bad_Name (empty)
	km.command_register(&k2, km.Command(2), {name = "Bad.Upper"})     // Bad_Name (uppercase)
	km.command_register(&k2, km.Command(3), {name = "has-dash"})      // Bad_Name (dash)
	km.command_register(&k2, km.Command(4), {name = "good.name_1"})   // OK
	km.command_register(&k2, km.Command(5), {name = "good.name_1"})   // Duplicate_Name
	km.scope_register(&k2, km.ROOT, "other")                          // Duplicate (ROOT id)
	km.scope_register(&k2, km.Scope(10), "")                          // Bad_Name (empty)
	km.scope_register(&k2, km.Scope(11), "Bad Space")                 // Bad_Name (uppercase/space)
	km.scope_register(&k2, km.Scope(12), "root")                      // Duplicate_Name ("root")
	km.scope_register(&k2, km.Scope(13), "editor")                    // OK
	km.scope_register(&k2, km.Scope(14), "editor")                    // Duplicate_Name

	probs2 := km.keymap_build(&k2, .Linux, nil)
	testing.expect(t, !km.keymap_ready(&k2), "registration errors fail build")
	bad_name_count := 0
	dup_name_count := 0
	dup_id_count := 0
	for p in probs2 {
		testing.expect_value(t, p.severity, km.Severity.Error)
		#partial switch p.code {
		case .Bad_Name:       bad_name_count += 1
		case .Duplicate_Name: dup_name_count += 1
		case .Duplicate:      dup_id_count += 1
		}
	}
	testing.expect_value(t, bad_name_count, 5)
	testing.expect_value(t, dup_name_count, 3)
	testing.expect_value(t, dup_id_count, 1)
}

@(test)
scope_none_lookup_register_and_unchecked_loader :: proc(t: ^testing.T) {
	// Zero/uninitialized keymap: scope_lookup miss returns (SCOPE_NONE, false).
	empty: km.Keymap
	s_empty, ok_empty := km.scope_lookup(&empty, "root")
	testing.expect(t, !ok_empty, "uninitialized scope_lookup must fail")
	testing.expect_value(t, s_empty, km.SCOPE_NONE)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), mem.Allocator_Error.None)
	defer km.keymap_destroy(&k)

	CMD_SAVE :: km.Command(1)
	SCOPE_ED :: km.Scope(10)
	km.command_register(&k, CMD_SAVE, {name = "file.save"})
	km.scope_register(&k, SCOPE_ED, "editor")

	// Unknown name and empty name both return (SCOPE_NONE, false), never ROOT.
	s_miss, ok_miss := km.scope_lookup(&k, "does_not_exist")
	testing.expect(t, !ok_miss, "unknown scope must miss")
	testing.expect_value(t, s_miss, km.SCOPE_NONE)

	s_blank, ok_blank := km.scope_lookup(&k, "")
	testing.expect(t, !ok_blank, "empty scope name must miss")
	testing.expect_value(t, s_blank, km.SCOPE_NONE)

	// Loader ignores `ok` (`s, _ := scope_lookup(...)`) and builds -> build fails
	// with Unknown_Scope naming the entry (never silently binds to ROOT).
	ignored_scope, _ := km.scope_lookup(&k, "typo_editor")
	testing.expect_value(t, ignored_scope, km.SCOPE_NONE)

	loc := #location()
	probs := km.keymap_build(&k, .Linux, {
		{
			source = .User,
			name = "user_cfg",
			bindings = {
				{seq = "ctrl+s", command = CMD_SAVE, scope = SCOPE_ED},
				{seq = "ctrl+q", command = CMD_SAVE, scope = ignored_scope, loc = loc},
			},
		},
	})
	testing.expect(t, !km.keymap_ready(&k), "build with SCOPE_NONE binding must fail")
	testing.expect_value(t, len(probs), 1)
	testing.expect_value(t, probs[0].code, km.Problem_Code.Unknown_Scope)
	testing.expect_value(t, probs[0].severity, km.Severity.Error)
	testing.expect_value(t, probs[0].layer, "user_cfg")
	testing.expect_value(t, probs[0].entry_index, 1)
	testing.expect(t, strings.contains(probs[0].message, "user_cfg"), probs[0].message)
	testing.expect(t, strings.contains(probs[0].message, "#1"), probs[0].message)
	testing.expect(t, strings.contains(probs[0].message, "SCOPE_NONE"), probs[0].message)

	// Registering SCOPE_NONE is recorded and reported at build as an Error.
	k2: km.Keymap
	testing.expect_value(t, km.keymap_init(&k2), mem.Allocator_Error.None)
	defer km.keymap_destroy(&k2)

	km.scope_register(&k2, km.SCOPE_NONE, "reserved_none")
	// Must not have been registered.
	_, found_none := km.scope_name(&k2, km.SCOPE_NONE)
	testing.expect(t, !found_none, "SCOPE_NONE must not be registered")
	_, found_by_name := km.scope_lookup(&k2, "reserved_none")
	testing.expect(t, !found_by_name, "SCOPE_NONE registration must not add name")

	probs2 := km.keymap_build(&k2, .Linux, nil)
	testing.expect(t, !km.keymap_ready(&k2), "registering SCOPE_NONE must fail build")
	testing.expect_value(t, len(probs2), 1)
	testing.expect_value(t, probs2[0].severity, km.Severity.Error)
	testing.expect_value(t, probs2[0].code, km.Problem_Code.Unknown_Scope)
	testing.expect(t, strings.contains(probs2[0].message, "SCOPE_NONE"), probs2[0].message)
}

@(test)
command_name_scope_name_command_list_and_platform_host :: proc(t: ^testing.T) {
	// Zero/uninitialized keymap.
	empty: km.Keymap
	cn, c_ok := km.command_name(&empty, km.Command(1))
	testing.expect(t, !c_ok && cn == "", "command_name on zero keymap")
	sn, s_ok := km.scope_name(&empty, km.ROOT)
	testing.expect(t, !s_ok && sn == "", "scope_name on zero keymap")
	buf_empty: [4]km.Command
	testing.expect_value(t, km.command_list(&empty, buf_empty[:]), 0)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), mem.Allocator_Error.None)
	defer km.keymap_destroy(&k)

	// ROOT is pre-registered as "root"; SCOPE_NONE and unknown return ("", false).
	root_name, root_ok := km.scope_name(&k, km.ROOT)
	testing.expect(t, root_ok, "ROOT has name")
	testing.expect_value(t, root_name, "root")

	none_sname, none_sok := km.scope_name(&k, km.SCOPE_NONE)
	testing.expect(t, !none_sok && none_sname == "", "SCOPE_NONE has no name")

	unk_sname, unk_sok := km.scope_name(&k, km.Scope(999))
	testing.expect(t, !unk_sok && unk_sname == "", "unknown scope has no name")

	none_cname, none_cok := km.command_name(&k, km.COMMAND_NONE)
	testing.expect(t, !none_cok && none_cname == "", "COMMAND_NONE has no name")

	// Register scopes and commands in non-monotonic ID order to verify registration order.
	SCOPE_PANE   :: km.Scope(42)
	SCOPE_EDITOR :: km.Scope(7)
	CMD_C        :: km.Command(30)
	CMD_A        :: km.Command(10)
	CMD_B        :: km.Command(20)

	km.scope_register(&k, SCOPE_PANE, "pane")
	km.scope_register(&k, SCOPE_EDITOR, "editor")

	km.command_register(&k, CMD_C, {name = "cmd.c"})
	km.command_register(&k, km.COMMAND_NONE, {name = "cmd.bad_zero"}) // rejected
	km.command_register(&k, CMD_A, {name = "cmd.a"})
	km.command_register(&k, km.Command(99), {name = "Bad Name!"})     // rejected
	km.command_register(&k, CMD_B, {name = "cmd.b"})

	n1, ok1 := km.scope_name(&k, SCOPE_PANE)
	testing.expect(t, ok1 && n1 == "pane", "scope_name SCOPE_PANE")
	n2, ok2 := km.scope_name(&k, SCOPE_EDITOR)
	testing.expect(t, ok2 && n2 == "editor", "scope_name SCOPE_EDITOR")

	cn_c, cok_c := km.command_name(&k, CMD_C)
	testing.expect(t, cok_c && cn_c == "cmd.c", "command_name CMD_C")
	cn_a, cok_a := km.command_name(&k, CMD_A)
	testing.expect(t, cok_a && cn_a == "cmd.a", "command_name CMD_A")
	cn_b, cok_b := km.command_name(&k, CMD_B)
	testing.expect(t, cok_b && cn_b == "cmd.b", "command_name CMD_B")
	cn_u, cok_u := km.command_name(&k, km.Command(99))
	testing.expect(t, !cok_u && cn_u == "", "rejected command has no name")

	// command_list: nil/empty out, truncated out, full out (in registration order).
	testing.expect_value(t, km.command_list(&k, nil), 0)

	small: [2]km.Command
	testing.expect_value(t, km.command_list(&k, small[:]), 2)
	testing.expect_value(t, small[0], CMD_C)
	testing.expect_value(t, small[1], CMD_A)

	full: [8]km.Command
	testing.expect_value(t, km.command_list(&k, full[:]), 3)
	testing.expect_value(t, full[0], CMD_C)
	testing.expect_value(t, full[1], CMD_A)
	testing.expect_value(t, full[2], CMD_B)

	// platform_host matches ODIN_OS.
	expected_plat: km.Platform = .Mac when ODIN_OS == .Darwin else .Windows when ODIN_OS == .Windows else .Linux
	testing.expect_value(t, km.platform_host(), expected_plat)
}

@(test)
linux_gnome_reserved_shortcuts :: proc(t: ^testing.T) {
	CMD_A :: km.Command(1)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_A, {name = "cmd.a"})

	// Every GNOME desktop shortcut added from gsettings-desktop-schemas 51.0,
	// mutter 51.2, and gnome-shell 51.2 must warn Reserved on Linux for Default
	// and App layers, and emit 0 problems on User.
	new_gnome_chords := [?]string {
		// org.gnome.desktop.wm.keybindings
		"ctrl+alt+left",
		"ctrl+alt+right",
		"ctrl+alt+up",
		"ctrl+alt+down",
		"alt+grave",
		"shift+alt+grave",
		"alt+escape",
		"shift+alt+escape",
		"ctrl+alt+escape",
		"shift+ctrl+alt+escape",
		"alt+f2",
		"alt+f10",
		"shift+ctrl+alt+left",
		"shift+ctrl+alt+right",
		"shift+ctrl+alt+up",
		"shift+ctrl+alt+down",
		// org.gnome.mutter.wayland.keybindings
		"ctrl+alt+f1",
		"ctrl+alt+f2",
		"ctrl+alt+f3",
		"ctrl+alt+f4",
		"ctrl+alt+f5",
		"ctrl+alt+f6",
		"ctrl+alt+f7",
		"ctrl+alt+f8",
		"ctrl+alt+f9",
		"ctrl+alt+f10",
		"ctrl+alt+f11",
		"ctrl+alt+f12",
		// org.gnome.shell.keybindings
		"printscreen",
		"shift+ctrl+alt+r",
		"alt+printscreen",
		"shift+printscreen",
	}

	for seq in new_gnome_chords {
		spec := [?]km.Binding_Spec{{seq = seq, command = CMD_A, scope = km.ROOT}}

		for src in ([?]km.Source{.Default, .App}) {
			probs := km.keymap_build(&k, .Linux, {{source = src, name = "test", bindings = spec[:]}})
			testing.expectf(t, km.keymap_ready(&k), "Linux %v %s should build", src, seq)
			testing.expectf(t, len(probs) == 1, "Linux %v %s expected 1 problem, got %d", src, seq, len(probs))
			if len(probs) > 0 {
				testing.expectf(t, probs[0].code == .Reserved, "Linux %v %s expected Reserved, got %v", src, seq, probs[0].code)
				testing.expectf(t, probs[0].severity == .Warning, "Linux %v %s expected Warning, got %v", src, seq, probs[0].severity)
			}
		}

		// User layer never emits Reserved warnings.
		p_user := km.keymap_build(&k, .Linux, {{source = .User, name = "user", bindings = spec[:]}})
		testing.expectf(t, len(p_user) == 0, "Linux User %s expected 0 problems, got %d", seq, len(p_user))
	}

	// Mac and Windows tables are unchanged by the Linux GNOME additions:
	// none of the Linux-only GNOME chords fire Reserved on Mac or Windows.
	linux_only_chords := [?]string {
		"ctrl+alt+left",
		"ctrl+alt+right",
		"ctrl+alt+up",
		"ctrl+alt+down",
		"shift+alt+escape",
		"ctrl+alt+escape",
		"shift+ctrl+alt+escape",
		"alt+f2",
		"alt+f10",
		"shift+ctrl+alt+left",
		"shift+ctrl+alt+right",
		"shift+ctrl+alt+up",
		"shift+ctrl+alt+down",
		"ctrl+alt+f1",
		"ctrl+alt+f12",
		"shift+printscreen",
	}
	for seq in linux_only_chords {
		spec := [?]km.Binding_Spec{{seq = seq, command = CMD_A, scope = km.ROOT}}
		for plat in ([?]km.Platform{.Mac, .Windows}) {
			probs := km.keymap_build(&k, plat, {{source = .App, name = "app", bindings = spec[:]}})
			testing.expectf(t, len(probs) == 0, "%v App %s expected 0 problems, got %d", plat, seq, len(probs))
		}
	}

	// Existing Mac behavior on Alt+Grave (Option types text -> Printable, not Reserved)
	// and Windows behavior on Alt+Escape / PrintScreen / Alt+PrintScreen (already Windows Reserved)
	// remain unchanged.
	{
		alt_grave := [?]km.Binding_Spec{{seq = "alt+grave", command = CMD_A, scope = km.ROOT}}
		p_mac := km.keymap_build(&k, .Mac, {{source = .App, name = "app", bindings = alt_grave[:]}})
		testing.expect_value(t, len(p_mac), 1)
		testing.expect_value(t, p_mac[0].code, km.Problem_Code.Printable)

		p_win := km.keymap_build(&k, .Windows, {{source = .App, name = "app", bindings = alt_grave[:]}})
		testing.expect_value(t, len(p_win), 0)
	}
	{
		win_already_reserved := [?]string{"alt+escape", "printscreen", "alt+printscreen"}
		for seq in win_already_reserved {
			spec := [?]km.Binding_Spec{{seq = seq, command = CMD_A, scope = km.ROOT}}
			p_win := km.keymap_build(&k, .Windows, {{source = .App, name = "app", bindings = spec[:]}})
			testing.expectf(t, len(p_win) == 1 && p_win[0].code == .Reserved, "Windows %s should remain Reserved", seq)

			p_mac := km.keymap_build(&k, .Mac, {{source = .App, name = "app", bindings = spec[:]}})
			testing.expectf(t, len(p_mac) == 0, "Mac %s should remain unreserved", seq)
		}
	}
}
