package feature_program_tests

import "core:os"
import "core:strings"
import "core:testing"
import program ".."

SAMPLE_CONTRACT :: `return term.contract {
  guests = { "claude", "codex" },
  allow = {
    spawn = { max = 8, expiry = "8h" },
    act = { sessions = "own", expiry = "8h" },
    observe = { sessions = "any", expiry = "8h" },
    shape = { sessions = { 54, "build" }, expiry = "8h" },
  },
}`

UNION_CONTRACT :: `return term.contract {
  allow = {
    spawn = { max = 1, expiry = "1h" },
    act = { sessions = { own = true, 3, 5 }, expiry = "1h" },
    kill = { sessions = { owned = { 3, 5 } }, expiry = "1h" },
    shape = { sessions = { "own" }, expiry = "1h" },
  },
}`

@(test)
test_valid_contract_eval :: proc(t: ^testing.T) {
	res := program.contract_eval(SAMPLE_CONTRACT)
	testing.expect(t, res.ok, "sample contract should be valid")
	testing.expectf(t, len(res.contract.guests) == 2, "guests count %d", len(res.contract.guests))
	testing.expect(t, !res.contract.spawn.omitted, "spawn present")
	testing.expect(t, res.contract.spawn.rule.max.limit == 8, "spawn limit")
	testing.expect(t, !res.contract.act.omitted, "act present")
	testing.expect(t, res.contract.act.rule.sessions.own, "act own")
	testing.expect(t, !res.contract.observe.omitted, "observe present")
	testing.expect(t, res.contract.observe.rule.sessions.any, "observe any")
	testing.expect(t, !res.contract.shape.omitted, "shape present")
	testing.expect(t, !res.contract.shape.rule.sessions.any && len(res.contract.shape.rule.sessions.targets) > 0, "shape list")
	testing.expect(t, res.contract.kill.omitted, "kill omitted")
}

// The message class went with tell/queue (docs/SPEC.md §2.3): an owner's
// grant file that still names it is refused, not read as a narrower grant.
@(test)
test_message_class_is_refused :: proc(t: ^testing.T) {
	res := program.contract_eval(`return term.contract { allow = { message = { sessions = "any" } } }`)
	testing.expect(t, !res.ok, "a contract with message is refused")
	testing.expectf(t, strings.contains(res.err, "unknown grant class 'message'"), "error names the class: %q", res.err)
}

@(test)
test_sessions_own_union_list_forms :: proc(t: ^testing.T) {
	res := program.contract_eval(UNION_CONTRACT)
	testing.expect(t, res.ok, "own union list contract should be valid")
	act := res.contract.act.rule.sessions
	testing.expect(t, act.own && len(act.targets) == 2 && len(act.owned_targets) == 0, "own + targets")
	testing.expect(t, act.targets[0].id == 3 && act.targets[1].id == 5, "union target ids")
	owned := res.contract.kill.rule.sessions
	testing.expect(t, !owned.own && len(owned.targets) == 0 && len(owned.owned_targets) == 2, "owned-only list")
	named := res.contract.shape.rule.sessions
	testing.expect(t, !named.own && len(named.targets) == 1 && named.targets[0].name == "own", "\"own\" in an array is a name")
}

@(test)
test_p_contract_allows_own_union_list :: proc(t: ^testing.T) {
	c_res := program.contract_eval(UNION_CONTRACT)
	testing.expect(t, c_res.ok, "sample contract valid")
	dir := rig_dir()
	opts := rig_opts(dir)
	opts.contract = c_res.contract
	src := `return term.program {
    name = "test_own_union",
    main = function(p)
      if not p.contract:allows("act", "own") then error("own denied", 0) end
      if not p.contract:allows("act", 3) then error("target 3 denied", 0) end
      if not p.contract:allows("act", 5) then error("target 5 denied", 0) end
      if p.contract:allows("act", 99) then error("other id allowed", 0) end
      if not p.contract:allows("spawn") then error("spawn denied", 0) end
      p:print("allows_ok")
    end,
  }`
	path := rig_write(dir, "main.lua", src)
	out_path := rig_write(dir, "stdout", "")
	err_path := rig_write(dir, "stderr", "")
	opts.stdout = _open_out(out_path)
	opts.stderr = _open_out(err_path)
	code := program.program_run(path, nil, opts)
	out, _ := os.read_entire_file(out_path, context.temp_allocator)
	err, _ := os.read_entire_file(err_path, context.temp_allocator)
	r := Run{code, string(out), string(err)}
	testing.expectf(t, code == 0 && strings.contains(r.out, "allows_ok"), "allows: %s", rig_describe(r))
}

@(test)
test_G_L2_empty_fields_rejected :: proc(t: ^testing.T) {
	// kill = {} must fail with empty field error
	src_kill_empty := `return term.contract {
    allow = {
      spawn = { max = 1, expiry = "1h" },
      kill = {},
    },
  }`
	res := program.contract_eval(src_kill_empty)
	testing.expect(t, !res.ok, "kill = {} must fail")
	testing.expectf(t, strings.contains(res.err, "field 'sessions' is required") || strings.contains(res.err, "empty"), "expected empty field error, got %q", res.err)

	// spawn = {} must fail with empty field error
	src_spawn_empty := `return term.contract {
    allow = {
      spawn = {},
    },
  }`
	res_spawn := program.contract_eval(src_spawn_empty)
	testing.expect(t, !res_spawn.ok, "spawn = {} must fail")
	testing.expect(t, strings.contains(res_spawn.err, "empty") || strings.contains(res_spawn.err, "field 'max' is required"), "expected empty max error")
}

@(test)
test_contract_pure_data_rejects_functions :: proc(t: ^testing.T) {
	src_fn := `return term.contract {
    allow = {
      spawn = { max = function() return 8 end, expiry = "1h" },
    },
  }`
	res := program.contract_eval(src_fn)
	testing.expect(t, !res.ok, "function in contract must fail")
	testing.expect(t, strings.contains(res.err, "pure data") || strings.contains(res.err, "function"), "pure data error expected")
}

@(test)
test_layout_render_warnings :: proc(t: ^testing.T) {
	src := `return term.contract {
    allow = {
      spawn = { max = 1, expiry = "1h" },
      layout = { max = 1 },
      render = { mode = "direct" },
    },
  }`
	res := program.contract_eval(src)
	testing.expect(t, res.ok, "layout and render should not cause failure")
	testing.expectf(t, len(res.warnings) == 2, "expected 2 warnings, got %d", len(res.warnings))
	has_layout := false
	has_render := false
	for w in res.warnings {
		if strings.contains(w, "layout") do has_layout = true
		if strings.contains(w, "render") do has_render = true
	}
	testing.expect(t, has_layout, "warning for layout")
	testing.expect(t, has_render, "warning for render")
}

@(test)
test_unknown_class_rejected :: proc(t: ^testing.T) {
	src := `return term.contract {
    allow = {
      spawn = { max = 1, expiry = "1h" },
      network = { host = "any" },
    },
  }`
	res := program.contract_eval(src)
	testing.expect(t, !res.ok, "unknown class must fail")
	testing.expect(t, strings.contains(res.err, "unknown grant class"), "expected unknown class error")
}

@(test)
test_p_contract_nil_when_not_attached :: proc(t: ^testing.T) {
	// Program checks that p.contract is nil and cannot be modified
	src := `return term.program {
    name = "test_nil",
    main = function(p)
      if p.contract ~= nil then error("expected nil contract", 0) end
      local ok, err = pcall(function() p.contract = 123 end)
      if ok then error("should not allow assigning to p.contract", 0) end
      p:print("ok")
    end,
  }`
	r := rig_run(src)
	testing.expectf(t, r.code == 0 && strings.contains(r.out, "ok"), "nil contract test: %s", rig_describe(r))
}

@(test)
test_p_contract_readonly_when_attached :: proc(t: ^testing.T) {
	c_res := program.contract_eval(SAMPLE_CONTRACT)
	testing.expect(t, c_res.ok, "sample contract valid")

	dir := rig_dir()
	opts := rig_opts(dir)
	opts.contract = c_res.contract

	src := `return term.program {
    name = "test_attached",
    main = function(p)
      if p.contract == nil then error("expected contract", 0) end
      if not p.contract:allows("spawn") then error("expected spawn allowed", 0) end
      if p.contract:allows("kill") then error("kill should not be allowed", 0) end
      if p.contract.allow.spawn.max ~= 8 then error("max should be 8", 0) end
      if #p.contract.guests ~= 2 then error("guests should be 2", 0) end

      -- Test immutability
      local ok, e = pcall(function() p.contract = nil end)
      if ok then error("should reject p.contract = nil", 0) end

      ok, e = pcall(function() p.contract.allow.spawn.max = 99 end)
      if ok then error("should reject modifying allow.spawn.max", 0) end

      ok, e = pcall(function() p.contract.guests[1] = "hacked" end)
      if ok then error("should reject modifying guests", 0) end

      p:print("readonly_ok")
    end,
  }`
	path := rig_write(dir, "main.lua", src)
	out_path := rig_write(dir, "stdout", "")
	err_path := rig_write(dir, "stderr", "")
	opts.stdout = _open_out(out_path)
	opts.stderr = _open_out(err_path)

	code := program.program_run(path, nil, opts)
	testing.expectf(t, code == 0, "expected exit 0, got %d", code)
}
