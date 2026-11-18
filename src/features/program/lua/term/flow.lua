-- term.flow: waiting on a session and steering it, in plain Lua over p and
-- term.screen. Targets are term.screen's (a predicate, a text, "@eN" or a
-- locator); opts.refine refines the elements (an app package's elements).
--   expect(p, sess, target, {timeout = 10, refine, on = {{target, fn}, …}})
--       waits until target shows; its match and the screen. on: while it
--       waits, fn(p, sess, screen) handles what can come in between (a
--       prompt, a dialog), each one at most once per wait
--   gone(p, sess, target, opts)      waits until it is not there
--   choose(p, sess, {{target, fn}, …, default = fn}, opts)
--       the first case that shows runs: fn(match, screen); default when none
--       shows in time (else a timeout)
--   within(p, s, fn, …)              fn(…) or a timeout after s seconds
--   retry(n, fn, …)                  fn(…) up to n times while it fails
--   with_lease(p, sess, fn, {owner, flush})
--       fn(…) while the program holds the session's input; a person's Esc or
--       ^C ends it as refused, as does taking the session back
--   handoff(p, sess, {reason, until_})
--       a person types in the session (under a lease) until until_(screen)
--       holds or they press Enter where the program runs
--   ask(p, {text, choices}) a person's answer, typed where the program runs
--   serve(p, sess, fn, {workers = 1})
--       takes the requests to sess, workers at a time: fn(p, req) returns the
--       answer's text (an error answers it failed; nil: it was answered
--       another way, the app in the session ran term session answer); a
--       request that ends meanwhile (its sender cancelled it, …) cancels its
--       fn. Runs until the program is stopped or fails.
local screen = require "term.screen"

local flow = {}
local EXPECT_TIMEOUT = 10

local function describe(target)
  local kind = type(target)
  if kind == "string" then return ("%q"):format(target) end
  if kind == "function" then return "the condition" end
  local parts = {}
  for k, v in pairs(target) do parts[#parts + 1] = k .. "=" .. tostring(v) end
  table.sort(parts)
  return "{" .. table.concat(parts, ", ") .. "}"
end

-- evidence: the screen's last lines that hold something, for an error
local function evidence(s)
  local lines, out = s:lines(), {}
  for row = #lines, 1, -1 do
    if lines[row] ~= "" then table.insert(out, 1, "  | " .. lines[row]) end
    if #out == 6 then break end
  end
  return #out > 0 and ("\n" .. table.concat(out, "\n")) or "\n  (the screen is empty)"
end

local function wait(p, sess, target, present, opts)
  opts = opts or {}
  local timeout = opts.timeout or EXPECT_TIMEOUT
  local deadline, handled = p:now() + timeout, {}
  while true do
    local s = p:snapshot(sess)
    local m = screen.match(s, target, opts.refine)
    if (m ~= nil) == present then return m, s end
    local interrupted = false
    for i, case in ipairs(opts.on or {}) do
      if not handled[i] and screen.match(s, case[1], opts.refine) then
        handled[i], interrupted = true, true
        case[2](p, sess, s)
        break
      end
    end
    if not interrupted then
      local left = deadline - p:now()
      if left <= 0 then
        error(term.error("timeout", ("%s did not %s within %g s%s"):format(describe(target),
          present and "show" or "go away", timeout, evidence(s))), 0)
      end
      local r = p:wait(sess, { since = s.gen, timeout = left })
      if r.exited then
        error(term.error("failed", ("the program ended (exit %d) before %s %s%s"):format(r.exit_code,
          describe(target), present and "showed" or "went away", evidence(p:snapshot(sess)))), 0)
      end
    end
  end
end

function flow.expect(p, sess, target, opts) return wait(p, sess, target, true, opts) end
function flow.gone(p, sess, target, opts)
  local _, s = wait(p, sess, target, false, opts)
  return s
end

function flow.choose(p, sess, cases, opts)
  local function any(s)
    for _, case in ipairs(cases) do
      local m = screen.match(s, case[1], opts and opts.refine)
      if m then return { case = case, match = m } end
    end
  end
  local ok, hit, s = pcall(wait, p, sess, any, true, opts)
  if ok then return hit.case[2](hit.match, s) end
  if cases.default and term.error_code(hit) == "timeout" then return cases.default() end
  error(hit, 0)
end

function flow.within(p, seconds, fn, ...)
  local work = p:spawn(fn, ...)
  local clock = p:spawn(function()
    p:sleep(seconds)
    work:cancel(term.error("timeout", ("it did not end within %g s"):format(seconds)))
  end)
  local r = table.pack(pcall(work.join, work))
  clock:cancel()
  if not r[1] then error(r[2], 0) end
  return table.unpack(r, 2, r.n)
end

function flow.retry(n, fn, ...)
  local err
  for _ = 1, n do
    local r = table.pack(pcall(fn, ...))
    if r[1] then return table.unpack(r, 2, r.n) end
    err = r[2]
    if term.error_code(err) == "cancelled" then break end
  end
  error(err, 0)
end

local ENDS = {
  takeover = { "refused", "a person took the session back" },
  exited = { "failed", "the program in the session ended" },
  removed = { "failed", "the session was killed" },
}

function flow.with_lease(p, sess, fn, opts)
  opts = opts or {}
  p:lease(sess, opts.owner)
  local work = p:spawn(fn)
  local watch = p:spawn(function()
    for ev in p:lease_events(sess):iter() do
      local why = ENDS[ev.kind] or (ev.interrupt and { "refused", "a person pressed Esc or ^C" })
      if why then return work:cancel(term.error(why[1], why[2])) end
    end
  end)
  local r = table.pack(pcall(work.join, work))
  watch:cancel()
  pcall(p.release, p, sess, opts.flush ~= false) -- the lease may be gone already
  if not r[1] then error(r[2], 0) end
  return table.unpack(r, 2, r.n)
end

local read_line
local function hand_over(p, sess, opts)
  p:log(("[%s] over to you in session %s: %s (press Enter here when done)"):format(p.name,
    tostring(type(sess) == "table" and sess.id or sess), opts.reason or "the program needs you"))
  local done = p:queue() -- whichever comes first: Enter, or until_ on the screen
  local typed = p:spawn(function() read_line(p); done:push("typed") end)
  local seen = opts.until_ and p:spawn(function() flow.expect(p, sess, opts.until_, { timeout = 1e9 }); done:push("seen") end)
  done:pop()
  typed:cancel()
  if seen then seen:cancel() end
end

function flow.handoff(p, sess, opts)
  p:lease_mode(sess, true)
  local ok, err = pcall(hand_over, p, sess, opts or {})
  pcall(p.lease_mode, p, sess, false) -- however it ended (the lease may be gone)
  if not ok then error(err, 0) end
end

-- read_line: the next line typed where the program runs (nil: input ended);
-- what came after it waits for the next one.
local pending = setmetatable({}, { __mode = "k" })
read_line = function(p)
  local buf = pending[p] or ""
  while not buf:find("\n", 1, true) do
    local chunk = p:input()
    if chunk == nil then
      pending[p] = nil
      if buf == "" then return nil end
      return buf
    end
    buf = buf .. chunk:gsub("\r\n?", "\n")
  end
  local line, rest = buf:match("^(.-)\n(.*)$")
  pending[p] = rest
  return line
end

function flow.ask(p, opts)
  if type(opts) ~= "table" or type(opts.text) ~= "string" then error("ask takes {text, choices}", 2) end
  local choices = opts.choices
  local hint = choices and (" [" .. table.concat(choices, "/") .. "]") or ""
  while true do
    p:log(opts.text .. hint)
    local line = read_line(p)
    if line == nil then error(term.error("refused", "no answer: the input ended"), 0) end
    line = line:match("^%s*(.-)%s*$")
    if not choices then return line end
    for _, c in ipairs(choices) do if c == line then return line end end
    p:log(("%q is not one of: %s"):format(line, table.concat(choices, ", ")))
  end
end

function flow.serve(p, sess, fn, opts)
  local running, ended = {}, {}
  local watch = p:spawn(function()
    for ev in p:request_ends(sess):iter() do
      ended[ev.id] = true
      if running[ev.id] then running[ev.id]:cancel(term.error("cancelled", "the request was " .. ev.status)) end
    end
  end)
  local function worker()
    while true do
      local req = p:next_request(sess)
      running[req.id] = p:spawn(fn, p, req)
      local ok, out = pcall(running[req.id].join, running[req.id])
      running[req.id] = nil
      if not ended[req.id] then
        if ok then
          if out ~= nil then p:answer(req, tostring(out)) end
        elseif term.error_code(out) == "cancelled" then error(out, 0) -- the program stops
        else p:answer(req, tostring(out), { failed = true }) end
      end
      ended[req.id] = nil
    end
  end
  local workers = {}
  for i = 1, (opts and opts.workers) or 1 do workers[i] = p:spawn(worker) end
  for _, w in ipairs(workers) do w:join() end
  watch:cancel()
end

return flow
