-- Photo-mode overrides for the game's rendering settings: GI, reflections, AO,
-- character/rim light, fog, sun and sky lighting, sky dome, colour.
--
-- The game's pipeline reads these from Unity's Volume system
-- (UnityEngine.Rendering.Volume / VolumeProfile). We add one global Volume with
-- a very high priority and our own profile; each effect can be left to the
-- game ("game"), switched off ("off", where that means something) or set from
-- the sliders ("custom"). Nothing in the game's own volumes is modified:
-- destroying ours restores the game's look.

local plog = require 'ext.camera.poser_log'

-- Volume / VolumeProfile / VolumeManager live in the SRP core assembly, which
-- nothing else in the mod loads; the effect components are in ZRenderPipeline.
pcall(tolua.loadassembly, 'Unity.RenderPipelines.Core.Runtime')
pcall(tolua.loadassembly, 'ZRenderPipeline')
-- the scene weather / sky / ambient volumes are in the environment assembly
pcall(tolua.loadassembly, 'Panda.BlueprotocolEnv')

local M = {}

-- Params are VolumeParameter fields of the component.
--   kind: "float" (default), "color" (one row of R/G/B sliders, max = HDR
--         limit), "dir" (a Vector3 direction shown as yaw + pitch rows)
--   min/max: slider range; needed for unclamped (Float/MinFloat) parameters
-- off: values that switch the effect off (no "Off" button without it)
-- on: values forced while custom
-- Several effects may use the same component type (e.g. sun and sky).
local WEATHER = "ZBlueProtocolWeatherParamsVolume"
M.TABS = {"GI", "Reflections", "AO", "Character", "Fog", "Sun", "Sky", "Sun & moon", "Clouds", "Color"}
M.EFFECTS = {
  {id = "toongi", tab = "GI", label = "Toon GI", type = "ZToonSSGIVolume",
    off = {Instensity = 0},
    params = {
      {f = "Instensity", label = "Intensity"},
      {f = "Saturation", label = "Saturation"},
      {f = "LightingScales", label = "Light boost"},
      {f = "DarkScales", label = "Shadow boost"},
      {f = "BlurRadius", label = "Blur"},
    }},
  {id = "ssgi", tab = "GI", label = "Screen-space GI", type = "ZScreenSpaceGlobalIlluminationVolume",
    off = {SSGIIntensity = 0},
    params = {
      {f = "SSGIIntensity", label = "Intensity"},
      {f = "SSGIThreshold", label = "Threshold"},
    }},
  {id = "ssr", tab = "Reflections", label = "Screen-space reflections", type = "ZSSRVolume",
    off = {Intensity = 0},
    params = {
      {f = "Intensity", label = "Intensity"},
      {f = "MaxRoughness", label = "Max roughness"},
      {f = "ScaleRoughness", label = "Roughness scale"},
      {f = "IntensityMatSSR", label = "Material SSR"},
    }},
  {id = "hbao", tab = "AO", label = "HBAO", type = "Bokura.Rendering.ZHbaoVolume",
    off = {intensity = 0},
    params = {
      {f = "intensity", label = "Intensity"},
      {f = "radius", label = "Radius"},
    }},
  {id = "ssao", tab = "AO", label = "SSAO", type = "ZSsaoVolume",
    off = {intensity = 0},
    params = {
      {f = "intensity", label = "Intensity"},
      {f = "radius", label = "Radius"},
      {f = "power", label = "Power"},
    }},
  {id = "charlight", tab = "Character", label = "Character light", type = "Bokura.Rendering.CharacterLightVolume",
    off = {Enable = false}, on = {Enable = true},
    params = {
      {f = "Intensity", label = "Intensity", min = 0, max = 10},
      {f = "Range", label = "Range", min = 0, max = 30},
      {f = "LightColor", label = "Colour", kind = "color", max = 2},
    }},
  {id = "rim", tab = "Character", label = "Rim light", type = "Bokura.Rendering.ZEnvRimVolume",
    off = {RL_Intensity = 0},
    params = {
      {f = "RL_Intensity", label = "Intensity"},
      {f = "RL_LightColor", label = "Colour", kind = "color", max = 2},
    }},
  {id = "charsun", tab = "Character", label = "Character sun / sky", type = WEATHER,
    params = {
      {f = "creatureSunlightColorIntensity", label = "Sun", min = 0, max = 4},
      {f = "creatureSunlightColor", label = "Sun colour", kind = "color", max = 2},
      {f = "creatureSkylightColorIntensity", label = "Sky", min = 0, max = 4},
      {f = "creatureSkylightColor", label = "Sky colour", kind = "color", max = 2},
    }},
  {id = "fog", tab = "Fog", label = "Height fog", type = "ZPostFogVolume",
    off = {closeFog = true}, on = {closeFog = false},
    params = {
      {f = "fogDensity", label = "Density"},
      {f = "fogHeightFalloff", label = "Height falloff"},
      {f = "fogHeight", label = "Height", min = -200, max = 600},
      {f = "fogMaxOpacity", label = "Max opacity"},
      {f = "fogStartDistance", label = "Start"},
      {f = "fogInscatteringColor", label = "Colour", kind = "color", max = 2},
      {f = "fogDirectionalInscatteringColor", label = "Sun glow", kind = "color", max = 2},
    }},
  {id = "distfog", tab = "Fog", label = "Distance / sky fog", type = "ZPostFogVolume",
    params = {
      {f = "fogDistanceDensity", label = "Distance density"},
      {f = "fogDistanceStart", label = "Distance start"},
      {f = "fogDistanceInscatteringColor", label = "Distance colour", kind = "color", max = 2},
      {f = "skyboxFogDensity", label = "Sky fog"},
    }},
  {id = "sun", tab = "Sun", label = "Sun", type = WEATHER,
    params = {
      {f = "sunIntensity", label = "Intensity", min = 0, max = 10},
      {f = "lightColor", label = "Colour", kind = "color", max = 2},
      {f = "lightDirect", label = "Direction", kind = "dir"},
      {f = "shadowStrength", label = "Shadows", min = 0, max = 1},
    }},
  {id = "ambient", tab = "Sun", label = "Ambient", type = WEATHER,
    params = {
      {f = "ambientSkyIntensity", label = "Sky ambient", min = 0, max = 4},
      {f = "ambientSkyColor", label = "Sky colour", kind = "color", max = 2},
      {f = "matExposure", label = "Exposure", min = 0, max = 4},
    }},
  {id = "env", tab = "Sun", label = "Scene ambient", type = "Bokura.Rendering.ZBlueProtocolEnvVolume",
    params = {
      {f = "Intensity", label = "Intensity"},
      {f = "AmbientIntensity", label = "Ambient"},
      {f = "AmbientColor", label = "Colour", kind = "color", max = 2},
    }},
  {id = "sky", tab = "Sky", label = "Sky dome", type = WEATHER,
    params = {
      {f = "ZenithColor", label = "Zenith", kind = "color", max = 2},
      {f = "SkyColor", label = "Sky", kind = "color", max = 2},
      {f = "HorizonColorHigh", label = "Horizon high", kind = "color", max = 2},
      {f = "HorizonColorMiddle", label = "Horizon mid", kind = "color", max = 2},
      {f = "HorizonColorLow", label = "Horizon low", kind = "color", max = 2},
      {f = "SkyBottom", label = "Below horizon", kind = "color", max = 2},
      {f = "HorizonBrightness", label = "Horizon glow"},
      {f = "HorizonAreaContrast", label = "Horizon contrast"},
      {f = "HorizonColorShift", label = "Horizon shift"},
      {f = "SkyBottomAreaContrast", label = "Bottom contrast"},
      {f = "SkyDarkening", label = "Darkening", min = 0, max = 1},
      {f = "SkySphereContrast", label = "Contrast"},
      {f = "Atmosphere_Color_Mult", label = "Atmosphere tint", kind = "color", max = 2},
      {f = "Atmosphere_Color_Lerp", label = "Atmosphere blend", kind = "color", max = 1},
    }},
  {id = "sunmoon", tab = "Sun & moon", label = "Sun, moon, rings", type = WEATHER,
    params = {
      {f = "SunDiskColor", label = "Sun disk", kind = "color", max = 4},
      {f = "SunDiskBrightness", label = "Disk brightness"},
      {f = "SunSideColorInside", label = "Glow inner", kind = "color", max = 2},
      {f = "SunSideOutSide", label = "Glow outer", kind = "color", max = 2},
      {f = "SunSideBrightness", label = "Glow brightness"},
      {f = "SunSideRadius", label = "Glow radius"},
      {f = "SunSideHardness", label = "Glow hardness"},
      {f = "ShadowSideColor", label = "Shadow side", kind = "color", max = 2},
      {f = "SunMoonLightBrightness", label = "Sun/moon light"},
      {f = "MoonOpacity", label = "Moon", min = 0, max = 1},
      {f = "RingBrightness", label = "Rings brightness"},
      {f = "RingOpacity", label = "Rings opacity"},
      {f = "DaytimeNight", label = "Day / night", min = 0, max = 1},
    }},
  {id = "clouds", tab = "Clouds", label = "Clouds", type = WEATHER,
    params = {
      {f = "CloudColorFront", label = "Lit", kind = "color", max = 2},
      {f = "CloudColorMiddle", label = "Middle", kind = "color", max = 2},
      {f = "CloudColorShadow", label = "Shadow", kind = "color", max = 2},
      {f = "CloudsBrightnessSunSide", label = "Sun-side bright"},
      {f = "CloudsSaturation", label = "Saturation"},
      {f = "CloudShadingContrastShadowSide", label = "Shade contrast"},
      {f = "CloudHOpacity", label = "Layer H opacity"},
      {f = "CloudZOpacity", label = "Layer Z opacity"},
      {f = "CloudSOpacity", label = "Layer S opacity"},
      -- cloud wind/drift speeds are left out on purpose: the weather system
      -- integrates them into cloud positions, so overriding them sticks
    }},
  {id = "cloudshadow", tab = "Clouds", label = "Cloud shadows", type = WEATHER,
    params = {
      {f = "cloudShadowIntensity", label = "Intensity"},
      {f = "cloudShadowScale", label = "Scale"},
      {f = "cloudShadowContrast", label = "Contrast"},
    }},
  {id = "coloradj", tab = "Color", label = "Colour grading", type = "Bokura.Rendering.ZColorAdjustmentVolume",
    params = {
      {f = "postExposure", label = "Exposure", min = -3, max = 3},
      {f = "contrast", label = "Contrast"},
      {f = "saturation", label = "Saturation"},
      {f = "colorFilter", label = "Filter", kind = "color", max = 2},
    }},
  {id = "whitebal", tab = "Color", label = "White balance", type = "Bokura.Rendering.ZWhiteBalanceVolume",
    off = {Enabled = false}, on = {Enabled = true},
    params = {
      {f = "Temperature", label = "Temperature"},
      {f = "Tint", label = "Tint"},
    }},
  {id = "bloom", tab = "Color", label = "Bloom", type = "Bokura.Rendering.ZBloomVolume",
    off = {Enabled = false}, on = {Enabled = true},
    params = {
      {f = "intensity_PC", label = "Intensity", min = 0, max = 5},
      {f = "threshold_PC", label = "Threshold", min = 0, max = 3},
      {f = "scatter_PC", label = "Scatter"},
    }},
}

-- UI rows of an effect: one per float, one per colour, two per direction
function M.Rows(def)
  local rows = {}
  for _, prm in ipairs(def.params) do
    local kind = prm.kind or "float"
    if kind == "dir" then
      rows[#rows + 1] = {f = prm.f, kind = "dir", sub = "yaw", label = prm.label .. " yaw"}
      rows[#rows + 1] = {f = prm.f, kind = "dir", sub = "pitch", label = prm.label .. " pitch"}
    else
      rows[#rows + 1] = {f = prm.f, kind = kind, label = prm.label}
    end
  end
  return rows
end

local VolumeT = typeof('UnityEngine.Rendering.Volume')
local VolumeProfileT = typeof('UnityEngine.Rendering.VolumeProfile')
local VolumeManagerT = typeof('UnityEngine.Rendering.VolumeManager')
local VolumeStackT = typeof('UnityEngine.Rendering.VolumeStack')

local function safeType(name)
  local ok, t = pcall(typeof, name)
  if ok then return t end
end

local function paramDef(def, f)
  for _, prm in ipairs(def.params) do
    if prm.f == f then return prm end
  end
end

------------------------------------------------------------------------------
-- value conversion: Lua side keeps numbers, {r,g,b,a} and {x,y,z}
------------------------------------------------------------------------------

local function fromUnity(kind, v)
  if v == nil then return nil end
  if kind == "color" then
    local ok, c = pcall(function() return {r = v.r, g = v.g, b = v.b, a = v.a} end)
    if ok and type(c.r) == "number" then return c end
  elseif kind == "dir" then
    local ok, d = pcall(function() return {x = v.x, y = v.y, z = v.z} end)
    if ok and type(d.x) == "number" then return d end
  elseif type(v) == "number" or type(v) == "boolean" then
    return v
  end
end

local function toUnity(kind, v)
  if kind == "color" then return Color.New(v.r, v.g, v.b, v.a or 1) end
  if kind == "dir" then return Vector3.New(v.x, v.y, v.z) end
  return v
end

local function copy(v)
  if type(v) ~= "table" then return v end
  local c = {}
  for k, x in pairs(v) do c[k] = x end
  return c
end

-- direction <-> yaw/pitch (degrees); yaw 0 = +Z, pitch positive = up
local function dirAngles(d)
  local l = math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
  if l < 1e-9 then return 0, 0 end
  local atan2 = math.atan2 or math.atan
  return math.deg(atan2(d.x, d.z)), math.deg(math.asin(math.max(-1, math.min(1, d.y / l))))
end
local function anglesDir(yaw, pitch)
  local y, p = math.rad(yaw), math.rad(pitch)
  return {x = math.sin(y) * math.cos(p), y = math.sin(p), z = math.cos(y) * math.cos(p)}
end

------------------------------------------------------------------------------

local Fx = {}
Fx.__index = Fx

function M.New()
  local self = setmetatable({effects = {}, byId = {}, ready = false}, Fx)
  for _, def in ipairs(M.EFFECTS) do
    -- touched: settings the user changed; only those are overridden, the rest
    -- keep following the game live (its weather system animates some of them)
    local e = {def = def, mode = "game", values = {}, touched = {}, handles = {}, available = false}
    self.effects[#self.effects + 1] = e
    self.byId[def.id] = e
  end
  return self
end

-- The weather / sky settings are written every frame by the game's environment
-- manager into its own component (BlueprotocolEnvMgr.envVolumeProxy_.
-- weatherParamsVolume_); that's where their real current values are.
local function envWeatherComponent()
  local ok, comp = pcall(function()
    local mgrT = typeof('BlueprotocolEnvMgr')
    local mgr = tolua.getmethod(typeof('UnityEngine.Object'), 'FindObjectOfType', typeof('System.Type')):Call(mgrT)
    if mgr == nil then return nil end
    local R = require 'ext.utils.reflection'
    local proxy = R.GetNonPublicField(mgrT, 'envVolumeProxy_'):GetValue(mgr)
    if proxy == nil then return nil end
    return tolua.getfield(typeof('BlueprotocolEnvMgr+BlueprotocolEnvVolumeProxy'), 'weatherParamsVolume_'):Get(proxy)
  end)
  if ok then return comp end
  plog.log("effects: can't reach the environment manager: %s", tostring(comp))
end

-- ask the environment system to re-apply the weather at the current time
-- (undoes anything it picked up from our overrides)
function M.ResyncWeather()
  local ok, err = pcall(function()
    local env = BlueprotocolEnvInterface.instance
    env:SetCurWeatherTime24(env:GetCurWeatherTime24(), true)
  end)
  if not ok then
    ok, err = pcall(function()
      local t = typeof('BlueprotocolEnvInterface')
      local env = tolua.getproperty(t, 'instance'):Get(nil, nil)
      local now = tolua.getmethod(t, 'GetCurWeatherTime24'):Call(env)
      tolua.getmethod(t, 'SetCurWeatherTime24', typeof('System.Single'), typeof('System.Boolean')):Call(env, now, true)
    end)
  end
  if not ok then plog.log("effects: weather re-sync failed: %s", tostring(err)) end
  return ok
end

-- the stack the pipeline blends into (the game's current effective values)
local function currentStack()
  local vm = tolua.getproperty(VolumeManagerT, 'instance'):Get(nil, nil)
  return tolua.getproperty(VolumeManagerT, 'stack'):Get(vm, nil)
end

-- copy the layer of one of the scene's global volumes, so ours is in the
-- camera's volume layer mask
local function sceneVolumeLayer()
  local ok, layer = pcall(function()
    local arr = tolua.getmethod(typeof('UnityEngine.Object'), 'FindObjectsOfType', typeof('System.Type')):Call(VolumeT)
    local isGlobal = tolua.getproperty(VolumeT, 'isGlobal')
    for k = 0, arr.Length - 1 do
      local v = arr[k]
      if isGlobal:Get(v, nil) then return v.gameObject.layer end
    end
  end)
  return ok and layer or nil
end

local function makeHandle(comp, compT, field)
  local p = tolua.getfield(compT, field):Get(comp)
  local pt = p:GetType()
  local h = {
    param = p,
    value = tolua.getproperty(pt, 'value'),
    override = tolua.getproperty(pt, 'overrideState'),
  }
  pcall(function() h.min = tolua.getfield(pt, 'min'):Get(p) end)
  pcall(function() h.max = tolua.getfield(pt, 'max'):Get(p) end)
  return h
end

-- create the volume and look up every parameter (once)
function Fx:Ensure()
  if self.ready then return true end
  if self.failed then return false end
  if not (VolumeT and VolumeProfileT and VolumeManagerT and VolumeStackT) then
    plog.log("effects: Unity's Volume types not found (Unity.RenderPipelines.Core.Runtime not loaded?)")
    self.failed = true
    return false
  end
  local ok, err = pcall(function()
    local go = UnityEngine.GameObject.New("PoserFxVolume")
    go:SetActive(false)
    self.go = go
    local layer = sceneVolumeLayer()
    if layer then go.layer = layer end
    local vol = go:AddComponent(VolumeT)
    tolua.getproperty(VolumeT, 'isGlobal'):Set(vol, true, nil)
    tolua.getfield(VolumeT, 'priority'):Set(vol, 100000)
    tolua.getfield(VolumeT, 'weight'):Set(vol, 1)
    local profile = tolua.getmethod(typeof('UnityEngine.ScriptableObject'), 'CreateInstance', typeof('System.Type')):Call(VolumeProfileT)
    self.profile = profile
    local add = tolua.getmethod(VolumeProfileT, 'Add', typeof('System.Type'), typeof('System.Boolean'))
    local stack = nil
    pcall(function() stack = currentStack() end)
    local getComp = tolua.getmethod(VolumeStackT, 'GetComponent', typeof('System.Type'))
    local comps = {}  -- type name -> component (shared by effects of the same type)
    local envComp = envWeatherComponent()
    plog.log("effects: environment weather component %s", envComp ~= nil and "found" or "not found (using the volume stack)")
    for _, e in ipairs(self.effects) do
      local def = e.def
      local t = safeType(def.type)
      if t == nil then
        plog.log("effects: %s (%s) not found in this build", def.label, def.type)
      else
        local cok, cerr = pcall(function()
          local comp = comps[def.type]
          if not comp then
            comp = add:Call(profile, t, false)
            comps[def.type] = comp
          end
          local fields = {}
          for _, prm in ipairs(def.params) do fields[prm.f] = true end
          for f in pairs(def.off or {}) do fields[f] = true end
          for f in pairs(def.on or {}) do fields[f] = true end
          -- a field missing from this build only loses its own row
          local missing = {}
          for f in pairs(fields) do
            local hok, h = pcall(makeHandle, comp, t, f)
            if hok and h then
              e.handles[f] = h
              pcall(function() h.override:Set(h.param, false, nil) end)
            else
              missing[#missing + 1] = f
            end
          end
          if #missing > 0 then
            table.sort(missing)
            plog.log("effects: %s: not in this build: %s", def.label, table.concat(missing, ", "))
          end
          local any = false
          for _, prm in ipairs(def.params) do if e.handles[prm.f] then any = true end end
          if not any then error("none of its settings exist") end
          -- the game's current values, to start the sliders from: the weather
          -- settings from the environment manager's component, the rest from
          -- the blended stack
          local sc
          if def.type == WEATHER and envComp ~= nil then
            sc = envComp
          elseif stack then
            sc = getComp:Call(stack, t)
          end
          if def.type == WEATHER and envComp ~= nil and stack and not self.compareLogged then
            self.compareLogged = true
            pcall(function()
              local stc = getComp:Call(stack, t)
              local parts = {}
              for _, f in ipairs({"ZenithColor", "SkyColor", "SunDiskColor", "sunIntensity", "CloudsSaturation"}) do
                local a = makeHandle(envComp, t, f)
                local b = makeHandle(stc, t, f)
                local function fmtv(v)
                  if type(v) == "number" then return string.format("%.3f", v) end
                  local ok2, str = pcall(function() return string.format("(%.3f, %.3f, %.3f)", v.r, v.g, v.b) end)
                  return ok2 and str or tostring(v)
                end
                parts[#parts + 1] = string.format("%s env=%s stack=%s", f, fmtv(a.value:Get(a.param, nil)), fmtv(b.value:Get(b.param, nil)))
              end
              plog.log("effects: weather values: %s", table.concat(parts, "; "))
            end)
          end
          do
            if sc then
              e.gameHandles = {}
              for _, prm in ipairs(def.params) do
                pcall(function() e.gameHandles[prm.f] = makeHandle(sc, t, prm.f) end)
              end
            end
          end
          e.available = true
          for _, prm in ipairs(def.params) do self:GameValue(e, prm.f) end
        end)
        if not cok then plog.log("effects: can't set up %s: %s", def.label, tostring(cerr)) end
      end
    end
    tolua.getfield(VolumeT, 'sharedProfile'):Set(vol, profile)
    go:SetActive(true)  -- OnEnable registers the volume
  end)
  if not ok then
    plog.log("effects: volume setup failed: %s", tostring(err))
    self.failed = true
    return false
  end
  self.ready = true
  plog.log("effects: override volume ready")
  return true
end

function Fx:Effect(id) return self.byId[id] end

-- slider range of a row (sub: colour channel 1..3, or "yaw"/"pitch")
function Fx:Range(e, f, sub)
  local prm = paramDef(e.def, f)
  if not prm then return 0, 1 end
  local kind = prm.kind or "float"
  if kind == "color" then return 0, prm.max or 1 end
  if kind == "dir" then
    if sub == "pitch" then return -89, 89 end
    return -180, 180
  end
  local h = e.handles[f]
  local lo = prm.min or (h and h.min)
  local hi = prm.max or (h and h.max)
  if lo == nil or hi == nil then
    -- unbounded game float: a range around the game's value, fixed once so
    -- the slider doesn't rescale while it's dragged
    e.ranges = e.ranges or {}
    local r = e.ranges[f]
    if not r then
      local g = e.gameCache and e.gameCache[f]
      if type(g) ~= "number" then g = 1 end
      local span = math.max(1, math.abs(g) * 3)
      r = {g < 0 and -span or 0, span}
      e.ranges[f] = r
    end
    lo, hi = lo or r[1], hi or r[2]
  end
  if hi <= lo then hi = lo + 1 end
  return lo, hi
end

-- The game's own value (number / colour / direction). The blended stack
-- includes our overrides, so it's only read (and remembered) while this
-- effect is left to the game.
function Fx:GameValue(e, f)
  e.gameCache = e.gameCache or {}
  local h = e.gameHandles and e.gameHandles[f]
  if h and (e.mode == "game" or (e.mode == "custom" and not e.touched[f])) then
    local prm = paramDef(e.def, f)
    local ok, v = pcall(function() return h.value:Get(h.param, nil) end)
    if ok then
      local lv = fromUnity(prm and prm.kind or "float", v)
      if lv ~= nil then e.gameCache[f] = lv end
    end
  end
  return copy(e.gameCache[f])
end

-- full value (number / {r,g,b,a} / {x,y,z}) in effect now
function Fx:FullValue(e, f)
  if e.mode == "custom" and e.touched[f] and e.values[f] ~= nil then return copy(e.values[f]) end
  if e.mode == "off" and e.def.off and e.def.off[f] ~= nil then return e.def.off[f] end
  local v = self:GameValue(e, f)
  if v ~= nil then return v end
  local prm = paramDef(e.def, f)
  local kind = prm and prm.kind or "float"
  local h = e.handles[f]
  if h then
    local ok, dv = pcall(function() return h.value:Get(h.param, nil) end)
    if ok then
      local lv = fromUnity(kind, dv)
      if lv ~= nil then return lv end
    end
  end
  if kind == "color" then return {r = 1, g = 1, b = 1, a = 1} end
  if kind == "dir" then return {x = 0, y = -0.5, z = 0.8} end
  return 0
end

local CH = {"r", "g", "b"}

-- what one slider shows
function Fx:Value(e, f, sub)
  local v = self:FullValue(e, f)
  local prm = paramDef(e.def, f)
  local kind = prm and prm.kind or "float"
  if kind == "color" then return type(v) == "table" and v[CH[sub or 1]] or 0 end
  if kind == "dir" then
    if type(v) ~= "table" then return 0 end
    local yaw, pitch = dirAngles(v)
    return sub == "pitch" and pitch or yaw
  end
  return type(v) == "number" and v or 0
end

local function setParam(h, value, override)
  if value ~= nil then h.value:Set(h.param, value, nil) end
  h.override:Set(h.param, override, nil)
end

function Fx:Apply(e)
  if not e.available then return end
  local ok, err = pcall(function()
    for f, h in pairs(e.handles) do setParam(h, nil, false) end
    if e.mode == "off" then
      for f, v in pairs(e.def.off or {}) do
        if e.handles[f] then setParam(e.handles[f], v, true) end
      end
    elseif e.mode == "custom" then
      for _, prm in ipairs(e.def.params) do
        local v = e.values[prm.f]
        if v ~= nil and e.touched[prm.f] and e.handles[prm.f] then
          setParam(e.handles[prm.f], toUnity(prm.kind or "float", v), true)
        end
      end
      for f, v in pairs(e.def.on or {}) do
        if e.handles[f] then setParam(e.handles[f], v, true) end
      end
    end
  end)
  if not ok then plog.log("effects: applying %s failed: %s", e.def.label, tostring(err)) end
end

function Fx:SetMode(e, mode)
  if not (e.available or self:Ensure() and e.available) then return end
  if mode == "off" and not e.def.off then return end
  if mode == "custom" then
    -- start from what's on screen now
    for _, prm in ipairs(e.def.params) do
      if e.values[prm.f] == nil then
        local v = self:GameValue(e, prm.f)
        if v == nil then v = self:FullValue(e, prm.f) end
        e.values[prm.f] = v
      end
    end
  end
  e.mode = mode
  self:Apply(e)
end

-- set one slider (sub: colour channel 1..3, or "yaw"/"pitch")
function Fx:HasParam(e, f) return e.available and e.handles[f] ~= nil end
function Fx:Touched(e, f) return e.mode == "custom" and e.touched[f] == true end

function Fx:SetValue(e, f, v, sub)
  if not e.available or not e.handles[f] then return end
  if e.mode ~= "custom" then self:SetMode(e, "custom") end
  local lo, hi = self:Range(e, f, sub)
  v = math.max(lo, math.min(hi, v))
  local prm = paramDef(e.def, f)
  local kind = prm and prm.kind or "float"
  if kind == "color" then
    local c = copy(e.values[f]) or {r = 1, g = 1, b = 1, a = 1}
    c[CH[sub or 1]] = v
    e.values[f] = c
  elseif kind == "dir" then
    local cur = e.values[f] or {x = 0, y = -0.5, z = 0.8}
    local yaw, pitch = dirAngles(cur)
    if sub == "pitch" then pitch = v else yaw = v end
    e.values[f] = anglesDir(yaw, pitch)
  else
    e.values[f] = v
  end
  e.touched[f] = true
  self:Apply(e)
end

function Fx:ResetAll()
  for _, e in ipairs(self.effects) do
    e.mode = "game"
    e.values = {}
    e.touched = {}
    self:Apply(e)
  end
  M.ResyncWeather()
end

-- presets: {effects = {id = {mode, values}}}
function Fx:Serialize()
  local out = {}
  for _, e in ipairs(self.effects) do
    if e.mode ~= "game" then
      local vals = {}
      for f, v in pairs(e.values) do
        if e.touched[f] then vals[f] = copy(v) end
      end
      out[e.def.id] = {mode = e.mode, values = vals}
    end
  end
  return out
end

function Fx:Deserialize(data)
  if type(data) ~= "table" then return end
  self:Ensure()
  for _, e in ipairs(self.effects) do
    local d = data[e.def.id]
    e.values = {}
    e.touched = {}
    if type(d) == "table" and e.available then
      for f, v in pairs(d.values or {}) do
        local prm = paramDef(e.def, f)
        if prm then
          local kind = prm.kind or "float"
          if (kind == "float" and type(v) == "number")
              or (kind == "color" and type(v) == "table" and type(v.r) == "number")
              or (kind == "dir" and type(v) == "table" and type(v.x) == "number") then
            e.values[f] = copy(v)
            e.touched[f] = true
          end
        end
      end
      local mode = d.mode
      if mode == "off" and not e.def.off then mode = "game" end
      if mode ~= "off" and mode ~= "custom" then mode = "game" end
      self:SetMode(e, mode)
    else
      e.mode = "game"
      self:Apply(e)
    end
  end
end

function Fx:Destroy()
  local had = self.go ~= nil
  if self.go then pcall(UnityEngine.Object.Destroy, self.go) end
  if self.profile then pcall(UnityEngine.Object.Destroy, self.profile) end
  self.go, self.profile = nil, nil
  self.ready = false
  if had then M.ResyncWeather() end
end

return M
