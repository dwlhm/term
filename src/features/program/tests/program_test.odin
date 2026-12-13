package feature_program_tests

// term.program itself: what a file must return, its args and help, require,
// and where `termctl run <name>` finds it.

import "core:strings"
import "core:testing"
import program ".."

ARGS_PROGRAM :: `return term.define {
  name = "greet", description = "greets",
  args = {
    { "who", "whom", required = true },
    { "--times", "how often", default = 1 },
    { "--loud", "shout", flag = true },
    { "rest", "more names", many = true },
  },
  main = function(p, a)
    p:print(a.who, a.times, a.loud, a.rest and table.concat(a.rest, ",") or "-")
  end,
}`

@(test)
test_args_are_parsed_or_refused :: proc(t: ^testing.T) {
	cases := [?]struct {
		argv: []string,
		code: int,
		out, err: string,
	}{
		{{"ann"}, 0, "ann\t1\tfalse\t-\n", ""},
		{{"ann", "--times=3", "--loud", "bo", "cy"}, 0, "ann\t3\ttrue\tbo,cy\n", ""},
		{{"--times", "2", "--", "--ann"}, 0, "--ann\t2\tfalse\t-\n", ""},
		{{}, 2, "", "missing <who>"},
		{{"ann", "--times", "x"}, 2, "", "--times takes a number"},
		{{"ann", "--loud=yes"}, 2, "", "--loud takes no value"},
		{{"ann", "--nope"}, 2, "", "unknown option --nope"},
		{{"ann", "--times"}, 2, "", "--times needs a value"},
	}
	for c in cases {
		r := rig_run(ARGS_PROGRAM, c.argv)
		ok := r.code == c.code && r.out == c.out && strings.contains(r.err, c.err)
		testing.expectf(t, ok, "%v: %s", c.argv, rig_describe(r))
	}
	help := rig_run(ARGS_PROGRAM, {"--help"})
	testing.expectf(t, help.code == 0 && strings.contains(help.out, "usage: termctl program run greet [options] <who> [<rest>…]") &&
		strings.contains(help.out, "--times <times>  how often (default 1)"), "help: %s", rig_describe(help))
}

@(test)
test_a_bad_manifest_says_what_is_wrong :: proc(t: ^testing.T) {
	cases := [?]struct {
		source, err: string,
	}{
		{`return term.define { name = "t" }`, "needs main"},
		{`return term.define { name = "Bad Name", main = function() end }`, "name must match"},
		{`return term.define { name = "t", main = function() end, colour = 1 }`, "unknown field 'colour'"},
		{`return term.define { name = "t", main = function() end, args = { { "--help", "x" } } }`, "--help is the program's help"},
		{`return term.define { name = "t", main = function() end, args = { { "a", "x", many = true }, { "b", "y" } } }`, "a positional after one that takes many"},
		{`return { main = function() end }`, "does not return term.define"},
		{`return term.define {`, "unexpected symbol"},
	}
	for c in cases {
		r := rig_run(c.source)
		testing.expectf(t, r.code == 1 && strings.contains(r.err, c.err), "%q: %s", c.source, rig_describe(r))
	}
}

@(test)
test_require_finds_modules_and_refuses_the_rest :: proc(t: ^testing.T) {
	dir := rig_dir()
	rig_write(dir, "lib/greeting.lua", `return { text = function(who) return "hi " .. who end }`)
	rig_write(dir, "loop_a.lua", `return require "loop_b"`)
	rig_write(dir, "loop_b.lua", `return require "loop_a"`)
	r := rig_run(`local g = require "lib.greeting"
local json = require "term.json"
return term.define { name = "t", main = function(p)
  p:print(g.text("ann"), json.encode({ 1, "two", { k = true } }), json.decode('{"a":[1,2.5,null]}').a[2])
  for _, m in ipairs({ "loop_a", "term.nope", "../x", "missing" }) do
    local ok, e = pcall(require, m)
    p:print(m, ok, (e:gsub("^.-: ", "")))
  end
end }`, dir = dir)
	testing.expectf(t, r.code == 0 && strings.contains(r.out, "hi ann\t[1,\"two\",{\"k\":true}]\t2.5\n") &&
		strings.contains(r.out, "loop_a\tfalse\tmodule 'loop_a' requires itself") &&
		strings.contains(r.out, "term.nope\tfalse\tmodule 'term.nope' is not one of Term's packages") &&
		strings.contains(r.out, "../x\tfalse\ta name is a-z") &&
		strings.contains(r.out, "missing\tfalse\tmodule 'missing' not found"), "%s", rig_describe(r))
}

@(test)
test_programs_are_found_by_name_and_listed :: proc(t: ^testing.T) {
	dir := rig_dir()
	rig_write(dir, ".term/programs/alpha.lua", `return term.define { name = "alpha", description = "first", main = function() end }`)
	rig_write(dir, ".term/programs/helper.lua", `return {}`)
	rig_write(dir, ".term/programs/broken.lua", `return term.define {`)
	opts := rig_opts(dir)
	path, found := program.program_resolve("alpha", opts)
	testing.expectf(t, found && strings.has_suffix(path, ".term/programs/alpha.lua"), "alpha resolves: %q", path)
	_, missing := program.program_resolve("zeta", opts)
	testing.expect(t, !missing, "an unknown name does not resolve")
	names: [dynamic]string
	defer delete(names)
	for e in program.program_list(opts) do append(&names, e.name)
	testing.expectf(t, len(names) == 3 && names[0] == "alpha" && names[1] == "broken" && names[2] == "helper", "listed %v", names[:])
	desc, _, state := program.program_text(path, opts, false, context.temp_allocator)
	testing.expectf(t, state == .Ok && strings.contains(desc, `"description":"first"`) && strings.contains(desc, `"name":"alpha"`), "describe: %q", desc)
	_, _, hstate := program.program_text(filepath_of(dir, ".term/programs/helper.lua"), opts, false, context.temp_allocator)
	testing.expect_value(t, hstate, program.Open_State.Not_Program)
}

@(private = "file")
filepath_of :: proc(dir, rel: string) -> string { return strings.concatenate({dir, "/", rel}, context.temp_allocator) }

@(test)
test_the_sandbox_has_pure_lua_only :: proc(t: ^testing.T) {
	dir := rig_dir()
	rig_write(dir, "binary.lua", "\x1bLua\x54\x00 not text")
	r := rig_run(`return term.define { name = "t", main = function(p)
  for _, name in ipairs({ "io", "os", "debug", "package", "load", "loadfile", "dofile", "print", "collectgarbage", "require" }) do
    if name ~= "require" then assert(_G[name] == nil, name .. " is reachable") end
  end
  assert(string.dump == nil and math.random == nil and math.randomseed == nil, "dump/random")
  assert(type(coroutine.wrap) == "function" and type(utf8.char) == "function", "coroutine and utf8")
  local ok, e = pcall(require, "binary")
  assert(not ok and e:find("binary chunk"), "a binary chunk is refused: " .. tostring(e))
  p:print("ok")
end }`, dir = dir)
	testing.expectf(t, r.code == 0 && r.out == "ok\n", "%s", rig_describe(r))
}

// The handle's fields never shadow its methods: p.session_id is nil outside
// a term session, and p:session stays the method.
@(test)
test_handle_fields_keep_methods :: proc(t: ^testing.T) {
	r := rig_run(`return term.define { name = "t", main = function(p)
  p:print(p.session_id, type(p.session), type(p.lease), type(p.snapshot), p.name, p.term)
end }`)
	testing.expectf(t, r.code == 0 && r.out == "nil\tfunction\tfunction\tfunction\tt\ttermctl\n", "%s", rig_describe(r))
}

@(test)
test_optional_name_defaults_to_filename :: proc(t: ^testing.T) {
	r := rig_run(`return term.define { main = function(p) p:print(p.name) end }`)
	testing.expectf(t, r.code == 0 && r.out == "main\n", "default name from main.lua: %s", rig_describe(r))
}
