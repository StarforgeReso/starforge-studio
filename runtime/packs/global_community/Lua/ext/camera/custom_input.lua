local keyboard = require "ext.utils.keyboard"
local KeyCode = keyboard.KeyCode
local mouse = require "ext.utils.mouse"

local CustomInput = {}
local CustomInput_mt = {__index = CustomInput}

function CustomInput.New()
  return setmetatable({
  }, CustomInput_mt)
end

function CustomInput:GetElevationInput()
  local elevation = 0
  if keyboard.GetKey(KeyCode.Q) then elevation = -1 end
  if keyboard.GetKey(KeyCode.E) then elevation = 1 end
  return elevation
end

function CustomInput:GetPlayerRotationInput()
  local rotation = 0
  if keyboard.GetKey(KeyCode.Z) then rotation = 1 end
  if keyboard.GetKey(KeyCode.X) then rotation = -1 end
  return rotation
end

function CustomInput:IsTeleportToPoint()
  local ret = keyboard.GetKey(KeyCode.LeftAlt) and mouse.GetMouseButtonDown(0)
  if ret then
    local objs = mouse.GetHoveredObjects()
    for i = 0, objs.Count - 1 do
      local obj = objs[i]
      if tostring(obj.name) == "binder_head" then
        return false
      end
    end
  end
  return ret
end

function CustomInput:IsOpenFashion()
  return keyboard.GetKey(KeyCode.LeftControl)
end

function CustomInput:IsOpenFace()
  return keyboard.GetKey(KeyCode.LeftAlt)
end

local instance = CustomInput.New()
return instance
