-- StarForge Plugin Framework Host (`ext.plugins.host`)
-- Dalamud / StellarResonance-inspired Lua plugin runtime for Global BPSR.
-- Loads plugins declared in `Lua/plugins/registry.json`, injects a safe `api` object,
-- manages clean lifecycle registration & F4 hot-reload, and exposes live control to the F1 Plugins panel.

local cjson = require("cjson")
local paths = require("ext.utils.paths")
local lifecycle = require("ext.utils.lifecycle")

local M = {}

local state = {
  initialized = false,
  registryPath = nil,
  plugins = {},       -- ordered list of plugin records
  byId = {},          -- id -> plugin record
  logs = {},          -- ring buffer of recent plugin messages
  registryError = nil,
  cleanupRegistered = false,
  shortcuts = {},
  shortcutError = nil,
  listener = nil,
  nextTimerDue = math.huge,
}

local function logMsg(pluginId, level, msg)
  local line = string.format("[%s][%s] %s", tostring(pluginId or "host"), tostring(level or "INFO"), tostring(msg or ""))
  state.logs[#state.logs + 1] = line
  if #state.logs > 80 then table.remove(state.logs, 1) end
  pcall(function()
    local svc = package.loaded["ext.services.logs"]
    if svc and type(svc.Append) == "function" then
      svc.Append(level == "ERROR" and "error" or "info", "plugin." .. tostring(pluginId or "host"), "log", tostring(msg or ""))
    end
  end)
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()
  return data
end

local function writeFile(path, data)
  local f = io.open(path, "wb")
  if not f then return false end
  local written = f:write(data)
  local closed = f:close()
  return written ~= nil and closed == true
end

local function getLuaRoot()
  local root = rawget(_G, "__EXT_LUA_ROOT")
  if type(root) == "string" and root ~= "" then
    return root:gsub("[/\\]$", "")
  end
  local ok, p = pcall(function() return paths.LuaRoot() end)
  if ok and type(p) == "string" and p ~= "" then
    return p:gsub("[/\\]$", "")
  end
  return "Lua"
end

local function saveRegistry()
  if not state.registryPath then return false end
  local out = { schema_version = 1, plugins = {} }
  for _, rec in ipairs(state.plugins) do
    out.plugins[#out.plugins + 1] = {
      id = rec.id,
      name = rec.name,
      version = rec.version,
      author = rec.author,
      category = rec.category,
      description = rec.description,
      enabled = rec.enabled == true,
      entrypoint = rec.entrypoint,
      config = rec.config or {},
    }
  end
  local ok, encoded = pcall(cjson.encode, out)
  if not ok then return false end
  return writeFile(state.registryPath, encoded)
end

-- Build the clean service API passed into each plugin's OnLoad(api)
local function buildPluginApi(rec)
  local api = {}
  api.id = rec.id
  api.version = rec.version
  api.config = rec.config

  function api.Log(msg)
    logMsg(rec.id, "INFO", msg)
  end

  function api.Warn(msg)
    logMsg(rec.id, "WARN", msg)
  end

  function api.Error(msg)
    logMsg(rec.id, "ERROR", msg)
  end

  function api.GetConfig(key, defaultVal)
    if rec.config and rec.config[key] ~= nil then
      return rec.config[key]
    end
    return defaultVal
  end

  function api.SetConfig(key, val)
    rec.config = rec.config or {}
    local old = rec.config[key]
    rec.config[key] = val
    if not saveRegistry() then
      rec.config[key] = old
      return false, "Could not save plugin settings"
    end
    return true
  end

  function api.Toast(msg)
    pcall(function()
      if Z and Z.TipsVM and type(Z.TipsVM.OpenViewByContent) == "function" then
        Z.TipsVM.OpenViewByContent(tostring(msg))
      end
    end)
    pcall(function()
      local sys = package.loaded["ext.utils.system_chat"]
      if sys and type(sys.Post) == "function" then
        sys.Post("[StarForge · " .. tostring(rec.name) .. "] " .. tostring(msg))
      end
    end)
  end

  local function schedule(delay, fn, repeating)
    assert(type(fn) == "function", "Plugin timer needs a callback")
    delay = assert(tonumber(delay), "Invalid plugin timer delay")
    delay = math.max(0.01, delay)
    local timer = { due = tonumber(UnityEngine.Time.realtimeSinceStartup) + delay,
      interval = repeating and delay or nil, fn = fn }
    rec.timers[#rec.timers + 1] = timer
    state.nextTimerDue = math.min(state.nextTimerDue, timer.due)
    return timer
  end

  function api.Every(intervalSec, fn) return schedule(intervalSec, fn, true) end
  function api.After(delaySec, fn) return schedule(delaySec, fn, false) end

  -- Safe coroutine launcher
  function api.RunCoro(fn)
    pcall(function()
      Z.CoroUtil.create_coro_xpcall(fn, function(err)
        logMsg(rec.id, "ERROR", "Coro error: " .. tostring(err))
      end)()
    end)
  end

  -- Safe method hook with automatic restore on plugin unload
  function api.HookMethod(tbl, methodName, wrapperFactory)
    if type(tbl) ~= "table" or type(tbl[methodName]) ~= "function" then
      return false
    end
    local orig = tbl[methodName]
    local wrapped = wrapperFactory(orig)
    if type(wrapped) ~= "function" then return false end
    rawset(tbl, methodName, wrapped)
    rec._cleanups[#rec._cleanups + 1] = function()
      pcall(function()
        if rawget(tbl, methodName) == wrapped then
          rawset(tbl, methodName, orig)
        end
      end)
    end
    return true
  end

  -- Register an arbitrary cleanup callback
  function api.OnCleanup(fn)
    if type(fn) == "function" then
      rec._cleanups[#rec._cleanups + 1] = fn
    end
  end

  -- Safe player & entity helpers
  function api.GetPlayer()
    local ent = nil
    pcall(function()
      if Z and Z.EntityMgr then ent = Z.EntityMgr.PlayerEnt end
    end)
    return ent
  end

  function api.IsWorldReady()
    local ready = false
    pcall(function()
      ready = (Z ~= nil and Z.EntityMgr ~= nil and Z.EntityMgr.PlayerEnt ~= nil and Z.UIMgr ~= nil)
    end)
    return ready
  end

  function api.GetPlayerName()
    local name = "Player"
    pcall(function()
      if Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize and Z.ContainerMgr.CharSerialize.charBase then
        local n = Z.ContainerMgr.CharSerialize.charBase.name
        if type(n) == "string" and n ~= "" then name = n end
      end
    end)
    return name
  end

  function api.GetPlayerCharId()
    local cid = nil
    pcall(function()
      if Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize and Z.ContainerMgr.CharSerialize.charBase then
        cid = Z.ContainerMgr.CharSerialize.charBase.charId
      end
    end)
    return cid
  end

  -- Register interactive quick actions surfaced inside the F1 -> Plugins panel
  function api.RegisterAction(label, callback, shortcutId)
    assert(type(callback) == "function", "Plugin action needs a callback")
    rec.actions[#rec.actions + 1] = { label = tostring(label), fn = callback,
      id = type(shortcutId) == "string" and shortcutId or tostring(label),
      bindable = type(shortcutId) == "string" }
  end

  -- Register a live status line function for the F1 Plugins panel
  function api.SetStatusProvider(fn)
    rec._statusFn = fn
  end

  -- JP/SEA StellarProtocol-inspired Pure-Reflection SDK services (lazy-resolved, zero raw memory offsets)
  local function lazySvc(modName)
    local loaded = package.loaded[modName]
    if loaded ~= nil then return loaded end
    local ok, mod = pcall(require, modName)
    return ok and mod or nil
  end
  function api.Reflection()      return lazySvc("ext.reflection.interop") end
  function api.ModelVisibility() return lazySvc("ext.reflection.model_visibility") end
  function api.SceneHides()      return lazySvc("ext.reflection.scene_hides") end
  function api.Lights()          return lazySvc("ext.reflection.studio_lights") end
  function api.Quality()         return lazySvc("ext.reflection.render_quality") end
  function api.TimeLook()        return lazySvc("ext.reflection.time_look") end
  function api.Bridge()          return lazySvc("ext.reflection.remote_bridge") end
  function api.Poser()           return lazySvc("ext.camera.poser") end

  return api
end

local function unloadPlugin(rec)
  if not rec or not rec.active then return end
  rec.active = false
  if rec.instance and type(rec.instance.OnUnload) == "function" then
    local ok, err = pcall(rec.instance.OnUnload)
    if not ok then
      logMsg(rec.id, "ERROR", "OnUnload error: " .. tostring(err))
    end
  end
  rec.timers = {}
  rec.api = nil
  if rec._cleanups then
    for i = #rec._cleanups, 1, -1 do
      pcall(rec._cleanups[i])
    end
  end
  rec._cleanups = {}
  rec.actions = {}
  rec._statusFn = nil
  rec.instance = nil
  logMsg(rec.id, "INFO", "Unloaded")
end

local function loadPlugin(rec)
  if not rec or rec.active then return true end
  local root = getLuaRoot()
  local entryRel = rec.entrypoint or "main.lua"
  entryRel = entryRel:gsub("^[/\\]+", "")
  local fullPath = entryRel:match("^plugins/") and (root .. "/" .. entryRel)
    or (root .. "/plugins/" .. rec.id .. "/" .. entryRel)
  local code = readFile(fullPath)
  if not code then
    rec.lastError = "Entrypoint not found: " .. entryRel
    logMsg(rec.id, "ERROR", rec.lastError)
    return false, rec.lastError
  end

  local chunk, compileErr = (loadstring or load)(code, "@" .. fullPath)
  if not chunk then
    rec.lastError = "Syntax error: " .. tostring(compileErr)
    logMsg(rec.id, "ERROR", rec.lastError)
    return false, rec.lastError
  end

  local okExec, pluginTbl = pcall(chunk)
  if not okExec or type(pluginTbl) ~= "table" then
    rec.lastError = "Load error: " .. tostring(pluginTbl)
    logMsg(rec.id, "ERROR", rec.lastError)
    return false, rec.lastError
  end

  rec._cleanups = {}
  rec.actions = {}
  rec.timers = {}
  rec._statusFn = nil
  rec.lastError = nil
  rec.lastAction = nil
  rec.instance = pluginTbl
  rec.active = true

  local api = buildPluginApi(rec)
  rec.api = api

  if type(pluginTbl.OnLoad) == "function" then
    local okLoad, errLoad = pcall(pluginTbl.OnLoad, api)
    if not okLoad then
      rec.lastError = "OnLoad failed: " .. tostring(errLoad)
      logMsg(rec.id, "ERROR", rec.lastError)
      unloadPlugin(rec)
      return false, rec.lastError
    end
  end

  logMsg(rec.id, "INFO", "Loaded v" .. tostring(rec.version))
  return true
end

local keyboard = require("ext.utils.keyboard")
local bindKeys = {}
for byte = string.byte("A"), string.byte("Z") do bindKeys[string.char(byte)] = string.char(byte) end
for n = 0, 9 do bindKeys[tostring(n)] = "Alpha" .. n end

local function findAction(rec, id)
  for _, action in ipairs(rec.actions) do
    if action.id == id then return action end
  end
end

function M.RunAction(pluginId, actionId)
  local rec = M.Get(pluginId)
  if not rec or not rec.active then return false, "Plugin is not loaded" end
  local action = findAction(rec, actionId)
  if not action then return false, "Action is no longer available" end
  local called, result, detail = pcall(action.fn)
  local ok = called and result ~= false
  local message = tostring((not called and result) or (result == false and detail)
    or (type(result) == "string" and result) or (ok and "Action ran" or "Action failed"))
  rec.lastAction = { ok = ok, message = message }
  if not ok then logMsg(pluginId, "ERROR", action.label .. ": " .. message) end
  return ok, message
end

-- Keep bindings outside the replaceable Lua pack and desktop-synced registry.
local function shortcutPath() return paths.Poopoo("system/services/state/starforge_keybinds.json") end
local function shortcutId(pluginId, actionId) return pluginId .. ":" .. actionId end

function M.GetBinding(pluginId, actionId)
  return state.shortcuts[shortcutId(pluginId, actionId)]
end

function M.SetBinding(pluginId, actionId, key)
  local rec = M.Get(pluginId)
  local action = rec and findAction(rec, actionId)
  if not action or not action.bindable then return false, "This action cannot be bound" end
  if key ~= nil and not bindKeys[key] then return false, "Choose a letter or number" end
  local id = shortcutId(pluginId, actionId)
  local saved = {}
  for other, assigned in pairs(state.shortcuts) do
    if other ~= id and assigned == key then return false, "Ctrl+Shift+" .. key .. " is already assigned to " .. other end
    saved[other] = assigned
  end
  saved[id] = key
  local called, ok, why = pcall(function()
    return require("ext.services.storage").WriteJson(shortcutPath(), saved)
  end)
  if not called or not ok then return false, "Could not save keybinds: " .. tostring(called and why or ok) end
  state.shortcuts = saved
  state.shortcutError = nil
  return true, key and ("Bound Ctrl+Shift+" .. key) or "Keybind cleared"
end

local function held(name) return keyboard.GetKey(keyboard.KeyCode[name]) end
local function down(name) return keyboard.GetKeyDown(keyboard.KeyCode[name]) end

function M.CaptureBindingKey()
  if down("Escape") then return "cancel" end
  if down("Backspace") then return "clear" end
  for key, code in pairs(bindKeys) do if down(code) then return "bind", key end end
end

local focusApi
local function hasTextFocus()
  local ok, focused = pcall(function()
    if not focusApi then
      local t = typeof("UnityEngine.EventSystems.EventSystem")
      local tmpOk, tmp = pcall(typeof, "TMPro.TMP_InputField")
      focusApi = { current = assert(tolua.getmethod(t, "get_current")),
        selected = assert(tolua.getmethod(t, "get_currentSelectedGameObject")),
        legacy = typeof("UnityEngine.UI.InputField"), tmp = tmpOk and tmp or nil }
    end
    local eventSystem = focusApi.current:Call()
    local selected = eventSystem and focusApi.selected:Call(eventSystem)
    if not selected then return false end
    return (focusApi.legacy and selected:GetComponentInParent(focusApi.legacy) ~= nil)
      or (focusApi.tmp and selected:GetComponentInParent(focusApi.tmp) ~= nil)
  end)
  return not ok or focused
end

local function pollShortcuts()
  if rawget(_G, "__EXT_RELOADING")
      or rawget(_G, "__EXT_INDEPENDENT_WINDOW") then return end
  local menu = package.loaded["ext.ui.feature_menu"] or package.loaded["ext.profile_panel"]
  if menu and menu.IsOpen and menu.IsOpen() then return end
  if not ((held("LeftControl") or held("RightControl")) and (held("LeftShift") or held("RightShift")))
      or held("LeftAlt") or held("RightAlt") or hasTextFocus() then return end
  for _, rec in ipairs(state.plugins) do
    if rec.active and rec.api.IsWorldReady() then
      for _, action in ipairs(rec.actions) do
        local key = action.bindable and M.GetBinding(rec.id, action.id)
        if key and down(bindKeys[key]) then
          local _, message = M.RunAction(rec.id, action.id)
          if rec.active then rec.api.Toast(message) end
          return
        end
      end
    end
  end
end

local function runDueTimers(now)
  -- Scheduling from a callback also lowers this deadline, including for an
  -- earlier plugin in the list. An unloaded plugin can cause one early check.
  state.nextTimerDue = math.huge
  for _, rec in ipairs(state.plugins) do
    if rec.active then
      local timers = rec.timers
      for i = #timers, 1, -1 do
        local timer = timers[i]
        if now >= timer.due then
          if timer.interval then timer.due = now + timer.interval else table.remove(timers, i) end
          local ok, err = pcall(timer.fn)
          if not ok then
            rec.lastError = "Timer: " .. tostring(err)
            logMsg(rec.id, "ERROR", rec.lastError)
            if timer.interval then table.remove(timers, i) end
          end
          if rec.timers ~= timers then break end
        end
        if timers[i] == timer then
          state.nextTimerDue = math.min(state.nextTimerDue, timer.due)
        end
      end
    end
  end
end

local function tick()
  if state.nextTimerDue < math.huge then
    local now = tonumber(UnityEngine.Time.realtimeSinceStartup)
    if now >= state.nextTimerDue then runDueTimers(now) end
  end
  -- Never throttle key-down events.
  if not next(state.shortcuts) then return end
  local ok, err = pcall(pollShortcuts)
  if not ok and not state.shortcutError then
    state.shortcutError = tostring(err)
    logMsg("host", "ERROR", state.shortcutError)
  end
end

function M.RegistryError() return state.registryError end
function M.ShortcutsError() return state.shortcutError end

function M.Init()
  if state.initialized then return not state.registryError, state.registryError end
  state.initialized = true

  local root = getLuaRoot()
  state.registryPath = root .. "/plugins/registry.json"
  state.plugins = {}
  state.nextTimerDue = math.huge
  state.byId = {}

  state.registryError = nil
  state.shortcutError = nil
  state.shortcuts = {}
  local saved = readFile(shortcutPath())
  if saved then
    local ok, data = pcall(cjson.decode, saved)
    if ok and type(data) == "table" then
      local used = {}
      for id, key in pairs(data) do
        if type(id) == "string" and bindKeys[key] and not used[key] then
          state.shortcuts[id], used[key] = key, true
        end
      end
    else
      state.shortcutError = "Keybind file could not be read"
    end
  end
  local raw = readFile(state.registryPath)
  if raw then
    local ok, data = pcall(cjson.decode, raw)
    if ok and type(data) == "table" and type(data.plugins) == "table" then
      for _, entry in ipairs(data.plugins) do
        if type(entry) == "table" and type(entry.id) == "string" and entry.id ~= "" then
          local rec = {
            id = entry.id,
            name = entry.name or entry.id,
            version = entry.version or "1.0.0",
            author = entry.author or "StarForge",
            category = entry.category or "qol",
            description = entry.description or "",
            enabled = entry.enabled == true,
            entrypoint = entry.entrypoint or ("plugins/" .. entry.id .. "/main.lua"),
            config = type(entry.config) == "table" and entry.config or {},
            active = false,
            actions = {},
            _cleanups = {},
          }
          state.plugins[#state.plugins + 1] = rec
          state.byId[rec.id] = rec
        end
      end
    else
      state.registryError = "Invalid plugin registry. Sync to Game in Studio, then Reload All."
    end
  else
    state.registryError = "No plugin registry. Sync to Game in Studio, then Reload All."
  end

  local loadedCount = 0
  for _, rec in ipairs(state.plugins) do
    if rec.enabled then
      if loadPlugin(rec) then
        loadedCount = loadedCount + 1
      end
    end
  end
  logMsg("host", "INFO", string.format("Plugin Host ready (%d/%d active)", loadedCount, #state.plugins))

  if not state.cleanupRegistered then
    lifecycle.AddCleanup(function() M.Shutdown() end, "Plugin host", "ext.plugins.host")
    state.cleanupRegistered = true
  end
  if UpdateBeat then
    local ok, err = pcall(function()
      state.listener = assert(UpdateBeat:CreateListener(tick, nil))
      assert(UpdateBeat:AddListener(state.listener) ~= false, "Listener registration refused")
    end)
    if not ok then
      state.shortcutError = "Plugin updates unavailable: " .. tostring(err)
      logMsg("host", "ERROR", state.shortcutError)
    end
  else
    state.shortcutError = "Plugin updates unavailable: no update event"
  end
  return not state.registryError, state.registryError
end

function M.Shutdown()
  if state.listener then
    assert(UpdateBeat:RemoveListener(state.listener) ~= false, "Plugin listener removal refused")
    state.listener = nil
  end
  for i = #state.plugins, 1, -1 do
    unloadPlugin(state.plugins[i])
  end
  state.initialized = false
end

function M.List()
  if not state.initialized then M.Init() end
  return state.plugins
end

function M.Get(id)
  if not state.initialized then M.Init() end
  return state.byId[id]
end

function M.SetEnabled(id, enabled)
  if not state.initialized then M.Init() end
  local rec = state.byId[id]
  if not rec then return false, "Unknown plugin: " .. tostring(id) end
  local previous = rec.enabled
  rec.enabled = (enabled == true)
  if not saveRegistry() then
    rec.enabled = previous
    return false, "Could not save plugin settings"
  end
  if rec.enabled then return loadPlugin(rec) end
  unloadPlugin(rec)
  rec.lastError, rec.lastAction = nil, nil
  return true
end

function M.ReloadPlugin(id)
  local rec = state.byId[id]
  if not rec then return false, "Unknown plugin" end
  unloadPlugin(rec)
  if rec.enabled then
    return loadPlugin(rec)
  end
  return true
end

function M.GetStatusText(rec)
  if not rec then return "" end
  if rec.lastError then return "Error: " .. tostring(rec.lastError) end
  if not rec.active then return "Disabled" end
  if type(rec._statusFn) == "function" then
    local ok, txt = pcall(rec._statusFn)
    if ok and type(txt) == "string" and txt ~= "" then
      return txt
    end
  end
  return #rec.actions > 0 and "Actions available" or "No actions registered"
end

function M.GetLogs()
  return state.logs
end

-- Auto-initialize when required during loader boot
pcall(M.Init)

return M
