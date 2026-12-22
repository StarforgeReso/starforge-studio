-- StarForge F1 Menu Customization Preferences (`ext.ui.menu_prefs`)
-- Persists hidden sidebar workspaces, hidden Home quick-access cards, and
-- pinned plugin workspaces to `f1_menu_prefs.json` inside the runtime state dir.
local cjson = require("cjson")
local paths = require("ext.utils.paths")

local M = {}
local FILE_NAME = "f1_menu_prefs.json"
local LOCKED_GROUPS = { home = true, plugins = true }
local cache = nil

local function defaultPrefs()
  return {
    schema_version = 1,
    hiddenGroups = {},
    hiddenQuick = {},
    pinnedPlugins = {},
  }
end

local function normalize(raw)
  local p = defaultPrefs()
  if type(raw) ~= "table" then return p end
  if type(raw.hiddenGroups) == "table" then
    for k, v in pairs(raw.hiddenGroups) do
      if v == true and not LOCKED_GROUPS[k] then p.hiddenGroups[tostring(k)] = true end
    end
  end
  if type(raw.hiddenQuick) == "table" then
    for k, v in pairs(raw.hiddenQuick) do
      if v == true then p.hiddenQuick[tostring(k)] = true end
    end
  end
  if type(raw.pinnedPlugins) == "table" then
    local seen = {}
    for _, pid in ipairs(raw.pinnedPlugins) do
      local id = tostring(pid or "")
      if id ~= "" and not seen[id] then
        seen[id] = true
        p.pinnedPlugins[#p.pinnedPlugins + 1] = id
      end
    end
  end
  return p
end

function M.Load(force)
  if cache and not force then return cache end
  local loaded = nil
  pcall(function()
    local f = io.open(paths.Runtime(FILE_NAME), "rb")
    if not f then return end
    local raw = f:read("*a")
    f:close()
    if raw and #raw > 0 then
      local ok, decoded = pcall(cjson.decode, raw)
      if ok and type(decoded) == "table" then loaded = decoded end
    end
  end)
  cache = normalize(loaded)
  return cache
end

function M.Save()
  local prefs = M.Load(false)
  local ok = pcall(function()
    local f = io.open(paths.Runtime(FILE_NAME), "wb")
    if f then
      f:write(cjson.encode(prefs))
      f:close()
    end
  end)
  return ok
end

function M.IsGroupVisible(id)
  if LOCKED_GROUPS[id] then return true end
  local prefs = M.Load(false)
  return prefs.hiddenGroups[id] ~= true
end

function M.ToggleGroup(id)
  if LOCKED_GROUPS[id] then return true end
  local prefs = M.Load(false)
  if prefs.hiddenGroups[id] then
    prefs.hiddenGroups[id] = nil
  else
    prefs.hiddenGroups[id] = true
  end
  M.Save()
  return prefs.hiddenGroups[id] ~= true
end

function M.IsQuickVisible(id)
  local prefs = M.Load(false)
  return prefs.hiddenQuick[id] ~= true
end

function M.ToggleQuick(id)
  local prefs = M.Load(false)
  if prefs.hiddenQuick[id] then
    prefs.hiddenQuick[id] = nil
  else
    prefs.hiddenQuick[id] = true
  end
  M.Save()
  return prefs.hiddenQuick[id] ~= true
end

function M.IsPluginPinned(pid)
  local prefs = M.Load(false)
  for _, id in ipairs(prefs.pinnedPlugins) do
    if id == pid then return true end
  end
  return false
end

function M.TogglePinPlugin(pid)
  local prefs = M.Load(false)
  for i, id in ipairs(prefs.pinnedPlugins) do
    if id == pid then
      table.remove(prefs.pinnedPlugins, i)
      M.Save()
      return false
    end
  end
  prefs.pinnedPlugins[#prefs.pinnedPlugins + 1] = pid
  M.Save()
  return true
end

function M.PinnedPlugins()
  return M.Load(false).pinnedPlugins
end

function M.Reset()
  cache = defaultPrefs()
  M.Save()
  return cache
end

return M
