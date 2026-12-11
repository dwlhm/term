-- handle.lua: p, the running program — the only door to Term. Every method
-- either asks native to do something now (call) or starts native work the
-- fiber waits for (op); Lua itself touches nothing.
local K, native = ...

local function make_readonly(tbl)
  if type(tbl) ~= "table" then return tbl end
  return setmetatable({}, {
    __index = function(_, k)
      local v = tbl[k]
      return type(v) == "table" and make_readonly(v) or v
    end,
    __newindex = function() error("contract is read-only", 2) end,
    __pairs = function() return pairs(tbl) end,
    __ipairs = function() return ipairs(tbl) end,
    __len = function() return #tbl end,
  })
end

local function sessions_allows(sessions, target, own)
  if sessions == "any" then return true end
  local own_flag = sessions == "own"
  local plain, owned_list = {}, nil
  if type(sessions) == "table" then
    own_flag = sessions.own == true
    plain = sessions
    owned_list = sessions.owned
  end
  if own and own_flag then return true end
  for _, t in ipairs(plain) do if t == target then return true end end
  if own and type(owned_list) == "table" then
    for _, t in ipairs(owned_list) do if t == target then return true end end
  end
  return false
end

local function contract_allows(c, class, target)
  if not c or not c.allow then return false end
  local rule = c.allow[class]
  if not rule then return false end
  if class == "spawn" then return true end
  if not target then return false end
  return sessions_allows(rule.sessions, target, target == "own")
end

local function wrap_contract(raw)
  if not raw then return nil end
  return setmetatable({}, {
    __name = "term.contract.readonly",
    __index = function(_, k)
      if k == "allows" then return function(_, cls, tgt) return contract_allows(raw, cls, tgt) end end
      local v = raw[k]
      return type(v) == "table" and make_readonly(v) or v
    end,
    __newindex = function() error("contract is read-only", 2) end,
    __pairs = function() return pairs(raw) end,
    __ipairs = function() return ipairs(raw) end,
    __len = function() return #raw end,
  })
end

local P = { __name = "term.program.handle" }
P.__index = function(self, k)
  if k == "contract" then return rawget(self, "_contract") end
  return P[k]
end
P.__newindex = function(self, k, v)
  if k == "contract" or k == "_contract" then error("p.contract is read-only", 2) end
  rawset(self, k, v)
end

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

function P:tab_new(opts)
  local t = type(opts)
  if t == "number" then opts = { session = opts }
  elseif t ~= "table" then opts = {} end
  return call("tab_new", opts)
end

function P:pane_split(opts)
  local t = type(opts)
  if t == "number" then opts = { session = opts }
  elseif t ~= "table" then opts = {} end
  return call("pane_split", opts)
end

-- sessions ------------------------------------------------------------------
-- A session is its id, or a table with one ({id = n, …} as sessions() and
-- session_open give).

local function id_of(sess)
  local id = type(sess) == "table" and sess.id or sess
  if math.type(id) ~= "integer" or id <= 0 then error("a session is an id or {id = …}", 3) end
  return id
end

-- sessions(): every session, {id, name, state, process, cwd, title, status, …}
function P:sessions() return op("sessions") end
-- session(id or name): that one, or an error
function P:session(key)
  for _, row in ipairs(self:sessions()) do
    if row.id == key or (key ~= "" and row.name == key) then return row end
  end
  error("no session " .. tostring(key), 2)
end
-- session_open{argv, cwd, name, env, cols, rows}: a new session (no argv:
-- the login shell); it stays after the program ends unless closed
function P:session_open(spec)
  spec = spec or {}
  if type(spec) ~= "table" then error("session_open takes {argv, cwd, name, env, cols, rows}", 2) end
  return { id = op("session_open", spec), name = spec.name or "" }
end
function P:session_close(sess) return op("session_kill", id_of(sess)) end

-- snapshot(sess, {history = n}): the screen now (term.screen reads it)
function P:snapshot(sess, opts)
  return op("snapshot", { id = id_of(sess), history = opts and opts.history or 0 })
end
-- wait(sess, {since = gen, quiet = s, timeout = s}): until the screen moved
-- past since and stayed quiet ({settled = true, gen, exited, exit_code}), or
-- timeout passed ({settled = false, gen = since}: not an error)
function P:wait(sess, opts)
  opts = opts or {}
  local r = op("settle", { id = id_of(sess), since = opts.since or 0, quiet = opts.quiet, timeout = opts.timeout })
  r.gen = r.gen or opts.since or 0
  return r
end
-- send(sess, input…): what term.input built, typed in one go; the screen
-- generation it went in at
function P:send(sess, ...)
  local inputs = table.pack(...)
  inputs.n = nil
  return op("act", { id = id_of(sess), inputs = inputs })
end

-- A lease makes a session's input the program's: a person's typing is held
-- (or passed through: lease_mode) and reported on lease_events.
function P:lease(sess, owner) return op("lease", { id = id_of(sess), owner = owner or self.name }) end
function P:release(sess, flush) return op("release", { id = id_of(sess), flush = flush ~= false }) end
function P:lease_mode(sess, pass) return op("lease_mode", { id = id_of(sess), pass = pass == true }) end
-- lease_events(sess): a stream of {kind = human|takeover|exited|removed, interrupt, bytes, …}
function P:lease_events(sess) return K.stream("lease_events", id_of(sess)) end

-- adapter(argv, {cwd}): runs an adapter process (term.transport's
-- protocol bridge) with its control channel on fd 3; a stream of the
-- parties it opens for ({id, claim}). It ends when the process does (an
-- error unless it exited 0); closing it ends the process and its channels.
function P:adapter(argv, opts)
  if type(argv) ~= "table" or type(argv[1]) ~= "string" then error("adapter takes argv (a list of strings)", 2) end
  return K.stream("adapter", { argv = argv, cwd = opts and opts.cwd })
end
local function adapter_id(ad)
  if getmetatable(ad) == nil or type(ad.id) ~= "number" then error("takes the stream p:adapter gave", 3) end
  return ad.id
end
-- admit(ad, id, {principal, grant = {control, create, sessions, expires}}):
-- party id gets a session link that acts as principal and may do only
-- what grant says (sessions nil = all; expires in seconds, nil = never)
function P:admit(ad, id, who)
  if type(who) ~= "table" or type(who.principal) ~= "string" or type(who.grant) ~= "table" then error("admit takes {principal, grant}", 2) end
  return call("admit", { adapter = adapter_id(ad), id = id, principal = who.principal, grant = who.grant })
end
-- refuse(ad, id, reason): party id is turned away
function P:refuse(ad, id, reason) return call("refuse", { adapter = adapter_id(ad), id = id, reason = tostring(reason or "refused") }) end

-- screen_load(path): a snapshot saved with termctl snapshot --save
function P:screen_load(path)
  if type(path) ~= "string" then error("screen_load takes a path", 2) end
  return call("screen_load", path)
end

return function(info)
  return setmetatable({
    name = info.name, cwd = info.cwd, home = info.home,
    session_id = info.session, term = info.term,
    _contract = wrap_contract(info.contract),
  }, P)
end
