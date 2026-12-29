-- Lazy-loads ext.camera.poser (10,748 lines + 12 submodules) ONLY on first F6 press in Photo Mode
-- or explicit Poser launch, keeping its Lua heap & per-frame callbacks at ZERO during raids & gameplay!
local lifecycle = require("ext.utils.lifecycle")
local keyboard = require("ext.utils.keyboard")
local plog = require("ext.camera.poser_log")

local M = {}
local loaded = false
local listener = nil
local lastCamCheck = -1e9
local cachedInPhoto = false

local function loadNow(autoToggle)
  if loaded or package.loaded["ext.camera.poser"] then
    loaded = true
    if listener and UpdateBeat then
      pcall(UpdateBeat.RemoveListener, UpdateBeat, listener)
      listener = nil
    end
    return package.loaded["ext.camera.poser"]
  end
  loaded = true
  if listener and UpdateBeat then
    pcall(UpdateBeat.RemoveListener, UpdateBeat, listener)
    listener = nil
  end
  plog.log("==== lazy-loading poser on demand (log file: %s)", plog.path)
  local ok, res = xpcall(require, debug.traceback, "ext.camera.poser")
  if ok then
    plog.log("poser loaded cleanly on demand")
    if autoToggle and type(res) == "table" and type(res.Toggle) == "function" then
      pcall(res.Toggle, res)
    elseif autoToggle and type(res) == "table" and type(res.SetEnabled) == "function" then
      pcall(res.SetEnabled, res, true)
    end
    return res
  else
    loaded = false
    plog.log("POSER FAILED TO LOAD:\n%s", tostring(res))
    plog.tip("Poser failed to load, see " .. plog.where)
    return nil
  end
end

M.LoadNow = loadNow

local kcF6 = keyboard.KeyCode and keyboard.KeyCode.F6
if kcF6 and UpdateBeat then
  listener = UpdateBeat:CreateListener(function()
    if loaded then return end
    local now = (UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0
    if (now - lastCamCheck) >= 0.4 then
      lastCamCheck = now
      local ok, active = pcall(function()
        return Z and Z.UIMgr and (Z.UIMgr:IsActive("camerasys_main_pc") == true or Z.UIMgr:IsActive("camerasys") == true)
      end)
      cachedInPhoto = (ok and active == true)
    end
    if not cachedInPhoto then return end
    if keyboard.GetKeyDown(kcF6) then
      loadNow(true)
    end
  end, nil)
  UpdateBeat:AddListener(listener)
  lifecycle.AddCleanup(function()
    if listener and UpdateBeat then
      pcall(UpdateBeat.RemoveListener, UpdateBeat, listener)
      listener = nil
    end
    return true
  end, "lazy poser F6 trigger cleanup", "ext.camera.poser_loader")
end

return M
