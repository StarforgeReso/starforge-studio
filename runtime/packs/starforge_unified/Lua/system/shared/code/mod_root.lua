-- Shared writable data folder for Poser Studio & Reflection presets.
-- Resolves to `<LuaRoot>/poser_data` (when writable), then `<game>/Mod`, then `%LOCALAPPDATA%/StarForgePoser`.
-- Never loads code from this folder — saves poses, scenes, lights, timelines, looks, and logs only.
local M = {}
M.NAME = "Mod"
M.OLD = {"Lua", "Lua_"}

local cached

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function parent(p)
  return p and tostring(p):gsub("[/\\]+$", ""):match("^(.*)[/\\][^/\\]+$")
end

local function dotnet(class, name, ...)
  local types, args = {}, {...}
  for i, a in ipairs(args) do
    types[i] = typeof(type(a) == "boolean" and "System.Boolean" or "System.String")
  end
  return tolua.getmethod(typeof("System.IO." .. class), name, table.unpack(types)):Call(...)
end

local function exists(dir)
  local ok, r = pcall(dotnet, "Directory", "Exists", dir)
  return ok and r == true
end

local function list(name, dir)
  local out = {}
  pcall(function()
    local a = dotnet("Directory", name, dir)
    for k = 0, a.Length - 1 do
      out[#out + 1] = tostring(a[k])
    end
  end)
  return out
end

function M.Writable(dir)
  pcall(dotnet, "Directory", "CreateDirectory", dir)
  local test = dir .. "/.write_test"
  local f = io.open(test, "w")
  if not f then return false end
  f:close()
  os.remove(test)
  return true
end

function M.CopySaved(from, to)
  local n = 0
  for _, f in ipairs(list("GetFiles", from)) do
    local name = f:match("([^/\\]+)$")
    local low = name:lower()
    if not (low:match("%.lua$") or low:match("%.log$") or low == "lua_root.txt" or low:match("^%.")) then
      local dest = to .. "/" .. name
      local probe = io.open(dest, "rb")
      if probe then
        probe:close()
      elseif pcall(dotnet, "File", "Copy", f, dest, false) then
        n = n + 1
      end
    end
  end
  for _, d in ipairs(list("GetDirectories", from)) do
    local name = d:match("([^/\\]+)[/\\]*$")
    if name ~= "ext" and name ~= "config" and name ~= "ext_private"
        and name ~= "features" and name ~= "system" and name ~= "plugins" and name ~= "runtime" then
      local sub = to .. "/" .. name
      pcall(dotnet, "Directory", "CreateDirectory", sub)
      n = n + M.CopySaved(d, sub)
    end
  end
  return n
end

local function localAppData()
  local ok, v = pcall(os.getenv, "LOCALAPPDATA")
  if ok and type(v) == "string" and v ~= "" then return v end
  ok, v = pcall(function()
    return tolua.getmethod(typeof("System.Environment"), "GetEnvironmentVariable", typeof("System.String")):Call("LOCALAPPDATA")
  end)
  if ok and type(v) == "string" and v ~= "" then return v end
  return nil
end

local function resolve()
  local candidates = {}
  local okp, dataPath = pcall(function() return UnityEngine.Application.dataPath end)
  local game = okp and parent(dataPath) or nil
  local luaRoot = rawget(_G, "__EXT_LUA_ROOT")
  if type(luaRoot) == "string" and luaRoot ~= "" then
    candidates[#candidates + 1] = { trim(luaRoot):gsub("[/\\]+$", "") .. "/poser_data", "poser_data" }
  end
  if game then
    candidates[#candidates + 1] = { game .. "/" .. M.NAME, nil }
  end
  local lad = localAppData()
  if lad then
    candidates[#candidates + 1] = { lad:gsub("[/\\]+$", "") .. "/StarForgePoser", "localappdata" }
  end
  for _, c in ipairs(candidates) do
    local dir, why = c[1], c[2]
    if M.Writable(dir) then
      return dir, why
    end
  end
  return (candidates[1] and candidates[1][1]) or ".", "fallback"
end

function M.Get()
  if cached then return cached end
  local ok, dir, why = pcall(resolve)
  if not ok then dir, why = ".", tostring(dir) end
  cached, M.why = dir, why
  return cached
end

return M
