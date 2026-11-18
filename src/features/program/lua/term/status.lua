-- term.status: what a program reports about itself with OSC 7501 (any
-- program: an agent, a build, a test runner), read off a screen.
--   state(s)          clear|idle|working|blocked|done|error
--   idle(s)           idle or done: it waits for input
--   working(s)        it is busy
--   blocked(s)        it waits for a person (a permission, a sign-in)
--   settled(s)        idle, done or error: what it was doing has ended
--   is(s, app, proc)  it reports app (or its process is proc)
--   app(s), kind(s), message(s)
--   since(s, gen)     it reported something after screen generation gen
--                     (status.gen(s) before a step, since(s, g) after it)
--   gen(s)            the screen generation of its last report
local status = {}

local function st(s) return s.status end

function status.state(s) return st(s).state end
function status.app(s) return st(s).app end
function status.kind(s) return st(s).kind end
function status.message(s) return st(s).msg end
function status.gen(s) return st(s).gen end
function status.since(s, gen) return st(s).gen > gen end

function status.idle(s) local x = st(s).state return x == "idle" or x == "done" end
function status.working(s) return st(s).state == "working" end
function status.blocked(s) return st(s).state == "blocked" end
function status.settled(s) local x = st(s).state return x == "idle" or x == "done" or x == "error" end

function status.is(s, app, process)
  return st(s).app == app or (process ~= nil and s.process == process)
end

return status
