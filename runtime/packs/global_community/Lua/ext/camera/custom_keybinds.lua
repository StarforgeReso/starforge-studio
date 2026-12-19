local keyboard = require "ext.utils.keyboard"
local KeyCode = keyboard.KeyCode

local serialization = require "ext.camera.serialization"
local freeCam = require "ext.camera.free_camera"
local playerCustomMove = require "ext.camera.player_custom_move"

local CameraCustomKeybinds = {}
local CameraCustomKeybinds_mt = {__index = CameraCustomKeybinds}

function CameraCustomKeybinds.New()
  return setmetatable({
  }, CameraCustomKeybinds_mt)
end

function CameraCustomKeybinds:Start()
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
end

function CameraCustomKeybinds:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
end

function CameraCustomKeybinds:Update()
  if keyboard.GetKeyDown(KeyCode.F1) and not keyboard.GetKey(KeyCode.LeftAlt) then
    serialization.SaveAllCameraDataToFile(nil)
  end
  if keyboard.GetKeyDown(KeyCode.F2) then
    serialization.LoadAllCameraDataFromFile(nil)
  end

  if keyboard.GetKeyDown(KeyCode.BackQuote) then
    if not freeCam.active then
      freeCam:EnableFreeCam()
      freeCam:SetUsePlayerMovementInput(true)
    else
      freeCam:SetUsePlayerMovementInput(not freeCam.usePlayerMovementInput)
    end
  end
end

function CameraCustomKeybinds:GetElevationInput()
  local elevation = 0
  if keyboard.GetKey(KeyCode.Q) then elevation = -1 end
  if keyboard.GetKey(KeyCode.E) then elevation = 1 end
  return elevation
end

function CameraCustomKeybinds:GetPlayerRotationInput()
  local rotation = 0
  if keyboard.GetKey(KeyCode.Z) then rotation = 1 end
  if keyboard.GetKey(KeyCode.X) then rotation = -1 end
  return rotation
end

local instance = CameraCustomKeybinds.New()
return instance
