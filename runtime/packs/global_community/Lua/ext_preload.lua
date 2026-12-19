local function getParentDir(path)
  -- remove trailing slash, if any
  path = path:gsub("[/\\]$", "")
  -- remove last path component
  return path:match("^(.*)[/\\][^/\\]+$")
end
local function findLuaRoot()
  local file = io.open("lua_root.txt", "r")
  if file == nil then
    local path = UnityEngine.Application.dataPath
    return getParentDir(path) .. "/Lua"
  end
  local content = file:read("*all")
  file:close()
  return content:gsub("^%s+", ""):gsub("%s+$", "") -- trim whitespace from path
end

local luaRoot = findLuaRoot()
local function loader(name, filename)
  local file = io.open(filename, "r")
  if file == nil then return end
  local content = file:read("*all")
  file:close()
  return assert(load(content, name, "bt"))()
end
table.insert(package.searchers, 2, function(name)
  -- `ext.` for code, `config.` for configs (see ext.utils.config)
  if name:sub(1, 4) ~= "ext." and name:sub(1, 12) ~= "ext_private." and name:sub(1, 7) ~= "config." then
    return
  end
  -- package.searchpath checks whether it can open the file in read mode
  local filename = package.searchpath(name, luaRoot .. "/?.lua")
  if filename == nil then return end
  return loader, filename
end)

--

local function reload()
  require("ext.loader"):Reload()
end

local function init()
  require("ext.loader"):Reload()

  local keyboard = require("ext.utils.keyboard")
  local function onUpdate()
    if keyboard.GetKeyDown(keyboard.KeyCode.F4) then
      local status, err = xpcall(reload, debug.traceback)
      if not status then
        logError("Error during ext reload:" .. tostring(err))
      end
    end
  end

  local timerHandle = UpdateBeat:CreateListener(onUpdate, nil)
  UpdateBeat:AddListener(timerHandle)
end

local hasLateInitRun = rawget(_G, 'DeclareGlobal')
if hasLateInitRun then
  init()
else
  local game = require "game"
  local OpenLoading_orig = game.OpenLoading
  game.OpenLoading = function(self, ...)
    OpenLoading_orig(self, ...)
    game.OpenLoading = OpenLoading_orig

    local status, err = pcall(init)
    if not status then
      logError("Error during ext init:" .. tostring(err))
    end
  end
end
