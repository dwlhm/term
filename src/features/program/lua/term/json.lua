-- term.json: JSON text ↔ Lua values. Objects are tables with string keys,
-- arrays are sequences (an empty table encodes as []), null is json.null.
local json = {}

json.null = setmetatable({}, { __name = "json.null", __tostring = function() return "null" end })

local ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function quote(s)
  return '"' .. s:gsub('[%c"\\]', function(c) return ESC[c] or string.format("\\u%04x", c:byte()) end) .. '"'
end

local function is_array(t)
  local n = 0
  for k in pairs(t) do
    if math.type(k) ~= "integer" or k < 1 then return false end
    n = math.max(n, k)
  end
  return n == #t
end

local encode
local function encode_table(t, seen, out)
  if seen[t] then error("json.encode: a table refers to itself", 0) end
  seen[t] = true
  if is_array(t) then
    out[#out + 1] = "["
    for i, v in ipairs(t) do
      if i > 1 then out[#out + 1] = "," end
      encode(v, seen, out)
    end
    out[#out + 1] = "]"
  else
    local keys = {}
    for k in pairs(t) do
      if type(k) ~= "string" then error("json.encode: object keys must be strings", 0) end
      keys[#keys + 1] = k
    end
    table.sort(keys)
    out[#out + 1] = "{"
    for i, k in ipairs(keys) do
      if i > 1 then out[#out + 1] = "," end
      out[#out + 1] = quote(k) .. ":"
      encode(t[k], seen, out)
    end
    out[#out + 1] = "}"
  end
  seen[t] = nil
end

encode = function(v, seen, out)
  local ty = type(v)
  if v == nil or v == json.null then out[#out + 1] = "null"
  elseif ty == "boolean" then out[#out + 1] = tostring(v)
  elseif ty == "number" then
    if v ~= v or v == math.huge or v == -math.huge then error("json.encode: " .. tostring(v) .. " is not a JSON number", 0) end
    out[#out + 1] = math.type(v) == "integer" and tostring(v) or string.format("%.17g", v)
  elseif ty == "string" then out[#out + 1] = quote(v)
  elseif ty == "table" then encode_table(v, seen, out)
  else error("json.encode: cannot encode a " .. ty, 0) end
end

function json.encode(v)
  local out = {}
  encode(v, {}, out)
  return table.concat(out)
end

-- decoding ------------------------------------------------------------------

local function fail(s, i, what) error(("json.decode: %s at byte %d"):format(what, i), 0) end
local function skip(s, i) return s:find("[^ \t\r\n]", i) or #s + 1 end

local decode_value
local UNESC = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

local function decode_string(s, i)
  local out, j = {}, i + 1
  while true do
    local c = s:sub(j, j)
    if c == "" then fail(s, j, "unterminated string") end
    if c == '"' then return table.concat(out), j + 1 end
    if c == "\\" then
      local e = s:sub(j + 1, j + 1)
      if e == "u" then
        local hex = s:sub(j + 2, j + 5)
        if not hex:match("^%x%x%x%x$") then fail(s, j, "bad \\u escape") end
        local cp, nxt = tonumber(hex, 16), j + 6
        if cp >= 0xD800 and cp <= 0xDBFF and s:sub(nxt, nxt + 1) == "\\u" then
          local lo = tonumber(s:sub(nxt + 2, nxt + 5), 16)
          if lo and lo >= 0xDC00 and lo <= 0xDFFF then cp, nxt = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00), nxt + 6 end
        end
        out[#out + 1], j = utf8.char(cp), nxt
      elseif UNESC[e] then out[#out + 1], j = UNESC[e], j + 2
      else fail(s, j, "bad escape") end
    elseif c:byte() < 0x20 then fail(s, j, "control character in a string")
    else
      local k = s:find('["\\%c]', j) or #s + 1
      out[#out + 1], j = s:sub(j, k - 1), k
    end
  end
end

local function decode_list(s, i, close, item)
  i = skip(s, i + 1)
  if s:sub(i, i) == close then return i + 1 end
  while true do
    i = skip(s, item(i))
    local c = s:sub(i, i)
    if c == close then return i + 1 end
    if c ~= "," then fail(s, i, "expected ',' or '" .. close .. "'") end
    i = skip(s, i + 1)
  end
end

decode_value = function(s, i)
  i = skip(s, i)
  local c = s:sub(i, i)
  if c == "{" then
    local t = {}
    return t, decode_list(s, i, "}", function(j)
      if s:sub(j, j) ~= '"' then fail(s, j, "expected a key") end
      local k, after = decode_string(s, j)
      after = skip(s, after)
      if s:sub(after, after) ~= ":" then fail(s, after, "expected ':'") end
      local v, nxt = decode_value(s, after + 1)
      t[k] = v
      return nxt
    end)
  elseif c == "[" then
    local t = {}
    return t, decode_list(s, i, "]", function(j)
      local v, nxt = decode_value(s, j)
      t[#t + 1] = v
      return nxt
    end)
  elseif c == '"' then return decode_string(s, i)
  end
  for word, v in pairs({ ["true"] = true, ["false"] = false, ["null"] = json.null }) do
    if s:sub(i, i + #word - 1) == word then return v, i + #word end
  end
  local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
  local n = num and tonumber(num)
  if n then
    if not num:find("[.eE]") then n = math.tointeger(n) or n end
    return n, i + #num
  end
  fail(s, i, c == "" and "unexpected end" or "unexpected '" .. c .. "'")
end

function json.decode(s)
  if type(s) ~= "string" then error("json.decode takes a string", 2) end
  local v, i = decode_value(s, 1)
  i = skip(s, i)
  if i <= #s then fail(s, i, "trailing text") end
  return v
end

return json
