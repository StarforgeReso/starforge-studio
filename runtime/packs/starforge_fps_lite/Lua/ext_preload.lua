-- StarForge FPS Lite — Ultra-Lean Bootstrap (`ext_preload.lua`)
-- Zero CN services, zero i18n text filtering, zero plugin bloat, zero idle disk I/O.
-- Single UpdateBeat listener managed by `fps_lite.loader`.

local GLOBAL_KEY = "__STARFORGE_FPS_LITE_BOOT"

local function normalize(p)
  return tostring(p or ""):gsub("\\", "/"):gsub("/+$", "")
end

local function parentDir(p)
  return normalize(p):match("^(.*)/[^/]+$")
end

local function findLuaRoot()
  local f = io.open("lua_root.txt", "r")
  if f then
    local v = f:read("*a")
    f:close()
    v = v:gsub("^%s+", ""):gsub("%s+$", "")
    if v ~= "" then return normalize(v) end
  end
  local dp = UnityEngine and UnityEngine.Application and UnityEngine.Application.dataPath or "."
  return parentDir(dp) .. "/Lua"
end

local root = findLuaRoot()
rawset(_G, "__EXT_LUA_ROOT", root)

local function fileLoader(modName, filename)
  local f = assert(io.open(filename, "rb"), "fps_lite missing module: " .. tostring(filename))
  local src = f:read("*a")
  f:close()
  src = src:gsub("^\239\187\191", "")
  return assert(load(src, "@" .. modName, "t"))()
end

local existing = rawget(_G, GLOBAL_KEY)
if type(existing) == "table" and existing.searcher then
  for i = #package.searchers, 1, -1 do
    if package.searchers[i] == existing.searcher then
      table.remove(package.searchers, i)
    end
  end
end

local function fpsLiteSearcher(name)
  if type(name) ~= "string" then return nil end
  if name:sub(1, 9) ~= "fps_lite." then return nil end
  local rel = name:gsub("%.", "/") .. ".lua"
  local full = root .. "/" .. rel
  local f = io.open(full, "rb")
  if not f then return nil end
  f:close()
  return fileLoader, full
end

table.insert(package.searchers, 2, fpsLiteSearcher)

local boot = {
  root = root,
  searcher = fpsLiteSearcher,
}
rawset(_G, GLOBAL_KEY, boot)

local function startLite()
  local ok, err = xpcall(function()
    local loader = require("fps_lite.loader")
    loader.Start(root)
  end, debug.traceback)
  if not ok and type(logError) == "function" then
    pcall(logError, "[StarForge FPS Lite] startup error: " .. tostring(err))
  end
end

if rawget(_G, "DeclareGlobal") then
  startLite()
else
  local game = require("game")
  local origOpenLoading = game.OpenLoading
  game.OpenLoading = function(self, ...)
    local res = table.pack(origOpenLoading(self, ...))
    game.OpenLoading = origOpenLoading
    startLite()
    return table.unpack(res, 1, res.n)
  end
end
