-- StarForge Pure-Reflection Time-of-Day, FOV & FreeCam Controller (`ext.reflection.time_look`)
-- Adapted from JP/SEA StellarPhotoStudioPlugin (`LookController`, `FreeCamSession`, `LuaTimeOfDayBackend`).
-- Zero native C++ hooks or raw memory addresses.

local unload = require("ext.utils.unload")

local M = {}

local state = {
  pinnedHour = nil,
  savedFov = nil,
  fovOverride = nil,
  listener = nil,
  lastPinTick = 0,
}

local function nowSec()
  local ok, t = pcall(function() return UnityEngine.Time.realtimeSinceStartup end)
  return (ok and type(t) == "number") and t or os.clock()
end

local function applyHourNow(hour)
  hour = (tonumber(hour) or 12) % 24
  local applied = false
  -- Try Z.LuaBridge / WeatherMgr / EnvCtrl Lua bindings cleanly
  pcall(function()
    if Z and Z.LuaBridge and type(Z.LuaBridge.SetEnvTime) == "function" then
      Z.LuaBridge.SetEnvTime(hour)
      applied = true
    end
  end)
  if not applied then
    pcall(function()
      local weatherMgr = Z and Z.WeatherMgr
      if weatherMgr and type(weatherMgr.SetCustomTime) == "function" then
        weatherMgr:SetCustomTime(hour)
        applied = true
      end
    end)
  end
  if not applied then
    pcall(function()
      local envMod = package.loaded["ext.camera.env_time"]
      if envMod and type(envMod.SetHour) == "function" then
        envMod.SetHour(hour)
        applied = true
      end
    end)
  end
  if not applied then
    pcall(function()
      local poserEnv = package.loaded["ext.camera.poser_env"]
      if poserEnv and type(poserEnv.SetTime) == "function" then
        poserEnv.SetTime(hour)
        applied = true
      end
    end)
  end
  return applied
end

local function ensureTicker()
  if state.listener ~= nil or UpdateBeat == nil then return end
  state.listener = UpdateBeat:CreateListener(function()
    local t = nowSec()
    if state.pinnedHour ~= nil and (t - state.lastPinTick) >= 0.45 then
      state.lastPinTick = t
      pcall(applyHourNow, state.pinnedHour)
    end
  end, nil)
  UpdateBeat:AddListener(state.listener)
end

function M.SetTimeOfDay(hour)
  hour = math.max(0, math.min(23.95, tonumber(hour) or 12))
  state.pinnedHour = hour
  state.lastPinTick = nowSec()
  ensureTicker()
  local ok = applyHourNow(hour)
  return true, ok and string.format("Time pinned to %02d:%02d", math.floor(hour), math.floor((hour % 1) * 60))
    or string.format("Time pin queued (%02d:%02d)", math.floor(hour), math.floor((hour % 1) * 60))
end

function M.ClearTimeOfDay()
  state.pinnedHour = nil
  pcall(function()
    if Z and Z.LuaBridge and type(Z.LuaBridge.ResetEnvTime) == "function" then
      Z.LuaBridge.ResetEnvTime()
    end
  end)
  pcall(function()
    local envMod = package.loaded["ext.camera.env_time"]
    if envMod and type(envMod.Reset) == "function" then envMod.Reset() end
  end)
  return true, "Time-of-day restored to server clock"
end

function M.GetFov()
  local fc = package.loaded["ext.camera.free_camera"]
  if fc and type(fc.GetFov) == "function" then
    local ok, v = pcall(fc.GetFov, fc)
    if ok and type(v) == "number" then return v end
  end
  local ok, v = pcall(function() return UnityEngine.Camera.main.fieldOfView end)
  return (ok and type(v) == "number") and v or 45
end

function M.SetFov(deg)
  deg = math.max(10, math.min(120, tonumber(deg) or 45))
  if state.savedFov == nil then
    state.savedFov = M.GetFov()
  end
  state.fovOverride = deg
  local fc = package.loaded["ext.camera.free_camera"]
  if fc then
    if type(fc.SetFov) == "function" then pcall(fc.SetFov, fc, deg) end
    if type(fc.SetCurrentCameraFov) == "function" then pcall(fc.SetCurrentCameraFov, fc, deg) end
  end
  pcall(function()
    if UnityEngine.Camera.main then UnityEngine.Camera.main.fieldOfView = deg end
  end)
  return true, string.format("FOV set to %.1f°", deg)
end

function M.ResetFov()
  local target = state.savedFov or 45
  state.fovOverride = nil
  local fc = package.loaded["ext.camera.free_camera"]
  if fc then
    if type(fc.SetFov) == "function" then pcall(fc.SetFov, fc, nil) end
    if type(fc.SetCurrentCameraFov) == "function" then pcall(fc.SetCurrentCameraFov, fc, target) end
  end
  pcall(function()
    if UnityEngine.Camera.main then UnityEngine.Camera.main.fieldOfView = target end
  end)
  state.savedFov = nil
  return true, "FOV reset"
end

function M.ToggleFreeCam()
  local ok, fc = pcall(require, "ext.camera.free_camera")
  if not ok or type(fc) ~= "table" then return false, "free_camera unavailable" end
  if fc.active then
    pcall(fc.DisableFreeCam, fc)
    return true, "FreeCam disabled"
  else
    pcall(fc.EnableFreeCam, fc)
    return true, "FreeCam enabled"
  end
end

function M.IsFreeCamActive()
  local fc = package.loaded["ext.camera.free_camera"]
  return type(fc) == "table" and fc.active == true
end

function M.GetStatus()
  return {
    pinnedHour = state.pinnedHour,
    fov = M.GetFov(),
    fovOverride = state.fovOverride,
    freeCamActive = M.IsFreeCamActive(),
  }
end

unload.AddUnloadHook(function()
  pcall(M.ClearTimeOfDay)
  pcall(M.ResetFov)
  if state.listener ~= nil and UpdateBeat ~= nil then
    pcall(function() UpdateBeat:RemoveListener(state.listener) end)
    state.listener = nil
  end
end, "ext.reflection.time_look")

return M
