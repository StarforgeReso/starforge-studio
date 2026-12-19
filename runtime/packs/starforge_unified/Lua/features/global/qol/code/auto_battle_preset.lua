local unload = require("ext.utils.unload")
local keyboard = require("ext.utils.keyboard")
local config = require("ext.utils.config")("auto_battle_preset")

local VALID_SLOT_IDS = {
  [1] = true,
  [2] = true,
  [3] = true,
  [4] = true,
  [5] = true,
  [6] = true,
  [7] = true,
  [8] = true,
  [9] = true,
}

local function presetIsValid(preset)
  if type(preset) ~= "table" then
    return false, "Preset must be a table"
  end
  for key, value in pairs(preset) do
    if not VALID_SLOT_IDS[key] then
      return false, "Invalid slot ID: " .. tostring(key)
    end
    if type(value) ~= "boolean" then
      return false, "Slot value must be true or false"
    end
  end
  return true
end

local worldProxy = require("zproxy.world_proxy")

local function importPreset(preset)
  assert(presetIsValid(preset))
  Z.CoroUtil.create_coro_xpcall(function()
    worldProxy.SetSlotAutoBattle({
      slots = preset
    }, ZUtil.ZCancelSource.NeverCancelToken)
  end)()
end

local hotkeyListener = UpdateBeat:CreateListener(function()
  if not keyboard.GetKey(config.modifierKey) then return end
  for key, preset in pairs(config.presets) do
    if keyboard.GetKeyDown(key) then
      importPreset(preset)
    end
  end
end)
UpdateBeat:AddListener(hotkeyListener)
unload.AddUnloadHook(function()
  UpdateBeat:RemoveListener(hotkeyListener)
end)
