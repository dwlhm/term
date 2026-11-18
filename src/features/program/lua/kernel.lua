-- kernel.lua: the scheduler every program runs on, in plain Lua. A fiber is
-- a coroutine that waits by yielding an effect; native work (a timer, input,
-- a session, a process) starts with native.start and ends as a completion
-- native hands back once every fiber waits. A fiber's children never outlive
-- it; a child's error goes to whoever joins it, else it fails its parent.
local native = ...
local co_create, co_resume, co_yield, co_status, co_running =
  coroutine.create, coroutine.resume, coroutine.yield, coroutine.status, coroutine.running
local pack, unpack = table.pack, table.unpack

local K = {}
local EFFECT = setmetatable({}, { __name = "term.effect" })

local ERROR = { __name = "term.error", __tostring = function(e) return e.message end }
function K.error(code, message) return setmetatable({ code = code, message = message }, ERROR) end
function K.is_error(e) return getmetatable(e) == ERROR end
K.CANCELLED = K.error("cancelled", "cancelled")
local function is_cancel(e) return K.is_error(e) and e.code == "cancelled" end

local fibers = setmetatable({}, { __mode = "k" }) -- coroutine → its fiber
local ready, waiting_op, streams, current, root = {}, {}, {}, nil, nil

-- A program's own coroutines may call p's methods: their effects go on to
-- the scheduler and the answers come back in.
local function forward(co, r)
  while r[1] and r[2] == EFFECT and co_status(co) == "suspended" do
    r = pack(co_resume(co, co_yield(unpack(r, 2, r.n))))
  end
  return r
end
coroutine.resume = function(co, ...) local r = forward(co, pack(co_resume(co, ...))) return unpack(r, 1, r.n) end
coroutine.wrap = function(fn)
  local co = co_create(fn)
  return function(...)
    local r = forward(co, pack(co_resume(co, ...)))
    if not r[1] then error(r[2], 0) end
    return unpack(r, 2, r.n)
  end
end
coroutine.yield = function(...)
  if fibers[co_running()] then error("coroutine.yield outside a coroutine of your own (wait with p's methods)", 2) end
  return co_yield(...)
end

local function schedule(f, ...) ready[#ready + 1] = { f, pack(...) } end

local function unwait(f)
  local w = f.wait
  f.wait = nil
  if not w then return end
  if w.op then waiting_op[w.op] = nil; native.cancel(w.op)
  elseif w.list then
    for i, g in ipairs(w.list) do if g == f then table.remove(w.list, i) break end end
  end
end

local cancel
local function fail(f, err)
  if f.state == "done" then return end
  f.failure = f.failure or err
  cancel(f)
end

cancel = function(f, why)
  if f.state == "done" or f.cancelled then return end
  if why then f.failure = f.failure or why end -- it ends with why, not "cancelled"
  f.cancelled = true
  for c in pairs(f.children) do cancel(c) end
  if f.finalizing or not f.wait then return end -- its defers run to the end; a ready one sees it at its next effect
  unwait(f)
  schedule(f, false, f.failure or K.CANCELLED)
end

local function finish(f, result)
  f.state, f.result = "done", f.failure and pack(false, f.failure) or result
  fibers[f.co] = nil
  local observed = #f.joiners > 0
  for _, j in ipairs(f.joiners) do j.wait = nil; schedule(j, unpack(f.result, 1, f.result.n)) end
  f.joiners = {}
  local parent = f.parent
  if not parent then return end
  parent.children[f] = nil
  if not f.result[1] and not observed and not is_cancel(f.result[2]) then fail(parent, f.result[2]) end
  if parent.wait and parent.wait.reap and next(parent.children) == nil then parent.wait = nil; schedule(parent, true) end
end

local function settle(r) if r[1] then return unpack(r, 2, r.n) end error(r[2], 0) end

function K.effect(kind, ...)
  if not current then error("p's methods work only while the program runs (in main or a fiber)", 3) end
  return settle(pack(co_yield(EFFECT, kind, ...)))
end

-- check: a sync method's guard (a cancelled fiber stops at its next call).
function K.check()
  if not current then error("p's methods work only while the program runs (in main or a fiber)", 3) end
  if current.cancelled and not current.finalizing then error(current.failure or K.CANCELLED, 0) end
end

local HANDLERS = {
  op = function(f, name, args)
    local ok, id = pcall(native.start, name, args)
    if not ok then return schedule(f, false, id) end
    f.wait = { op = id }
    waiting_op[id] = f
  end,
  join = function(f, g)
    if g.state == "done" then return schedule(f, unpack(g.result, 1, g.result.n)) end
    g.joiners[#g.joiners + 1] = f
    f.wait = { list = g.joiners }
  end,
  take = function(f, q)
    if #q.items > 0 then return schedule(f, true, table.remove(q.items, 1)) end
    if q.closed then return schedule(f, true, nil) end
    q.takers[#q.takers + 1] = f
    f.wait = { list = q.takers }
  end,
  reap = function(f)
    if next(f.children) == nil then return schedule(f, true) end
    f.wait = { reap = true }
  end,
}

local function step(f, vals)
  if f.cancelled and not f.started then return finish(f, pack(false, f.failure or K.CANCELLED)) end
  f.started, current = true, f
  local r = pack(co_resume(f.co, unpack(vals, 1, vals.n)))
  current = nil
  if not r[1] then return finish(f, pack(false, r[2])) end
  if co_status(f.co) == "dead" then return finish(f, pack(unpack(r, 2, r.n))) end
  if r[2] ~= EFFECT then return finish(f, pack(false, "a fiber yielded something that is not an effect")) end
  if f.cancelled and not f.finalizing then return schedule(f, false, f.failure or K.CANCELLED) end
  HANDLERS[r[3]](f, unpack(r, 4, r.n))
end

local function body(f, fn, args)
  local r = pack(pcall(fn, unpack(args, 1, args.n)))
  f.finalizing = true
  for i = #f.defers, 1, -1 do
    local ok, e = pcall(f.defers[i])
    if not ok and r[1] then r = pack(false, e) end
  end
  for c in pairs(f.children) do cancel(c) end
  K.effect("reap")
  return unpack(r, 1, r.n)
end

local function new_fiber(parent, fn, args)
  local f = { parent = parent, children = {}, defers = {}, joiners = {}, state = "ready" }
  f.co = co_create(function() return body(f, fn, args) end)
  fibers[f.co] = f
  if parent then parent.children[f] = true end
  schedule(f)
  return f
end

local TASK = { __name = "term.task" }; TASK.__index = TASK
function TASK:join() return K.effect("join", self.f) end
function TASK:cancel(why) cancel(self.f, why) end -- at its next wait; why: it fails with that
function TASK:done() return self.f.state == "done" end

function K.spawn(fn, ...)
  K.check()
  if type(fn) ~= "function" then error("spawn takes a function", 3) end
  return setmetatable({ f = new_fiber(current, fn, pack(...)) }, TASK)
end

function K.defer(fn)
  K.check()
  if type(fn) ~= "function" then error("defer takes a function", 3) end
  current.defers[#current.defers + 1] = fn
end

local QUEUE = { __name = "term.queue" }; QUEUE.__index = QUEUE
function QUEUE:push(v)
  if v == nil then error("a queue cannot hold nil", 2) end
  if self.closed then error("push on a closed queue", 2) end
  local f = table.remove(self.takers, 1)
  if f then f.wait = nil; schedule(f, true, v) else self.items[#self.items + 1] = v end
end
function QUEUE:pop()
  if #self.items > 0 then K.check(); return table.remove(self.items, 1) end
  if self.closed then return nil end
  return K.effect("take", self)
end
function QUEUE:close()
  self.closed = true
  for _, f in ipairs(self.takers) do f.wait = nil; schedule(f, true, nil) end
  self.takers = {}
end
function QUEUE:iter() return function() return self:pop() end end
function K.queue() return setmetatable({ items = {}, takers = {}, closed = false }, QUEUE) end

-- A stream: native work that gives values until it ends (lease events, a
-- process's output); it ends with the fiber that opened it at the latest.
local STREAM = { __name = "term.stream" }; STREAM.__index = STREAM
-- next(): the next value; nil once it ended (its error, when it failed)
function STREAM:next()
  local v = self.q:pop()
  if v == nil and self.err then error(self.err, 0) end
  return v
end
function STREAM:iter() return function() return self:next() end end
function STREAM:close()
  if streams[self.id] then streams[self.id] = nil; native.cancel(self.id) end
  if not self.q.closed then self.q:close() end
end
function K.stream(name, args)
  K.check()
  local s = setmetatable({ id = native.start(name, args), q = K.queue() }, STREAM)
  streams[s.id] = s
  current.defers[#current.defers + 1] = function() s:close() end
  return s
end

local DEADLOCK = K.error("deadlock", "every fiber waits and nothing can wake them (a queue nobody pushes to, a join on itself?)")

local function deliver(ev)
  if ev.signal then return cancel(root) end
  if ev.deadlock then return fail(root, DEADLOCK) end
  local s = streams[ev.id]
  if s then
    if ev.more then return s.q:push(ev.value) end
    streams[ev.id] = nil
    if not ev.ok then s.err = K.error(ev.code or "failed", ev.message) end
    return s.q:close()
  end
  local f = waiting_op[ev.id]
  if not f then return end
  waiting_op[ev.id], f.wait = nil, nil
  if ev.ok then schedule(f, true, ev.value) else schedule(f, false, K.error(ev.code or "failed", ev.message)) end
end

-- run: fn(...) as the root fiber; (true, results…) or (false, error).
function K.run(fn, ...)
  root = new_fiber(nil, fn, pack(...))
  while true do
    local batch = ready
    ready = {}
    for _, e in ipairs(batch) do
      if e[1].state ~= "done" then step(e[1], e[2]) end
    end
    if root.state == "done" then return unpack(root.result, 1, root.result.n) end
    if #ready == 0 then
      for _, ev in ipairs(co_yield("wait")) do deliver(ev) end
    end
  end
end

return K
