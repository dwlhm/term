package feature_program_tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import program ".."
import wait "../../../../packages/wait"

VALID_X25519_KEY :: "x25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

SAMPLE_DEFINE :: `return term.define {
  name = "worker",
  description = "Build worker",
  allow = {
    spawn = { max = 8, expiry = "8h" },
    act = { sessions = "own", expiry = "8h" },
    observe = { sessions = "any", expiry = "8h" },
    shape = { sessions = { 54, "build" }, expiry = "8h" },
  },
}`

UNION_DEFINE :: `return term.define {
  allow = {
    spawn = { max = 1, expiry = "1h" },
    act = { sessions = { own = true, 3, 5 }, expiry = "1h" },
    kill = { sessions = { owned = { 3, 5 } }, expiry = "1h" },
    shape = { sessions = { "own" }, expiry = "1h" },
  },
}`

@(test)
test_valid_define_eval :: proc(t: ^testing.T) {
	res := program.contract_eval(SAMPLE_DEFINE)
	testing.expect(t, res.ok, "sample define should be valid")
	testing.expect_value(t, res.name, "worker")
	testing.expect(t, res.has_allow, "has_allow should be true")
	testing.expect(t, !res.has_peer, "has_peer should be false")
	testing.expect(t, !res.has_main, "has_main should be false")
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

// Unified file: peer + allow + args + main in one term.define file.
// contract_eval must extract peer & allow safely and NEVER execute main.
@(test)
test_unified_define_peer_allow_main_never_runs_main :: proc(t: ^testing.T) {
	src := `return term.define {
  name = "full-worker",
  description = "Unified manifest",
  peer = {
    key = "` + VALID_X25519_KEY + `",
  },
  allow = {
    spawn = { max = 4, expiry = "8h" },
    observe = { sessions = "any", expiry = "8h" },
  },
  args = {
    { "target", "make target", default = "test" },
  },
  main = function(p, args)
    error("MAIN_MUST_NEVER_BE_CALLED_BY_CONTRACT_EVAL")
  end,
}`
	res := program.contract_eval(src)
	testing.expectf(t, res.ok, "unified define must succeed without running main, got err=%q", res.err)
	testing.expect_value(t, res.name, "full-worker")
	testing.expect(t, res.has_peer, "has_peer")
	testing.expect_value(t, res.peer_key, VALID_X25519_KEY)
	testing.expect(t, res.has_allow, "has_allow")
	testing.expect(t, res.has_main, "has_main")
	testing.expect(t, !res.contract.spawn.omitted && res.contract.spawn.rule.max.limit == 4, "spawn parsed")
	testing.expect(t, !res.contract.observe.omitted && res.contract.observe.rule.sessions.any, "observe parsed")
	testing.expect(t, res.contract.act.omitted && res.contract.kill.omitted && res.contract.shape.omitted, "others omitted")
}

// Peer-only term.define without allow must produce an empty default-deny contract without error.
@(test)
test_peer_only_define_is_default_deny :: proc(t: ^testing.T) {
	src := `return term.define {
  name = "main-server",
  peer = { key = "` + VALID_X25519_KEY + `" },
}`
	res := program.contract_eval(src)
	testing.expectf(t, res.ok, "peer-only define should be valid, got err=%q", res.err)
	testing.expect_value(t, res.name, "main-server")
	testing.expect(t, res.has_peer && res.peer_key == VALID_X25519_KEY, "peer extracted")
	testing.expect(t, !res.has_allow, "has_allow is false when allow omitted")
	testing.expect(t, res.contract.spawn.omitted && res.contract.observe.omitted &&
		res.contract.act.omitted && res.contract.kill.omitted && res.contract.shape.omitted,
		"all classes omitted (default-deny)")

	// Explicit empty allow = {} is also default-deny, with has_allow = true.
	res_empty := program.contract_eval(`return term.define { allow = {} }`)
	testing.expectf(t, res_empty.ok, "empty allow = {} should be valid default-deny, got err=%q", res_empty.err)
	testing.expect(t, res_empty.has_allow, "has_allow is true for explicit allow = {}")
	testing.expect(t, res_empty.contract.spawn.omitted && res_empty.contract.observe.omitted, "empty allow omits all classes")
}

@(test)
test_peer_key_validation_and_unknown_fields :: proc(t: ^testing.T) {
	bad_cases := [?]struct {
		src, err_substr: string,
	}{
		{`return term.define { peer = {} }`, "peer.key is required"},
		{`return term.define { peer = { key = "not-x25519" } }`, "x25519:"},
		{`return term.define { peer = { key = "x25519:short" } }`, "x25519:"},
		// 44 chars with '=' padding must be rejected (unpadded base64 only)
		{`return term.define { peer = { key = "x25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" } }`, "x25519:"},
		// 43rd char 'B' has non-zero trailing 2 bits (not canonical 32-byte encoding)
		{`return term.define { peer = { key = "x25519:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB" } }`, "x25519:"},
		// Unknown peer field (e.g. IP/host forbidden by PEER_SPEC)
		{`return term.define { peer = { key = "` + VALID_X25519_KEY + `", host = "1.2.3.4" } }`, "unknown peer field 'host'"},
		// Function inside peer rejected
		{`return term.define { peer = { key = function() return "x" end } }`, "pure data"},
		// Unknown top-level field rejected
		{`return term.define { guests = { "claude" } }`, "unknown field 'guests'"},
		{`return term.define { colour = "blue" }`, "unknown field 'colour'"},
		// Wrong field types
		{`return term.define { name = 123 }`, "name must be a string"},
		{`return term.define { name = "Bad Name" }`, "name must match"},
		{`return term.define { description = 42 }`, "description must be a string"},
		{`return term.define { peer = "x25519:abc" }`, "peer must be a table"},
		{`return term.define { allow = "all" }`, "allow must be a table"},
		{`return term.define { args = "x" }`, "args must be a table"},
		{`return term.define { main = "not-fn" }`, "main must be a function"},
		{`return term.define { expires_at = -1 }`, "expires_at"},
		{`return term.define { expires_at = 1.5 }`, "expires_at"},
		// Legacy constructors removed
		{`return term.contract { allow = {} }`, "nil value"},
		{`return term.program { name = "x", main = function() end }`, "nil value"},
		// Empty file / non-define return
		{``, "does not return a table"},
		{`return {}`, "does not return term.define"},
		{`return term.define("nope")`, "term.define takes a table"},
	}
	for c in bad_cases {
		res := program.contract_eval(c.src)
		testing.expectf(t, !res.ok && strings.contains(res.err, c.err_substr),
			"src=%q: expected failure containing %q, got ok=%v err=%q", c.src, c.err_substr, res.ok, res.err)
	}
}

@(test)
test_security_sandbox_and_size_limit :: proc(t: ^testing.T) {
	// Sandbox escape attempts inside contract_eval
	escapes := [?]string{
		`os.execute("id"); return term.define {}`,
		`io.open("/etc/passwd"); return term.define {}`,
		`load("return 1")(); return term.define {}`,
		`require("os"); return term.define {}`,
		`require("io"); return term.define {}`,
		`require("local_mod"); return term.define {}`,
		`return term.define { allow = { spawn = { max = function() return 1 end, expiry = "1h" } } }`,
		`return term.define { args = { { "a", function() end } } }`,
	}
	for src in escapes {
		res := program.contract_eval(src)
		testing.expectf(t, !res.ok, "sandbox escape must be rejected: %q", src)
	}

	// Source size limit check (> READ_FILE_MAX)
	oversize := make([]u8, program.READ_FILE_MAX + 1)
	defer delete(oversize)
	res_big := program.contract_eval(string(oversize))
	testing.expectf(t, !res_big.ok && strings.contains(res_big.err, "limit"), "oversize source rejected, got %q", res_big.err)
}

// The message class went with tell/queue (docs/internal/GRANT_SPEC.md §3): an owner's
// grant file that still names it is refused, not read as a narrower grant.
@(test)
test_message_class_is_refused :: proc(t: ^testing.T) {
	res := program.contract_eval(`return term.define { allow = { message = { sessions = "any" } } }`)
	testing.expect(t, !res.ok, "a contract with message is refused")
	testing.expectf(t, strings.contains(res.err, "unknown grant class 'message'"), "error names the class: %q", res.err)
}

@(test)
test_sessions_own_union_list_forms :: proc(t: ^testing.T) {
	res := program.contract_eval(UNION_DEFINE)
	testing.expect(t, res.ok, "own union list define should be valid")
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
	c_res := program.contract_eval(UNION_DEFINE)
	testing.expect(t, c_res.ok, "sample define valid")
	dir := rig_dir()
	opts := rig_opts(dir)
	opts.contract = c_res.contract
	src := `return term.define {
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
	defer wait.stream_close(&opts.stdout)
	defer wait.stream_close(&opts.stderr)
	code := program.program_run(path, nil, opts)
	out, _ := os.read_entire_file(out_path, context.temp_allocator)
	err, _ := os.read_entire_file(err_path, context.temp_allocator)
	r := Run{code, string(out), string(err)}
	testing.expectf(t, code == 0 && strings.contains(r.out, "allows_ok"), "allows: %s", rig_describe(r))
}

@(test)
test_G_L2_empty_fields_rejected :: proc(t: ^testing.T) {
	src_kill_empty := `return term.define {
    allow = {
      spawn = { max = 1, expiry = "1h" },
      kill = {},
    },
  }`
	res := program.contract_eval(src_kill_empty)
	testing.expect(t, !res.ok, "kill = {} must fail")
	testing.expectf(t, strings.contains(res.err, "field 'sessions' is required") || strings.contains(res.err, "empty"), "expected empty field error, got %q", res.err)

	src_spawn_empty := `return term.define {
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
	src_fn := `return term.define {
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
	src := `return term.define {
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
	src := `return term.define {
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
	src := `return term.define {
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
test_p_contract_readonly_and_self_confining :: proc(t: ^testing.T) {
	src := `return term.define {
    name = "test_self_confine",
    allow = {
      spawn = { max = 8, expiry = "8h" },
      observe = { sessions = "any", expiry = "8h" },
    },
    main = function(p)
      if p.contract == nil then error("expected self-confining contract", 0) end
      if not p.contract:allows("spawn") then error("expected spawn allowed", 0) end
      if p.contract:allows("kill") then error("kill should not be allowed", 0) end
      if p.contract.allow.spawn.max ~= 8 then error("max should be 8", 0) end

      local ok = pcall(function() p.contract = nil end)
      if ok then error("should reject p.contract = nil", 0) end

      ok = pcall(function() p.contract.allow.spawn.max = 99 end)
      if ok then error("should reject modifying allow.spawn.max", 0) end

      p:print("self_confine_readonly_ok")
    end,
  }`
	r := rig_run(src)
	testing.expectf(t, r.code == 0 && strings.contains(r.out, "self_confine_readonly_ok"), "self-confining readonly: %s", rig_describe(r))
}


@(test)
test_contract_security_regressions :: proc(t: ^testing.T) {
	// 1. Metatable / __index / __gc disabled in contract_eval sandbox
	mt_cases := [?]string{
		`return setmetatable({}, { __name = "term.define" })`,
		`return term.define { allow = { spawn = setmetatable({ max = 1, expiry = "1h" }, { __index = function() while true do end end }) } }`,
		`local x = setmetatable({}, { __gc = function() while true do end end }); return term.define { name = "x" }`,
	}
	for src in mt_cases {
		res := program.contract_eval(src)
		testing.expect(t, !res.ok, fmt.tprintf("expected metatable case rejected: %s", src))
	}

	// 2. Exponential DAG (Billion Laughs) stopped by node budget
	dag := `local t = {1,2,3,4,5,6,7,8,9,10}
for i = 1, 9 do t = {t,t,t,t,t,t,t,t,t,t} end
return term.define { args = t }`
	dag_res := program.contract_eval(dag)
	testing.expect(t, !dag_res.ok, "DAG bomb must be rejected by node budget")

	// 3. Integer truncation (i64 -> u32), bool type confusion, unknown keys, duration overflow
	bad_rules := [?]string{
		`return term.define { allow = { spawn = { max = 4294967296, expiry = "1h" } } }`,
		`return term.define { allow = { observe = { sessions = { 4294967297 }, expiry = "1h" } } }`,
		`return term.define { allow = { observe = { sessions = { own = "false", 1 }, expiry = "1h" } } }`,
		`return term.define { allow = { spawn = { max = 1, expiry = "1h", extra = 1 } } }`,
		`return term.define { allow = { observe = { sessions = { ownd = { 1 }, own = true }, expiry = "1h" } } }`,
		`return term.define { allow = { observe = { sessions = "any", expiry = "9223372036.854775808s" } } }`,
	}
	for src in bad_rules {
		res := program.contract_eval(src)
		testing.expect(t, !res.ok, fmt.tprintf("expected invalid rule rejected: %s", src))
	}

	// 4. Special non-regular file (/dev/zero) rejected immediately without OOM
	dev_zero := program.contract_load("/dev/zero")
	testing.expect(t, !dev_zero.ok, "/dev/zero must be rejected as non-regular file")
}
