-- term.screen: reading a screen (p:snapshot gives one). Pure: nothing here
-- waits or touches a session.
--   elements(s, refine)   s:elements(), refined by refine(s, base) when given
--                         (marked elements stay as the program marked them;
--                         new ones get the next refs)
--   match(s, target, refine)
--       target: a predicate function(s) (its value when truthy), "@eN" (an
--       element), a plain text (the first line holding it, as an element),
--       or a locator {role, name, text, match = pattern, selected, focused,
--       checked, source, inside = target, nth}
--   find(s, pattern)      the first line matching a Lua pattern:
--                         {row, col, text, captures…}
--   find_last(s, pattern) the captures (or the match) of the last such line
--   text(s)               every line, joined by "\n"
local screen = {}

local cache = setmetatable({}, { __mode = "k" }) -- screen → refine → elements
local DEFAULTS = { name = "", text = "", selected = false, focused = false, checked = false, width = 1, height = 1 }
local NONE = {}

local function len(s) return utf8.len(s) or #s end

local function refined(s, base, refine)
  local es = refine(s, base)
  if type(es) ~= "table" then error("refine must return a list of elements", 0) end
  local marked, kept, n = {}, {}, #base
  for _, e in ipairs(base) do if e.source ~= "inferred" then marked[e.ref] = e end end
  for i, e in ipairs(es) do
    if type(e) ~= "table" or type(e.role) ~= "string" or type(e.row) ~= "number" or type(e.col) ~= "number" then
      error("refine: an element needs role, row and col", 0)
    end
    if e.ref and marked[e.ref] then es[i] = marked[e.ref] end
    if es[i].ref then kept[es[i].ref] = true end
  end
  for ref, e in pairs(marked) do if not kept[ref] then es[#es + 1] = e end end
  for _, e in ipairs(es) do
    if not e.ref then n = n + 1; e.ref = "@e" .. n; e.source = e.source or "refined" end
    for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
  end
  return es
end

function screen.elements(s, refine)
  local per = cache[s]
  if not per then per = setmetatable({}, { __mode = "k" }); cache[s] = per end
  local key = refine or NONE
  if not per[key] then per[key] = refine and refined(s, s:elements(), refine) or s:elements() end
  return per[key]
end

local function find_text(s, text)
  for row, line in ipairs(s:lines()) do
    local at = string.find(line, text, 1, true)
    if at then
      local col = len(string.sub(line, 1, at - 1)) + 1
      return { role = "text", name = text, text = text, row = row, col = col, width = len(text), height = 1 }
    end
  end
end

local FIELDS = { role = true, name = true, text = true, match = true, selected = true, focused = true,
  checked = true, source = true, inside = true, nth = true }

local function fits(e, loc, by_ref, s, refine)
  for k, v in pairs(loc) do
    if not FIELDS[k] then error("locator field '" .. tostring(k) .. "' is unknown", 0) end
    if k == "match" then
      if not (string.find(e.name, v) or string.find(e.text, v)) then return false end
    elseif k == "inside" then
      local p, outer, found = e.parent, screen.match(s, v, refine), false
      while p and not found do
        found = type(outer) == "table" and outer.ref == p
        p = by_ref[p] and by_ref[p].parent
      end
      if not found then return false end
    elseif k ~= "nth" and e[k] ~= v then
      return false
    end
  end
  return true
end

function screen.match(s, target, refine)
  local kind = type(target)
  if kind == "function" then
    local r = target(s)
    if r == nil or r == false then return nil end
    return r
  end
  if kind == "string" then
    if target:match("^@e%d+$") then
      for _, e in ipairs(screen.elements(s, refine)) do if e.ref == target then return e end end
      return nil
    end
    return find_text(s, target)
  end
  if kind ~= "table" then error("a target is a function, a text, \"@eN\" or a locator table", 2) end
  local es, by_ref = screen.elements(s, refine), {}
  for _, e in ipairs(es) do by_ref[e.ref] = e end
  local want, seen = target.nth or 1, 0
  for _, e in ipairs(es) do
    if fits(e, target, by_ref, s, refine) then
      seen = seen + 1
      if seen == want then return e end
    end
  end
end

function screen.find(s, pattern)
  for row, line in ipairs(s:lines()) do
    local r = table.pack(line:find(pattern))
    if r[1] then
      return { row = row, col = len(line:sub(1, r[1] - 1)) + 1, text = line:sub(r[1], r[2]), table.unpack(r, 3, r.n) }
    end
  end
end

function screen.find_last(s, pattern)
  local lines = s:lines()
  for row = #lines, 1, -1 do
    local r = table.pack(lines[row]:match(pattern))
    if r[1] ~= nil then return table.unpack(r, 1, r.n) end
  end
end

function screen.text(s) return table.concat(s:lines(), "\n") end

return screen
