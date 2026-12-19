-- StarForge Public External Control Bridge (`ext.reflection.remote_bridge`)
-- Pure-Lua loopback JSON-RPC server (`127.0.0.1:17420`) over BPSR's built-in LuaSocket (`socket`) + `cjson`.
--
-- Security & Architecture:
--   * Strictly localhost-only (`127.0.0.1`), zero external memory reads/writes, zero DLL injection.
--   * Strict command allowlist — NO arbitrary Lua `eval` endpoint.
--   * Lets any external UI (such as StarForge Public Control Studio) inspect and drive Poser Studio,
--     Model Visibility / Hide Me, Scene Hides, Studio Lights, Render Quality / Render Scale,
--     Camera FOV & Time-of-Day, Local Wardrobe / Custom Outfits / 10-Slot Dye Presets, Emotes, and Plugins.

local cjson = require("cjson")
local unload = require("ext.utils.unload")

local M = {}

local HOST = "127.0.0.1"
local PORT = 17420

local state = {
  running = false,
  port = PORT,
  server = nil,
  clients = {},
  clientCount = 0,
  requestCount = 0,
  lastCmd = nil,
  lastError = nil,
  listener = nil,
}

local function safeRequire(name)
  local loaded = package.loaded[name]
  if loaded ~= nil then return loaded end
  local ok, mod = pcall(require, name)
  return ok and mod or nil
end

local function getPlayerInfo()
  local info = { worldReady = false, name = "Offline", charId = 0, fps = 0 }
  pcall(function()
    local dt = UnityEngine.Time.smoothDeltaTime
    if type(dt) == "number" and dt > 0.0001 then
      info.fps = math.floor((1.0 / dt) + 0.5)
    end
  end)
  pcall(function()
    info.worldReady = (Z ~= nil and Z.EntityMgr ~= nil and Z.EntityMgr.PlayerEnt ~= nil)
    if Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize and Z.ContainerMgr.CharSerialize.charBase then
      local cb = Z.ContainerMgr.CharSerialize.charBase
      info.name = tostring(cb.name or "Player")
      info.charId = tonumber(cb.charId) or 0
    end
  end)
  return info
end

local function getPoser()
  return package.loaded["ext.camera.poser"] or safeRequire("ext.camera.poser")
end

local function getWardrobeMod()
  return package.loaded["ext.misc.local_wardrobe_emotes"] or safeRequire("ext.misc.local_wardrobe_emotes")
end

local function getPluginHost()
  return package.loaded["ext.plugins.host"]
end

local COMMANDS = {}

function COMMANDS.ping()
  return { ok = true, pong = true, bridge = "starforge.reflection.remote_bridge", version = "1.0.0" }
end

function COMMANDS.status()
  local mv = safeRequire("ext.reflection.model_visibility")
  local sh = safeRequire("ext.reflection.scene_hides")
  local sl = safeRequire("ext.reflection.studio_lights")
  local rq = safeRequire("ext.reflection.render_quality")
  local tl = safeRequire("ext.reflection.time_look")
  local poser = package.loaded["ext.camera.poser"]
  local host = getPluginHost()
  local wardrobe = getWardrobeMod()

  local pluginCount, activePlugins = 0, 0
  if host and type(host.GetPlugins) == "function" then
    local list = host.GetPlugins() or {}
    pluginCount = #list
    for _, p in ipairs(list) do
      if p.active then activePlugins = activePlugins + 1 end
    end
  end

  return {
    ok = true,
    player = getPlayerInfo(),
    bridge = { running = state.running, host = HOST, port = state.port, clients = state.clientCount, requests = state.requestCount },
    poser = {
      loaded = type(poser) == "table",
      enabled = type(poser) == "table" and poser.enabled == true,
      hasTarget = type(poser) == "table" and poser.current ~= nil,
    },
    visibility = mv and mv.GetStatus() or { bound = false },
    sceneHides = sh and sh.GetStatus() or { bound = false },
    lights = sl and sl.GetStatus() or { count = 0, max = 8, lights = {}, presets = {} },
    quality = rq and rq.GetStatus() or { renderScale = 1.0 },
    timeLook = tl and tl.GetStatus() or { fov = 45 },
    wardrobe = {
      available = type(wardrobe) == "table",
      customOutfits = (wardrobe and type(wardrobe.GetCustomOutfits) == "function") and wardrobe.GetCustomOutfits() or {},
      dyePresets = (wardrobe and type(wardrobe.ListDyePresets) == "function") and wardrobe.ListDyePresets() or {},
    },
    plugins = { total = pluginCount, active = activePlugins },
  }
end

-- Poser Studio (Archive 5) controls
COMMANDS["poser/toggle"] = function()
  local poser = getPoser()
  if type(poser) ~= "table" then return { ok = false, error = "Poser Studio not loaded" } end
  if poser.enabled then
    pcall(poser.Disable, poser)
  else
    pcall(poser.Enable, poser)
  end
  return { ok = true, enabled = poser.enabled == true }
end

COMMANDS["poser/release"] = function()
  local poser = getPoser()
  if type(poser) ~= "table" then return { ok = false, error = "Poser Studio not loaded" } end
  pcall(poser.ReleaseCurrent, poser)
  return { ok = true, message = "Released current character pose" }
end

COMMANDS["poser/add_light"] = function()
  local poser = getPoser()
  if type(poser) ~= "table" then return { ok = false, error = "Poser Studio not loaded" } end
  pcall(poser.AddLight, poser)
  return { ok = true, message = "Added Poser scene light" }
end

COMMANDS["poser/toggle_fx"] = function()
  local poser = getPoser()
  if type(poser) ~= "table" then return { ok = false, error = "Poser Studio not loaded" } end
  pcall(poser.ToggleFx, poser)
  return { ok = true }
end

COMMANDS["poser/toggle_poselib"] = function()
  local poser = getPoser()
  if type(poser) ~= "table" then return { ok = false, error = "Poser Studio not loaded" } end
  pcall(poser.TogglePoseLib, poser)
  return { ok = true }
end

COMMANDS["poser/toggle_chars"] = function()
  local poser = getPoser()
  if type(poser) ~= "table" then return { ok = false, error = "Poser Studio not loaded" } end
  pcall(poser.ToggleChars, poser)
  return { ok = true }
end

-- Model Visibility & Hide Me (StellarPhotoStudioPlugin port)
COMMANDS["visibility/hide_me"] = function(p)
  local mv = safeRequire("ext.reflection.model_visibility")
  if not mv then return { ok = false, error = "model_visibility unavailable" } end
  local want = p.enabled
  if want == nil then want = not mv.IsHideMe() end
  local ok, err = mv.SetHideMe(want == true)
  return { ok = ok, hideMe = mv.IsHideMe(), error = err }
end

COMMANDS["visibility/fix_ghosts"] = function(p)
  local mv = safeRequire("ext.reflection.model_visibility")
  if not mv then return { ok = false, error = "model_visibility unavailable" } end
  local n = mv.FixCameraMembers({ hideWeapon = p.hideWeapon == true, track = true })
  return { ok = true, fixed = n, status = mv.GetStatus() }
end

-- Scene Hides (GameCharacterHides port)
COMMANDS["hides/set_category"] = function(p)
  local sh = safeRequire("ext.reflection.scene_hides")
  if not sh then return { ok = false, error = "scene_hides unavailable" } end
  local ok, err = sh.SetCategory(tostring(p.category or ""), p.hidden == true)
  return { ok = ok, status = sh.GetStatus(), error = err }
end

COMMANDS["hides/hide_uid"] = function(p)
  local sh = safeRequire("ext.reflection.scene_hides")
  if not sh then return { ok = false, error = "scene_hides unavailable" } end
  sh.HideUid(p.uid)
  return { ok = true, status = sh.GetStatus() }
end

COMMANDS["hides/show_uid"] = function(p)
  local sh = safeRequire("ext.reflection.scene_hides")
  if not sh then return { ok = false, error = "scene_hides unavailable" } end
  sh.ShowUid(p.uid)
  return { ok = true, status = sh.GetStatus() }
end

COMMANDS["hides/reset"] = function()
  local sh = safeRequire("ext.reflection.scene_hides")
  if not sh then return { ok = false, error = "scene_hides unavailable" } end
  sh.ResetAll()
  return { ok = true, status = sh.GetStatus() }
end

-- Studio Lights (LampCalls / LightsController port)
COMMANDS["lights/add"] = function(p)
  local sl = safeRequire("ext.reflection.studio_lights")
  if not sl then return { ok = false, error = "studio_lights unavailable" } end
  local rec, err = sl.AddLight(p)
  if not rec then return { ok = false, error = err } end
  return { ok = true, id = rec.id, status = sl.GetStatus() }
end

COMMANDS["lights/update"] = function(p)
  local sl = safeRequire("ext.reflection.studio_lights")
  if not sl then return { ok = false, error = "studio_lights unavailable" } end
  local ok, err = sl.UpdateLight(p.id, p)
  return { ok = ok, status = sl.GetStatus(), error = err }
end

COMMANDS["lights/remove"] = function(p)
  local sl = safeRequire("ext.reflection.studio_lights")
  if not sl then return { ok = false, error = "studio_lights unavailable" } end
  local ok = sl.RemoveLight(p.id)
  return { ok = ok, status = sl.GetStatus() }
end

COMMANDS["lights/preset"] = function(p)
  local sl = safeRequire("ext.reflection.studio_lights")
  if not sl then return { ok = false, error = "studio_lights unavailable" } end
  local ok, msg = sl.ApplyPreset(tostring(p.preset or ""))
  return { ok = ok, message = msg, status = sl.GetStatus() }
end

COMMANDS["lights/clear"] = function()
  local sl = safeRequire("ext.reflection.studio_lights")
  if not sl then return { ok = false, error = "studio_lights unavailable" } end
  sl.ClearAll()
  return { ok = true, status = sl.GetStatus() }
end

-- Render Quality (Pure-Reflection RenderScale / Shadows / FPS)
COMMANDS["quality/set_scale"] = function(p)
  local rq = safeRequire("ext.reflection.render_quality")
  if not rq then return { ok = false, error = "render_quality unavailable" } end
  local ok, err = rq.SetRenderScale(p.scale)
  return { ok = ok, status = rq.GetStatus(), error = err }
end

COMMANDS["quality/set_fps"] = function(p)
  local rq = safeRequire("ext.reflection.render_quality")
  if not rq then return { ok = false, error = "render_quality unavailable" } end
  local ok, err = rq.SetFpsCap(p.fps)
  return { ok = ok, status = rq.GetStatus(), error = err }
end

COMMANDS["quality/set_shadows"] = function(p)
  local rq = safeRequire("ext.reflection.render_quality")
  if not rq then return { ok = false, error = "render_quality unavailable" } end
  local ok, err = rq.SetShadowDistance(p.distance)
  return { ok = ok, status = rq.GetStatus(), error = err }
end

COMMANDS["quality/preset"] = function(p)
  local rq = safeRequire("ext.reflection.render_quality")
  if not rq then return { ok = false, error = "render_quality unavailable" } end
  local ok, msg = rq.ApplyPreset(tostring(p.preset or ""))
  return { ok = ok, message = msg, status = rq.GetStatus() }
end

COMMANDS["quality/restore"] = function()
  local rq = safeRequire("ext.reflection.render_quality")
  if not rq then return { ok = false, error = "render_quality unavailable" } end
  local ok, msg = rq.Restore()
  return { ok = ok, message = msg, status = rq.GetStatus() }
end

-- Time-of-Day, FOV, FreeCam
COMMANDS["camera/set_fov"] = function(p)
  local tl = safeRequire("ext.reflection.time_look")
  if not tl then return { ok = false, error = "time_look unavailable" } end
  local ok, msg = tl.SetFov(p.fov)
  return { ok = ok, message = msg, status = tl.GetStatus() }
end

COMMANDS["camera/reset_fov"] = function()
  local tl = safeRequire("ext.reflection.time_look")
  if not tl then return { ok = false, error = "time_look unavailable" } end
  local ok, msg = tl.ResetFov()
  return { ok = ok, message = msg, status = tl.GetStatus() }
end

COMMANDS["camera/set_time"] = function(p)
  local tl = safeRequire("ext.reflection.time_look")
  if not tl then return { ok = false, error = "time_look unavailable" } end
  local ok, msg = tl.SetTimeOfDay(p.hour)
  return { ok = ok, message = msg, status = tl.GetStatus() }
end

COMMANDS["camera/clear_time"] = function()
  local tl = safeRequire("ext.reflection.time_look")
  if not tl then return { ok = false, error = "time_look unavailable" } end
  local ok, msg = tl.ClearTimeOfDay()
  return { ok = ok, message = msg, status = tl.GetStatus() }
end

COMMANDS["camera/toggle_freecam"] = function()
  local tl = safeRequire("ext.reflection.time_look")
  if not tl then return { ok = false, error = "time_look unavailable" } end
  local ok, msg = tl.ToggleFreeCam()
  return { ok = ok, message = msg, status = tl.GetStatus() }
end

-- Local Wardrobe, Custom Outfits, 10-Slot Dye Presets & Emotes
COMMANDS["wardrobe/open"] = function()
  local w = getWardrobeMod()
  if not w or type(w.OpenWardrobe) ~= "function" then
    pcall(function() Z.UIMgr:OpenView("fashion_system") end)
    return { ok = true, message = "Opened Wardrobe" }
  end
  local ok, msg = w.OpenWardrobe()
  return { ok = ok ~= false, message = msg or "Opened Wardrobe" }
end

COMMANDS["wardrobe/equip_custom"] = function(p)
  local w = getWardrobeMod()
  if not w or type(w.EquipCustomOutfit) ~= "function" then
    return { ok = false, error = "Custom outfit loader unavailable" }
  end
  local ok, msg = w.EquipCustomOutfit(tonumber(p.fashionId))
  return { ok = ok == true, message = msg }
end

COMMANDS["wardrobe/save_dye"] = function(p)
  local w = getWardrobeMod()
  if not w or type(w.SaveCurrentDyePreset) ~= "function" then
    return { ok = false, error = "Dye preset manager unavailable" }
  end
  local ok, msg = w.SaveCurrentDyePreset(tostring(p.name or "External Preset"))
  return { ok = ok == true, message = msg }
end

COMMANDS["wardrobe/apply_dye"] = function(p)
  local w = getWardrobeMod()
  if not w or type(w.ApplyDyePreset) ~= "function" then
    return { ok = false, error = "Dye preset manager unavailable" }
  end
  local ok, msg = w.ApplyDyePreset(tostring(p.presetId or ""))
  return { ok = ok == true, message = msg }
end

COMMANDS["wardrobe/play_emote"] = function(p)
  local w = getWardrobeMod()
  if not w or type(w.PlayAction) ~= "function" then
    return { ok = false, error = "Emote player unavailable" }
  end
  local ok, msg = w.PlayAction(tonumber(p.actionId))
  return { ok = ok ~= false, message = msg }
end

COMMANDS["wardrobe/stop_emote"] = function()
  local w = getWardrobeMod()
  if not w or type(w.StopAction) ~= "function" then
    return { ok = false, error = "Emote player unavailable" }
  end
  local ok, msg = w.StopAction()
  return { ok = ok ~= false, message = msg }
end

-- Plugin Hub control
COMMANDS["plugins/list"] = function()
  local host = getPluginHost()
  if not host or type(host.GetPlugins) ~= "function" then
    return { ok = true, plugins = {}, logs = {} }
  end
  local out = {}
  for _, rec in ipairs(host.GetPlugins() or {}) do
    local actions = {}
    for idx, act in ipairs(rec.actions or {}) do
      actions[#actions + 1] = { index = idx, label = act.label, id = act.id }
    end
    local stText = nil
    if type(rec._statusFn) == "function" then
      local sok, s = pcall(rec._statusFn)
      if sok then stText = tostring(s) end
    end
    out[#out + 1] = {
      id = rec.id,
      name = rec.name,
      version = rec.version,
      author = rec.author,
      category = rec.category,
      description = rec.description,
      enabled = rec.enabled == true,
      active = rec.active == true,
      status = stText,
      lastError = rec.lastError,
      actions = actions,
    }
  end
  local logs = type(host.GetLogs) == "function" and host.GetLogs() or {}
  return { ok = true, plugins = out, logs = logs }
end

COMMANDS["plugins/toggle"] = function(p)
  local host = getPluginHost()
  if not host or type(host.SetEnabled) ~= "function" then
    return { ok = false, error = "Plugin host unavailable" }
  end
  local ok, err = host.SetEnabled(tostring(p.id or ""), p.enabled == true)
  return { ok = ok == true, error = err }
end

COMMANDS["plugins/action"] = function(p)
  local host = getPluginHost()
  if not host or type(host.InvokeAction) ~= "function" then
    return { ok = false, error = "Plugin host unavailable" }
  end
  local ok, res = host.InvokeAction(tostring(p.id or ""), tonumber(p.actionIndex) or 1)
  return { ok = ok == true, result = tostring(res or "") }
end

local function handleLine(line)
  local okDec, req = pcall(cjson.decode, line)
  if not okDec or type(req) ~= "table" then
    return { ok = false, error = "Invalid JSON payload" }
  end
  local cmd = tostring(req.cmd or "")
  local params = type(req.params) == "table" and req.params or req
  state.requestCount = state.requestCount + 1
  state.lastCmd = cmd

  local handler = COMMANDS[cmd]
  if type(handler) ~= "function" then
    return { ok = false, error = "Command not allowed: " .. cmd }
  end
  local okRun, res = xpcall(function() return handler(params) end, debug.traceback)
  if not okRun then
    state.lastError = tostring(res)
    return { ok = false, error = tostring(res) }
  end
  if type(res) ~= "table" then res = { ok = true, result = res } end
  if req.id ~= nil then res.id = req.id end
  return res
end

local function pollOnce()
  if not state.running or state.server == nil then return end
  -- Accept new clients (non-blocking)
  for _ = 1, 4 do
    local client = state.server:accept()
    if not client then break end
    client:settimeout(0)
    state.clients[client] = true
    state.clientCount = state.clientCount + 1
  end
  -- Drain incoming JSON-line commands
  for client in pairs(state.clients) do
    for _ = 1, 8 do
      local line, err = client:receive("*l")
      if not line then
        if err ~= "timeout" then
          state.clients[client] = nil
          state.clientCount = math.max(0, state.clientCount - 1)
          pcall(function() client:close() end)
        end
        break
      end
      if line ~= "" then
        local resp = handleLine(line)
        local okEnc, encoded = pcall(cjson.encode, resp)
        if not okEnc then
          encoded = '{"ok":false,"error":"encode_failed"}'
        end
        pcall(function() client:send(encoded .. "\n") end)
      end
    end
  end
end

function M.Start(port)
  if state.running then return true, "Already listening on " .. HOST .. ":" .. tostring(state.port) end
  local okSock, socket = pcall(require, "socket")
  if not okSock or type(socket) ~= "table" then
    state.lastError = "LuaSocket unavailable"
    return false, state.lastError
  end
  local targetPort = tonumber(port) or PORT
  local srv, err = socket.bind(HOST, targetPort)
  if not srv then
    state.lastError = "Bind failed on " .. HOST .. ":" .. tostring(targetPort) .. " (" .. tostring(err) .. ")"
    return false, state.lastError
  end
  srv:settimeout(0)
  state.server = srv
  state.port = targetPort
  state.running = true
  state.lastError = nil

  if UpdateBeat ~= nil and state.listener == nil then
    state.listener = UpdateBeat:CreateListener(function()
      pcall(pollOnce)
    end, nil)
    UpdateBeat:AddListener(state.listener)
  end
  return true, "Listening on " .. HOST .. ":" .. tostring(targetPort)
end

function M.Stop()
  state.running = false
  if state.listener ~= nil and UpdateBeat ~= nil then
    pcall(function() UpdateBeat:RemoveListener(state.listener) end)
    state.listener = nil
  end
  for client in pairs(state.clients) do
    pcall(function() client:close() end)
    state.clients[client] = nil
  end
  state.clientCount = 0
  if state.server ~= nil then
    pcall(function() state.server:close() end)
    state.server = nil
  end
  return true
end

function M.GetStatus()
  return {
    running = state.running,
    host = HOST,
    port = state.port,
    clients = state.clientCount,
    requests = state.requestCount,
    lastCmd = state.lastCmd,
    lastError = state.lastError,
  }
end

unload.AddUnloadHook(function()
  pcall(M.Stop)
end, "ext.reflection.remote_bridge")

-- Auto-start bridge safely on load so External Control UI connects immediately!
pcall(M.Start, PORT)

return M
