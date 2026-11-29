-- term.ui: OSC 8400 (Surface & Layer Protocol) for a program on one PTY.
-- Builders return the escape sequences as strings (show them with p:out);
-- parse_event reads an event Term sends back on the program's input.
local ui = {}

local ST = "\27\\"
local function osc(body) return "\27]8400;" .. body .. ST end

local function int(v, default, lo, hi)
  v = math.tointeger(v) or default
  if lo and v < lo then v = lo end
  if hi and v > hi then v = hi end
  return v
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(s)
  return (s:gsub("..?.?", function(c)
    local a, b, d = c:byte(1, 3)
    local n = (a << 16) | ((b or 0) << 8) | (d or 0)
    local out = {}
    for i = 1, 4 do
      local k = (n >> (6 * (4 - i))) & 63
      out[i] = (i <= #c + 1) and B64:sub(k + 1, k + 1) or "="
    end
    return table.concat(out)
  end))
end

local DIR = { right = 0, down = 1, left = 2, up = 3 }
local ANCHOR = { center = 0, absolute = 1, cursor = 2 }
local CHROME = { none = 0, box = 1, modal = 2 }

local function enum(map, v, default)
  if type(v) == "string" then return map[v] or default end
  return int(v, default)
end

function ui.probe() return "\27]8400;?" .. ST end
function ui.reset() return osc("0") end

-- target(id, text): text drawn into surface id (0: the main grid)
function ui.target(id, text) return "\27]8400;1;" .. int(id, 0, 0) .. "\7" .. (text or "") end

-- split{id, parent, dir = right|down|left|up, ratio = 10..90, focus}
function ui.split(o)
  if type(o) ~= "table" then error("term.ui.split takes an options table", 2) end
  return osc(("2;%d;%d;%d;%d;%d"):format(int(o.id, 1, 1), int(o.parent, 0, 0), enum(DIR, o.dir, 0),
    int(o.ratio, 50, 10, 90), o.focus and 1 or 0))
end

-- popup{id, w, h, x, y, z, anchor = center|absolute|cursor, chrome = none|box|modal, focus, title}
function ui.popup(o)
  if type(o) ~= "table" then error("term.ui.popup takes an options table", 2) end
  local title = type(o.title) == "string" and o.title or ""
  return osc(("3;%d;%d;%d;%d;%d;%d;%d;%d;%d;%s"):format(int(o.id, 1, 1), int(o.w, 30, 1), int(o.h, 8, 1),
    enum(ANCHOR, o.anchor, 0), int(o.x, 0), int(o.y, 0), int(o.z, 10), enum(CHROME, o.chrome, 2),
    o.focus == false and 0 or 1, title ~= "" and base64(title) or ""))
end

function ui.focus(id) return osc("4;" .. int(id, 0, 0)) end
function ui.show(id) return osc("5;" .. int(id, 1, 1) .. ";1") end
function ui.hide(id) return osc("5;" .. int(id, 1, 1) .. ";0") end
function ui.close(id) return osc("6;" .. int(id, 1, 1)) end

local FIT = { contain = 0, cover = 1, stretch = 2, native = 3 }

-- bind(id, image_id, fit = contain|cover|stretch|native): surface id shows Kitty
-- image image_id (send its frames with APC G i=image_id); image 0 shows the grid again
function ui.bind(id, image_id, fit)
  return osc(("10;%d;%d;%d"):format(int(id, 1, 1), int(image_id, 0, 0), enum(FIT, fit, 0)))
end

-- fence(id, seq): Term answers with a fence event once the frames sent before it are committed
function ui.fence(id, seq) return osc(("13;%d;%d"):format(int(id, 1, 1), int(seq, 0, 0))) end

local function unhex(h)
  return (h:gsub("%x%x", function(x) return string.char(tonumber(x, 16)) end))
end

-- parse_event(bytes): {kind = probe|close|input|focus|resize|fence, id, …} for the
-- first OSC 8400 event in bytes (its ST or BEL may be cut off), or nil
function ui.parse_event(raw)
  if type(raw) ~= "string" then return nil end
  local at = raw:find("\27]8400;", 1, true)
  if not at then return nil end
  local body = raw:sub(at + 7)
  local stop = body:find("\27\\", 1, true) or body:find("\7", 1, true)
  if stop then body = body:sub(1, stop - 1) end
  if body:match("^%?1") then
    return { kind = "probe", supported = true, layer = body:find(";layer=1", 1, true) ~= nil }
  end
  local op, id, rest = body:match("^(%d+);(%d+);?(.*)$")
  if not op then return nil end
  id = tonumber(id)
  if op == "6" then return { kind = "close", id = id } end
  if op == "7" then return { kind = "input", id = id, data = unhex(rest:match("^[^;]*")) } end
  if op == "8" then return { kind = "focus", id = id } end
  if op == "9" then
    local cols, rows, w_px, h_px, scale = rest:match("^(%d+);(%d+);?(%d*);?(%d*);?(%d*)")
    if cols then
      w_px = tonumber(w_px)
      h_px = tonumber(h_px)
      scale = tonumber(scale)
      return {
        kind = "resize",
        id = id,
        cols = tonumber(cols),
        rows = tonumber(rows),
        w_px = (w_px and w_px > 0) and w_px or nil,
        h_px = (h_px and h_px > 0) and h_px or nil,
        scale = (scale and scale > 0) and scale or nil,
      }
    end
  end
  if op == "13" then
    local seq = rest:match("^(%d+)")
    if seq then return { kind = "fence", id = id, seq = tonumber(seq) } end
  end
  return nil
end

return ui
