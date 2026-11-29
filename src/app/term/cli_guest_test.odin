package term

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import program "../../features/program"

@(test)
test_guest_parse_accepts_the_documented_forms :: proc(t: ^testing.T) {
	cases := [][]string{
		{"--", "sh"},
		{"--as", "tester", "--", "claude"},
		{"--contract", "c.lua", "--", "sh", "-c", "echo hi"},
		{"--allow", "observe:sessions=any;expiry=never", "--", "sh"},
		{"--allow", "observe:sessions=any", "--allow", "act:sessions=own", "--", "sh"},
	}
	for args in cases {
		p := app_cli_guest_parse(args)
		if !testing.expectf(t, p.code == 0, "%v → code %d", args, p.code) do continue
		testing.expect(t, len(p.opts.cmd) > 0)
	}
	dflt := app_cli_guest_parse({"--as", "x", "--", "/usr/bin/claude"})
	testing.expect_value(t, dflt.opts.name, "x")
	base := app_cli_guest_parse({"--", "/usr/bin/claude"})
	testing.expect_value(t, base.opts.name, "claude")
	two := app_cli_guest_parse({"--allow", "observe:sessions=any", "--allow", "act:sessions=own", "--", "sh"})
	testing.expect_value(t, len(two.opts.allow), 2)
	help := app_cli_guest_parse({"--help"})
	testing.expect(t, help.help && help.code == 0)
}

@(test)
test_guest_parse_rejects_bad_forms_with_two :: proc(t: ^testing.T) {
	bad := [][]string{
		{}, {"sh"}, {"--"}, {"--as"}, {"--as", "", "--", "sh"},
		{"--as", "local", "--", "sh"}, {"--contract"}, {"--allow"},
		{"--contract", "", "--", "sh"}, {"--as", "a", "--as", "", "--", "sh"},
		{"-x", "1", "--", "sh"}, {"sh", "--", "sh"}, {"--as=foo", "--", "sh"},
		{"--", ""},
	}
	for args in bad do testing.expectf(t, app_cli_guest_parse(args).code == 2, "%v should be rejected", args)
	// A bare name is the W4-6 forced-command bridge: "sh" is a grant name,
	// so an absent grant exits 1 (not a parse error).
	testing.expect_value(t, app_cli_guest({"sh"}), 1)
	testing.expect_value(t, app_cli_guest({"--", "sh"}), 2)
}

@(test)
test_guest_allow_translation_matches_handwritten_lua :: proc(t: ^testing.T) {
	specs := []string{
		"observe:sessions=any;expiry=never",
		"act:sessions=own;expiry=1h",
		"spawn:max=3;expiry=8h",
		"message:sessions=1+foo;expiry=never",
	}
	generated := program.contract_eval(guest_allow_source(specs))
	if !testing.expect(t, generated.ok, generated.err) do return
	manual := program.contract_eval(`return term.contract {
  allow = {
    observe = { sessions = "any", expiry = "never" },
    act = { sessions = "own", expiry = "1h" },
    spawn = { max = 3, expiry = "8h" },
    message = { sessions = {1, "foo"}, expiry = "never" },
  },
}`)
	if !testing.expect(t, manual.ok, manual.err) do return
	testing.expect_value(t,
		program.contract_format_summary(generated.contract, generated.warnings[:]),
		program.contract_format_summary(manual.contract, manual.warnings[:]),
	)
}

@(test)
test_guest_allow_empty_field_uses_check_wording :: proc(t: ^testing.T) {
	generated := program.contract_eval(guest_allow_source({"observe:sessions=;expiry=never"}))
	manual := program.contract_eval(`return term.contract { allow = { observe = { expiry = "never" } } }`)
	testing.expect(t, !generated.ok && !manual.ok)
	testing.expect_value(t, generated.err, manual.err)
	testing.expect(t, strings.contains(generated.err, "field 'sessions' is required (cannot be empty)"), generated.err)
}

@(test)
test_guest_allow_bad_syntax_is_rejected_by_the_evaluator :: proc(t: ^testing.T) {
	cases := []struct{spec: string, want: string}{
		{"nope:sessions=any", "unknown grant class 'nope'"},
		{"observe:bogus=x", "unknown --allow field 'bogus'"},
		{"observe:sessions=any;", "unknown --allow field ''"},
		{"observe", "bad --allow entry"},
		{"spawn:sessions=any", "class 'spawn' has no sessions field"},
		{"act:sessions=1+;expiry=1h", "invalid sessions"},
	}
	for c in cases {
		res := program.contract_eval(guest_allow_source({c.spec}))
		testing.expect(t, !res.ok, c.spec)
		testing.expect(t, strings.contains(res.err, c.want), fmt.tprintf("%s → %s", c.spec, res.err))
	}
}

@(test)
test_guest_contract_and_allow_are_intersected :: proc(t: ^testing.T) {
	base_dir := os.get_env("TMPDIR", context.temp_allocator)
	if len(base_dir) == 0 do base_dir = "/tmp"
	path := filepath.join({base_dir, fmt.tprintf("guest-contract-%d.lua", os.get_pid())}, context.temp_allocator) or_else "/tmp/guest-contract.lua"
	src := `return term.contract { allow = {
  observe = { sessions = "any", expiry = "8h" },
  act = { sessions = "any", expiry = "8h" },
} }`
	_ = os.write_entire_file(path, transmute([]u8)src)
	defer os.remove(path)
	opts := app_cli_guest_parse({"--contract", path, "--allow", "act:sessions=own;expiry=1h", "--", "sh"})
	res := guest_resolve_contract(opts.opts)
	if !testing.expect_value(t, res.code, 0) do return
	testing.expect(t, res.contract.observe.omitted, "observe is not in the intersection")
	testing.expect(t, !res.contract.act.omitted, "act is in both")
}

@(test)
test_guest_needs_contract_or_allow :: proc(t: ^testing.T) {
	opts := app_cli_guest_parse({"--", "sh"})
	res := guest_resolve_contract(opts.opts)
	testing.expect_value(t, res.code, 2)
}
