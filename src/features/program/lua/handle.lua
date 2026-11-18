-- handle.lua: p, the running program — the only door to Term. Every method
-- either asks native to do something now (call) or starts native work the
-- fiber waits for (op); Lua itself touches nothing.
local K, native = ...

local P = { __name = "term.program.handle" }
P.__index = P

local function call(name, args)
  K.check()
  return native.call(name, args)
end

local function op(name, args) return K.effect("op", name, args) end

local function text_of(...)
  local n, parts = select("#", ...), {}
  for i = 1, n do parts[i] = tostring((select(i, ...))) end
  return table.concat(parts, "\t")
end

local function seconds(v, what)
  if type(v) ~= "number" or v < 0 or v ~= v then error(what .. " takes seconds (a number ≥ 0)", 3) end
  return v
end

function P:now() return call("now") end
function P:sleep(s) return op("timer", seconds(s, "sleep")) end
function P:spawn(fn, ...) return K.spawn(fn, ...) end
function P:queue() return K.queue() end
function P:defer(fn) return K.defer(fn) end

function P:print(...) return call("print", text_of(...)) end
function P:log(...) return call("log", text_of(...)) end

-- the terminal the program runs in
function P:out(bytes)
  if type(bytes) ~= "string" then error("out takes a string", 2) end
  return call("out", bytes)
end
function P:raw(on) return call("raw", on ~= false) end
function P:size()
  local s = call("size")
  return s.cols, s.rows
end
-- input{timeout = s}: the bytes typed next, or nil when none came in time
function P:input(opts)
  local t = opts and opts.timeout
  return op("input", t ~= nil and seconds(t, "input's timeout") or -1)
end

function P:read_file(path)
  if type(path) ~= "string" then error("read_file takes a path", 2) end
  return call("read_file", path)
end

-- window{"split"|"tab"|"show"|"attach", session = id, direction = …}
function P:window(spec)
  if type(spec) ~= "table" or type(spec[1]) ~= "string" then error("window takes {verb, …}", 2) end
  return call("window", spec)
end

return function(info)
  return setmetatable({ name = info.name, cwd = info.cwd, home = info.home }, P)
end
