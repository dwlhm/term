package keymap_tests

import km ".."
import "core:testing"

// Named cases ported from VS Code (src/vs/platform/keybinding/test/common/keybindingResolver.test.ts)
// and Zed (crates/gpui/src/keymap.rs @ 72729192efec27c9f1072f5fba3c272dc38ee2fa).
//
// Note on caller misuse (rev 85): resolve() and bindings_of() enforce
// `len(path) > 0 && path[0] == ROOT` via assert_contextless / assert. Odin's
// test runner aborts on assertion failure without catching panics, so this
// invariant is enforced in code and documented rather than executed in-process.

@(test)
vscode_kbs_having_common_prefix_later_defined_wins :: proc(t: ^testing.T) {
	// Source: microsoft/vscode src/vs/platform/keybinding/test/common/keybindingResolver.test.ts
	// lines 519-528 (bindings) and 634-636 ("KBs having common prefix - the one defined later is returned").
	// Adapted to keymap v0: L9 forbids prefix conflicts within the same (scope, source),
	// so the shorter binding lives in Default and the longer overriding sequence lives in App
	// (higher precedence), and non-printable chords are used to satisfy L5.
	CMD_SHORT :: km.Command(1)
	CMD_LONG :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_SHORT, {name = "shadowed"})
	km.command_register(&k, CMD_LONG, {name = "long_multi_chord_2"})

	probs := km.keymap_build(&k, .Linux, {
		{source = .Default, name = "default", bindings = {{seq = "ctrl+b ctrl+c", command = CMD_SHORT, scope = km.ROOT}}},
		{source = .App, name = "app", bindings = {{seq = "ctrl+b ctrl+c ctrl+i", command = CMD_LONG, scope = km.ROOT}}},
	})
	testing.expect_value(t, len(probs), 0)

	r: km.Resolver
	path := [?]km.Scope{km.ROOT}
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_B, mods = {.Ctrl}, down = true}).kind, km.Result_Kind.Pending)
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_C, mods = {.Ctrl}, down = true}).kind, km.Result_Kind.Pending)
	res := km.resolve(&k, &r, path[:], {key = km.K_I, mods = {.Ctrl}, down = true})
	testing.expect_value(t, res, km.Result{kind = .Command, command = CMD_LONG, scope = km.ROOT})
}

@(test)
vscode_removal_with_not_matching_keybinding :: proc(t: ^testing.T) {
	// Source: microsoft/vscode src/vs/platform/keybinding/test/common/keybindingResolver.test.ts
	// lines 126-138 ("removal with not matching keybinding").
	// Unbind of yes1 on ctrl+b does not remove yes1 on ctrl+a or yes2 on ctrl+b.
	CMD_YES1 :: km.Command(1)
	CMD_YES2 :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_YES1, {name = "yes1"})
	km.command_register(&k, CMD_YES2, {name = "yes2"})

	probs := km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "default",
			bindings = {
				{seq = "ctrl+a", command = CMD_YES1, scope = km.ROOT},
				{seq = "ctrl+b", command = CMD_YES2, scope = km.ROOT},
			},
		},
		{
			source = .User,
			name = "user",
			bindings = {
				{seq = "ctrl+b", command = CMD_YES1, kind = .Unbind, scope = km.ROOT},
			},
		},
	})
	testing.expect_value(t, len(probs), 0)

	r: km.Resolver
	path := [?]km.Scope{km.ROOT}
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_A, mods = {.Ctrl}, down = true}), km.Result{kind = .Command, command = CMD_YES1, scope = km.ROOT})
	testing.expect_value(t, km.resolve(&k, &r, path[:], {key = km.K_B, mods = {.Ctrl}, down = true}), km.Result{kind = .Command, command = CMD_YES2, scope = km.ROOT})
}

@(test)
vscode_removal_with_unspecified_keybinding_rejected :: proc(t: ^testing.T) {
	// Source: microsoft/vscode src/vs/platform/keybinding/test/common/keybindingResolver.test.ts
	// lines 155-167 ("removal with unspecified keybinding").
	// Intentional divergence (keymap Spec v0 rev 85, Model data / Target):
	// Unbind always requires a sequence (1..MAX_SEQ chords); empty seq is a Parse error.
	CMD_YES1 :: km.Command(1)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_YES1, {name = "yes1"})

	probs := km.keymap_build(&k, .Linux, {
		{source = .Default, name = "default", bindings = {{seq = "ctrl+a", command = CMD_YES1, scope = km.ROOT}}},
		{source = .User, name = "user", bindings = {{seq = "", command = CMD_YES1, kind = .Unbind, scope = km.ROOT}}},
	})
	testing.expect_value(t, len(probs), 1)
	testing.expect_value(t, probs[0].code, km.Problem_Code.Parse)
	testing.expect_value(t, probs[0].severity, km.Severity.Error)
}

@(test)
zed_test_depth_precedence :: proc(t: ^testing.T) {
	// Source: zed-industries/gpui crates/gpui/src/keymap.rs @ 7272919 lines 393-416
	// (test_depth_precedence): deeper scope ("editor") wins over shallower ("pane").
	SCOPE_PANE :: km.Scope(1)
	SCOPE_EDITOR :: km.Scope(2)
	CMD_BETA :: km.Command(1)
	CMD_GAMMA :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_BETA, {name = "beta"})
	km.command_register(&k, CMD_GAMMA, {name = "gamma"})
	km.scope_register(&k, SCOPE_PANE, "pane")
	km.scope_register(&k, SCOPE_EDITOR, "editor")

	probs := km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "default",
			bindings = {
				{seq = "ctrl+a", command = CMD_BETA, scope = SCOPE_PANE},
				{seq = "ctrl+a", command = CMD_GAMMA, scope = SCOPE_EDITOR},
			},
		},
	})
	testing.expect_value(t, len(probs), 0)

	r: km.Resolver
	path := [?]km.Scope{km.ROOT, SCOPE_PANE, SCOPE_EDITOR}
	res := km.resolve(&k, &r, path[:], {key = km.K_A, mods = {.Ctrl}, down = true})
	testing.expect_value(t, res, km.Result{kind = .Command, command = CMD_GAMMA, scope = SCOPE_EDITOR})
}

@(test)
zed_test_disable_weaker_sources_only :: proc(t: ^testing.T) {
	// Source: zed-industries/gpui crates/gpui/src/keymap.rs @ 7272919 lines 622-688
	// (test_disable_weaker_sources_only):
	// 1) App Disable disables Default Run in same scope -> Unbound.
	// 2) User Run at ROOT survives Default and App Disables in editor.
	// 3) User Run at shallower scope (workspace) survives deeper App Disable (editor).
	// 4) User Disable disables Default and App Runs -> Unbound.
	SCOPE_WORKSPACE :: km.Scope(1)
	SCOPE_EDITOR :: km.Scope(2)
	CMD_ALPHA :: km.Command(1)
	CMD_BETA :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_ALPHA, {name = "alpha"})
	km.command_register(&k, CMD_BETA, {name = "beta"})
	km.scope_register(&k, SCOPE_WORKSPACE, "workspace")
	km.scope_register(&k, SCOPE_EDITOR, "editor")

	r: km.Resolver
	ed_path := [?]km.Scope{km.ROOT, SCOPE_EDITOR}
	ws_ed_path := [?]km.Scope{km.ROOT, SCOPE_WORKSPACE, SCOPE_EDITOR}
	ev := km.Key_Event{key = km.K_X, mods = {.Ctrl}, down = true}

	// Case 1: App Disable disables Default Run.
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .Default, name = "d", bindings = {{seq = "ctrl+x", command = CMD_ALPHA, scope = SCOPE_EDITOR}}},
		{source = .App, name = "a", bindings = {{seq = "ctrl+x", kind = .Disable, scope = SCOPE_EDITOR}}},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, ed_path[:], ev).kind, km.Result_Kind.Unbound)

	// Case 2: User Run at ROOT is not affected by Default/App Disables in editor.
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .Default, name = "d", bindings = {{seq = "ctrl+x", kind = .Disable, scope = SCOPE_EDITOR}}},
		{source = .App, name = "a", bindings = {{seq = "ctrl+x", kind = .Disable, scope = SCOPE_EDITOR}}},
		{source = .User, name = "u", bindings = {{seq = "ctrl+x", command = CMD_BETA, scope = km.ROOT}}},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, ed_path[:], ev), km.Result{kind = .Command, command = CMD_BETA, scope = km.ROOT})

	// Case 3: User Run at shallower scope (workspace) survives deeper App Disable (editor).
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .App, name = "a", bindings = {{seq = "ctrl+x", kind = .Disable, scope = SCOPE_EDITOR}}},
		{source = .User, name = "u", bindings = {{seq = "ctrl+x", command = CMD_BETA, scope = SCOPE_WORKSPACE}}},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, ws_ed_path[:], ev), km.Result{kind = .Command, command = CMD_BETA, scope = SCOPE_WORKSPACE})

	// Case 4: User Disable disables Default and App Runs.
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .Default, name = "d", bindings = {{seq = "ctrl+x", command = CMD_ALPHA, scope = SCOPE_EDITOR}}},
		{source = .App, name = "a", bindings = {{seq = "ctrl+x", command = CMD_BETA, scope = SCOPE_EDITOR}}},
		{source = .User, name = "u", bindings = {{seq = "ctrl+x", kind = .Disable, scope = SCOPE_EDITOR}}},
	})), 0)
	testing.expect_value(t, km.resolve(&k, &r, ed_path[:], ev).kind, km.Result_Kind.Unbound)
}

@(test)
zed_test_fail_to_disable :: proc(t: ^testing.T) {
	// Source: zed-industries/gpui crates/gpui/src/keymap.rs @ 7272919 lines 691-711
	// (test_fail_to_disable): Disable at shallower scope (workspace) does not disable
	// Run at deeper scope (editor) within the same source.
	SCOPE_WORKSPACE :: km.Scope(1)
	SCOPE_EDITOR :: km.Scope(2)
	CMD_ALPHA :: km.Command(1)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_ALPHA, {name = "alpha"})
	km.scope_register(&k, SCOPE_WORKSPACE, "workspace")
	km.scope_register(&k, SCOPE_EDITOR, "editor")

	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "ctrl+x", command = CMD_ALPHA, scope = SCOPE_EDITOR},
				{seq = "ctrl+x", kind = .Disable, scope = SCOPE_WORKSPACE},
			},
		},
	})), 0)

	r: km.Resolver
	path := [?]km.Scope{km.ROOT, SCOPE_WORKSPACE, SCOPE_EDITOR}
	res := km.resolve(&k, &r, path[:], {key = km.K_X, mods = {.Ctrl}, down = true})
	testing.expect_value(t, res, km.Result{kind = .Command, command = CMD_ALPHA, scope = SCOPE_EDITOR})
}

@(test)
zed_test_pending_match_and_overriding_prefix :: proc(t: ^testing.T) {
	// Source: zed-industries/gpui crates/gpui/src/keymap.rs @ 7272919 lines 736-757
	// (test_pending_match_enabled) and lines 801-822 (test_overriding_prefix).
	// Spec v0 deliberately resolves prefix conflicts by full precedence with no 1s timeout:
	// - Deeper exact binding ("ctrl+x" in Editor) beats shallower longer seq ("ctrl+x ctrl+0" in Workspace) -> Command immediately.
	// - Deeper longer seq ("ctrl+x ctrl+0" in Editor) beats shallower exact binding ("ctrl+x" in Workspace) -> Pending.
	SCOPE_WORKSPACE :: km.Scope(1)
	SCOPE_PANE :: km.Scope(2)
	SCOPE_EDITOR :: km.Scope(3)
	CMD_ALPHA :: km.Command(1)
	CMD_BETA :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_ALPHA, {name = "alpha"})
	km.command_register(&k, CMD_BETA, {name = "beta"})
	km.scope_register(&k, SCOPE_WORKSPACE, "workspace")
	km.scope_register(&k, SCOPE_PANE, "pane")
	km.scope_register(&k, SCOPE_EDITOR, "editor")

	path := [?]km.Scope{km.ROOT, SCOPE_WORKSPACE, SCOPE_PANE, SCOPE_EDITOR}

	// Deeper exact beats shallower prefix -> Command immediately, not Pending.
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "ctrl+x ctrl+0", command = CMD_ALPHA, scope = SCOPE_WORKSPACE},
				{seq = "ctrl+x", command = CMD_BETA, scope = SCOPE_EDITOR},
			},
		},
	})), 0)
	r: km.Resolver
	res := km.resolve(&k, &r, path[:], {key = km.K_X, mods = {.Ctrl}, down = true})
	testing.expect_value(t, res, km.Result{kind = .Command, command = CMD_BETA, scope = SCOPE_EDITOR})
	testing.expect_value(t, r.pending.len, u8(0))

	// Deeper prefix beats shallower exact -> Pending, then second chord runs Alpha.
	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "ctrl+x", command = CMD_BETA, scope = SCOPE_WORKSPACE},
				{seq = "ctrl+x ctrl+0", command = CMD_ALPHA, scope = SCOPE_EDITOR},
			},
		},
	})), 0)
	res = km.resolve(&k, &r, path[:], {key = km.K_X, mods = {.Ctrl}, down = true})
	testing.expect_value(t, res.kind, km.Result_Kind.Pending)
	res = km.resolve(&k, &r, path[:], {key = km.K_0, mods = {.Ctrl}, down = true})
	testing.expect_value(t, res, km.Result{kind = .Command, command = CMD_ALPHA, scope = SCOPE_EDITOR})
}

@(test)
zed_test_targeted_unbind_l3 :: proc(t: ^testing.T) {
	// Source: zed-industries/gpui crates/gpui/src/keymap.rs @ 7272919 lines 882-904
	// (test_targeted_unbind_ignores_target_context).
	// Adapted to keymap v0's scope tree (no context predicates) as an L3 case:
	// Unbind(Alpha) at deeper scope removes Alpha bound at shallower scope, while
	// Beta on the same seq remains live.
	SCOPE_EDITOR :: km.Scope(1)
	SCOPE_COMPLETIONS :: km.Scope(2)
	SCOPE_PREDICTION :: km.Scope(3)
	CMD_ALPHA :: km.Command(1)
	CMD_BETA :: km.Command(2)

	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)
	km.command_register(&k, CMD_ALPHA, {name = "alpha"})
	km.command_register(&k, CMD_BETA, {name = "beta"})
	km.scope_register(&k, SCOPE_EDITOR, "editor")
	km.scope_register(&k, SCOPE_COMPLETIONS, "completions")
	km.scope_register(&k, SCOPE_PREDICTION, "prediction")

	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{
			source = .Default,
			name = "d",
			bindings = {
				{seq = "tab", command = CMD_ALPHA, scope = SCOPE_EDITOR},
				{seq = "tab", command = CMD_BETA, scope = SCOPE_COMPLETIONS},
				{seq = "tab", command = CMD_ALPHA, kind = .Unbind, scope = SCOPE_PREDICTION},
			},
		},
	})), 0)

	r: km.Resolver
	path := [?]km.Scope{km.ROOT, SCOPE_EDITOR, SCOPE_COMPLETIONS, SCOPE_PREDICTION}
	res := km.resolve(&k, &r, path[:], {key = km.K_TAB, down = true})
	testing.expect_value(t, res, km.Result{kind = .Command, command = CMD_BETA, scope = SCOPE_COMPLETIONS})
}

@(test)
longer_seq_disable_does_not_swallow_prefix :: proc(t: ^testing.T) {
	// Spec v0 rev 85: Disable is a candidate only when d.seq == s'.
	// Disable("ctrl+k ctrl+s") alone + input "ctrl+k" -> Unhandled (or Discarded if pending).
	k: km.Keymap
	testing.expect_value(t, km.keymap_init(&k), nil)
	defer km.keymap_destroy(&k)

	testing.expect_value(t, len(km.keymap_build(&k, .Linux, {
		{source = .User, name = "u", bindings = {{seq = "ctrl+k ctrl+s", kind = .Disable, scope = km.ROOT}}},
	})), 0)

	r: km.Resolver
	path := [?]km.Scope{km.ROOT}
	res := km.resolve(&k, &r, path[:], {key = km.K_K, mods = {.Ctrl}, down = true})
	testing.expect_value(t, res.kind, km.Result_Kind.Unhandled)
	testing.expect_value(t, r.pending.len, u8(0))
}
