-- program.lua: term.define{name, description, peer, allow, args, main},
-- the single Lua manifest constructor Term's native side knows. Args are
-- parsed here, help and description come from the same table, and what main
-- ends with becomes the exit code.
local K, handle = ...
local json = require "term.json"

local DEFINE = { __name = "term.define", __metatable = false }
local DEFINES = setmetatable({}, { __mode = "k" })
local FIELDS = {
  name        = "string",
  description = "string",
  peer        = "table",
  allow       = "table",
  args        = "table",
  main        = "function",
  expires_at  = "number",
}

-- exit codes a program ends with (an error's code picks one)
local EXIT = { ok = 0, failed = 1, args = 2, timeout = 3, refused = 4, cancelled = 5 }

local function key_of(name) return (name:gsub("^%-%-", ""):gsub("-", "_")) end

local function check_arg(spec, i, seen)
  local where = "args[" .. i .. "]"
  if type(spec) ~= "table" or type(spec[1]) ~= "string" or type(spec[2]) ~= "string" then
    error(where .. " must be {name, help, …}", 0)
  end
  local name = spec[1]
  if not (name:match("^%-%-[a-z][a-z0-9-]*$") or name:match("^[a-z][a-z0-9_]*$")) then
    error(where .. ": '" .. name .. "' is neither --an-option nor a_positional", 0)
  end
  if name == "--help" then error(where .. ": --help is the program's help", 0) end
  if seen[key_of(name)] then error(where .. ": '" .. name .. "' comes twice", 0) end
  seen[key_of(name)] = true
  if spec.flag and (spec.default ~= nil or name:sub(1, 2) ~= "--") then error(where .. ": a flag is an option without a default", 0) end
  if spec.many and name:sub(1, 2) == "--" then error(where .. ": only a positional takes many", 0) end
end

local function check_args(args)
  local seen, many = {}, false
  for i, spec in ipairs(args) do
    check_arg(spec, i, seen)
    if spec[1]:sub(1, 2) ~= "--" then
      if many then error("args[" .. i .. "]: a positional after one that takes many", 0) end
      many = spec.many
    end
  end
end

term = term or {}
-- term.error(code, message): an error a package raises; its code picks the
-- exit code (args 2, timeout 3, refused 4, cancelled 5; others 1)
term.error = K.error
-- term.error_code(e): that code when e is such an error ("cancelled" too)
function term.error_code(e) return K.is_error(e) and e.code or nil end

function term.define(t)
  if type(t) ~= "table" then error("term.define takes a table", 2) end
  for k, v in pairs(t) do
    if not FIELDS[k] then error("term.define: unknown field '" .. tostring(k) .. "'", 2) end
    if type(v) ~= FIELDS[k] then error("term.define: " .. k .. " must be a " .. FIELDS[k], 2) end
  end
  if t.name ~= nil and not t.name:match("^[a-z][a-z0-9_-]*$") then
    error("term.define: name must match a-z, 0-9, _ and -", 2)
  end
  if t.expires_at ~= nil and (math.type(t.expires_at) ~= "integer" or t.expires_at < 0) then
    error("term.define: expires_at must be a non-negative integer", 2)
  end
  if t.peer ~= nil then
    for k, v in pairs(t.peer) do
      if k ~= "key" then error("term.define: unknown peer field '" .. tostring(k) .. "'", 2) end
      if type(v) ~= "string" then error("term.define: peer.key must be a string", 2) end
    end
    if type(t.peer.key) ~= "string" or t.peer.key:sub(1, 7) ~= "x25519:" then
      error("term.define: peer.key must be a valid x25519:<base64> key", 2)
    end
  end
  if t.args then
    local ok, err = pcall(check_args, t.args)
    if not ok then error("term.define: " .. err, 2) end
  end
  DEFINES[t] = true
  return setmetatable(t, DEFINE)
end

local M = {}
function M.is_define(v) return type(v) == "table" and DEFINES[v] == true end

-- usage ---------------------------------------------------------------------

local function label(spec)
  local n = spec[1]
  if n:sub(1, 2) == "--" then return spec.flag and n or n .. " <" .. key_of(n) .. ">" end
  return "<" .. n .. ">" .. (spec.many and "…" or "")
end

local function name_of(prog, fallback)
  return prog.name or fallback or "define"
end

local function usage(prog, fallback)
  local parts = { "usage: termctl program run " .. name_of(prog, fallback) }
  local opts = false
  for _, s in ipairs(prog.args or {}) do
    if s[1]:sub(1, 2) == "--" then opts = true
    else parts[#parts + 1] = s.required and label(s) or "[" .. label(s) .. "]" end
  end
  if opts or not prog.args then table.insert(parts, 2, "[options]") end
  return table.concat(parts, " ")
end

function M.help(prog, fallback)
  local name = name_of(prog, fallback)
  local lines = { name .. (prog.description and (": " .. prog.description) or ""), "", usage(prog, name) }
  local width = 0 -- in characters: a label may hold "…"
  for _, s in ipairs(prog.args or {}) do width = math.max(width, utf8.len(label(s))) end
  if prog.args and #prog.args > 0 then lines[#lines + 1] = "" end
  for _, s in ipairs(prog.args or {}) do
    local extra = s.default ~= nil and (" (default " .. tostring(s.default) .. ")") or (s.required and " (required)" or "")
    local l = label(s)
    lines[#lines + 1] = ("  %s%s  %s%s"):format(l, (" "):rep(width - utf8.len(l)), s[2], extra)
  end
  return table.concat(lines, "\n")
end

function M.describe(prog, path, fallback)
  local name = name_of(prog, fallback)
  local args = {}
  for i, s in ipairs(prog.args or {}) do
    args[i] = { name = s[1], help = s[2], required = s.required == true, flag = s.flag == true, many = s.many == true, default = s.default }
  end
  return json.encode({ name = name, description = prog.description or "", usage = usage(prog, name), args = args, path = path })
end

-- parsing ---------------------------------------------------------------------

local function args_error(msg) error(K.error("args", msg), 0) end

local function value_of(spec, v)
  if type(spec.default) ~= "number" then return v end
  return tonumber(v) or args_error(spec[1] .. " takes a number, not '" .. v .. "'")
end

local function parse(prog, argv)
  local out, opts, pos = {}, {}, {}
  for _, s in ipairs(prog.args) do
    if s[1]:sub(1, 2) == "--" then opts[s[1]:sub(3)] = s else pos[#pos + 1] = s end
    if s.flag then out[key_of(s[1])] = false else out[key_of(s[1])] = s.default end
  end
  local i, n, rest = 1, 0, false
  while i <= #argv do
    local a = argv[i]
    if not rest and a == "--" then rest = true
    elseif not rest and a:sub(1, 2) == "--" then
      local name, v = a:match("^%-%-([^=]+)=(.*)$")
      name = name or a:sub(3)
      local s = opts[name] or args_error("unknown option --" .. name)
      if s.flag then
        if v then args_error("--" .. name .. " takes no value") end
        out[key_of(name)] = true
      else
        if not v then i = i + 1; v = argv[i] or args_error("--" .. name .. " needs a value") end
        out[key_of(name)] = value_of(s, v)
      end
    else
      local s = pos[math.min(n + 1, #pos)]
      if not s or (n >= #pos and not s.many) then args_error("unexpected argument '" .. a .. "'") end
      if s.many then
        local list = type(out[s[1]]) == "table" and out[s[1]] or {}
        list[#list + 1] = value_of(s, a)
        out[s[1]] = list
      else out[s[1]] = value_of(s, a) end
      n = n + 1
    end
    i = i + 1
  end
  for _, s in ipairs(prog.args) do
    if s.required and (out[key_of(s[1])] == nil) then args_error("missing " .. label(s)) end
  end
  return out
end

-- running ---------------------------------------------------------------------

local function exit_of(ok, v, ...)
  if ok then
    if v == nil or v == true then return 0 end
    if v == false then return 1 end
    if math.type(v) == "integer" and v >= 0 and v <= 125 then return v end
    return 1, "main returned " .. tostring(v) .. " (return nothing, true/false or an exit code 0–125)"
  end
  local code = K.is_error(v) and EXIT[v.code] or 1
  return code, tostring(v)
end

-- run: (exit code, text for stdout, text for stderr)
function M.run(prog, argv, info)
  local name = name_of(prog, info.name)
  if argv[1] == "--help" or argv[1] == "-h" then return 0, M.help(prog, name) end
  if not prog.main then return 1, nil, name .. ": term.define needs main(p, args)" end
  local args = argv
  if prog.args then
    local ok, parsed = pcall(parse, prog, argv)
    if not ok then return EXIT.args, nil, tostring(parsed) .. "\n" .. usage(prog, name) end
    args = parsed
  end
  info.name = name
  local code, msg = exit_of(K.run(prog.main, handle(info), args))
  return code, nil, msg and (name .. ": " .. msg) or nil
end

return M
