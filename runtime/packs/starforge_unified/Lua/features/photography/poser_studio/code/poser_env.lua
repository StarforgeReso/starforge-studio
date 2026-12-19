-- Time of day and weather for photos and timelines.
--
-- Time: the game's 0-24 h clock (Z.LuaBridge.SetCurWeatherTime, the call its
-- own photo-mode time slider uses). While we hold it, the server's clock is
-- switched off (SetWeatherIsUpdateFromServer(false)); letting go switches it
-- back the way it was.
--
-- Weather: a map has its own weather presets (usually one:
-- BlueprotocolEnvRecordCom.envRecordData, ScriptableObjects of plain values:
-- sun, sky, fog, clouds, ground rain ripples...). On top of those come
-- "looks": the same values saved to a file, so a map's weather can be taken
-- to another map and edited (rain on/off etc.). A look is played by copying
-- the map's preset (Object.Instantiate) and overwriting it with the look's
-- values; any two entries are blended with UpdateEnvConfig(from, to, amount),
-- the overload that takes the configs themselves. Letting go hands the
-- weather back to the scene (ResumeWeatherStateFromSceneAttr).
--
-- Animation: time keys {t, h} and weather keys {t, w = entry name} on the
-- timeline (timeline seconds, like camera keys). Time runs at a steady rate
-- between keys, the short way round the clock (22:00 -> 02:00 goes through
-- midnight); weather eases from one key's entry to the next's.
--
-- Sampling is pure Lua (testable offline); game calls go through M.io.

local plog = require 'ext.camera.poser_log'
pcall(tolua.loadassembly, 'Panda.BlueprotocolEnv')

local M = {}

------------------------------------------------------------------------------
-- keys (pure)
------------------------------------------------------------------------------

local function smooth(u) return u * u * (3 - 2 * u) end

function M.Wrap(h)
  h = h % 24
  if h < 0 then h = h + 24 end
  return h
end

-- the step from a to b on the clock: (-12, 12]
function M.ClockStep(a, b)
  local d = M.Wrap(b - a)
  if d > 12 then d = d - 24 end
  return d
end

local function sortKeys(keys) table.sort(keys, function(a, b) return a.t < b.t end) end
M.Sort = sortKeys

-- clock hour at timeline time t, or nil without keys
function M.TimeAt(keys, t)
  local n = #keys
  if n == 0 then return nil end
  if t <= keys[1].t then return M.Wrap(keys[1].h) end
  if t >= keys[n].t then return M.Wrap(keys[n].h) end
  for i = 1, n - 1 do
    local a, b = keys[i], keys[i + 1]
    if t < b.t then
      local span = b.t - a.t
      local u = span > 0 and (t - a.t) / span or 1
      return M.Wrap(a.h + M.ClockStep(a.h, b.h) * u)
    end
  end
  return M.Wrap(keys[n].h)
end

-- weather at timeline time t: from, to, amount (0 = all "from"); nil without keys
function M.WeatherAt(keys, t)
  local n = #keys
  if n == 0 then return nil end
  if t <= keys[1].t then return keys[1].w, keys[1].w, 0 end
  if t >= keys[n].t then return keys[n].w, keys[n].w, 0 end
  for i = 1, n - 1 do
    local a, b = keys[i], keys[i + 1]
    if t < b.t then
      if a.w == b.w then return a.w, a.w, 0 end
      local span = b.t - a.t
      local u = span > 0 and (t - a.t) / span or 1
      return a.w, b.w, smooth(u)
    end
  end
  return keys[n].w, keys[n].w, 0
end

-- set or add the key at t (within tol); fields copied from `values`
function M.SetKey(keys, t, values, tol)
  for _, k in ipairs(keys) do
    if math.abs(k.t - t) <= (tol or 1e-4) then
      for f, v in pairs(values) do k[f] = v end
      return k
    end
  end
  local k = {t = t}
  for f, v in pairs(values) do k[f] = v end
  keys[#keys + 1] = k
  sortKeys(keys)
  return k
end

-- index of the key nearest t within tol
function M.KeyNear(keys, t, tol)
  local best, bd
  for i, k in ipairs(keys) do
    local d = math.abs(k.t - t)
    if d <= tol and (not bd or d < bd) then best, bd = i, d end
  end
  return best
end

-- previous / next key time from t
function M.Step(keys, t, dir, eps)
  eps = eps or 1e-3
  if dir < 0 then
    for i = #keys, 1, -1 do if keys[i].t < t - eps then return keys[i].t end end
  else
    for _, k in ipairs(keys) do if k.t > t + eps then return k.t end end
  end
end

-- keys for a file / from a file. Weather keys are by name, so another map
-- (or a changed list) can still find them.
function M.SerializeKeys(env)
  local out = {time = {}, weather = {}}
  for _, k in ipairs(env.timeKeys) do out.time[#out.time + 1] = {t = k.t, h = k.h} end
  for _, k in ipairs(env.weatherKeys) do out.weather[#out.weather + 1] = {t = k.t, name = k.w} end
  return out
end

-- an entry name from a saved name, or (old files) a map preset index
function M.Resolve(name, w, names)
  if not names then return nil end
  if type(name) == "string" then
    for _, n in ipairs(names) do if n == name then return n end end
  end
  if type(w) == "number" and w >= 0 and names[math.floor(w) + 1] then return names[math.floor(w) + 1] end
end

function M.CleanKeys(data, names)
  local time, weather, lost = {}, {}, 0
  data = type(data) == "table" and data or {}
  for _, k in ipairs(type(data.time) == "table" and data.time or {}) do
    if type(k) == "table" and type(k.t) == "number" and type(k.h) == "number" then
      time[#time + 1] = {t = math.max(0, k.t), h = M.Wrap(k.h)}
    end
  end
  for _, k in ipairs(type(data.weather) == "table" and data.weather or {}) do
    if type(k) == "table" and type(k.t) == "number" then
      local w = M.Resolve(k.name, k.w, names)
      if w then
        weather[#weather + 1] = {t = math.max(0, k.t), w = w}
      else
        lost = lost + 1
      end
    end
  end
  sortKeys(time); sortKeys(weather)
  return time, weather, lost
end

-- "Env_Sunny_Day" style names: drop the part every name shares
function M.ShortNames(names)
  local out = {}
  if #names == 0 then return out end
  local prefix = names[1]
  for _, n in ipairs(names) do
    local k = 0
    while k < #prefix and k < #n and prefix:sub(k + 1, k + 1) == n:sub(k + 1, k + 1) do k = k + 1 end
    prefix = prefix:sub(1, k)
  end
  -- cut at a separator so "Rain" / "Rainbow" keep their whole word
  local cut = #names > 1 and (prefix:match("^(.*[_%-%s%.])") or "") or ""
  for i, n in ipairs(names) do
    local s = n:sub(#cut + 1)
    out[i] = s ~= "" and s or n
  end
  return out
end

function M.Clock(h)
  h = M.Wrap(h)
  local hh = math.floor(h)
  local mm = math.floor((h - hh) * 60 + 0.5)
  if mm == 60 then hh, mm = (hh + 1) % 24, 0 end
  return string.format("%02d:%02d", hh, mm)
end

------------------------------------------------------------------------------
-- looks (pure): the preset's fields
------------------------------------------------------------------------------

-- kind:name; f float, b bool, i int, c Color, v3/v4 Vector3/4, t texture (by
-- name); "m" in front: only on the moon presets (BlueprotocolEnvRecordWithMoonConfig).
-- Left out: what belongs to the map itself (rain height map and its bounds,
-- latitude / longitude, light group, home cubemap).
local FIELD_SPEC = [[
  f:matExposure f:stageSahdowThreshold f:stageShadowDistance f:stageShadowNearWeight f:stageShadowFarWeight
  f:sunIntensity f:sunShadowStrength f:lensflareIntensity f:lensflareScale f:roughnessOffset f:specularOffset
  c:lightColor c:weatherRimColor f:oceanSpecularAttenuation f:waterSpecularAttenuation f:oceanSpecularGlossness
  c:quadPC_FogColor c:quadPC_oceanFoamColor c:parallaxFogLightColor c:parallaxFogDarkColor c:skyColor
  f:skyIntensity c:emissionInt c:aoColor c:plantShadowColor v3:stageShadowNearColorHSV
  v3:stageShadowFarColorHSV c:reflectionFallbackColor b:EnableRain c:RainColor f:RainScale f:RainSpeed
  f:RainContrast f:RainDev f:NormalBlendMin f:NormalBlendMax f:NormalBlendIntensity t:NoiseNormalMap
  f:NoiseNormaIntensity f:NoiseNormaTiling b:EnableSplash t:SplashTexture f:Splash_Intensity f:Splash_UVTiling
  b:EnablePostRain t:PostRainTexture t:Splash2Texture f:GradientOffset_EdgeBlur f:GradientOffset_Threshold
  f:Param f:Param1_FlowValue f:Param2_FlowValue f:Param_1 f:Param_5 f:Param_6 v4:Flow_Param1 v4:Flow_Param2
  f:fogDensity f:fogHeightFallOff f:fogHeight f:fogDensitySecond f:fogHeightFalloffSecond f:fogHeightSecond
  f:fogMaxOpacitySecond c:fogInscatteringColor f:fogMaxOpacity f:startDistance
  f:directionalInscatteringExponent f:directionalInscatteringStartDistance c:directionalInscatteringColor
  f:fogDistanceStart f:fogDistanceRange f:fogDistanceDensity f:fogDistanceGradient f:fogDistanceScreenGradient
  c:fogDistanceInscatteringColor f:mobileDistanceFogStart f:mobileDistanceExp c:mobileDistanceFogColor
  f:mobileSkyFogDensity f:mobileSkyFogExp f:PrimaryLightTransition f:SkyDarkening c:ZenithColor c:SkyColor
  f:HorizonBrightness f:HorizonAreaContrast f:HorizonReduceShadowSide f:SunSideHardness f:SunSideRadius
  f:SunSideBrightness f:SunLightAreaHardnessCurve f:SunLightAreaRadius f:SunLigthAreaMaskDistortionScale
  c:ShadowSideColor f:ShadowSideHardness f:ShadiwSideRadius c:SunDiskColor f:DaytimeNight f:SkySphereContrast
  f:MoonOpacity c:CloudColorFront c:CloudColorMiddle c:CloudColorShadow f:CloudsBrightnessSunSide
  f:CloudsSaturation f:MoonLightAreaMaskDistortionScale f:SunMoonLightBrightness f:VertexNormalFlipTiming
  f:CloudShadingStepBalanceSunSide f:CloudShadingStepBalanceShadowSide f:CloudShadingContrastShadowSide
  f:SunDiskBrightness c:SkyBottom f:SkyBottomAreaContrast c:HorizonColorHigh c:HorizonColorLow
  c:HorizonColorMiddle f:HorizonColorShift f:HorizonAddSunSide f:SkyBottomReduceShadowSide c:SunSideColorInside
  c:SunSideOutSide f:RingBrightness f:SkyColorRefrectionAreaContrast f:SkyColorRefrectionScale
  f:vignetteCenterStart f:vignetteCenterRange f:vignetteTopRotateSensitivity f:vignetteTopWrap
  f:vignetteTopCrossParam f:vignetteTopRangeStart f:vignetteTopRangeEnd f:vignetteBottomRotateSensitivity
  f:vignetteBottomWrap f:vignetteBottomCrossParam f:vignetteBottomRangeStart f:vignetteBottomRangeEnd
  f:vignetteBottomBlendMethod c:vignetteTopFrontColor c:vignetteTopBackColor c:vignetteBottomFrontColor
  c:vignetteBottomBackColor f:cloudShadowSpeedX f:cloudShadowSpeedY f:cloudShadowScale f:cloudShadowIntensity
  f:cloudShadowContrast f:cloudShadowBottomUp f:cloudShadowBlendContrast f:cloudShadowBlendDistance
  f:cloudShadowNoiseStrength f:cloudShadowNoiseScale f:cloudShadowNoiseSpeedX f:cloudShadowNoiseSpeedY
  f:creatureSunlightColorIntensity c:creatureSunLightColor f:creatureSunlight_LowLightIntensity
  f:creatureSunlight_ToonIntensityScale f:creatureSunlight_ToonSaturationScale f:creatureSkylightColorIntensity
  c:creatureSkyLightColor f:creatureSkyight_LowLightIntensity f:creatureSkylight_ToonIntensityScale
  f:creatureSkylight_ToonSaturationScale f:creaturePointlightColorIntensity f:ColorGradingGreyScale
  f:LightingTime f:CrossTime f:lutCrossTime t:lut t:lutPc f:CloudSOpacity f:CloudZOpacity f:CloudHOpacity
  f:RingOpacity b:enableSkyOverrideKey t:skyOverrideTexture01 t:skyOverrideTexture02 c:skyOverrideColor1
  c:skyOverrideColor2 f:skyOverrideCross f:skyOverrideDensity b:enableRollSpeedLerp f:skyOverrideRollSpeed
  c:Atmosphere_Color_Mult c:Atmosphere_Color_Lerp f:WindSpeed_CloudZ f:Clouds_Brightness_SunSide
  f:CloudS_ShiftU f:CloudS_ShiftU_AnimetionSpeed b:EnableLoopData b:EnableRimData f:RL_Threshold f:RL_Intensity
  f:RL_BaseReflectFraction f:RL_GroundAttenuation f:RL_BacklightAttenuation f:RL_ZenithAttenuation
  f:RL_Exponent c:RL_LightColor t:LineBaseTex c:LineColor c:LineRimColor v4:LinePointParams f:LineRollSpeed
  f:LineDistanceScale f:LineHorizontalOffset f:LineDistanceOffset f:LineContrast f:LineIntensity
  f:LineCrossStart f:LineCrossRange t:LineSubTex c:LineSubColor f:LineSubRollSpeed t:LineNoiseTex
  f:LineNoiseScale f:LineNoiseIntensity v4:LineNoiseSpeed b:UseSkyCrack b:UseSkyCrackWsUv mt:MoonTexture
  mf:MoonBrightnessMulti mf:MoonRadius mf:MoonHardness mf:MoonCloudShieldScale mc:MoonDiscColor
  mc:MoonHaloColor mf:MoonHaloRadius mf:MoonHaloBrightness mf:MoonHaloDistortionScale mc:MoonColorCloud
  mf:MoonLightAreaHardness mf:MoonLightAreaRadius mf:MoonLightDistortionDirectionU
  mf:MoonLightDistortionDirectionV mf:MoonSideHardness mf:MoonSideRadius mf:CloudsBrightnessMoonSide
  mf:SunMoonLightSaturation mf:SunMoonLightNarrowness mf:SunMoonLightTranslucentAdjustH
  mf:SunMoonLightTranslucentAdjustZ mf:SunMoonLightCoverMaskContrastH mf:SunMoonLightCoverMaskContrastZ
  mf:SunMoonColorReflectionScale mf:MoonGroup mf:MoonLightGroup mf:MoonSideGroup mf:SunMoonLightGroup
]]

M.FIELDS, M.FIELD = {}, {}
for kind, name in FIELD_SPEC:gmatch("(%w+):([%w_]+)") do
  local moon = kind:sub(1, 1) == "m"
  local f = {name = name, kind = moon and kind:sub(2) or kind, moon = moon}
  M.FIELDS[#M.FIELDS + 1] = f
  M.FIELD[name] = f
end

local VEC_N = {c = 4, v3 = 3, v4 = 4}

-- a value of `kind` from a file (nil if it isn't one)
function M.CleanValue(kind, v)
  if kind == "f" then
    if type(v) == "number" and v == v then return v end
    return nil
  end
  if kind == "i" then
    if type(v) == "number" and v == v then return math.floor(v) end
    return nil
  end
  if kind == "b" then
    if type(v) == "boolean" then return v end
    return nil
  end
  if kind == "t" then
    if type(v) == "string" and v ~= "" then return v end
    return nil
  end
  local n = VEC_N[kind]
  if n and type(v) == "table" then
    local out = {}
    for i = 1, n do
      if type(v[i]) ~= "number" then return nil end
      out[i] = v[i]
    end
    return out
  end
end

local function copyValue(v)
  if type(v) ~= "table" then return v end
  local o = {}
  for i, x in ipairs(v) do o[i] = x end
  return o
end
M.CopyValue = copyValue

-- a look from a file / a saved timeline (nil if there's nothing usable)
function M.CleanLook(d)
  if type(d) ~= "table" or type(d.name) ~= "string" or d.name == "" then return nil end
  local look = {name = d.name, from = type(d.from) == "string" and d.from or nil, values = {}, tex = {}}
  local n = 0
  for name, v in pairs(type(d.values) == "table" and d.values or {}) do
    local f = M.FIELD[name]
    if f and f.kind ~= "t" then
      local cv = M.CleanValue(f.kind, v)
      if cv ~= nil then look.values[name] = cv; n = n + 1 end
    end
  end
  for name, v in pairs(type(d.tex) == "table" and d.tex or {}) do
    local f = M.FIELD[name]
    if f and f.kind == "t" and M.CleanValue("t", v) then look.tex[name] = v end
  end
  if n == 0 then return nil end
  return look
end

-- what goes in a file
function M.LookData(look)
  local values, tex = {}, {}
  for k, v in pairs(look.values) do values[k] = copyValue(v) end
  for k, v in pairs(look.tex or {}) do tex[k] = v end
  return {kind = "poser-look", version = 1, name = look.name, from = look.from, values = values, tex = tex}
end

-- the Rain & sky tab's rows. Ranges are guesses; a value already beyond
-- one widens it (M.Range).
M.EDIT = {
  {head = "Rain (ground ripples)", toggle = "EnableRain"},
  {f = "RainColor", label = "Colour", max = 2},
  {f = "RainScale", label = "Ripple size", max = 2},
  {f = "RainSpeed", label = "Ripple speed", max = 2},
  {f = "RainContrast", label = "Contrast", max = 2},
  {f = "NormalBlendIntensity", label = "Wetness", max = 1},
  {head = "Splashes", toggle = "EnableSplash"},
  {f = "Splash_Intensity", label = "Intensity", max = 2},
  {head = "Post rain", toggle = "EnablePostRain"},
  {head = "Sky & fog"},
  {f = "skyIntensity", label = "Sky light", max = 2},
  {f = "sunIntensity", label = "Sun light", max = 3},
  {f = "fogDensity", label = "Fog density", max = 0.1},
  {f = "fogInscatteringColor", label = "Fog colour", max = 2},
}

-- slider range for an edit row given the value the look started from
function M.Range(row, base)
  local m = 0
  if type(base) == "number" then m = math.abs(base)
  elseif type(base) == "table" then for i = 1, 3 do m = math.max(m, math.abs(base[i] or 0)) end end
  return 0, math.max(row.max or 1, m * 2)
end

-- a name not taken yet ("Custom", "Custom 2", ...)
function M.FreeName(base, taken)
  if not taken[base] then return base end
  local i = 2
  while taken[base .. " " .. i] do i = i + 1 end
  return base .. " " .. i
end

------------------------------------------------------------------------------
-- game calls
------------------------------------------------------------------------------

local io_ = {}
M.io = io_

local function bridge() return Z and Z.LuaBridge end

function io_.GetTime()
  local b = bridge()
  local v = b and b.GetCurWeatherTime24()
  return tonumber(v)
end

function io_.SetTime(h) bridge().SetCurWeatherTime(h) end

function io_.GetServerUpdate()
  local b = bridge()
  return b.GetWeatherIsUpdateFromServer()
end

function io_.SetServerUpdate(on) bridge().SetWeatherIsUpdateFromServer(on == true) end

local EnvIfT, RecordT
local function types()
  if not EnvIfT then
    EnvIfT = typeof('BlueprotocolEnvInterface')
    RecordT = typeof('BlueprotocolEnvRecordCom')
  end
  return EnvIfT, RecordT
end

local function recordCom()
  local ifT, recT = types()
  local env = tolua.getproperty(ifT, 'instance'):Get(nil, nil)
  if env == nil then return nil end
  return tolua.getproperty(ifT, 'EnvRecord'):Get(env, nil), recT
end

-- the map's presets: {{name, obj}}
function io_.Presets()
  local rec, recT = recordCom()
  if rec == nil then return {} end
  local arr = tolua.getfield(recT, 'envRecordData'):Get(rec)
  local out = {}
  if arr == nil then return out end
  local n = arr.Length
  for i = 0, n - 1 do
    local cfg = arr:GetValue(i)
    local name = cfg ~= nil and tostring(cfg.name) or ""
    out[#out + 1] = {name = name ~= "" and name or ("Weather " .. (i + 1)), obj = cfg}
  end
  return out
end

function io_.CurrentWeather()
  local rec, recT = recordCom()
  if rec == nil then return nil end
  local R = require 'ext.utils.reflection'
  return tonumber(R.GetNonPublicField(recT, 'curEnvDataIndex_'):GetValue(rec))
end

local blendI, blendC
function io_.BlendWeather(a, b, u)
  local rec, recT = recordCom()
  if rec == nil then error("no weather in this scene") end
  blendI = blendI or tolua.getmethod(recT, 'UpdateEnvConfig', typeof('System.Int32'), typeof('System.Int32'),
    typeof('System.Single'), typeof('System.Boolean'))
  blendI:Call(rec, a, b, u, false)
end

-- blend two config objects (map presets or our copies)
function io_.BlendConfigs(a, b, u)
  local rec, recT = recordCom()
  if rec == nil then error("no weather in this scene") end
  local cfgT = typeof('BlueprotocolEnvRecordConfig')
  blendC = blendC or tolua.getmethod(recT, 'UpdateEnvConfig', cfgT, cfgT, typeof('System.Single'), typeof('System.Boolean'))
  blendC:Call(rec, a, b, u, false)
end

function io_.ChangeWeather(i) Panda.ZGame.ZEventParser.ChangeWeatherByIndex(i) end

function io_.ResumeWeather() Panda.ZGame.ZEventParser.ResumeWeatherStateFromSceneAttr() end

-- fields through reflection (the types aren't wrapped)
local fieldCache = {}
local function fieldOf(f)
  local fi = fieldCache[f.name]
  if fi == nil then
    fi = false
    local names = f.moon and {'BlueprotocolEnvRecordWithMoonConfig'}
      or {'BlueprotocolEnvRecordConfig', 'BlueprotocolEnvMgr+BlueprotocolEnvConfig'}
    for _, tn in ipairs(names) do
      local ok, r = pcall(function() return tolua.getfield(typeof(tn), f.name) end)
      if ok and r then fi = r; break end
    end
    fieldCache[f.name] = fi
  end
  return fi or nil
end

local function fromUnity(kind, v)
  if kind == "f" or kind == "i" then return tonumber(v) end
  if kind == "b" then return v == true end
  if kind == "c" then return {v.r, v.g, v.b, v.a} end
  if kind == "v3" then return {v.x, v.y, v.z} end
  if kind == "v4" then return {v.x, v.y, v.z, v.w} end
  if kind == "t" then
    if v == nil then return nil end
    local n = tostring(v.name)
    return n ~= "" and n or nil
  end
end

local function toUnity(kind, v)
  if kind == "c" then return Color.New(v[1], v[2], v[3], v[4]) end
  if kind == "v3" then return Vector3.New(v[1], v[2], v[3]) end
  if kind == "v4" then return Vector4.New(v[1], v[2], v[3], v[4]) end
  if kind == "i" then return math.floor(v) end
  return v
end

-- all of a config's values: values, textures by name
function io_.ReadConfig(obj)
  local values, tex = {}, {}
  for _, f in ipairs(M.FIELDS) do
    local fi = fieldOf(f)
    if fi then
      local ok, v = pcall(function() return fromUnity(f.kind, fi:Get(obj)) end)
      if ok and v ~= nil then
        if f.kind == "t" then tex[f.name] = v else values[f.name] = v end
      end
    end
  end
  return values, tex
end

function io_.SetField(obj, name, value)
  local f = M.FIELD[name]
  local fi = f and fieldOf(f)
  if not fi then error("no field " .. tostring(name)) end
  fi:Set(obj, toUnity(f.kind, value))
end

-- textures by name, among the ones loaded right now
local texByName
function io_.ForgetTextures() texByName = nil end
function io_.FindTexture(name)
  if texByName == nil then
    texByName = {}
    local all = tolua.getmethod(typeof('UnityEngine.Resources'), 'FindObjectsOfTypeAll', typeof('System.Type'))
      :Call(typeof('UnityEngine.Texture'))
    for i = 0, all.Length - 1 do
      local t = all:GetValue(i)
      if t ~= nil then
        local n = tostring(t.name)
        if n ~= "" and texByName[n] == nil then texByName[n] = t end
      end
    end
  end
  return texByName[name]
end

-- write a look's values onto a config; returns fields not set, textures not found
function io_.Apply(obj, look)
  local failed, missing = 0, {}
  for name, v in pairs(look.values) do
    if not pcall(io_.SetField, obj, name, v) then failed = failed + 1 end
  end
  for name, tn in pairs(look.tex or {}) do
    local f = M.FIELD[name]
    local fi = f and fieldOf(f)
    if fi then
      local cur = nil
      pcall(function() cur = fromUnity("t", fi:Get(obj)) end)
      if cur ~= tn then
        local ok, t = pcall(io_.FindTexture, tn)
        if ok and t ~= nil then
          if not pcall(function() fi:Set(obj, t) end) then failed = failed + 1 end
        else
          missing[#missing + 1] = tn
        end
      end
    end
  end
  return failed, missing
end

function io_.Clone(base, look)
  local c = tolua.getmethod(typeof('UnityEngine.Object'), 'Instantiate', typeof('UnityEngine.Object')):Call(base)
  pcall(function() c.name = look.name end)
  local failed, missing = io_.Apply(c, look)
  if failed > 0 or #missing > 0 then
    plog.log("time/weather: look '%s': %d values not set%s", look.name, failed,
      #missing > 0 and (", textures not loaded on this map: " .. table.concat(missing, ", ")) or "")
  end
  return c
end

function io_.Destroy(obj) UnityEngine.Object.Destroy(obj) end

------------------------------------------------------------------------------
-- state
------------------------------------------------------------------------------

local Env = {}
Env.__index = Env

-- every this many frames a held value is written again even if unchanged
-- (the game's own updates may have moved it)
M.REFRESH = 15

function M.New()
  return setmetatable({
    timeMode = "game", weatherMode = "game",  -- "game" / "custom"
    time = 12, weather = nil,                 -- the custom values (weather: entry name)
    timeKeys = {}, weatherKeys = {},
    looks = {}, clones = {}, rev = 0,
    frame = 0,
  }, Env)
end

local function try(what, f, ...)
  local ok, err = pcall(f, ...)
  if not ok then plog.log("time/weather: %s: %s", what, tostring(err)) end
  return ok, err
end

-- the map's presets, then our looks: {{name, short, index (presets) | look}}
function Env:Entries()
  if self.presets == nil then
    local ok, list = pcall(io_.Presets)
    if not ok then plog.log("time/weather: no weather list: %s", tostring(list)) end
    self.presets = ok and list or {}
    self.presetVals = {}
    self.entries = nil
  end
  if self.entries == nil then
    local names = {}
    for i, p in ipairs(self.presets) do names[i] = p.name end
    local short = M.ShortNames(names)
    local out, byName = {}, {}
    for i, p in ipairs(self.presets) do
      out[#out + 1] = {name = p.name, short = short[i], index = i - 1, obj = p.obj}
    end
    for _, l in ipairs(self.looks) do out[#out + 1] = {name = l.name, short = l.name, look = l} end
    for _, e in ipairs(out) do byName[e.name] = e end
    self.entries, self.byName = out, byName
  end
  return self.entries
end

-- entry names and short names
function Env:Names()
  local names, short = {}, {}
  for i, e in ipairs(self:Entries()) do names[i], short[i] = e.name, e.short end
  return names, short
end

function Env:Entry(name)
  self:Entries()
  return name ~= nil and self.byName[name] or nil
end

function Env:dropClones()
  for _, c in pairs(self.clones) do pcall(io_.Destroy, c) end
  self.clones = {}
end

-- the scene may have changed: read the map's list again (our copies are of
-- the old map's preset, so they go if the list changed)
function Env:Rescan()
  local before = {}
  for _, p in ipairs(self.presets or {}) do before[#before + 1] = p.name end
  self.presets, self.entries = nil, nil
  self:Entries()
  local after = {}
  for _, p in ipairs(self.presets) do after[#after + 1] = p.name end
  if table.concat(before, "\0") ~= table.concat(after, "\0") then
    self:dropClones()
    self.baseIndex = nil
    pcall(io_.ForgetTextures)
  end
end

function Env:GameTime()
  local ok, v = pcall(io_.GetTime)
  return ok and v or nil
end

-- the map preset the game shows (index)
function Env:GameWeather()
  local ok, v = pcall(io_.CurrentWeather)
  return ok and v or nil
end

function Env:GameEntry()
  local i = self:GameWeather()
  local p = self:Entries()[(i or 0) + 1]
  return p and p.index and p or nil
end

-- the entry the Weather tab shows: ours while custom, else the game's
function Env:ShownEntry()
  if self.weatherMode == "custom" then return self:Entry(self.weather) end
  return self:GameEntry()
end

-- a map preset's values (read once per list)
function Env:PresetValues(e)
  self:Entries()
  local v = self.presetVals[e.index]
  if v == nil then
    local ok, values, tex = pcall(io_.ReadConfig, e.obj)
    v = ok and {values = values, tex = tex} or {values = {}, tex = {}}
    if not ok then plog.log("time/weather: can't read '%s': %s", e.name, tostring(values)) end
    self.presetVals[e.index] = v
  end
  return v
end

-- a value of the shown entry (nil if unknown)
function Env:Value(field)
  local e = self:ShownEntry()
  if not e then return nil end
  if e.look then return e.look.values[field] end
  return self:PresetValues(e).values[field]
end

-- the server clock off while we hold time or weather
function Env:hold(on)
  if on and not self.holding then
    local ok, prev = pcall(io_.GetServerUpdate)
    self.prevServer = (not ok) or prev ~= false
    if try("server update off", io_.SetServerUpdate, false) then self.holding = true end
  elseif not on and self.holding then
    try("server update back", io_.SetServerUpdate, self.prevServer ~= false)
    self.holding = false
  end
end

function Env:SetTimeMode(mode)
  if mode == self.timeMode then return end
  if mode == "custom" then
    self.time = self:GameTime() or self.time
    self.timeMode = "custom"
  else
    self.timeMode = "game"
    self.applied = nil
  end
  self:sync()
end

function Env:SetWeatherMode(mode)
  if mode == self.weatherMode then return end
  if mode == "custom" then
    local g = self:GameEntry()
    if g then self.weather = g.name end
    if self:Entry(self.weather) == nil then
      local first = self:Entries()[1]
      self.weather = first and first.name or nil
    end
    self.weatherMode = "custom"
  else
    self.weatherMode = "game"
    self.appliedW = nil
    try("weather back to the scene's", io_.ResumeWeather)
  end
  self:sync()
end

function Env:sync()
  self:hold(self.timeMode == "custom" or self.weatherMode == "custom")
end

function Env:SetTime(h)
  if self.timeMode ~= "custom" then self:SetTimeMode("custom") end
  self.time = M.Wrap(h)
end

function Env:SetWeather(name)
  if self.weatherMode ~= "custom" then self:SetWeatherMode("custom") end
  self.weather = name
  self.blend = nil
end

-- the map preset our copies start from (fields a look doesn't have stay the map's)
function Env:BaseEntry()
  local list = self:Entries()
  if self.baseIndex == nil then
    local g = self:GameEntry()
    self.baseIndex = g and g.index or 0
  end
  local e = list[self.baseIndex + 1]
  return e and e.index and e or nil
end

-- the config object to blend for an entry
function Env:ConfigFor(e)
  if e.obj ~= nil then return e.obj end
  local c = self.clones[e.look]
  if c == nil then
    local base = self:BaseEntry()
    if not base then error("no weather preset on this map to start from") end
    c = io_.Clone(base.obj, e.look)
    self.clones[e.look] = c
  end
  return c
end

-- the timeline at t: keyed channels take their value from the keys
function Env:Sample(t)
  local h = M.TimeAt(self.timeKeys, t)
  if h then
    if self.timeMode ~= "custom" then self:SetTimeMode("custom") end
    self.time = h
  end
  local a, b, u = M.WeatherAt(self.weatherKeys, t)
  if a then
    if self.weatherMode ~= "custom" then self:SetWeatherMode("custom") end
    self.weather = u >= 0.5 and b or a
    self.blend = (a ~= b and u > 0) and {a = a, b = b, u = u} or nil
  end
end

function Env:applyWeather(a, b, u)
  local ea, eb = self:Entry(a), self:Entry(b)
  if not (ea and eb) then return false, "not on this map: " .. tostring(ea and b or a) end
  local ok, err = pcall(function() io_.BlendConfigs(self:ConfigFor(ea), self:ConfigFor(eb), u) end)
  if ok then return true end
  -- map presets only: the index blend, then a plain switch
  if ea.index and eb.index then
    if pcall(io_.BlendWeather, ea.index, eb.index, u) then return true end
    local w = u >= 0.5 and eb or ea
    if self.switched ~= w.name then
      local sok, serr = pcall(io_.ChangeWeather, w.index)
      if not sok then return false, serr end
      self.switched = w.name
    end
    return true
  end
  return false, err
end

-- every frame: write held values when they change (and now and then anyway)
function Env:Tick()
  self.frame = self.frame + 1
  local refresh = self.frame % M.REFRESH == 0
  if self.timeMode == "custom" and (refresh or self.applied == nil or math.abs(self.applied - self.time) > 1e-4) then
    if try("set time", io_.SetTime, self.time) then self.applied = self.time end
  end
  if self.weatherMode == "custom" and self.weather ~= nil then
    local a, b, u = self.weather, self.weather, 0
    if self.blend then a, b, u = self.blend.a, self.blend.b, self.blend.u end
    local key = string.format("%s>%s@%.4f#%d", a, b, u, self.rev)
    if refresh or self.appliedW ~= key then
      local ok, err = self:applyWeather(a, b, u)
      if ok then
        self.appliedW, self.failedW = key, nil
      elseif self.failedW ~= a .. ">" .. b then
        self.failedW = a .. ">" .. b  -- once, not every refresh
        plog.log("time/weather: weather %s: %s", key, tostring(err))
      end
    end
  end
end

-- everything back to the game
function Env:Release()
  if self.weatherMode == "custom" then try("weather back to the scene's", io_.ResumeWeather) end
  self.timeMode, self.weatherMode = "game", "game"
  self.applied, self.appliedW, self.blend, self.switched = nil, nil, nil, nil
  self:hold(false)
  self:dropClones()
  self.baseIndex = nil
end

------------------------------------------------------------------------------
-- looks
------------------------------------------------------------------------------

-- add (or replace one of the same name); a map preset's name gets " (saved)"
function Env:AddLook(look)
  self:Entries()
  for _, p in ipairs(self.presets) do
    if p.name == look.name then look.name = look.name .. " (saved)"; break end
  end
  for i, l in ipairs(self.looks) do
    if l.name == look.name then
      if self.clones[l] then pcall(io_.Destroy, self.clones[l]); self.clones[l] = nil end
      self.looks[i] = look
      self.entries = nil
      self.rev = self.rev + 1
      return look
    end
  end
  self.looks[#self.looks + 1] = look
  self.entries = nil
  return look
end

-- remove a look; returns how many weather keys used it (they're kept)
function Env:RemoveLook(name)
  for i, l in ipairs(self.looks) do
    if l.name == name then
      if self.clones[l] then pcall(io_.Destroy, self.clones[l]); self.clones[l] = nil end
      table.remove(self.looks, i)
      self.entries = nil
      if self.weatherMode == "custom" and self.weather == name then self:SetWeatherMode("game") end
      local n = 0
      for _, k in ipairs(self.weatherKeys) do if k.w == name then n = n + 1 end end
      return n
    end
  end
end

-- rename a look (its keys follow); another look of the new name is replaced
function Env:RenameLook(old, new)
  if old == new then return true end
  local look
  for _, l in ipairs(self.looks) do if l.name == old then look = l end end
  if not look then return false end
  for _, p in ipairs(self:Entries()) do
    if p.index and p.name == new then return false end
  end
  for i = #self.looks, 1, -1 do
    local l = self.looks[i]
    if l ~= look and l.name == new then
      if self.clones[l] then pcall(io_.Destroy, self.clones[l]); self.clones[l] = nil end
      table.remove(self.looks, i)
    end
  end
  look.name = new
  for _, k in ipairs(self.weatherKeys) do if k.w == old then k.w = new end end
  if self.weather == old then self.weather = new end
  if self.blend then
    if self.blend.a == old then self.blend.a = new end
    if self.blend.b == old then self.blend.b = new end
  end
  self.entries = nil
  self.rev = self.rev + 1
  return true
end

-- the shown entry as a look, ready to save: map presets are read as they are
function Env:CurrentLook()
  local e = self:ShownEntry()
  if not e then return nil end
  if e.look then return e.look end
  local v = self:PresetValues(e)
  local values, tex = {}, {}
  for k, x in pairs(v.values) do values[k] = copyValue(x) end
  for k, x in pairs(v.tex) do tex[k] = x end
  return {name = e.name, from = e.name, values = values, tex = tex}
end

-- change one value of what's shown. A map preset isn't touched: the first
-- edit makes a look ("Custom") from it and switches to that.
function Env:EditValue(field, value)
  local e = self:ShownEntry()
  if not e then return nil end
  local look, created = e.look, false
  if not look then
    local taken = {}
    for _, x in ipairs(self:Entries()) do taken[x.name] = true end
    look = self:CurrentLook()
    look.name = M.FreeName("Custom", taken)
    self:AddLook(look)
    created = true
    -- copies start from the preset the edit began on
    self.baseIndex = e.index
  end
  look.values[field] = copyValue(value)
  if self.weatherMode ~= "custom" or self.weather ~= look.name then self:SetWeather(look.name) end
  local c = self.clones[look]
  if c ~= nil then try("edit " .. field, io_.SetField, c, field, value) end
  self.rev = self.rev + 1
  return look, created
end

function Env:SerializeLooks()
  local out = {}
  for _, l in ipairs(self.looks) do out[#out + 1] = M.LookData(l) end
  return out
end

-- looks from a file (replacing ones of the same name); returns how many
function Env:LoadLooks(list)
  local n = 0
  for _, d in ipairs(type(list) == "table" and list or {}) do
    local look = M.CleanLook(d)
    if look then self:AddLook(look); n = n + 1 end
  end
  return n
end

-- keys at the playhead
function Env:KeyTime(t, tol)
  return M.SetKey(self.timeKeys, t, {h = self.time}, tol)
end

function Env:KeyWeather(t, tol)
  return M.SetKey(self.weatherKeys, t, {w = self.weather}, tol)
end

-- scene presets: the held values (weather by name) and the looks
function Env:Serialize()
  return {
    time = self.timeMode == "custom" and self.time or nil,
    weather = self.weatherMode == "custom" and self.weather or nil,
    looks = #self.looks > 0 and self:SerializeLooks() or nil,
  }
end

function Env:Deserialize(d)
  d = type(d) == "table" and d or {}
  self:LoadLooks(d.looks)
  if type(d.time) == "number" then self:SetTime(d.time) elseif self.timeMode == "custom" then self:SetTimeMode("game") end
  local w = d.weather ~= nil and M.Resolve(type(d.weather) == "string" and d.weather or nil,
    type(d.weather) == "number" and d.weather or nil, (self:Names()))
  if w then self:SetWeather(w)
  else
    if d.weather ~= nil then plog.log("time/weather: weather '%s' isn't on this map", tostring(d.weather)) end
    if self.weatherMode == "custom" then self:SetWeatherMode("game") end
  end
end

M.Env = Env
return M
