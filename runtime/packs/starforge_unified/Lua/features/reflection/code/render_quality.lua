-- StarForge Pure-Reflection Render Quality Controller (`ext.reflection.render_quality`)
-- Replaces legacy C++ raw struct-offset renderScale writes (`char filler[0x2C]`) with
-- 100% pure managed reflection over `Bokura.Rendering.ZRenderPipeline.asset`,
-- `UnityEngine.QualitySettings`, and `UnityEngine.Application`.

local interop = require("ext.reflection.interop")
local unload = require("ext.utils.unload")

local M = {}

local baseline = nil
local current = {
  renderScale = nil,
  shadowDistance = nil,
  lodBias = nil,
  targetFps = nil,
  vSyncCount = nil,
  activePreset = "vanilla",
}

local function getPipelineAsset()
  interop.LoadAssembly("ZRenderPipeline")
  local rpType = interop.FindType("Bokura.Rendering.ZRenderPipeline")
  if rpType == nil then return nil end
  local getter = interop.FindMethod(rpType, "get_asset")
  if getter == nil then return nil end
  local ok, asset = pcall(function() return getter:Call() end)
  return (ok and asset ~= nil) and asset or nil
end

local function readRenderScale()
  local asset = getPipelineAsset()
  if asset == nil then return nil end
  local v, ok = interop.GetMember(asset, "renderScale")
  if ok and type(v) == "number" then return v end
  v, ok = interop.GetMember(asset, "m_RenderScale")
  if ok and type(v) == "number" then return v end
  return nil
end

local function writeRenderScale(val)
  val = math.max(0.4, math.min(2.5, tonumber(val) or 1.0))
  local asset = getPipelineAsset()
  if asset == nil then return false, "ZRenderPipeline.asset unavailable" end
  local ok = interop.SetMember(asset, "renderScale", val)
  if not ok then
    ok = interop.SetMember(asset, "m_RenderScale", val)
  end
  if ok then
    current.renderScale = val
    return true
  end
  return false, "Could not set renderScale via reflection"
end

local function captureBaseline()
  if baseline ~= nil then return end
  baseline = {}
  baseline.renderScale = readRenderScale() or 1.0
  pcall(function() baseline.shadowDistance = UnityEngine.QualitySettings.shadowDistance end)
  pcall(function() baseline.lodBias = UnityEngine.QualitySettings.lodBias end)
  pcall(function() baseline.vSyncCount = UnityEngine.QualitySettings.vSyncCount end)
  pcall(function() baseline.targetFps = UnityEngine.Application.targetFrameRate end)
end

function M.SetRenderScale(scale)
  captureBaseline()
  current.activePreset = "custom"
  return writeRenderScale(scale)
end

function M.SetShadowDistance(dist)
  captureBaseline()
  dist = math.max(0, math.min(300, tonumber(dist) or 60))
  local ok, err = pcall(function() UnityEngine.QualitySettings.shadowDistance = dist end)
  if ok then
    current.shadowDistance = dist
    current.activePreset = "custom"
  end
  return ok, err
end

function M.SetLodBias(bias)
  captureBaseline()
  bias = math.max(0.3, math.min(4.0, tonumber(bias) or 1.0))
  local ok, err = pcall(function() UnityEngine.QualitySettings.lodBias = bias end)
  if ok then
    current.lodBias = bias
    current.activePreset = "custom"
  end
  return ok, err
end

function M.SetFpsCap(fps)
  captureBaseline()
  fps = math.floor(tonumber(fps) or -1)
  local ok, err = pcall(function()
    UnityEngine.QualitySettings.vSyncCount = 0
    UnityEngine.Application.targetFrameRate = fps
  end)
  if ok then
    current.vSyncCount = 0
    current.targetFps = fps
    current.activePreset = "custom"
  end
  return ok, err
end

local PRESETS = {
  low_fps = {
    label = "Low · Max FPS",
    renderScale = 0.80,
    shadowDistance = 0,
    lodBias = 0.70,
    targetFps = 240,
  },
  balanced = {
    label = "Balanced",
    renderScale = 1.00,
    shadowDistance = 55,
    lodBias = 1.00,
    targetFps = 144,
  },
  high_quality = {
    label = "High · Crisp",
    renderScale = 1.25,
    shadowDistance = 110,
    lodBias = 1.50,
    targetFps = 120,
  },
  ultra_photo = {
    label = "Photo · 1.5x SSAA",
    renderScale = 1.50,
    shadowDistance = 160,
    lodBias = 2.20,
    targetFps = 120,
  },
  supersample_2x = {
    label = "Ultra · 2.0x SSAA",
    renderScale = 2.00,
    shadowDistance = 200,
    lodBias = 3.00,
    targetFps = 60,
  },
}

function M.ApplyPreset(presetId)
  local p = PRESETS[presetId]
  if not p then return false, "Unknown quality preset: " .. tostring(presetId) end
  captureBaseline()
  pcall(writeRenderScale, p.renderScale)
  pcall(function() UnityEngine.QualitySettings.shadowDistance = p.shadowDistance end)
  pcall(function() UnityEngine.QualitySettings.lodBias = p.lodBias end)
  pcall(function()
    UnityEngine.QualitySettings.vSyncCount = 0
    UnityEngine.Application.targetFrameRate = p.targetFps
  end)
  current.renderScale = p.renderScale
  current.shadowDistance = p.shadowDistance
  current.lodBias = p.lodBias
  current.vSyncCount = 0
  current.targetFps = p.targetFps
  current.activePreset = presetId
  return true, p.label
end

function M.Restore()
  if baseline == nil then return true, "Already at baseline" end
  if baseline.renderScale then pcall(writeRenderScale, baseline.renderScale) end
  if baseline.shadowDistance then pcall(function() UnityEngine.QualitySettings.shadowDistance = baseline.shadowDistance end) end
  if baseline.lodBias then pcall(function() UnityEngine.QualitySettings.lodBias = baseline.lodBias end) end
  if baseline.vSyncCount ~= nil then pcall(function() UnityEngine.QualitySettings.vSyncCount = baseline.vSyncCount end) end
  if baseline.targetFps ~= nil then pcall(function() UnityEngine.Application.targetFrameRate = baseline.targetFps end) end
  current.renderScale = baseline.renderScale
  current.shadowDistance = baseline.shadowDistance
  current.lodBias = baseline.lodBias
  current.vSyncCount = baseline.vSyncCount
  current.targetFps = baseline.targetFps
  current.activePreset = "vanilla"
  return true, "Restored baseline quality"
end

function M.GetStatus()
  local rs = readRenderScale()
  local sd, lb, fps, vs
  pcall(function() sd = UnityEngine.QualitySettings.shadowDistance end)
  pcall(function() lb = UnityEngine.QualitySettings.lodBias end)
  pcall(function() fps = UnityEngine.Application.targetFrameRate end)
  pcall(function() vs = UnityEngine.QualitySettings.vSyncCount end)
  local presets = {}
  for id, p in pairs(PRESETS) do
    presets[#presets + 1] = { id = id, label = p.label, renderScale = p.renderScale, shadowDistance = p.shadowDistance }
  end
  table.sort(presets, function(a, b) return a.renderScale < b.renderScale end)
  return {
    renderScale = rs or current.renderScale or 1.0,
    shadowDistance = sd or current.shadowDistance or 60,
    lodBias = lb or current.lodBias or 1.0,
    targetFps = fps or current.targetFps or 60,
    vSyncCount = vs or current.vSyncCount or 0,
    activePreset = current.activePreset,
    presets = presets,
  }
end

unload.AddUnloadHook(function()
  pcall(M.Restore)
end, "ext.reflection.render_quality")

return M
