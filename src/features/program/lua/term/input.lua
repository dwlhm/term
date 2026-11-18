-- term.input: what p:send(sess, …) types. Each builder returns a value;
-- nothing is sent until p:send. Positions are 1-based screen cells; a target
-- may also be an element (or any {row, col, width, height}): its middle.
--   key(name, …)             keys pressed in order: "Enter", "Ctrl+C", "ArrowUp", "F5", "a"
--   text(s) / paste(s)       typed text / a bracketed paste
--   raw(bytes)               bytes as they are (for what has no key name)
--   click(target, {button = left|right|middle, double = bool})
--   scroll(target, n)        n notches, < 0 up
--   drag(from, to)
local input = {}

function input.key(...)
  local keys = table.pack(...)
  if keys.n == 0 then error("key takes at least one key name", 2) end
  for i = 1, keys.n do
    if type(keys[i]) ~= "string" then error("key: key " .. i .. " is not a name", 2) end
  end
  keys.n = nil
  return { kind = "keys", keys = keys }
end

local function text_of(s, what)
  if type(s) ~= "string" or s == "" then error(what .. " takes a non-empty string", 3) end
  return s
end

function input.text(s) return { kind = "text", text = text_of(s, "text") } end
function input.paste(s) return { kind = "text", text = text_of(s, "paste"), paste = true } end
function input.raw(bytes) return { kind = "raw", bytes = text_of(bytes, "raw") } end

local function cell(target, what)
  if type(target) ~= "table" or type(target.row) ~= "number" or type(target.col) ~= "number" then
    error(what .. " takes {row, col} or an element", 3)
  end
  local h, w = target.height or 1, target.width or 1
  return target.row + h // 2, target.col + math.max(w - 1, 0) // 2
end

function input.click(target, opts)
  local row, col = cell(target, "click")
  opts = opts or {}
  return { kind = "click", row = row, col = col, button = opts.button, double = opts.double == true }
end

function input.scroll(target, n)
  local row, col = cell(target, "scroll")
  return { kind = "scroll", row = row, col = col, n = math.tointeger(n) or 1 }
end

function input.drag(from, to)
  local row, col = cell(from, "drag")
  local to_row, to_col = cell(to, "drag")
  return { kind = "drag", row = row, col = col, to_row = to_row, to_col = to_col }
end

return input
