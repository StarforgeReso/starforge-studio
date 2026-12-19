local inspect = require("ext.vendor.inspect")
local unload = require("ext.utils.unload")
local keyboard = require("ext.utils.keyboard")
local config = require("ext.utils.config")("quality_preset")


local number = {
  deserialize = function(x)
    if type(x) ~= "number" then error(inspect(x) .. " must be number") end
    return x
  end,
  serialize = function(x) return x end,
}

local boolean = {
  deserialize = function(x)
    if type(x) ~= "boolean" then error(inspect(x) .. " must be boolean") end
    return x
  end,
  serialize = function(x) return x end,
}

local enum = function(enumType)
  return {
    deserialize = function(x)
      if type(x) == "number" then
        return enumType.IntToEnum(x)
      elseif type(x) == "string" then
        return enumType[x]
      elseif type(x) == "userdata" then
        return x
      else
        error(inspect(x) .. " must be number, string, or userdata")
      end
    end,
    serialize = function(x)
      return x:ToString()
    end,
  }
end

local SETTINGS = {
  Quality = {
    ["IsLimitWorkerCount"] = boolean,
    ["SrpBatchSwitch"] = boolean,
    ["IsSavePowerMode"] = boolean,
    ["IsFullScreenUI"] = boolean,
    ["UseExtendRenderScale"] = boolean,
    ["CurrentPlatform"] = enum(Panda.Utility.Quality.EQualityPlatform),
    ["MipmapStreamingBudgetSize"] = number,
    ["MipmapStreamingMaxReduction"] = number,
    ["FrameRate"] = enum(Panda.Utility.Quality.EFrameRate),
    ["EnableVSync"] = boolean,
    ["ResolutionHeight"] = enum(Panda.Utility.Quality.EResolution),
    ["RenderScale"] = enum(Panda.Utility.Quality.ERenderScale),
    ["ExtendScale"] = number,
    ["CharLimit"] = number,
    ["ShadowGrade"] = enum(Panda.Utility.Quality.EShadowGrade),
    ["CSMShadowDistance"] = number,
    ["PostEffectGrade"] = enum(Panda.Utility.Quality.EPostEffectGrade),
    ["LodBias"] = number,
    ["SceneDetailGrade"] = enum(Panda.Utility.Quality.ESceneDetailGrade),
    ["CharDetailGrade"] = enum(Panda.Utility.Quality.ECharDetailGrade),
    ["EffectDetailGrade"] = enum(Panda.Utility.Quality.EEffectDetailGrade),
    ["EnableOutline"] = boolean,
    ["EnableSubpass"] = boolean,
    ["EnableAA"] = boolean,
    ["EnableBloom"] = boolean,
    ["EnableBloomLensflare"] = boolean,
    ["EnableMotionBlur"] = boolean,
    ["EnableSsr"] = boolean,
    ["UpScaleGrade"] = enum(Panda.Utility.Quality.EUpScaleGrade),
    ["ApplySharpness"] = number,
    ["EnableVolumeFog"] = boolean,
    ["EnableLightScattering"] = boolean,
    ["TextureQuality"] = enum(Panda.Core.ETextureQuality),
    ["IsSceneVisible"] = boolean,
    ["IsCharVisible"] = boolean,
  },
  Tweak = {
    ["FrameRate"] = number,
  },
}

local Setting = {
  Quality = Panda.Utility.Quality.QualityGradeSetting,
  Tweak = {},
}

local function validatePreset(preset)
  for category, _ in pairs(preset) do
    if SETTINGS[category] == nil then
      error(("unknown setting category %s"):format(inspect(category)))
    end
    for key, value in pairs(preset[category]) do
      if SETTINGS[category][key] == nil then
        error(("unknown setting %s in category %s"):format(inspect(category), inspect(key)))
      end
      local type = SETTINGS[category][key]
      type.deserialize(value) -- throw if value cannot be deserialized.
    end
  end
end

local function exportPreset()
  local preset = {}
  preset.Quality = {}
  for key, type in pairs(SETTINGS.Quality) do
    preset.Quality[key] = type.serialize(Setting.Quality[key])
  end
  preset.Tweak = Setting.Tweak
  validatePreset(preset)
  return preset
end

local function importPreset(preset)
  -- preset is validated to prevent a partial import.
  validatePreset(preset)
  if preset.Quality ~= nil then
    for key, value in pairs(preset.Quality) do
      local type = SETTINGS.Quality[key]
      Setting.Quality[key] = type.deserialize(value)
    end
  end
  Setting.Quality.ApplyCurrentFrameRate()
  if preset.Tweak ~= nil then
    Setting.Tweak = preset.Tweak
  end
end

local KEY_MODIFIER = keyboard.KeyCode.Backslash
local KEY_COPY = keyboard.KeyCode.Backspace
local KEY_LOAD = {
  [keyboard.KeyCode.Alpha0] = 0,
  [keyboard.KeyCode.Alpha1] = 1,
  [keyboard.KeyCode.Alpha2] = 2,
  [keyboard.KeyCode.Alpha3] = 3,
  [keyboard.KeyCode.Alpha4] = 4,
  [keyboard.KeyCode.Alpha5] = 5,
  [keyboard.KeyCode.Alpha6] = 6,
  [keyboard.KeyCode.Alpha7] = 7,
  [keyboard.KeyCode.Alpha8] = 8,
  [keyboard.KeyCode.Alpha9] = 9,
}

local function loadPreset(slot)
  local preset = config[slot]
  if preset == nil then return false end
  importPreset(preset)
  return true
end

local hotkeyListener = UpdateBeat:CreateListener(function()
  if not keyboard.GetKey(KEY_MODIFIER) then return end
  if keyboard.GetKeyDown(KEY_COPY) then
    local preset = exportPreset()
    Z.LuaBridge.SystemCopy(inspect(preset))
  end
  for key, slot in pairs(KEY_LOAD) do
    if keyboard.GetKeyDown(key) then
      loadPreset(slot)
    end
  end
end)
UpdateBeat:AddListener(hotkeyListener)
unload.AddUnloadHook(function()
  UpdateBeat:RemoveListener(hotkeyListener)
end)

local focusState = nil;
local focusChangedAction = System.Action_bool(function(hasFocus)
  if config.focus == nil or not config.focus.enabled then return end
  if focusState == hasFocus then return end
  if hasFocus then
    focusState = true
    loadPreset(config.focus.on)
  else
    if not config.focus.enableOffInNonMainUIView and not Z.UIMgr:IsMainUIViewShow() then
      return
    end
    focusState = false
    loadPreset(config.focus.off)
  end
end)
UnityEngine.Application.focusChanged = UnityEngine.Application.focusChanged + focusChangedAction
unload.AddUnloadHook(function()
  UnityEngine.Application.focusChanged = UnityEngine.Application.focusChanged - focusChangedAction
end)

local updateListener = UpdateBeat:CreateListener(function()
  if Setting.Tweak.FrameRate ~= nil then
    UnityEngine.Application.targetFrameRate = Setting.Tweak.FrameRate
  end
end)
UpdateBeat:AddListener(updateListener)
unload.AddUnloadHook(function()
  UpdateBeat:RemoveListener(updateListener)
end)
