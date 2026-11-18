-- term.transport: lets parties in through an adapter (a process of any
-- language that bridges a protocol: iroh, ssh, a socket). serve runs the
-- adapter and keeps it running; for each party the adapter opens, the
-- program decides who it is (principal) and what it may do (grant), and the
-- party gets a session link of its own that the core holds to that grant.
--
--   transport.serve(p, {
--     run = { "term-adapter-iroh", "--listen" },
--     principal = function(claim) return "iroh:" .. claim end, -- nil, why: refused
--     grant = function(principal, claim) return { mode = "observe", sessions = { 7 } } end,
--   })
--
-- grant = {mode = observe|control, create, sessions (nil = all), expires
-- (seconds, nil = never)}. A hook that fails or returns nil turns the party
-- away. An adapter that fails is started again after backoff.min seconds,
-- twice that after each failure in a row up to backoff.max; one that ran
-- backoff.healthy seconds starts the count again. serve returns when the
-- adapter exits 0 by itself.
local transport = {}

local BACKOFF = { min = 0.5, max = 30, healthy = 60 }

local function grant_of(g)
  if type(g) ~= "table" then return nil, "a grant is a table" end
  if g.mode ~= "observe" and g.mode ~= "control" then return nil, "grant.mode is observe or control" end
  return { control = g.mode == "control", create = g.create == true, sessions = g.sessions, expires = g.expires or 0 }
end

-- decide: (principal, grant) for a claim, or nil and why not
local function decide(spec, claim)
  local ok, principal, why = pcall(spec.principal, claim)
  if not ok then return nil, "the transport failed on this party: " .. tostring(principal) end
  if type(principal) ~= "string" or principal == "" then return nil, why or "not allowed" end
  local gok, g, gwhy = pcall(spec.grant, principal, claim)
  if not gok then return nil, "the transport failed on this party: " .. tostring(g) end
  if g == nil then return nil, gwhy or "not allowed" end
  local grant, bad = grant_of(g)
  if not grant then return nil, "the transport gave a bad grant: " .. bad end
  return principal, grant
end

-- run_once: one life of the adapter; returns when it exits 0, raises when it fails
local function run_once(p, spec)
  local ad = p:adapter(spec.run, { cwd = spec.cwd })
  for open in ad:iter() do
    local principal, grant = decide(spec, open.claim)
    if not principal then
      p:refuse(ad, open.id, grant)
    else
      local ok, err = pcall(p.admit, p, ad, open.id, { principal = principal, grant = grant })
      if not ok then
        p:log(("transport: %s not let in: %s"):format(principal, tostring(err)))
        p:refuse(ad, open.id, tostring(err))
      end
    end
  end
end

function transport.serve(p, spec)
  if type(spec) ~= "table" or type(spec.run) ~= "table" then error("transport.serve takes {run = argv, principal, grant}", 2) end
  if type(spec.principal) ~= "function" or type(spec.grant) ~= "function" then error("transport.serve takes principal and grant functions", 2) end
  local b = setmetatable(spec.backoff or {}, { __index = BACKOFF })
  local delay = b.min
  while true do
    local started = p:now()
    local task = p:spawn(run_once, p, spec)
    local ok, err = pcall(task.join, task)
    if ok then return end
    if term.error_code(err) == "cancelled" then error(err, 0) end
    if p:now() - started >= b.healthy then delay = b.min end
    p:log(("transport: %s; starting it again in %gs"):format(tostring(err), delay))
    p:sleep(delay)
    delay = math.min(delay * 2, b.max)
  end
end

return transport
