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

-- requests -----------------------------------------------------------------
-- One party asks a session (tell); a worker of it takes the request
-- (next_request), may report on it (progress) and answers it (answer). With
-- no worker waiting a tell is refused at once: there is no queue.

local ENDS = { failed = "failed", cancelled = "cancelled", timeout = "timeout", error = "failed" }

-- tell(sess, text, {timeout = s, parent = request, progress = fn(note)}): its
-- answer's text (and the result {id, status, text, progress}); a refusal,
-- failure, timeout or cancel is an error. Stopping to wait cancels it.
function P:tell(sess, text, opts)
  opts = opts or {}
  if type(text) ~= "string" then error("tell takes a text", 2) end
  local s = K.stream("tell", { id = id_of(sess), body = text, timeout = opts.timeout and seconds(opts.timeout, "tell's timeout") or 0, parent = opts.parent or 0 })
  local res
  for ev in s:iter() do
    if ev.final then res = ev elseif opts.progress then opts.progress(ev.progress) end
  end
  if res.reject then error(term.error("refused", res.reason), 0) end
  if res.status == "done" then return res.text, res end
  error(term.error(ENDS[res.status] or "failed", res.text ~= "" and res.text or ("the request " .. res.status)), 0)
end
-- next_request(sess, {timeout = s}): the next request to sess, which the
-- program takes and holds ({id, session, from, parent, body}); nil when none
-- came in time. It ends with an error when the program ends unanswered.
function P:next_request(sess, opts)
  local t = opts and opts.timeout
  local id = id_of(sess)
  local req = op("next_request", { id = id, timeout = t ~= nil and seconds(t, "next_request's timeout") or 0 })
  if req then req.session = id end
  return req
end
local function request_of(req)
  if type(req) ~= "table" or math.type(req.id) ~= "integer" or math.type(req.session) ~= "integer" then
    error("a request is what next_request gave", 3)
  end
  return req
end
-- answer(req, text, {failed = true}): the request ends with text
function P:answer(req, text, opts)
  req = request_of(req)
  return op("answer", { session = req.session, id = req.id, text = tostring(text or ""), failed = opts and opts.failed == true })
end
-- progress(req, text): its sender hears how it goes (the last note counts)
function P:progress(req, text)
  req = request_of(req)
  return op("progress", { session = req.session, id = req.id, text = tostring(text) })
end
-- request_ends(sess): a stream of {id, session, status} for requests the
-- program took that ended without its answer (cancelled, timed out, …)
function P:request_ends(sess) return K.stream("request_ends", id_of(sess)) end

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

-- screen_load(path): a snapshot saved with term session snapshot --save
function P:screen_load(path)
  if type(path) ~= "string" then error("screen_load takes a path", 2) end
  return call("screen_load", path)
end

return function(info)
  return setmetatable({ name = info.name, cwd = info.cwd, home = info.home, session_id = info.session, term = info.term }, P)
end
