-- StarForge Studio Lights (`ext.reflection.studio_lights`)
-- Direct pure-reflection port of JP/SEA StellarResonanceModSystem (`Lights/LampCalls.cs` & `LightsController.cs`):
--   * Spawns up to 8 persistent `DontDestroyOnLoad` Unity Point Lights coupled with BPSR's
--     `Bokura.Rendering.MultiLight` cluster component (`lightLayer=Everything`, `type=Common`,
--     `maxDistance=128`, `falloff=4`, `specular=1`, `reflection=true`, `MarkDirty()`).
--   * Includes instant 3-Point Portrait Studio Presets (Key / Fill / Back) positioned around the player.
--   * Pure managed reflection — zero raw memory writes, zero hooks.

local interop = require("ext.reflection.interop")
local unload = require("ext.utils.unload")

local M = {}

local MAX_LAMPS = 8
local nextId = 1
local lamps = {} -- array of { id, role, go, light, multi, settings }

local bound = false
local bindTried = false
local multiLightType = nil
local multiLayerType = nil
local multiKindType = nil
local fnMarkDirty = nil

local function bindOnce()
  if bound then return true end
  if bindTried then return false end
  bindTried = true
  pcall(function()
    interop.LoadAssembly("ZRenderPipeline")
    multiLightType = interop.FindType("Bokura.Rendering.MultiLight")
    multiLayerType = interop.FindType("Bokura.Rendering.MultiLightLayer")
    multiKindType = interop.FindType("Bokura.Rendering.MultiLightType")
    if multiLightType ~= nil then
      fnMarkDirty = interop.FindMethod(multiLightType, "MarkDirty")
    end
  end)
  bound = true
  return true
end

local function getPlayerAnchor()
  local pos = { x = 0, y = 1.2, z = 0 }
  local yawRad = 0
  pcall(function()
    local ent = Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt
    if ent and ent.Model then
      local p = ent.Model:GetAttrGoPosition()
      local r = ent.Model:GetAttrGoRotation()
      if p then pos = { x = p.x, y = p.y, z = p.z } end
      if r then
        local e = r.eulerAngles
        if e then yawRad = math.rad(e.y or 0) end
      end
    end
  end)
  return pos, yawRad
end

local function applyLamp(rec)
  if not rec or not rec.go or not interop.Alive(rec.go) then return false end
  local s = rec.settings
  pcall(function()
    rec.go.transform.position = UnityEngine.Vector3.New(s.x, s.y, s.z)
    if rec.light then
      rec.light.color = UnityEngine.Color.New(s.r, s.g, s.b, 1.0)
      rec.light.intensity = s.strength
      rec.light.range = s.range
    end
    if rec.go.activeSelf ~= (s.enabled ~= false) then
      rec.go:SetActive(s.enabled ~= false)
    end
    if s.enabled ~= false and rec.multi and fnMarkDirty then
      fnMarkDirty:Call(rec.multi)
    end
  end)
  return true
end

local function createLampObject(s)
  bindOnce()
  local go = UnityEngine.GameObject.New("StarForgeStudioLamp_" .. tostring(nextId))
  local ok, light, multi = pcall(function()
    UnityEngine.Object.DontDestroyOnLoad(go)
    go:SetActive(false)
    local lt = go:AddComponent(typeof(UnityEngine.Light))
    lt.type = UnityEngine.LightType.Point
    lt.shadows = UnityEngine.LightShadows.None

    local ml = nil
    if multiLightType ~= nil then
      local okMl, comp = pcall(function() return go:AddComponent(multiLightType) end)
      if okMl and comp ~= nil then
        ml = comp
        local everything = multiLayerType and interop.EnumValue(multiLayerType, -1) or nil
        local common = multiKindType and interop.EnumValue(multiKindType, 0) or nil
        if everything ~= nil then interop.SetMember(ml, "lightLayer", everything) end
        if common ~= nil then interop.SetMember(ml, "type", common) end
        interop.SetMember(ml, "maxDistance", 128.0)
        interop.SetMember(ml, "falloff", 4.0)
        interop.SetMember(ml, "specular", 1.0)
        interop.SetMember(ml, "reflection", true)
      end
    end
    return lt, ml
  end)
  if not ok then
    pcall(function() UnityEngine.Object.Destroy(go) end)
    return nil, tostring(light)
  end
  local rec = {
    id = nextId,
    role = s.role or (#lamps == 0 and "Key" or (#lamps == 1 and "Fill" or (#lamps == 2 and "Back" or "Accent"))),
    go = go,
    light = light,
    multi = multi,
    settings = {
      x = tonumber(s.x) or 0,
      y = tonumber(s.y) or 1.8,
      z = tonumber(s.z) or 0,
      r = tonumber(s.r) or 1.0,
      g = tonumber(s.g) or 0.88,
      b = tonumber(s.b) or 0.72,
      strength = tonumber(s.strength) or 40.0,
      range = tonumber(s.range) or 6.0,
      enabled = s.enabled ~= false,
    },
  }
  nextId = nextId + 1
  applyLamp(rec)
  lamps[#lamps + 1] = rec
  return rec
end

function M.AddLight(opts)
  if #lamps >= MAX_LAMPS then return nil, "Max " .. tostring(MAX_LAMPS) .. " lamps reached" end
  opts = opts or {}
  if opts.x == nil or opts.y == nil or opts.z == nil then
    local anchor, yaw = getPlayerAnchor()
    local angle = yaw + math.rad(tonumber(opts.aroundDeg) or 35)
    local dist = tonumber(opts.distance) or 2.2
    local height = tonumber(opts.height) or 1.8
    opts.x = anchor.x + math.sin(angle) * dist
    opts.y = anchor.y + height
    opts.z = anchor.z + math.cos(angle) * dist
  end
  return createLampObject(opts)
end

function M.UpdateLight(id, patch)
  id = tonumber(id)
  for _, rec in ipairs(lamps) do
    if rec.id == id then
      local s = rec.settings
      for _, k in ipairs({ "x", "y", "z", "r", "g", "b", "strength", "range" }) do
        if patch[k] ~= nil then s[k] = tonumber(patch[k]) or s[k] end
      end
      if patch.enabled ~= nil then s.enabled = patch.enabled == true end
      if type(patch.role) == "string" and patch.role ~= "" then rec.role = patch.role end
      applyLamp(rec)
      return true
    end
  end
  return false, "Lamp not found"
end

function M.RemoveLight(id)
  id = tonumber(id)
  for i, rec in ipairs(lamps) do
    if rec.id == id then
      pcall(function()
        if rec.go and interop.Alive(rec.go) then
          rec.go:SetActive(false)
          UnityEngine.Object.Destroy(rec.go)
        end
      end)
      table.remove(lamps, i)
      return true
    end
  end
  return false
end

function M.ClearAll()
  for i = #lamps, 1, -1 do
    local rec = lamps[i]
    pcall(function()
      if rec.go and interop.Alive(rec.go) then
        rec.go:SetActive(false)
        UnityEngine.Object.Destroy(rec.go)
      end
    end)
    lamps[i] = nil
  end
  return true
end

local PRESETS = {
  warm_portrait = {
    label = "Warm 3-Point Portrait",
    lamps = {
      { role = "Key",  aroundDeg = 35,   height = 1.9, distance = 2.2, r = 1.00, g = 0.88, b = 0.72, strength = 45, range = 7.0 },
      { role = "Fill", aroundDeg = -55,  height = 1.5, distance = 2.8, r = 0.74, g = 0.85, b = 1.00, strength = 22, range = 8.0 },
      { role = "Back", aroundDeg = 160,  height = 2.2, distance = 2.1, r = 1.00, g = 0.78, b = 0.52, strength = 55, range = 6.5 },
    },
  },
  soft_anime = {
    label = "Soft Anime Studio",
    lamps = {
      { role = "Key",  aroundDeg = 20,   height = 2.0, distance = 2.5, r = 1.00, g = 0.96, b = 0.94, strength = 38, range = 8.0 },
      { role = "Fill", aroundDeg = -40,  height = 1.4, distance = 2.6, r = 0.98, g = 0.84, b = 0.94, strength = 24, range = 8.0 },
      { role = "Back", aroundDeg = 175,  height = 2.1, distance = 2.0, r = 0.82, g = 0.92, b = 1.00, strength = 48, range = 6.5 },
    },
  },
  cool_night = {
    label = "Cool Moonlight Rim",
    lamps = {
      { role = "Key",  aroundDeg = 45,   height = 2.2, distance = 2.4, r = 0.68, g = 0.82, b = 1.00, strength = 42, range = 7.5 },
      { role = "Fill", aroundDeg = -60,  height = 1.3, distance = 2.8, r = 0.56, g = 0.60, b = 0.95, strength = 18, range = 8.0 },
      { role = "Back", aroundDeg = 155,  height = 2.3, distance = 2.0, r = 0.95, g = 0.72, b = 1.00, strength = 58, range = 6.5 },
    },
  },
  golden_rim = {
    label = "Golden Sunset Rim",
    lamps = {
      { role = "Key",  aroundDeg = 55,   height = 1.7, distance = 2.3, r = 1.00, g = 0.74, b = 0.45, strength = 50, range = 7.5 },
      { role = "Fill", aroundDeg = -50,  height = 1.5, distance = 2.9, r = 0.88, g = 0.78, b = 0.96, strength = 20, range = 8.0 },
      { role = "Back", aroundDeg = 145,  height = 2.0, distance = 1.9, r = 1.00, g = 0.62, b = 0.30, strength = 68, range = 6.5 },
    },
  },
}

function M.ApplyPreset(presetId)
  local p = PRESETS[presetId]
  if not p then return false, "Unknown light preset: " .. tostring(presetId) end
  M.ClearAll()
  local created = 0
  for _, spec in ipairs(p.lamps) do
    local rec = M.AddLight({
      role = spec.role,
      aroundDeg = spec.aroundDeg,
      height = spec.height,
      distance = spec.distance,
      r = spec.r, g = spec.g, b = spec.b,
      strength = spec.strength,
      range = spec.range,
      enabled = true,
    })
    if rec then created = created + 1 end
  end
  return created > 0, p.label
end

function M.ListPresets()
  local out = {}
  for id, p in pairs(PRESETS) do
    out[#out + 1] = { id = id, label = p.label, count = #p.lamps }
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

function M.ListLights()
  local out = {}
  for _, rec in ipairs(lamps) do
    local s = rec.settings
    out[#out + 1] = {
      id = rec.id,
      role = rec.role,
      x = s.x, y = s.y, z = s.z,
      r = s.r, g = s.g, b = s.b,
      strength = s.strength,
      range = s.range,
      enabled = s.enabled,
    }
  end
  return out
end

function M.GetStatus()
  return {
    count = #lamps,
    max = MAX_LAMPS,
    multiLightReady = multiLightType ~= nil,
    lights = M.ListLights(),
    presets = M.ListPresets(),
  }
end

unload.AddUnloadHook(function()
  pcall(M.ClearAll)
end, "ext.reflection.studio_lights")

return M
