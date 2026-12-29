-- Stellar MMD Camera Track Player for Global BPSR
-- Plays sampled MMD camera tracks exported by StarForge Studio (`Lua/mmd_camera_active.lua`)
-- relative to the player's standing position & facing yaw, driving FreeCam + FOV + Roll!
--
-- Default Hotkeys (customizable in config/default/mmd_camera.lua):
--   Alt + F9  : Start / Stop MMD camera playback (locks stage origin to player's current pos & yaw)
--   Alt + F8  : Pause / Resume playback
--   Alt + F7  : Toggle Loop mode

local keyboard = require("ext.utils.keyboard")
local KeyCode = keyboard.KeyCode
local unload = require("ext.utils.unload")
local freeCam = require("ext.camera.free_camera")

local f_Lens_Fov = nil
local f_Lens_Dutch = nil
local f_Cm_Lens = nil
pcall(function()
  tolua.loadassembly("Cinemachine")
  f_Cm_Lens = tolua.getfield(typeof("Cinemachine.CinemachineVirtualCamera"), "m_Lens")
  f_Lens_Fov = tolua.getfield(typeof("Cinemachine.LensSettings"), "FieldOfView")
  f_Lens_Dutch = tolua.getfield(typeof("Cinemachine.LensSettings"), "Dutch")
end)

local M = {
  playing = false,
  paused = false,
  loop = false,
  elapsed = 0.0,
  track = nil,
  originPos = nil,
  originYawRad = 0.0,
}

local function logMsg(msg)
  pcall(function()
    logError("[mmd_camera] " .. tostring(msg))
  end)
end

local function loadActiveTrack()
  package.loaded["mmd_camera_active"] = nil
  local ok, data = pcall(require, "mmd_camera_active")
  if ok and type(data) == "table" and type(data.frames) == "table" and #data.frames > 0 then
    return data
  end
  -- Fallback: load directly from active Lua root
  local luaRoot = nil
  pcall(function()
    local paths = require("ext.utils.paths")
    if paths and type(paths.LuaRoot) == "function" then
      luaRoot = paths.LuaRoot()
    end
  end)
  if not luaRoot or luaRoot == "" then
    pcall(function()
      local f = io.open("lua_root.txt", "r")
      if f then
        luaRoot = f:read("*all"):gsub("^%s+", ""):gsub("%s+$", "")
        f:close()
      end
    end)
  end
  if luaRoot then
    local f = io.open(luaRoot .. "/mmd_camera_active.lua", "r")
    if f then
      local src = f:read("*all")
      f:close()
      local fn, err = load(src, "mmd_camera_active", "t")
      if fn then
        local ok2, res = pcall(fn)
        if ok2 and type(res) == "table" and type(res.frames) == "table" and #res.frames > 0 then
          return res
        end
      else
        logMsg("Failed to parse mmd_camera_active.lua: " .. tostring(err))
      end
    end
  end
  return nil
end

local function getPlayerTransform()
  local pos = Vector3.New(0, 0, 0)
  local yawRad = 0.0
  pcall(function()
    local ent = Z.EntityMgr.PlayerEnt
    if ent and ent.Model then
      local p = ent:GetLocalAttrVirtualPos()
      if p then pos = p end
      local rot = ent:GetLocalAttrVirtualRot()
      if rot then
        local e = rot.eulerAngles
        if e then yawRad = math.rad(e.y) end
      end
    end
  end)
  return pos, yawRad
end

local function rotY(x, y, z, yawRad)
  local c = math.cos(yawRad)
  local s = math.sin(yawRad)
  return x * c + z * s, y, -x * s + z * c
end

function M:StartPlayback()
  local track = loadActiveTrack()
  if not track then
    logMsg("No active MMD camera track found. Deploy a camera .vmd in StarForge Studio -> MMD Studio first!")
    return
  end
  self.track = track
  self.elapsed = 0.0
  self.paused = false
  self.playing = true
  self.originPos, self.originYawRad = getPlayerTransform()
  freeCam:EnableFreeCam()
  logMsg(string.format("Playing MMD camera '%s' (%.1fs, %d frames, %d cuts)", tostring(track.source or "camera"), tonumber(track.duration or 0), #track.frames, tonumber(track.cuts or 0)))
end

function M:StopPlayback()
  if not self.playing then return end
  self.playing = false
  self.paused = false
  freeCam:DisableFreeCam()
  logMsg("Stopped MMD camera playback")
end

local function applyFrame(self, fIdx)
  local frames = self.track.frames
  local idx = math.max(1, math.min(#frames, fIdx))
  local f = frames[idx]
  if not f then return end

  -- Player-local MMD coords (already scaled to meters, character faces +Z)
  -- Rotate into world space around player's initial yaw (180 deg offset matches MMD front-facing camera)
  local yaw = self.originYawRad + math.pi
  local ex, ey, ez = rotY(f[1], f[2], f[3], yaw)
  local tx, ty, tz = rotY(f[4], f[5], f[6], yaw)
  local rollDeg = f[7] or 0.0
  local fovDeg = f[8] or 45.0

  local eye = Vector3.New(self.originPos.x + ex, self.originPos.y + ey, self.originPos.z + ez)
  local tgt = Vector3.New(self.originPos.x + tx, self.originPos.y + ty, self.originPos.z + tz)

  local dx, dy, dz = tgt.x - eye.x, tgt.y - eye.y, tgt.z - eye.z
  local horiz = math.sqrt(dx * dx + dz * dz)
  local pitchDeg = -math.deg(math.atan2(dy, math.max(1e-5, horiz)))
  local yawDeg = math.deg(math.atan2(dx, dz))

  freeCam.pos = eye
  freeCam.rot = Vector3.New(pitchDeg, yawDeg, 0)
  freeCam:CommitPos()

  -- Apply FOV and Dutch roll directly onto the active Cinemachine VirtualCamera lens
  if freeCam.cm ~= nil and f_Cm_Lens ~= nil and f_Lens_Fov ~= nil and f_Lens_Dutch ~= nil then
    pcall(function()
      local lens = f_Cm_Lens:Get(freeCam.cm)
      f_Lens_Fov:Set(lens, math.max(10.0, math.min(110.0, fovDeg)))
      f_Lens_Dutch:Set(lens, rollDeg)
      f_Cm_Lens:Set(freeCam.cm, lens)
    end)
  end
end

local lastPhotoCheck = -1e9
local cachedInPhoto = false
function M:Update()
  if not self.playing then
    local now = (UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0
    if (now - lastPhotoCheck) >= 0.4 then
      lastPhotoCheck = now
      local ok, active = pcall(function()
        return Z and Z.UIMgr and (Z.UIMgr:IsActive("camerasys_main_pc") == true or Z.UIMgr:IsActive("camerasys") == true)
      end)
      cachedInPhoto = (ok and active == true)
    end
    if not cachedInPhoto then return end
  end
  local alt = keyboard.GetKey(KeyCode.LeftAlt) or keyboard.GetKey(KeyCode.RightAlt)
  if alt and keyboard.GetKeyDown(KeyCode.F9) then
    if self.playing then self:StopPlayback() else self:StartPlayback() end
    return
  end
  if alt and keyboard.GetKeyDown(KeyCode.F8) and self.playing then
    self.paused = not self.paused
    logMsg(self.paused and "MMD camera paused" or "MMD camera resumed")
  end
  if alt and keyboard.GetKeyDown(KeyCode.F7) then
    self.loop = not self.loop
    logMsg("MMD camera loop: " .. tostring(self.loop))
  end

  if not self.playing or self.paused or not self.track then
    return
  end

  local fps = tonumber(self.track.fps) or 30.0
  self.elapsed = self.elapsed + Time.deltaTime
  local frame = math.floor(self.elapsed * fps) + 1
  if frame > #self.track.frames then
    if self.loop then
      self.elapsed = 0.0
      frame = 1
    else
      self:StopPlayback()
      return
    end
  end
  applyFrame(self, frame)
end

local handle = UpdateBeat:CreateListener(M.Update, M)
UpdateBeat:AddListener(handle)

unload.AddUnloadHook(function()
  M:StopPlayback()
  UpdateBeat:RemoveListener(handle)
end)


function M:TogglePause()
  if not self.playing then return false, "Not playing" end
  self.paused = not self.paused
  return true, self.paused and "Paused" or "Resumed"
end

function M:ToggleLoop()
  self.loop = not self.loop
  return true, self.loop and "Loop ON" or "Loop OFF"
end

function M:GetStatus()
  local track = self.track or loadActiveTrack()
  return {
    playing = self.playing == true,
    paused = self.paused == true,
    loop = self.loop == true,
    elapsed = tonumber(self.elapsed) or 0,
    has_track = track ~= nil,
    source = track and tostring(track.source or "mmd_camera_active.lua") or nil,
    duration = track and tonumber(track.duration) or 0,
    frames = track and type(track.frames) == "table" and #track.frames or 0,
  }
end

return M
