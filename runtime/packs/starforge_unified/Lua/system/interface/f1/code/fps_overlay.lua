-- StarForge FPS overlay. Quality controls are restricted to graphics settings.
-- Native code retains ownership of gameplay, simulation, UI and render passes.
local lifecycle = require("ext.utils.lifecycle")
local paths = require("ext.utils.paths")
local cjson = require("cjson")

local M = {}
local KEY = "__STARFORGE_FPS_OVERLAY_OWNER"
local CFG_FILE = "fps_overlay_config.json"
local TELEMETRY_FILE = "fps_telemetry.json"
local BENCH_CMD_FILE = "fps_bench_cmd.json"

local DEFAULT_CFG = {
  enabled = true,
  position = "top_right", -- top_left | top_right | bottom_left | bottom_right
  show_frametime = true,
  show_1pct_low = true,
  opacity = 0.86,
  native_uncap = false,           -- Opt-in only: leave user's VSync / FPS cap untouched until enabled
  target_fps = -1,                -- Used when native_uncap=true or a tier preset is opted into (-1 removes limit)
  adaptive_presets = false,       -- Opt-in only: NEVER override user's stock in-game graphics settings by default
  default_tier = "low",           -- Default tier once adaptive_presets is opted into (low | medium | high | max)
  enforce_optimal_runtime = false,-- Legacy flag (handled per-tier by adaptive_presets)
  write_telemetry = false,        -- Zero steady-state disk writes unless armed by benchmark or opted in
  poll_config_disk = false,       -- Config updates run in-memory via SetConfig/ApplyTier/F4 (0 steady-state disk polls)
  tune_job_workers = true,        -- Cap Unity JobWorkerCount (23 -> 11) on >12-thread dual-CCD CPUs in Low tier
}
local BUILD = "pacing7-combat"
local readCurrentQualitySnapshot, startBeatProfile, startUnityProfile, runBurstDiag
local applyTierProfile, restoreAll

local cachedCombatBoost
local function getCombatBoost()
  if cachedCombatBoost ~= nil then return cachedCombatBoost or nil end
  local ok, m = pcall(require, "ext.ui.combat_boost")
  if not (ok and type(m) == "table") then
    ok, m = pcall(require, "system.interface.f1.code.combat_boost")
  end
  if ok and type(m) == "table" then
    cachedCombatBoost = m
    return m
  end
  cachedCombatBoost = false
  return nil
end

-- Heavy ZRenderPipeline passes disabled on Low (reversibly restored on Med/High/Max/Custom/teardown)
local HEAVY_FPS_STRIP_PASSES = {
  ScreenSpaceGlobalIllumination = true,
  SSRPass = true,
  SsaoPass = true,
  PlanarReflectionsRender = true,
  VolumeFog = true,
  VolumeLightRenderingPass = true,
  VolumeLightShadowPass = true,
  VolumetricShadowRenderPass = true,
  LightScatteringRenderPass = true,
  AdvancedBloomRender = true,
  BloomLensFlareRender = true,
  LensFlareRender = true,
  UEBloomRenderPass = true,
  Diffusion = true,
  MotionBlurRender = true,
  UnityDepthOfFieldPass = true,
  VignetteRender = true,
  EffectLight = true,
  ClusterLightDebug = true,
  VegetationPreZ = true,
  VegetationDraw = true,
  VegetationCull = true,
  SnnRender = true,
  PostFogPass = true,
  RadialBlurPass = true,
  FlickerRender = true,
  ShadowCast = true,
  ShadowCharacterPass = true,
  ShadowASM = true,
  ShadowAdditionalPass = true,
  ShadowOffset = true,
  GrassOffsetRenderPass = true,
  ScanLineRender = true,
  FSR3CameraMatrixPass = true,
  TaaCameraMatrix = true,
  DLSSRenderPass = true,
  DLSSCameraMatrixPass = true,
  ImposterBakePassEditor = true,
  PhotoPass = true,
  ZHideAndSeekPass = true,
  CrossSectionPass = true,
  HomeOutlinePass = true,
  HomeOutlineCompositePass = true,
}

local MEDIUM_STOCK_DISABLE_PASSES = {
  ScreenSpaceGlobalIllumination = true,
  SSRPass = true,
  PlanarReflectionsRender = true,
  VolumeLightRenderingPass = true,
  VolumeLightShadowPass = true,
  VolumetricShadowRenderPass = true,
  LightScatteringRenderPass = true,
  MotionBlurRender = true,
  UnityDepthOfFieldPass = true,
  SnnRender = true,
}

local HIGH_DLSS_DISABLE_PASSES = {
  MotionBlurRender = true,
  UnityDepthOfFieldPass = true,
  FlickerRender = true,
  RadialBlurPass = true,
}

local MAX_PHOTO_DISABLE_PASSES = {
  MotionBlurRender = true,
}

-- Core gameplay/telegraph/character/UI passes that MUST ALWAYS remain enabled
local ALWAYS_KEEP_ON_PASSES = {
  CopyDepth = true,
  SceneDecal = true,
  GenSceneMaskPass = true,
  DrawSceneMask = true,
  CopyColorAfterTransparentPass = true,
  CopyColorAfterTransparentPassScene = true,
  DepthStencilOnlyAfterLighting = true,
  Transparent = true,
  Opaque = true,
  Character = true,
  Weapon = true,
  DrawUI = true,
  HudRenderPass = true,
  DrawUISceneView = true,
  ModelSnapshotRenderPass = true,
  CaptureScreen = true,
  ColorGradingRender = true,
  MultiLight = true,
}

-- 4-Tier Adaptive Quality Profile Definitions
local TIER_PROFILES = {
  low = {
    id = "low",
    badge = "LOW",
    tuning = "Max FPS / Low-Latency",
    label = "Low",
    gradeEnum = "ELow",
    targetFps = -1,
    aniso = "Disable",
    jobWorkers = 11, -- Optimal physical-core worker cap for >12-thread dual-CCD CPUs (Ryzen 9 5900X)
    disablePasses = HEAVY_FPS_STRIP_PASSES,
    bgLoadLow = true,
    physics = {
      defaultSolverIterations = 2,
      defaultSolverVelocityIterations = 1,
      reuseCollisionCallbacks = true,
    },
    unityQuality = {
      realtimeReflectionProbes = false,
      shadowDistance = 0.0,
      shadowCascades = 0,
      shadows = "Disable",
      skinWeights = "TwoBones",
      pixelLightCount = 0,
      enableLODCrossFade = false,
      billboardsFaceCameraPosition = false,
      particleRaycastBudget = 0,
      softParticles = false,
      softVegetation = false,
      streamingMipmapsActive = false,
      asyncUploadTimeSlice = 2,
      maxQueuedFrames = 1,
    },
    quality = {
      FrameRate = "EUnlimit",
      SrpBatchSwitch = true,
      UpScaleGrade = "ENone",
      RenderScale = "E75Percent",
      ShadowGrade = "ENone",
      CSMShadowDistance = 0,
      PostEffectGrade = "ELow",
      SceneDetailGrade = "EMiddle",
      CharDetailGrade = "EMiddle",
      EffectDetailGrade = "EHigh", -- Preserve raid boss telegraphs & AoE readability
      TextureQuality = "EHigh",
      LodBias = 0.45,
      CharLimit = 5,
      EnableOutline = false,
      EnableAA = false,
      EnableBloom = false,
      EnableBloomLensflare = false,
      EnableMotionBlur = false,
      EnableSsr = false,
      EnableVolumeFog = false,
      EnableLightScattering = false,
      ApplySharpness = 0.55,
    },
  },
  medium = {
    id = "medium",
    badge = "MED",
    label = "Medium",
    gradeEnum = "EMiddle",
    targetFps = -1,
    aniso = "Enable",
    disablePasses = MEDIUM_STOCK_DISABLE_PASSES,
    bgLoadLow = true,
    physics = {
      defaultSolverIterations = 4,
    },
    unityQuality = {
      realtimeReflectionProbes = false,
      shadowDistance = 40.0,
      shadows = "All",
      skinWeights = "FourBones",
      pixelLightCount = 4,
      enableLODCrossFade = true,
      particleRaycastBudget = 64,
      softParticles = true,
      maxQueuedFrames = 1,
    },
    quality = {
      FrameRate = "EUnlimit",
      SrpBatchSwitch = true,
      UpScaleGrade = "ENone",
      RenderScale = "E100Percent",
      ShadowGrade = "EMiddle",
      CSMShadowDistance = 40,
      TextureQuality = "EHigh",
      LodBias = 1.50,
      CharLimit = 20,
      EnableOutline = true,
      EnableAA = true,
      EnableBloom = true,
      EnableBloomLensflare = false,
      EnableMotionBlur = false,
      EnableSsr = false,
      EnableVolumeFog = false,
      EnableLightScattering = false,
      ApplySharpness = 0.40,
    },
  },
  high = {
    id = "high",
    badge = "HIGH",
    label = "High",
    gradeEnum = "EHigh",
    targetFps = -1,
    aniso = "ForceEnable",
    disablePasses = HIGH_DLSS_DISABLE_PASSES,
    physics = {
      defaultSolverIterations = 4,
    },
    unityQuality = {
      realtimeReflectionProbes = true,
      shadowDistance = 75.0,
      shadows = "All",
      skinWeights = "FourBones",
      pixelLightCount = 6,
      enableLODCrossFade = true,
      particleRaycastBudget = 256,
      softParticles = true,
      maxQueuedFrames = 1,
    },
    quality = {
      FrameRate = "EUnlimit",
      SrpBatchSwitch = true,
      UpScaleGrade = "EDLSS",
      RenderScale = "E75Percent",
      ShadowGrade = "EHigh",
      CSMShadowDistance = 75,
      TextureQuality = "EVeryHigh",
      LodBias = 2.00,
      CharLimit = 35,
      EnableOutline = true,
      EnableAA = true,
      EnableBloom = true,
      EnableBloomLensflare = false,
      EnableMotionBlur = false,
      EnableSsr = true,
      EnableVolumeFog = true,
      EnableLightScattering = true,
      ApplySharpness = 0.65,
    },
  },
  max = {
    id = "max",
    badge = "MAX",
    label = "Max",
    gradeEnum = "EVeryHigh",
    targetFps = -1,
    aniso = "ForceEnable",
    disablePasses = MAX_PHOTO_DISABLE_PASSES,
    physics = {
      defaultSolverIterations = 4,
    },
    unityQuality = {
      realtimeReflectionProbes = true,
      shadowDistance = 160.0,
      shadows = "All",
      skinWeights = "FourBones",
      pixelLightCount = 8,
      enableLODCrossFade = true,
      particleRaycastBudget = 1024,
      softParticles = true,
    },
    quality = {
      FrameRate = "EUnlimit",
      SrpBatchSwitch = true,
      UpScaleGrade = "EDLSS",
      RenderScale = "E100Percent",
      ShadowGrade = "EHigh",
      CSMShadowDistance = 160,
      TextureQuality = "EVeryHigh",
      LodBias = 3.00,
      CharLimit = 60,
      EnableOutline = true,
      EnableAA = true,
      EnableBloom = true,
      EnableBloomLensflare = true,
      EnableMotionBlur = false,
      EnableSsr = true,
      EnableVolumeFog = true,
      EnableLightScattering = true,
      ApplySharpness = 0.35,
    },
  },
}
-- Read one complete payload. An in-progress edit must not replace valid settings.
local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local raw = f:read("*a")
  f:close()
  return raw
end

local function saveJson(path, value)
  local raw = cjson.encode(value)
  -- Runtime paths are resolved at init. Avoid the reflected directory check
  -- on ordinary writes, but still create the state directory when needed.
  local f = io.open(path, "wb") or paths.Open(path, "wb")
  if not f then return false end
  local ok = f:write(raw)
  local closed = f:close()
  return ok ~= nil and closed ~= nil
end

local function decodeConfig(raw)
  local cfg = {}
  for k,v in pairs(DEFAULT_CFG) do cfg[k] = v end
  if raw then
    local ok, parsed = pcall(cjson.decode, raw)
    if not ok or type(parsed) ~= "table" then return nil end
    for k,v in pairs(parsed) do cfg[k] = v end
  end
  return cfg
end

local function loadConfig()
  return decodeConfig(readFile(paths.Runtime(CFG_FILE))) or decodeConfig(nil)
end

local function readDelta() return tonumber(UnityEngine.Time.unscaledDeltaTime) end
local function deltaTime()
  local ok, dt = pcall(readDelta)
  -- Keep genuine long stalls. Invalid clock readings are not frame samples.
  if ok and dt and dt > 0 and dt < math.huge then return dt end
end

local function rounded(n, scale)
  return math.floor(n * scale + 0.5) / scale
end

-- For at most 240 samples p99 is the slowest, second or third slowest.
-- p99.9 is the maximum. Match the old nearest-rank HUD without sorting.
local function computeStats(samples, count, stats)
  if count == 0 then return end
  local sum, first, second, third = 0, 0, 0, 0
  for i=1,count do
    local dt = samples[i]
    sum = sum + dt
    if dt >= first then first,second,third = dt,first,second
    elseif dt >= second then second,third = dt,second
    elseif dt > third then third = dt end
  end
  local rank = count - math.ceil(count * 0.99)
  local p99 = rank == 2 and third or rank == 1 and second or first
  stats.fps = math.floor(count / sum + 0.5)
  stats.fps_exact = rounded(count / sum,100)
  stats.frametime_ms = rounded(1000 * sum / count,100)
  stats.low_1pct = rounded(1 / p99,10)
  stats.low_01pct = rounded(1 / first,10)
  stats.samples = count
end

local function clearSamples(owner)
  owner.sampleIdx, owner.sampleCount = 0, 0
  owner.lastStats = {fps=0, fps_exact=0, frametime_ms=0, low_1pct=0, low_01pct=0, samples=0}
  owner.frames, owner.frameSum, owner.frameMax, owner.spikes = 0, 0, 0, 0
end


local function resolveEnumType(enumSpec)
  if enumSpec == nil then return nil end
  if type(enumSpec) == "table" and enumSpec.clrName then
    local t = nil
    if enumSpec.tbl ~= nil then
      local ok, res = pcall(typeof, enumSpec.tbl)
      if ok and res ~= nil then t = res end
    end
    if not t then
      local ok, res = pcall(typeof, enumSpec.clrName)
      if ok and res ~= nil then t = res end
    end
    return t, enumSpec.tbl
  end
  local ok, t = pcall(typeof, enumSpec)
  if ok and t ~= nil then return t, enumSpec end
  return nil, enumSpec
end

local function parseEnumSafe(enumSpec, val)
  if type(val) == "userdata" then return val end
  local name = tostring(val)
  local t, enumTbl = resolveEnumType(enumSpec)
  -- Direct ToLua enum table lookup (works even when typeof(tbl) returns nil!)
  if type(enumTbl) == "table" or type(enumTbl) == "userdata" then
    local okDirect, direct = pcall(function() return enumTbl[name] end)
    if okDirect and direct ~= nil then return direct end
  end
  if not t then return nil, "enum type nil" end
  local ok, parsed = pcall(System.Enum.Parse, t, name, false)
  if not ok or parsed == nil then
    return nil, "parse failed: " .. name
  end
  if not System.Enum.IsDefined(t, parsed) then
    return nil, "invalid enum value: " .. name
  end
  return parsed
end

-- Some players strip Enum.GetNames. Probe known metadata candidates through
-- the actual loaded enum instead of assuming the candidate exists.
local enumCandidates = {
  QualityGrade = "EUnknown ELow EMiddle EHigh EVeryHigh ECustom",
  FrameRate = "E30 E45 E60 E90 E120 EUnlimit ECount",
  ShadowGrade = "ENone ELow EMiddle EHigh Count",
  PostEffectGrade = "ELow EMiddle EHigh EVeryHigh ECount",
  SceneDetailGrade = "ELow EMiddle EHigh EVeryHigh ECount",
  CharDetailGrade = "ELow EMiddle EHigh EVeryHigh Count",
  EffectDetailGrade = "ELow EMiddle EHigh EVeryHigh ECount",
  UpScaleGrade = "ENone ESGSR EEASU EGAUSS EDLSS EXESS EFSR3",
  RenderScale = "ENone E50Percent E75Percent E100Percent E125Percent E150Percent ECount",
  ResolutionHeight = "ENone E480 E560 E640 E720 E800 E880 E960 E1080 EOrigin ECount",
  TextureQuality = "ENone ELow EMedium EHigh EVeryHigh",
}

local function listEnumNames(key,enumSpec)
  local out = {}
  pcall(function()
    local t = resolveEnumType(enumSpec)
    if not t then return end
    local mGetNames = tolua.getmethod(typeof("System.Enum"), "GetNames", typeof(System.Type))
    if mGetNames then
      local names = mGetNames:Call(t)
      if names then
        for i = 0, names.Length - 1 do
          out[#out + 1] = tostring(names[i])
        end
      end
    end
  end)
  if #out==0 then
    for name in (enumCandidates[key] or ""):gmatch("%S+") do
      local ok,value = pcall(parseEnumSafe,enumSpec,name)
      if ok and value~=nil and tostring(value)==name then out[#out+1]=name end
    end
  end
  return out
end

local function getEnumMap()
  local pq = Panda and Panda.Utility and Panda.Utility.Quality or {}
  local pc = Panda and Panda.Core or {}
  return {
    QualityGrade      = { tbl = pq.EQualityGrade,      clrName = "Panda.Utility.Quality.EQualityGrade" },
    FrameRate         = { tbl = pq.EFrameRate,         clrName = "Panda.Utility.Quality.EFrameRate" },
    ShadowGrade       = { tbl = pq.EShadowGrade,       clrName = "Panda.Utility.Quality.EShadowGrade" },
    PostEffectGrade   = { tbl = pq.EPostEffectGrade,   clrName = "Panda.Utility.Quality.EPostEffectGrade" },
    SceneDetailGrade  = { tbl = pq.ESceneDetailGrade,  clrName = "Panda.Utility.Quality.ESceneDetailGrade" },
    CharDetailGrade   = { tbl = pq.ECharDetailGrade,   clrName = "Panda.Utility.Quality.ECharDetailGrade" },
    EffectDetailGrade = { tbl = pq.EEffectDetailGrade, clrName = "Panda.Utility.Quality.EEffectDetailGrade" },
    UpScaleGrade      = { tbl = pq.EUpScaleGrade,      clrName = "Panda.Utility.Quality.EUpScaleGrade" },
    RenderScale       = { tbl = pq.ERenderScale,       clrName = "Panda.Utility.Quality.ERenderScale" },
    ResolutionHeight  = { tbl = pq.EResolution,        clrName = "Panda.Utility.Quality.EResolution" },
    TextureQuality    = { tbl = pc.ETextureQuality,    clrName = "Panda.Core.ETextureQuality" },
  }
end

-- Map native `QualityGradeSetting.QualityGrade` string -> our 4 tier IDs
local function mapGradeNameToTier(gradeStr)
  if not gradeStr then return nil end
  local g = tostring(gradeStr)
  if g == "ELow" or g == "EVeryLow" or g == "Low" or g == "0" then
    return "low"
  elseif g == "EMiddle" or g == "EMedium" or g == "EMid" or g == "Medium" or g == "1" then
    return "medium"
  elseif g == "EHigh" or g == "High" or g == "2" then
    return "high"
  elseif g == "EVeryHigh" or g == "EUltra" or g == "EMax" or g == "EExtreme" or g == "VeryHigh" or g == "3" then
    return "max"
  end
  return nil
end

-- Read current in-game QualityGrade safely
local function readCurrentGradeName()
  local gradeStr = nil
  pcall(function()
    local q = Panda and Panda.Utility and Panda.Utility.Quality and Panda.Utility.Quality.QualityGradeSetting
    if q and q.QualityGrade ~= nil then
      gradeStr = tostring(q.QualityGrade)
    end
  end)
  return gradeStr
end

-- Reflected UnityEngine.QualitySettings helper via ToLua reflection (since QualitySettings isn't directly wrapped)
local cachedQs = nil
local function getQsReflect()
  if cachedQs ~= nil then return cachedQs end
  local info = { ready = false, props = {}, setters = {}, getters = {} }
  pcall(function()
    pcall(require, "tolua.reflection")
    pcall(tolua.loadassembly, "mscorlib")
    pcall(tolua.loadassembly, "UnityEngine")
    pcall(tolua.loadassembly, "UnityEngine.CoreModule")
    local tQs = typeof("UnityEngine.QualitySettings")
    if not tQs then return end
    info.tQs = tQs
    info.ready = true
  end)
  if info.ready then cachedQs = info end
  return info
end

local function setUnityQualityProp(propName, val)
  local okDirect = type(val) ~= "string" and pcall(function()
    if UnityEngine and UnityEngine.QualitySettings then
      assert(UnityEngine.QualitySettings[propName] ~= nil)
      UnityEngine.QualitySettings[propName] = val
    else
      error("nil")
    end
  end)
  if okDirect then return true end
  local info = getQsReflect()
  if not info or not info.ready then return false, "QualitySettings type nil" end
  local ok, err = pcall(function()
    local prop = info.props[propName]
    if prop == nil then
      prop = tolua.getproperty(info.tQs, propName)
      info.props[propName] = prop or false
    end
    if not prop then error("no prop " .. propName) end
    local setVal = val
    if type(val) == "string" then
      local enumTypes = {
        skinWeights = "UnityEngine.SkinWeights",
        anisotropicFiltering = "UnityEngine.AnisotropicFiltering",
        shadows = "UnityEngine.ShadowQuality",
      }
      local etName = enumTypes[propName]
      if etName then
        local et = typeof(etName)
        if et then setVal = System.Enum.Parse(et, val, true) end
      end
    end
    prop:Set(nil, setVal, nil)
  end)
  return ok, err
end

local function getUnityQualityProp(propName)
  local okD, resD = pcall(function()
    if UnityEngine and UnityEngine.QualitySettings then
      return UnityEngine.QualitySettings[propName]
    end
    error("nil")
  end)
  if okD and resD ~= nil then return resD end
  local info = getQsReflect()
  if not info or not info.ready then return nil end
  local ok, res = pcall(function()
    local prop = info.props[propName]
    if prop == nil then
      prop = tolua.getproperty(info.tQs, propName)
      info.props[propName] = prop or false
    end
    if not prop then return nil end
    return prop:Get(nil, nil)
  end)
  if ok then return res end
end

-- Live ZRenderPipeline pass toggle engine using ToLua reflection + LuaField (matches ext.utils.reflection!)
-- On-demand, read-only ZRenderPipeline audit using ToLua reflection + LuaField (matches ext.utils.reflection!)
local cachedPassReflect = nil
local function getPassReflect()
  if cachedPassReflect ~= nil then return cachedPassReflect end
  local info = { ready = false, errs = {} }
  local okAll, errAll = pcall(function()
    pcall(require, "tolua.reflection")
    pcall(tolua.loadassembly, "mscorlib")
    pcall(tolua.loadassembly, "ZRenderPipeline")

    local tPass = nil
    pcall(function()
      if Bokura and Bokura.Rendering and Bokura.Rendering.ZScriptableRendererPass then
        tPass = typeof(Bokura.Rendering.ZScriptableRendererPass)
      end
    end)
    if not tPass then
      pcall(function() tPass = typeof("Bokura.Rendering.ZScriptableRendererPass") end)
    end
    if not tPass then
      info.errs[#info.errs + 1] = "tPass nil"
      return
    end

    local tType = typeof(System.Type)
    local tBF = typeof("System.Reflection.BindingFlags")
    local bfAll = System.Enum.ToObject(tBF, 62) -- Public | NonPublic | Instance | Static | DeclaredOnly=0
    local mGetField = tolua.getmethod(tType, "GetField", typeof("System.String"), tBF)
    local mGetFields = tolua.getmethod(tType, "GetFields", tBF)
    local mGetName = tolua.getmethod(typeof("System.Reflection.MemberInfo"), "get_Name")
    local LuaField_ctor = tolua.getconstructor(typeof(LuaInterface.LuaField), typeof("System.Reflection.FieldInfo"), tType)

    local function wrapField(name)
      local fi = mGetField and mGetField:Call(tPass, name, bfAll)
      if fi and LuaField_ctor then
        return LuaField_ctor:Call(fi, tPass)
      end
      return nil
    end

    local lfRuntimeActive = wrapField("m_RuntimeActive")
    local lfActive = wrapField("m_Active")
    local fieldNames = {}
    pcall(function()
      local fs = mGetFields and mGetFields:Call(tPass, bfAll)
      if fs then
        for i = 0, fs.Length - 1 do
          fieldNames[#fieldNames + 1] = tostring(mGetName:Call(fs[i]))
        end
      end
    end)

    local mSetActive = nil
    pcall(function() mSetActive = tolua.getmethod(tPass, "SetActive", typeof("System.Boolean")) end)

    local mFindAll = nil
    pcall(function()
      pcall(tolua.loadassembly, "UnityEngine")
      pcall(tolua.loadassembly, "UnityEngine.CoreModule")
      local tRes = typeof("UnityEngine.Resources")
      if tRes then
        mFindAll = tolua.getmethod(tRes, "FindObjectsOfTypeAll", tType)
      end
    end)

    info.ready = true
    info.tPass = tPass
    info.lfRuntimeActive = lfRuntimeActive
    info.lfActive = lfActive
    info.mSetActive = mSetActive
    info.mFindAll = mFindAll
    info.boolFieldNames = fieldNames
  end)
  if not okAll then
    info.errs[#info.errs + 1] = tostring(errAll)
  end
  if info.ready then cachedPassReflect = info end
  return info
end

local function readCurrentSceneKey()
  local sid = nil
  pcall(function()
    if Z and Z.StageMgr and type(Z.StageMgr.GetCurrentSceneId) == "function" then
      sid = tonumber(Z.StageMgr.GetCurrentSceneId())
    end
  end)
  local sname = nil
  pcall(function()
    if UnityEngine and UnityEngine.SceneManagement and UnityEngine.SceneManagement.SceneManager then
      local sc = UnityEngine.SceneManagement.SceneManager.GetActiveScene()
      if sc and sc.name then sname = tostring(sc.name) end
    end
  end)
  if sid or (sname and sname ~= "") then
    return tostring(sid or 0) .. ":" .. tostring(sname or "")
  end
  return nil
end

local function engineSnapshot()
  local e = {gc_mode="unavailable", lua_kb=math.floor(collectgarbage("count")), lua_version=_VERSION}
  pcall(function() e.lua_running=collectgarbage("isrunning") end)
  local function prop(class, key)
    local ok, v = pcall(function()
      local t = typeof(class)
      local p = t and tolua.getproperty(t, key)
      if p then return p:Get(nil, nil) end
    end)
    if ok and v ~= nil then
      if type(v)=="userdata" then return tostring(v) end
      return v
    end
  end
  local gc = "UnityEngine.Scripting.GarbageCollector"
  e.gc_mode = prop(gc,"GCMode") or e.gc_mode
  e.incremental = prop(gc,"isIncremental")
  e.slice_ns = prop(gc,"incrementalTimeSliceNanoseconds")
  e.job_workers = prop("Unity.Jobs.LowLevel.Unsafe.JobsUtility","JobWorkerCount")
  pcall(tolua.loadassembly,"UnityEngine.PhysicsModule")
  for _, k in ipairs({"defaultSolverIterations","autoSyncTransforms","reuseCollisionCallbacks"}) do
    e[k] = prop("UnityEngine.Physics",k)
  end
  for _, k in ipairs({"asyncUploadBufferSize","asyncUploadTimeSlice","asyncUploadPersistentBuffer",
      "streamingMipmapsActive","streamingMipmapsMemoryBudget","streamingMipmapsMaxLevelReduction",
      "particleRaycastBudget","enableLODCrossFade","softParticles","softVegetation"}) do
    e[k] = getUnityQualityProp(k)
  end
  pcall(function() e.dlss_supported=Panda.Utility.Quality.QualityGradeSetting.IsSupportDLSS end)
  pcall(function() e.fixed_dt=UnityEngine.Time.fixedDeltaTime end)
  return e
end

readCurrentQualitySnapshot = function()
  local snap = {}
  pcall(function() snap.targetFrameRate = UnityEngine.Application.targetFrameRate end)
  pcall(function() snap.screenW = UnityEngine.Screen.width; snap.screenH = UnityEngine.Screen.height end)
  pcall(function() snap.fullScreenMode = tostring(UnityEngine.Screen.fullScreenMode) end)
  pcall(function()
    local vs = getUnityQualityProp("vSyncCount"); if vs ~= nil then snap.vSyncCount = vs end
    local sw = getUnityQualityProp("skinWeights"); if sw ~= nil then snap.skinWeights = tostring(sw) end
    local sh = getUnityQualityProp("shadows"); if sh ~= nil then snap.unityShadows = tostring(sh) end
    local sd = getUnityQualityProp("shadowDistance"); if sd ~= nil then snap.unityShadowDist = sd end
    local pl = getUnityQualityProp("pixelLightCount"); if pl ~= nil then snap.pixelLightCount = pl end
    local rp = getUnityQualityProp("realtimeReflectionProbes"); if rp ~= nil then snap.realtimeReflectionProbes = rp end
  end)
  pcall(function()
    local q = Panda and Panda.Utility and Panda.Utility.Quality and Panda.Utility.Quality.QualityGradeSetting
    if not q then return end
    for _, key in ipairs({
      "QualityGrade", "FrameRate", "EnableVSync", "UpScaleGrade", "RenderScale", "ExtendScale",
      "ShadowGrade", "CSMShadowDistance", "PostEffectGrade", "LodBias",
      "SceneDetailGrade", "CharDetailGrade", "EffectDetailGrade", "CharLimit",
      "EnableOutline", "EnableAA", "EnableBloom", "EnableBloomLensflare",
      "EnableMotionBlur", "EnableSsr", "EnableVolumeFog", "EnableLightScattering",
      "SrpBatchSwitch", "IsLimitWorkerCount", "TextureQuality", "ApplySharpness",
    }) do
      local ok, val = pcall(function() return q[key] end)
      if ok and val ~= nil then
        if type(val) == "boolean" or type(val) == "number" then snap[key] = val else snap[key] = tostring(val) end
      end
    end
  end)
  return snap
end

-- Snapshot *before* calling any setters. Panda can update related Unity
-- properties (including shadow distance and vSync) as a side effect.
local pandaKeys = {
  -- Apply coarse Panda grades FIRST so they never clobber fine overrides (LodBias, ShadowGrade, RenderScale, etc.)!
  "PostEffectGrade", "SceneDetailGrade", "CharDetailGrade", "EffectDetailGrade",
  "FrameRate", "SrpBatchSwitch", "ShadowGrade", "CSMShadowDistance", "LodBias", "TextureQuality",
  "CharLimit", "EnableAA", "UpScaleGrade", "RenderScale", "EnableOutline", "EnableBloom",
  "EnableBloomLensflare", "EnableMotionBlur", "EnableSsr", "EnableVolumeFog",
  "EnableLightScattering", "ApplySharpness", "EnableVSync",
}
local unityKeys = {
  "shadows", "shadowDistance", "shadowCascades", "realtimeReflectionProbes",
  "lodBias", "anisotropicFiltering", "skinWeights", "vSyncCount",
  "pixelLightCount", "enableLODCrossFade", "billboardsFaceCameraPosition",
  "particleRaycastBudget", "softParticles", "softVegetation",
  "streamingMipmapsActive", "asyncUploadTimeSlice", "maxQueuedFrames",
}
local physicsKeys = {
  "defaultSolverIterations", "defaultSolverVelocityIterations", "reuseCollisionCallbacks",
}

local function setBackgroundLoadLow(owner, enableLow)
  pcall(function()
    local tApp = typeof("UnityEngine.Application")
    local tPrio = typeof("UnityEngine.ThreadPriority")
    local p = tApp and tolua.getproperty(tApp, "backgroundLoadingPriority") or nil
    if not (p and tPrio) then return end
    if enableLow then
      if owner.origBgLoadPriority == nil then
        owner.origBgLoadPriority = p:Get(nil, nil)
      end
      p:Set(nil, System.Enum.ToObject(tPrio, 0), nil) -- ThreadPriority.Low
    elseif owner.origBgLoadPriority ~= nil then
      p:Set(nil, owner.origBgLoadPriority, nil)
      owner.origBgLoadPriority = nil
    end
  end)
end

local function effectiveDisablePasses(baseMap, upScaleName)
  if type(baseMap) ~= "table" then return baseMap end
  local needDlss = (upScaleName == "EDLSS")
  local needFsr3 = (upScaleName == "EFSR3")
  if not needDlss and not needFsr3 then return baseMap end
  local out = {}
  for k, v in pairs(baseMap) do out[k] = v end
  if needDlss then
    out.DLSSRenderPass = nil
    out.DLSSCameraMatrixPass = nil
  elseif needFsr3 then
    out.FSR3CameraMatrixPass = nil
  end
  return out
end

local cachedPhys = nil
local function getPhysReflect()
  if cachedPhys ~= nil then return cachedPhys end
  local info = { ready = false, props = {} }
  pcall(function()
    pcall(require, "tolua.reflection")
    pcall(tolua.loadassembly, "UnityEngine.PhysicsModule")
    local tPhys = typeof("UnityEngine.Physics")
    if tPhys then
      info.tPhys = tPhys
      info.ready = true
    end
  end)
  if info.ready then cachedPhys = info end
  return info
end

local function getPhysicsProp(propName)
  local info = getPhysReflect()
  if not info or not info.ready then return nil end
  local ok, res = pcall(function()
    local prop = info.props[propName]
    if prop == nil then
      prop = tolua.getproperty(info.tPhys, propName)
      info.props[propName] = prop or false
    end
    if not prop then return nil end
    return prop:Get(nil, nil)
  end)
  if ok then return res end
end

local function setPhysicsProp(propName, val)
  local info = getPhysReflect()
  if not info or not info.ready then return false, "Physics type nil" end
  local ok, err = pcall(function()
    local prop = info.props[propName]
    if prop == nil then
      prop = tolua.getproperty(info.tPhys, propName)
      info.props[propName] = prop or false
    end
    if not prop then error("no phys prop " .. propName) end
    prop:Set(nil, val, nil)
  end)
  return ok, err
end

local function applyRenderPassesForTier(owner, disableMap)
  local report = { found = 0, toggled = 0, disabled = 0, enabled = 0, method = "none" }
  local okRun, errRun = pcall(function()
    local ref = getPassReflect()
    if not ref or not ref.ready or not ref.tPass then
      report.method = "reflect_unready"
      report.errs = ref and ref.errs or {}
      return
    end
    local objs = nil
    if ref.mFindAll then
      objs = ref.mFindAll:Call(ref.tPass)
    elseif UnityEngine and UnityEngine.Resources then
      objs = UnityEngine.Resources.FindObjectsOfTypeAll(ref.tPass)
    end
    if not objs then
      report.method = "find_nil"
      return
    end
    report.found = objs.Length
    local lf = ref.lfRuntimeActive or ref.lfActive
    local lfName = ref.lfRuntimeActive and "m_RuntimeActive" or "m_Active"
    if not owner.savedPasses then owner.savedPasses = {} end
    for i = 0, objs.Length - 1 do
      local passObj = objs[i]
      if passObj then
        local nm = ""
        pcall(function() nm = tostring(passObj.name or "") end)
        if nm ~= "" and (HEAVY_FPS_STRIP_PASSES[nm] or ALWAYS_KEEP_ON_PASSES[nm]) then
          if owner.savedPasses[nm] == nil and lf then
            local okGet, origVal = pcall(function() return lf:Get(passObj) end)
            if okGet and origVal ~= nil then owner.savedPasses[nm] = origVal end
          end
          local wantActive
          if ALWAYS_KEEP_ON_PASSES[nm] then
            wantActive = true
          elseif disableMap and disableMap[nm] == true then
            wantActive = false
          else
            local orig = owner.savedPasses[nm]
            wantActive = (orig ~= nil) and orig or true
          end
          local okSet = false
          if lf then
            okSet = pcall(function() lf:Set(passObj, wantActive) end)
            if okSet then report.method = lfName end
          end
          if not okSet and ref.mSetActive then
            okSet = pcall(function() ref.mSetActive:Call(passObj, wantActive) end)
            if okSet then report.method = "SetActive" end
          end
          if okSet then
            report.toggled = report.toggled + 1
            if wantActive then report.enabled = report.enabled + 1 else report.disabled = report.disabled + 1 end
          end
        end
      end
    end
  end)
  if not okRun then report.err = tostring(errRun) end
  return report
end

local function restoreRenderPasses(owner)
  local saved = owner.savedPasses
  if not saved or not next(saved) then return true end
  pcall(function()
    local ref = getPassReflect()
    if not ref or not ref.ready or not ref.tPass then return end
    local objs = ref.mFindAll and ref.mFindAll:Call(ref.tPass)
      or (UnityEngine and UnityEngine.Resources and UnityEngine.Resources.FindObjectsOfTypeAll(ref.tPass))
    if not objs then return end
    local lf = ref.lfRuntimeActive or ref.lfActive
    for i = 0, objs.Length - 1 do
      local passObj = objs[i]
      if passObj then
        local nm = ""
        pcall(function() nm = tostring(passObj.name or "") end)
        if nm ~= "" and saved[nm] ~= nil then
          local origVal = saved[nm]
          local okSet = lf and pcall(function() lf:Set(passObj, origVal) end) or false
          if not okSet and ref.mSetActive then
            pcall(function() ref.mSetActive:Call(passObj, origVal) end)
          end
        end
      end
    end
  end)
  owner.savedPasses = nil
  return true
end

local function qualitySettings()
  return Panda and Panda.Utility and Panda.Utility.Quality and Panda.Utility.Quality.QualityGradeSetting
end

local function readSetting(entry)
  if entry.kind == "panda" then return qualitySettings()[entry.key] end
  if entry.kind == "unity" then return getUnityQualityProp(entry.key) end
  if entry.kind == "physics" then return getPhysicsProp(entry.key) end
  return UnityEngine.Application.targetFrameRate
end

local function writeSetting(entry, value)
  if entry.kind == "panda" then
    local q = assert(qualitySettings())
    q[entry.key] = value
  elseif entry.kind == "unity" then
    local ok, why = setUnityQualityProp(entry.key, value)
    assert(ok, why)
  elseif entry.kind == "physics" then
    local ok, why = setPhysicsProp(entry.key, value)
    assert(ok, why)
  else
    UnityEngine.Application.targetFrameRate = value
  end
end

local function equalValue(a,b)
  if type(a)=="number" and type(b)=="number" then return math.abs(a-b) < 0.00001 end
  return a == b or tostring(a) == tostring(b)
end

local function captureSettings(owner)
  local entries = owner.settings
  if not entries then
    entries = {}
    for _,k in ipairs(pandaKeys) do entries[#entries+1] = {kind="panda",key=k,name=k} end
    for _,k in ipairs(unityKeys) do entries[#entries+1] = {kind="unity",key=k,name="UQ."..k} end
    for _,k in ipairs(physicsKeys) do entries[#entries+1] = {kind="physics",key=k,name="PHYS."..k} end
    entries[#entries+1] = {kind="app",key="targetFrameRate",name="targetFrameRate"}
    owner.settings = entries
    owner.originalGrade = readCurrentGradeName()
  end
  for _,e in ipairs(entries) do
    local ok,v = pcall(readSetting,e)
    e.current = nil
    if ok and v ~= nil then
      e.current = v
      if e.last == nil or not equalValue(v,e.last) then
        -- A native menu edit or a new scene now owns this value.
        e.before, e.last = v, nil
      end
    end
  end
  return entries
end

local function rememberChanges(entries)
  for _,e in ipairs(entries) do
    if e.current ~= nil then
      local ok, v = pcall(readSetting,e)
      if ok and v ~= nil then
        if equalValue(v,e.before) then e.last=nil else e.last=v end
      end
    end
  end
end

local function applySettings(owner, wanted, report)
  local entries = captureSettings(owner)
  for _,e in ipairs(entries) do
    local value = wanted[e.name]
    if value ~= nil then
      local ok,why = pcall(function()
        assert(e.current ~= nil, "no readable original")
        local current = readSetting(e)
        if not equalValue(current, value) then
          local actual = value
          if e.kind=="panda" and owner.enums[e.key] then
            actual = assert(parseEnumSafe(owner.enums[e.key],value))
          end
          writeSetting(e, actual)
          e.last = actual
          assert(equalValue(readSetting(e),value), "readback mismatch")
        end
        report.applied[e.name] = value
      end)
      if not ok then report.errors[e.name] = tostring(why) end
    end
  end
  rememberChanges(entries)
end

local cachedJobs = nil
local function getJobsReflect()
  if cachedJobs ~= nil then return cachedJobs end
  local info = { ready = false }
  pcall(function()
    pcall(require, "tolua.reflection")
    pcall(tolua.loadassembly, "UnityEngine.CoreModule")
    local tJobs = typeof("Unity.Jobs.LowLevel.Unsafe.JobsUtility")
    if tJobs then
      info.tJobs = tJobs
      info.prop = tolua.getproperty(tJobs, "JobWorkerCount")
      info.getter = tolua.getmethod(tJobs, "get_JobWorkerCount")
      info.setter = tolua.getmethod(tJobs, "set_JobWorkerCount", typeof("System.Int32"))
      info.reset = tolua.getmethod(tJobs, "ResetJobWorkerCount")
      info.ready = (info.prop ~= nil or info.getter ~= nil)
    end
  end)
  if info.ready then cachedJobs = info end
  return info
end

local function readJobWorkers(info)
  if info.getter then
    local ok, v = pcall(info.getter.Call, info.getter)
    if ok and tonumber(v) then return math.floor(tonumber(v)) end
  end
  if info.prop then
    local ok, v = pcall(info.prop.Get, info.prop, nil, nil)
    if ok and tonumber(v) then return math.floor(tonumber(v)) end
  end
  return nil
end

local function writeJobWorkers(info, count)
  if info.setter then
    local ok = pcall(info.setter.Call, info.setter, count)
    if ok then return true end
  end
  if info.prop then
    local ok = pcall(info.prop.Set, info.prop, nil, count, nil)
    if ok then return true end
  end
  return false
end

local function applyJobWorkers(owner, targetCount)
  if not owner.cfg.tune_job_workers then return nil end
  local info = getJobsReflect()
  if not info or not info.ready then return nil end
  local applied = nil
  pcall(function()
    local cur = readJobWorkers(info)
    if not cur then return end
    if owner.origJobWorkers == nil then owner.origJobWorkers = cur end
    if targetCount and owner.origJobWorkers > 12 and cur ~= targetCount then
      local clamped = math.max(4, math.min(owner.origJobWorkers, math.floor(targetCount)))
      writeJobWorkers(info, clamped)
      applied = readJobWorkers(info)
    elseif (not targetCount) and owner.origJobWorkers and cur ~= owner.origJobWorkers then
      if info.reset then pcall(info.reset.Call, info.reset) else writeJobWorkers(info, owner.origJobWorkers) end
      applied = readJobWorkers(info)
    end
  end)
  return applied
end

local function restoreJobWorkers(owner)
  if owner.origJobWorkers == nil then return end
  local info = getJobsReflect()
  if info and info.ready then
    pcall(function()
      if info.reset then info.reset:Call() else writeJobWorkers(info, owner.origJobWorkers) end
    end)
  end
  owner.origJobWorkers = nil
end

local function tuneLua(owner)
  if owner.luaGc or _VERSION ~= "Lua 5.3" then return end
  if not collectgarbage("isrunning") then
    -- BPSR can temporarily pause Lua GC during startup/loading; arm deferred retry!
    owner.pendingGcTune = true
    owner.gcTuneAttempts = (owner.gcTuneAttempts or 0)
    return
  end
  local saved = {}
  owner.luaGc = saved
  owner.pendingGcTune = false
  saved.pause = collectgarbage("setpause", 110)
  saved.step = collectgarbage("setstepmul", 240)
end

local function restoreGc(owner)
  owner.pendingGcTune = false
  local saved = owner.luaGc
  if not saved then return end
  -- Lua 5.3 has no getter. Preserve a later change by a different owner.
  if saved.step then
    local current = collectgarbage("setstepmul",saved.step)
    if current ~= 240 then collectgarbage("setstepmul",current) end
  end
  if saved.pause then
    local current = collectgarbage("setpause",saved.pause)
    if current ~= 110 then collectgarbage("setpause",current) end
  end
  owner.luaGc = nil
end

restoreAll = function(owner)
  if owner.stopBeat then owner.stopBeat() end
  if owner.stopUnity then owner.stopUnity() end
  owner.capture = nil
  restoreGc(owner)
  restoreJobWorkers(owner)
  restoreRenderPasses(owner)
  local entries = owner.settings
  if not entries then return true end
  local failures = {}
  -- Determine ownership before restoring coupled values. A native selection
  -- made just before F4 must win over the previous overlay profile.
  local grade = readCurrentGradeName()
  local switched = grade ~= owner.lastObservedGrade and mapGradeNameToTier(grade) ~= nil
  local edited = false
  for _,e in ipairs(entries) do
    local ok,v = pcall(readSetting,e)
    e.restore = e.last ~= nil and ok and equalValue(v,e.last)
    if e.kind=="panda" then
      if switched then e.restore = false end
      if e.before~=nil and not e.restore and not equalValue(e.before,v) then edited=true end
    end
  end
  if not edited and not switched and grade=="ECustom" and mapGradeNameToTier(owner.originalGrade) then
    local ok,why = pcall(function()
      local q=assert(qualitySettings())
      q.QualityGrade=assert(parseEnumSafe(owner.enums.QualityGrade,owner.originalGrade))
    end)
    if not ok then failures[#failures+1] = tostring(why) end
  end
  for _,e in ipairs(entries) do
    if e.restore then
      local ok,why = pcall(function()
        if not equalValue(readSetting(e),e.before) then writeSetting(e,e.before) end
        assert(equalValue(readSetting(e),e.before), "restore readback mismatch")
      end)
      if ok then e.last=nil else failures[#failures+1] = e.name.." "..tostring(why) end
    end
  end
  if #failures>0 then return false,table.concat(failures,", ") end
  setBackgroundLoadLow(owner, false)
  owner.upscalerOverride, owner.scaleOverride = nil, nil
  owner.settings,owner.originalGrade,owner.target = nil,nil,nil
  return true
end

local function targetFor(owner, prof)
  if not owner.cfg.native_uncap then return nil end
  local n = prof and prof.id ~= "low" and prof.targetFps or tonumber(owner.cfg.target_fps)
  return n == -1 and n or math.max(30, math.min(1000, math.floor(n or -1)))
end

local function setTarget(owner, wanted, prof)
  owner.target = targetFor(owner, prof)
  if owner.target then
    wanted.FrameRate = "EUnlimit"
    wanted.EnableVSync = false
    wanted["UQ.vSyncCount"] = 0
    wanted.targetFrameRate = owner.target
  end
end

applyTierProfile = function(tierId, fromNativeSwitch)
  local prof = TIER_PROFILES[tostring(tierId or ""):lower()]
  local owner = rawget(_G,KEY)
  if not prof or not owner or not owner.active then return false, "tier or overlay unavailable" end
  if not qualitySettings() then return false, "quality service unavailable" end
  if owner.capture then
    owner.captureResult = {err="tier changed",tag=owner.capture.tag}
    owner.capture=nil
  end
  if fromNativeSwitch and owner.settings then
    -- The in-game selector has already applied its own preset. Never write
    -- the previous tier's Panda values into this new native configuration.
    owner.originalGrade=readCurrentGradeName()
    for _,e in ipairs(owner.settings) do
      if e.kind=="panda" then e.last=nil end
    end
  end
  local report = {tier=prof.id, label=prof.label, tuning=prof.tuning, applied={}, errors={}}
  local wanted = {}
  for k,v in pairs(prof.quality) do wanted[k] = v end
  for k,v in pairs(prof.unityQuality) do wanted["UQ."..k] = v end
  if type(prof.physics) == "table" then
    for k,v in pairs(prof.physics) do wanted["PHYS."..k] = v end
  end
  wanted["UQ.anisotropicFiltering"] = prof.aniso
  wanted["UQ.lodBias"] = prof.quality.LodBias
  if owner.upscalerOverride then wanted.UpScaleGrade = owner.upscalerOverride end
  if owner.scaleOverride then wanted.RenderScale = owner.scaleOverride end
  if wanted.UpScaleGrade=="EDLSS" and owner.engine.dlss_supported~=true then
    wanted.UpScaleGrade="ENone"
    report.upscale_fallback="DLSS support unconfirmed"
  end
  setTarget(owner,wanted,prof)
  applySettings(owner,wanted,report)
  pcall(function()
    local q = qualitySettings()
    if q and type(q.applyLodBias) == "function" then q.applyLodBias() end
    if q and type(q.applyEnableOutline) == "function" then q.applyEnableOutline() end
    if q and type(q.applyEffectDetailGrade) == "function" then q.applyEffectDetailGrade() end
  end)
  report.passes = applyRenderPassesForTier(owner, effectiveDisablePasses(prof.disablePasses, wanted.UpScaleGrade))
  setBackgroundLoadLow(owner, prof.bgLoadLow == true)
  local jw = applyJobWorkers(owner, prof.jobWorkers)
  if jw ~= nil then report.job_workers = jw end
  local ok,why=pcall(tuneLua,owner)
  if not ok then report.errors.lua_gc=tostring(why) end
  if owner.luaGc then report.lua_gc={pause=110,stepmul=240} end
  owner.activeTier,owner.activeTierBadge,owner.activeTierLabel = prof.id,prof.badge,prof.label
  owner.lastTierReport=report
  owner.lastObservedGrade=readCurrentGradeName()
  owner.cachedQualitySnap=readCurrentQualitySnapshot()
  owner.engine=engineSnapshot()
  owner.pendingSceneReapply,owner.retryTier=nil,nil
  clearSamples(owner)
  return true,report
end

local function useCustom(owner)
  if owner.cfg.adaptive_presets == false then
    owner.activeTier,owner.activeTierBadge,owner.activeTierLabel="custom","STOCK","Stock"
  else
    owner.activeTier,owner.activeTierBadge,owner.activeTierLabel="custom","CUST","Custom"
  end
  local wanted,report={},{tier="custom",applied={},errors={}}
  if owner.cfg.enforce_optimal_runtime then wanted.SrpBatchSwitch=true end
  setTarget(owner,wanted)
  if next(wanted) then applySettings(owner,wanted,report) end
  owner.lastTierReport=report
  owner.lastObservedGrade=readCurrentGradeName()
  owner.cachedQualitySnap=readCurrentQualitySnapshot()
  clearSamples(owner)
end

-- CollectionCount is available even in players without a reflected
-- GarbageCollector class. Negative counts mean unsupported, never zero.
local function collections(method)
  if method then
    local ok,a,b,c = pcall(function()
      return tonumber(method:Call(0)),tonumber(method:Call(1)),tonumber(method:Call(2))
    end)
    if ok and a and b and c then return a,b,c end
  end
  return -1,-1,-1
end

local function captureCollections(c,result)
  local a,b,d=collections(c.counter)
  if a>=0 and c.g0>=0 then
    result.cs_gc_gen0,result.cs_gc_gen1,result.cs_gc_gen2=a-c.g0,b-c.g1,d-c.g2
  else
    result.cs_gc_gen0,result.cs_gc_gen1,result.cs_gc_gen2=-1,-1,-1
  end
end

-- Exact nearest-rank tails over a continuous capture. Keep only the slowest
-- 1% (at most 181 numbers), with no final sort or per-frame sample tables.
local function startCapture(owner, spec)
  if type(spec)~="table" or spec.affinity or spec.gc or spec.dlss then
    return {err="capture accepts frames only"}
  end
  if owner.capture or owner._bpActive or owner._upActive then return {err="busy"} end
  local n = math.floor(math.max(1000,math.min(18000,tonumber(spec.frames) or 3600)))
  owner.captureResult=nil
  owner.capture={tag=owner.lastCmdTag, target=n, frames=0, scene=owner.lastSceneKey, tier=owner.activeTier,
    tail={}, count99=n-math.ceil(n*.99)+1, count999=n-math.ceil(n*.999)+1,
    elapsed=0, sum=0, sumSq=0, spikes=0, peakTaskMs=0, stalls={}}
  pcall(function()
    owner.capture.counter=tolua.getmethod(typeof("System.GC"),"CollectionCount",typeof("System.Int32"))
  end)
  return {started=true, frames=n}
end

local function captureFrame(owner,dt)
  local c=owner.capture
  c.elapsed=c.elapsed+dt
  if c.elapsed>300 or c.scene~=owner.lastSceneKey or c.tier~=owner.activeTier then
    owner.captureResult={tag=c.tag,err="timeout or scene/tier change"}
    owner.capture=nil
    return
  end
  if c.elapsed<2 then return end
  local kb=collectgarbage("count")
  if c.frames==0 then
    c.luaStart,c.lastKb=math.floor(kb),kb
    c.g0,c.g1,c.g2=collections(c.counter)
  end
  local a,k=c.tail,c.count99
  if #a<k or dt>a[k] then
    local j=math.min(#a+1,k)
    while j>1 and dt>a[j-1] do a[j]=a[j-1]; j=j-1 end
    a[j]=dt
  end
  c.frames=c.frames+1
  c.sum,c.sumSq=c.sum+dt,c.sumSq+dt*dt
  if dt>=.016 then
    c.spikes=c.spikes+1
    if #c.stalls<8 or dt>=a[1] then
      -- unscaledDeltaTime describes the preceding frame. This is correlation,
      -- not a claim that a particular listener or a GC caused a long frame.
      local spike={frame=c.frames,dt_ms=rounded(dt*1000,1000),
        previous_overlay_task=c.previousTask or "none", task_ms=c.previousMs or 0,
        lua_delta_kb=rounded(kb-c.lastKb,10)}
      captureCollections(c,spike)
      c.stalls[math.min(8,#c.stalls+1)]=spike
    end
  end
  c.previousTask,c.previousMs,c.lastKb=nil,nil,kb
  if c.frames<c.target then return end
  local mean=c.sum/c.frames
  owner.capture=nil
  owner.captureResult={
    tag=c.tag, tier=c.tier, frames=c.frames, scene=c.scene, fps=1/mean, frametime_ms=1000*mean,
    low_1pct=1/a[k], low_01pct=1/a[c.count999], max_frame_ms=1000*a[1], spikes_over_16ms=c.spikes,
    stddev_ms=1000*math.sqrt(math.max(0,c.sumSq/c.frames-mean*mean)),
    lua_kb_start=c.luaStart,lua_kb_end=math.floor(kb),stalls=c.stalls,
    peak_overlay_task=c.peakTask,peak_overlay_task_ms=c.peakTaskMs,
  }
  captureCollections(c,owner.captureResult)
end

-- One-shot live combat burst profiler (zero background loops — only runs when explicitly triggered!)
runBurstDiag = function()
  local out = { ps_top = {}, canvas_top = {}, lua_kb = 0 }
  pcall(function()
    out.lua_kb = math.floor(collectgarbage("count"))
    out.fsMode = tostring(UnityEngine.Screen.fullScreenMode)
    out.tfr = UnityEngine.Application.targetFrameRate
    pcall(tolua.loadassembly, "UnityEngine.CoreModule")
    pcall(tolua.loadassembly, "UnityEngine.ParticleSystemModule")
    pcall(tolua.loadassembly, "UnityEngine.UIModule")
    local tObj = typeof("UnityEngine.Object")
    local mFind = tObj and tolua.getmethod(tObj, "FindObjectsOfType", typeof(System.Type))
    if not mFind then return end

    -- 1. All active ParticleSystems grouped by root prefab name (catches non-boyce hit/crit/imagine/common VFX!)
    pcall(function()
      local tPs = typeof("UnityEngine.ParticleSystem")
      local pPlay = tPs and tolua.getproperty(tPs, "isPlaying")
      local pCnt = tPs and tolua.getproperty(tPs, "particleCount")
      local arr = tPs and mFind:Call(tPs)
      local byRoot = {}
      local totalPs, playingPs, totalP = 0, 0, 0
      for i = 0, (arr and arr.Length or 0) - 1 do
        local ps = arr[i]
        if ps then
          totalPs = totalPs + 1
          local isP = pPlay and pPlay:Get(ps, nil)
          local pc = (pCnt and tonumber(pCnt:Get(ps, nil))) or 0
          if isP then playingPs = playingPs + 1 end
          totalP = totalP + pc
          if isP or pc > 0 then
            local cur = ps.transform
            local rn = tostring(cur.name or "?")
            for d = 1, 8 do
              local okp, par = pcall(function() return cur.parent end)
              if not okp or not par then break end
              cur = par
              local pnm = tostring(cur.name or "")
              if pnm ~= "" and not string.find(pnm, "Pool", 1, true) and not string.find(pnm, "Effect", 1, true) then
                rn = pnm
              end
            end
            local e = byRoot[rn]
            if not e then e = { n = rn, ps = 0, p = 0 }; byRoot[rn] = e end
            e.ps = e.ps + 1
            e.p = e.p + pc
          end
        end
      end
      local list = {}
      for _, v in pairs(byRoot) do list[#list + 1] = v end
      table.sort(list, function(a, b) return (a.p * 10 + a.ps) > (b.p * 10 + b.ps) end)
      for i = 1, math.min(20, #list) do out.ps_top[i] = list[i] end
      out.ps_active = totalPs; out.ps_playing = playingPs; out.particles = totalP
    end)

    -- 2. Active Canvases + TMP_Text count + Graphic count (floating damage numbers & combat HUD load!)
    pcall(function()
      local tCv = typeof("UnityEngine.Canvas")
      local arr = tCv and mFind:Call(tCv)
      out.canvases = arr and arr.Length or 0
      local cvList = {}
      for i = 0, math.min(200, (arr and arr.Length or 0) - 1) do
        local c = arr[i]
        if c then
          pcall(function()
            local kids = c.transform and c.transform.childCount or 0
            if kids > 0 then cvList[#cvList + 1] = { n = tostring(c.name or "?"), k = kids } end
          end)
        end
      end
      table.sort(cvList, function(a, b) return a.k > b.k end)
      for i = 1, math.min(15, #cvList) do out.canvas_top[i] = cvList[i] end
    end)
    pcall(function()
      local tTmp = typeof("TMPro.TMP_Text")
      local arr = tTmp and mFind:Call(tTmp)
      out.tmp_texts = arr and arr.Length or 0
    end)
    pcall(function()
      local tLt = typeof("UnityEngine.Light")
      local arr = tLt and mFind:Call(tLt)
      out.lights = arr and arr.Length or 0
    end)
    pcall(function()
      local tAnim = typeof("UnityEngine.Animator")
      local arr = tAnim and mFind:Call(tAnim)
      out.animators = arr and arr.Length or 0
    end)
    pcall(function()
      local ub = UpdateBeat and UpdateBeat.list
      local cnt = 0
      if type(ub) == "table" then
        local node = ub._next
        while node and node ~= ub and cnt < 5000 do cnt = cnt + 1; node = node._next end
      end
      out.update_beat = cnt
    end)
    -- 3. Inspect native BPSR E.SettingID combat/damage/effect/HUD keys & current values
    pcall(function()
      if E and type(E.SettingID) == "table" then
        local sets = {}
        local getFn = Z and Z.SettingVM and Z.SettingVM.Get
        for k, id in pairs(E.SettingID) do
          local kl = string.lower(tostring(k))
          if string.find(kl, "effect", 1, true) or string.find(kl, "damage", 1, true) or string.find(kl, "num", 1, true)
            or string.find(kl, "hud", 1, true) or string.find(kl, "hit", 1, true) or string.find(kl, "shake", 1, true)
            or string.find(kl, "skill", 1, true) or string.find(kl, "battle", 1, true) or string.find(kl, "fight", 1, true)
            or string.find(kl, "float", 1, true) or string.find(kl, "show", 1, true) or string.find(kl, "name", 1, true)
            or string.find(kl, "player", 1, true) or string.find(kl, "other", 1, true) or string.find(kl, "team", 1, true) then
            local val = "?"
            if type(getFn) == "function" then
              local okv, v = pcall(getFn, id)
              if okv then val = tostring(v) end
            end
            sets[tostring(k)] = tostring(id) .. "=" .. val
          end
        end
        out.setting_ids = sets
      end
    end)
  end)
  return out
end

-- Passive non-intrusive UpdateBeat / LateUpdateBeat + GC / Spike frame profiler.
-- Wraps listener callbacks for `targetFrames` frames, records exact per-listener avg & max spike ms + Lua GC deltas,
-- restores original callbacks cleanly, and saves `beat_profile.json`!
startBeatProfile = function(targetFrames)
  local owner = rawget(_G, KEY)
  if not owner then return { err = "no owner" } end
  if owner._bpActive then return { err = "already running" } end
  targetFrames = math.max(60, math.min(1200, tonumber(targetFrames) or 450))
  local wrapped = {}
  local monitorListener
  local function stop()
    if monitorListener then pcall(UpdateBeat.RemoveListener,UpdateBeat,monitorListener) end
    for _,w in ipairs(wrapped) do
      if w.target[w.field] == w.proxy then w.target[w.field] = w.orig end
    end
    owner.stopBeat,owner._bpActive=nil,false
  end
  owner.stopBeat=stop
  local stats = {}
  local curFrame = { ub_ms = 0, lub_ms = 0 }

  local function wrapBeat(beatObj, beatName)
    if not beatObj or type(beatObj.list) ~= "table" then return 0 end
    local head = beatObj.list
    local node = head._next
    local cnt = 0
    while node and node ~= head and cnt < 500 do
      local val = node.value
      local origFn = nil
      local isTable = (type(val) == "table" and type(val.func) == "function")
      if isTable then origFn = val.func
      elseif type(val) == "function" then origFn = val end
      if origFn then
        local info = debug and debug.getinfo and debug.getinfo(origFn, "Sl")
        local src = (info and tostring(info.short_src or info.source or "?")) or "?"
        local line = (info and tonumber(info.linedefined)) or 0
        local key = beatName .. ":" .. src .. ":" .. tostring(line) .. "#" .. tostring(cnt)
        local st = { k = key, beat = beatName, src = src, line = line, total_ms = 0, max_ms = 0, calls = 0 }
        stats[#stats + 1] = st
        local function record(t0, ...)
          local dtMs = (os.clock() - t0) * 1000.0
          st.total_ms = st.total_ms + dtMs
          if dtMs > st.max_ms then st.max_ms = dtMs end
          st.calls = st.calls + 1
          if beatName == "UB" then curFrame.ub_ms = curFrame.ub_ms + dtMs
          else curFrame.lub_ms = curFrame.lub_ms + dtMs end
          return ...
        end
        local function proxy(...)
          local started = os.clock()
          return record(started, origFn(...))
        end
        if isTable then
          val.func = proxy
          wrapped[#wrapped + 1] = { target = val, field = "func", orig = origFn, proxy = proxy }
        else
          node.value = proxy
          wrapped[#wrapped + 1] = { target = node, field = "value", orig = origFn, proxy = proxy }
        end
        cnt = cnt + 1
      end
      node = node._next
    end
    return cnt
  end

  local nUb = wrapBeat(UpdateBeat, "UB")
  local nLub = wrapBeat(LateUpdateBeat, "LUB")
  local frames = 0
  local spikes = {}
  local sumDt, sumUb, sumLub = 0, 0, 0
  local prevKb = collectgarbage("count")
  local startKb = prevKb
  local startClock = os.clock()
  local gcDrops = 0
  local gcDropMaxKb = 0

  owner._bpActive = true
  local finishFn
  local maxFrameMs=0
  monitorListener = UpdateBeat:CreateListener(function()
    if not owner._bpActive then return end
    local dtMs=(deltaTime() or 0)*1000
    maxFrameMs=math.max(maxFrameMs,dtMs)
    local nowKb = collectgarbage("count")
    local dKb = nowKb - prevKb
    if dKb < -1000 then
      gcDrops = gcDrops + 1
      if (-dKb) > gcDropMaxKb then gcDropMaxKb = -dKb end
    end
    frames = frames + 1
    sumDt = sumDt + dtMs
    sumUb = sumUb + curFrame.ub_ms
    sumLub = sumLub + curFrame.lub_ms
    if dtMs >= 16.0 then
      spikes[#spikes + 1] = {
        f = frames,
        dt_ms = tonumber(string.format("%.2f", dtMs)),
        ub_ms = tonumber(string.format("%.2f", curFrame.ub_ms)),
        lub_ms = tonumber(string.format("%.2f", curFrame.lub_ms)),
        gc_dkb = math.floor(dKb),
        lua_kb = math.floor(nowKb),
      }
    end
    curFrame.ub_ms = 0
    curFrame.lub_ms = 0
    prevKb = nowKb
    if frames >= targetFrames then
      finishFn()
    end
  end, nil)

  finishFn = function()
    stop()
    local elapsed = math.max(0.001, os.clock() - startClock)
    table.sort(stats, function(a, b) return a.total_ms > b.total_ms end)
    local topAvg = {}
    for i = 1, math.min(18, #stats) do
      local s = stats[i]
      topAvg[i] = {
        beat = s.beat, src = s.src, line = s.line,
        avg_ms = tonumber(string.format("%.3f", s.total_ms / math.max(1, frames))),
        max_ms = tonumber(string.format("%.2f", s.max_ms)),
        tot_ms = tonumber(string.format("%.1f", s.total_ms)),
        calls = s.calls,
      }
    end
    table.sort(stats, function(a, b) return a.max_ms > b.max_ms end)
    local topSpike = {}
    for i = 1, math.min(12, #stats) do
      local s = stats[i]
      topSpike[i] = {
        beat = s.beat, src = s.src, line = s.line,
        max_ms = tonumber(string.format("%.2f", s.max_ms)),
        avg_ms = tonumber(string.format("%.3f", s.total_ms / math.max(1, frames))),
      }
    end
    table.sort(spikes, function(a, b) return a.dt_ms > b.dt_ms end)
    local topFrames = {}
    for i = 1, math.min(15, #spikes) do topFrames[i] = spikes[i] end
    local report = {
      frames = frames,
      elapsed_s = tonumber(string.format("%.2f", elapsed)),
      avg_fps = tonumber(string.format("%.1f", frames / elapsed)),
      avg_dt_ms = tonumber(string.format("%.2f", sumDt / math.max(1, frames))),
      avg_ub_ms = tonumber(string.format("%.2f", sumUb / math.max(1, frames))),
      avg_lub_ms = tonumber(string.format("%.2f", sumLub / math.max(1, frames))),
      lua_kb_start = math.floor(startKb),
      lua_kb_end = math.floor(prevKb),
      gc_drops = gcDrops,
      gc_drop_max_kb = math.floor(gcDropMaxKb),
      max_frame_ms = rounded(maxFrameMs,1000),
      spikes_over_16ms = #spikes,
      top_spike_frames = topFrames,
      top_listeners_avg = topAvg,
      top_listeners_max = topSpike,
    }
    pcall(saveJson,paths.Runtime("beat_profile.json"),report)
  end

  assert(UpdateBeat:AddListener(monitorListener)~=false, "beat monitor registration failed")
  return { started = true, target_frames = targetFrames, ub_wrapped = nUb, lub_wrapped = nLub }
end

-- Unity Engine Subsystem & GC Profiler (writes unity_profile.json after `targetFrames` frames)
startUnityProfile = function(targetFrames)
  local owner = rawget(_G, KEY)
  if not owner then return { err = "no owner" } end
  if owner._upActive then return { err = "already running" } end
  targetFrames = math.max(30, math.min(600, tonumber(targetFrames) or 180))

  pcall(require, "tolua.reflection")
  pcall(tolua.loadassembly, "UnityEngine")
  pcall(tolua.loadassembly, "UnityEngine.CoreModule")
  pcall(tolua.loadassembly, "mscorlib")

  local names = {
    "PlayerLoop",
    "BehaviourUpdate",
    "LateBehaviourUpdate",
    "FixedBehaviourUpdate",
    "CoroutinesDelayedCalls",
    "Physics.Processing",
    "Physics.FixedUpdate",
    "Canvas.SendWillRenderCanvases",
    "UIEvents.WillRenderCanvases",
    "UGUI.Rendering.EmitWorldScreenspaceCameraGeometry",
    "ParticleSystem.Update",
    "ParticleSystem.ScheduleGeometryJobs",
    "Animation.Update",
    "Animator.Update",
    "Director.Evaluate",
    "Camera.Render",
    "RenderPipelineManager.DoRenderLoop_Internal",
    "Culling",
    "Gfx.WaitForPresentOnGfxThread",
    "Gfx.WaitForCommands",
    "Gfx.PresentFrame",
    "WaitForTargetFPS",
    "Audio.Update",
    "GC.Alloc",
    "GC.Collect",
    "LuaLooper.Update",
    "LuaLooper.LateUpdate",
    "LuaLooper.FixedUpdate",
    "EarlyUpdate.UpdateKinematics",
    "PreLateUpdate.DirectorUpdateAnimationEnd",
    "PostLateUpdate.FinishFrameRendering",
    "PostLateUpdate.ParticleSystemEndUpdateAll",
  }

  local tRec = typeof("UnityEngine.Profiling.Recorder")
  local mGet = tRec and tolua.getmethod(tRec, "Get", typeof("System.String"))
  local pValid = tRec and tolua.getproperty(tRec, "isValid")
  local pEnabled = tRec and tolua.getproperty(tRec, "enabled")
  local pNs = tRec and tolua.getproperty(tRec, "elapsedNanoseconds")
  local pCnt = tRec and tolua.getproperty(tRec, "sampleBlockCount")

  local recs = {}
  local fbListener, monListener
  local function stop()
    if monListener then pcall(UpdateBeat.RemoveListener,UpdateBeat,monListener) end
    if fbListener then pcall(FixedUpdateBeat.RemoveListener,FixedUpdateBeat,fbListener) end
    for _,e in ipairs(recs) do
      if e.changed then pcall(function() pEnabled:Set(e.r,false,nil) end) end
    end
    owner.stopUnity,owner._upActive=nil,false
  end
  owner.stopUnity=stop
  local validCount = 0
  if mGet then
    for _, nm in ipairs(names) do
      pcall(function()
        local r = mGet:Call(nm)
        if r and pValid and pValid:Get(r, nil) then
          local changed=false
          if pEnabled and pEnabled:Get(r,nil)==false then
            pEnabled:Set(r,true,nil)
            changed=true
          end
          recs[#recs + 1] = {name=nm,r=r,changed=changed,sum_ns=0,max_ns=0,calls=0}
          validCount = validCount + 1
        end
      end)
    end
  end

  local tGc = typeof("System.GC")
  local mCc = tGc and tolua.getmethod(tGc, "CollectionCount", typeof("System.Int32"))
  local mMem = tGc and tolua.getmethod(tGc, "GetTotalMemory", typeof("System.Boolean"))
  local function readGc()
    local g0, g1, g2, mem = -1, -1, -1, -1
    pcall(function()
      if mCc then
        g0 = tonumber(mCc:Call(0)) or -1
        g1 = tonumber(mCc:Call(1)) or -1
        g2 = tonumber(mCc:Call(2)) or -1
      end
      if mMem then mem = tonumber(mMem:Call(false)) or -1 end
    end)
    return g0, g1, g2, mem
  end

  local engine=engineSnapshot()
  local gcMode=engine.gc_mode
  local function change(a,b) return (a<0 or b<0) and -1 or b-a end

  local fixedDt = -1
  pcall(function() fixedDt = tonumber(UnityEngine.Time.fixedDeltaTime) or -1 end)

  local g0s, g1s, g2s, memS = readGc()
  local frames = 0
  local sumDt = 0
  local fixedCalls = 0
  local startClock = os.clock()
  local qSnap = readCurrentQualitySnapshot()

  if FixedUpdateBeat then
    pcall(function()
      fbListener = FixedUpdateBeat:CreateListener(function() fixedCalls = fixedCalls + 1 end, nil)
      FixedUpdateBeat:AddListener(fbListener)
    end)
  end

  owner._upActive = true
  monListener = UpdateBeat:CreateListener(function()
    if not owner._upActive then return end
    local dtMs=(deltaTime() or 0)*1000
    frames = frames + 1
    sumDt = sumDt + dtMs
    if frames > 2 then
      for _, e in ipairs(recs) do
        pcall(function()
          local ns = tonumber(pNs:Get(e.r, nil)) or 0
          local bc = pCnt and (tonumber(pCnt:Get(e.r, nil)) or 0) or 0
          e.sum_ns = e.sum_ns + ns
          if ns > e.max_ns then e.max_ns = ns end
          e.calls = e.calls + bc
        end)
      end
    end
    if frames >= targetFrames then
      stop()
      local elapsed = math.max(0.001, os.clock() - startClock)
      local g0e, g1e, g2e, memE = readGc()
      local sampN = math.max(1, frames - 2)
      local list = {}
      for _, e in ipairs(recs) do
        list[#list + 1] = {
          name = e.name,
          avg_ms = tonumber(string.format("%.3f", (e.sum_ns / sampN) / 1e6)),
          max_ms = tonumber(string.format("%.3f", e.max_ns / 1e6)),
          avg_calls = tonumber(string.format("%.2f", e.calls / sampN)),
        }
      end
      table.sort(list, function(a, b) return a.avg_ms > b.avg_ms end)
      local rep = {
        frames = frames,
        elapsed_s = tonumber(string.format("%.2f", elapsed)),
        avg_fps = tonumber(string.format("%.1f", frames / elapsed)),
        avg_dt_ms = tonumber(string.format("%.2f", sumDt / math.max(1, frames))),
        recorders_valid = validCount,
        fixed_dt = fixedDt,
        fixed_ticks = fixedCalls,
        gc_mode = gcMode,
        engine = engine,
        cs_gc_gen0 = change(g0s,g0e),
        cs_gc_gen1 = change(g1s,g1e),
        cs_gc_gen2 = change(g2s,g2e),
        cs_mem_start_mb = tonumber(string.format("%.1f", memS / (1024 * 1024))),
        cs_mem_end_mb = tonumber(string.format("%.1f", memE / (1024 * 1024))),
        quality = qSnap,
        samplers = list,
      }
      pcall(saveJson,paths.Runtime("unity_profile.json"),rep)
    end
  end, nil)
  assert(UpdateBeat:AddListener(monListener)~=false, "Unity monitor registration failed")

  return { started = true, target_frames = targetFrames, recorders_valid = validCount, gc_mode = gcMode }
end

-- Only graphics controls with readable originals can be changed from a
-- benchmark command. Keep diagnostics, never hide the HUD or pause combat.
local function inspectPasses(applied)
      pcall(function()
        local ref = getPassReflect()
        local passList = {}
        if ref and ref.ready and ref.tPass then
          local objs = ref.mFindAll and ref.mFindAll:Call(ref.tPass) or nil
          if objs then
            for i = 0, objs.Length - 1 do
              local p = objs[i]
              if p then
                local nm = tostring(p.name or "?")
                local act = nil
                local ract = nil
                if ref.lfActive then pcall(function() act = ref.lfActive:Get(p) end) end
                if ref.lfRuntimeActive then pcall(function() ract = ref.lfRuntimeActive:Get(p) end) end
                passList[#passList + 1] = { name = nm, active = act, runtimeActive = ract }
              end
            end
          end
        end
        applied.passes_probe = {
          ready = ref and ref.ready or false,
          hasSetActive = ref and ref.mSetActive ~= nil or false,
          hasRuntimeField = ref and ref.lfRuntimeActive ~= nil or false,
          hasActiveField = ref and ref.lfActive ~= nil or false,
          boolFields = ref and ref.boolFieldNames or {},
          errs = ref and ref.errs or {},
          count = #passList,
          passes = passList,
        }
      end)
end

local function requestReload(owner)
  if not saveJson(owner.cmdPath,{}) then return {err="command clear failed"} end
  local bootstrap=rawget(_G,"__EXT_MANAGED_BOOTSTRAP") or rawget(_G,"__EXT_PRELOAD")
  if bootstrap and bootstrap.f4_active and bootstrap.initialized and bootstrap.phase=="ready" then
    bootstrap.i18n_reload=true
    return {queued=true}
  end
  local ok,_,why=require("ext.loader"):Reload()
  return {reloaded=ok==true,err=why}
end

local function beginProfiler(owner, start, frames, cancelKey)
  if owner.capture then return {err="capture running"} end
  local ok,report=pcall(start,frames)
  if ok then return report end
  if owner[cancelKey] then owner[cancelKey]() end
  return {err=tostring(report)}
end

local function applyLiveQualityCommand(owner,cmd)
  if cmd.reload then return requestReload(owner) end
  local applied = {}
  local rejected = {}
  local function reject(k) rejected[#rejected+1]=k end
  for _,key in ipairs({"combatAB","camera","physics","crowdCull","uiClutter","uiSparkles",
      "raycasters","boyceVfxMode","vfxTierStripMode","setPasses","stripHeavyPasses",
      "shaderLodCap","boostCpu","fullScreenMode","stopNetLogger"}) do
    if cmd[key]~=nil then reject(key) end
  end
  if cmd.tier then
    local ok,report=M.ApplyTier(cmd.tier)
    if ok then applied.tier=report else applied.err=report end
  end
  if cmd.dumpEnums then
    applied.enums={}
    for k,v in pairs(owner.enums) do applied.enums[k]=listEnumNames(k,v) end
    applied.currentGrade=readCurrentGradeName()
  end
  if cmd.probePasses then inspectPasses(applied) end
  if cmd.burstDiag then applied.burstDiag=runBurstDiag() end
  if type(cmd.gameSettings)=="table" then
    applied.gameSettings={}
    local vm=(Z and Z.VMMgr and Z.VMMgr.GetVM and Z.VMMgr.GetVM("setting")) or (Z and Z.SettingVM)
    for k,v in pairs(cmd.gameSettings) do
      local id=(E and E.SettingID and E.SettingID[k]) or tonumber(k)
      if vm and id and v=="get" then
        local ok,val=pcall(vm.Get,id)
        applied.gameSettings[k]=ok and tostring(val) or "err"
      else reject("gameSettings."..k) end
    end
  end
  local wanted={}
  if type(cmd.Quality)=="table" then
    for k,v in pairs(cmd.Quality) do
      local allowed=false
      for _,p in pairs(TIER_PROFILES) do
        if p.quality[k]~=nil and p.quality[k]==v then allowed=true;break end
      end
      if k=="UpScaleGrade" and v=="EDLSS" and owner.engine.dlss_supported~=true then allowed=false end
      if allowed then wanted[k]=v else reject("Quality."..k) end
    end
  end
  if type(cmd.UnityQuality)=="table" then
    for k,v in pairs(cmd.UnityQuality) do
      local allowed=false
      for _,p in pairs(TIER_PROFILES) do
        if p.unityQuality[k]~=nil and p.unityQuality[k]==v then allowed=true;break end
      end
      if allowed then wanted["UQ."..k]=v else reject("UnityQuality."..k) end
    end
  end
  if cmd.targetFrameRate~=nil then
    local n=tonumber(cmd.targetFrameRate)
    if n and (n==-1 or n>=30 and n<=1000) then
      wanted.targetFrameRate=math.floor(n)
      owner.target=wanted.targetFrameRate
    else reject("targetFrameRate") end
  end
  if cmd.vSyncCount~=nil then
    local n=tonumber(cmd.vSyncCount)
    if n and n>=0 and n<=4 then wanted["UQ.vSyncCount"]=math.floor(n) else reject("vSyncCount") end
  end
  if next(wanted) then
    owner.capture,owner.captureResult=nil,nil
    local report={applied={},errors={}}
    applySettings(owner,wanted,report)
    applied.settings=report
    owner.lastObservedGrade=readCurrentGradeName()
  end
  if #rejected>0 then applied.rejected=rejected end
  owner.cachedQualitySnap=readCurrentQualitySnapshot()
  if cmd.engine then owner.engine=engineSnapshot(); applied.engine=owner.engine end
  if cmd.capture then applied.capture=startCapture(owner,cmd.capture) end
  if cmd.beatProfile then applied.beatProfile=beginProfiler(owner,startBeatProfile,cmd.beatProfile,"stopBeat") end
  if cmd.unityProfile then applied.unityProfile=beginProfiler(owner,startUnityProfile,cmd.unityProfile,"stopUnity") end
  if cmd.jobWorkers ~= nil then
    local jn = tonumber(cmd.jobWorkers)
    if jn and jn >= 4 and jn <= 24 then
      local orig = owner.cfg.tune_job_workers
      owner.cfg.tune_job_workers = true
      applied.jobWorkers = applyJobWorkers(owner, math.floor(jn))
      owner.cfg.tune_job_workers = orig
    elseif jn == 0 then
      restoreJobWorkers(owner)
      applied.jobWorkers = "restored"
    end
  end
  owner.telemetryArmedUntil = owner.elapsed + 30
  return applied
end

local function pollCommand(owner)
  local raw=readFile(owner.cmdPath)
  if not raw or raw==owner.cmdRaw then return end
  if raw=="" or raw=="{}" then
    -- A completed pass dump can be several KB. Retire it when acknowledged.
    owner.cmdRaw,owner.lastAppliedCmd=raw,nil
    return
  end
  local ok,cmd=pcall(cjson.decode,raw)
  if not ok or type(cmd)~="table" then return end
  owner.cmdRaw=raw
  local tag=tostring(cmd.tag or "")
  if tag=="" or tag==owner.lastCmdTag then return end
  owner.lastCmdTag=tag
  rawset(_G,"__STARFORGE_LAST_FPS_CMD",tag)
  local success,res=pcall(applyLiveQualityCommand,owner,cmd)
  owner.lastAppliedCmd=success and res or {err=tostring(res)}
  clearSamples(owner)
end

local function buildUi(owner)
  local draw = require("ext.ui.core").New({ buttons = {}, root = nil, open = false }, lifecycle)
  local api = draw.Api()
  if not api then return false end

  local root = draw.Object("StarForgeFpsOverlay")
  if not root then return false end
  pcall(UnityEngine.Object.DontDestroyOnLoad, root)

  local canvas = draw.AddComponent(root, "UnityEngine.Canvas")
  if canvas then
    draw.Property(canvas, api.setCanvasRenderMode, "renderMode", api.overlay)
    draw.Property(canvas, api.setCanvasOverrideSorting, "overrideSorting", true)
    draw.Property(canvas, api.setCanvasSortingOrder, "sortingOrder", 32750)
  end
  local scaler = draw.AddComponent(root, "UnityEngine.UI.CanvasScaler")
  if scaler then
    draw.Property(scaler, api.setCanvasScaleMode, "uiScaleMode", api.constantPixel)
  end

  local sw = tonumber(UnityEngine.Screen.width) or 1920
  local sh = tonumber(UnityEngine.Screen.height) or 1080
  draw.Rect(root, 0, 0, sw, sh)

  local cfg = owner.cfg
  local pillW = 138 + (cfg.show_frametime and 90 or 0) + (cfg.show_1pct_low and 94 or 0)
  local pillH = 32
  local pad = 14
  local px, py = sw - pillW - pad, pad
  if cfg.position == "top_left" then
    px, py = pad, pad
  elseif cfg.position == "bottom_left" then
    px, py = pad, sh - pillH - pad
  elseif cfg.position == "bottom_right" then
    px, py = sw - pillW - pad, sh - pillH - pad
  end

  local alpha = math.max(0.25, math.min(0.98, tonumber(cfg.opacity) or 0.86))
  local border = draw.Box(root, px - 1, py - 1, pillW + 2, pillH + 2, draw.Ink("border", alpha))
  local bg = draw.Box(root, px, py, pillW, pillH, draw.Ink("canvas", alpha))
  local accent = draw.Box(root, px, py, 2, pillH, draw.Ink("accent"))
  if border then pcall(function() border:GetComponent(typeof("UnityEngine.UI.Image")).raycastTarget = false end) end
  if bg then pcall(function() bg:GetComponent(typeof("UnityEngine.UI.Image")).raycastTarget = false end) end
  if accent then pcall(function() accent:GetComponent(typeof("UnityEngine.UI.Image")).raycastTarget = false end) end

  local label = draw.Text(root, px + 6, py, pillW - 12, pillH, "-- FPS", 13, draw.Ink("text"), api.center)
  if label then
    label.raycastTarget = false
    if api.mono then pcall(function() label.font = api.mono end) end
  end

  root:SetActive(cfg.enabled == true)
  owner.root = root
  owner.label = label
  owner.accent = accent
  owner.accentImg, owner.lastAccentBucket = nil, nil
  owner.ink = draw.Ink
  owner.bg = bg
  owner.border = border
  owner.sw = sw
  owner.sh = sh
  return true
end

local function removeUi(owner)
  if owner.root then
    pcall(function() owner.root:SetActive(false) end)
    pcall(UnityEngine.Object.Destroy,owner.root)
  end
  owner.root,owner.label,owner.accent,owner.accentImg,owner.lastText=nil,nil,nil,nil,nil
end

local function updateLabel(owner)
  local stats=owner.lastStats
  if not owner.cfg.enabled or not owner.label then return end
  local prefix=owner.activeTierBadge and (owner.activeTierBadge.."  ") or ""
  local txt=string.format("%s%d FPS",prefix,stats.fps)
  if owner.cfg.show_frametime then txt=txt..string.format("  ·  %.1f ms",stats.frametime_ms) end
  if owner.cfg.show_1pct_low then txt=txt..string.format("  ·  1%% %d",math.floor(stats.low_1pct+.5)) end
  if txt~=owner.lastText then owner.label.text=txt;owner.lastText=txt end
  if owner.accent and owner.accentImg==nil then
    owner.accentImg=owner.accent:GetComponent(typeof("UnityEngine.UI.Image")) or false
  end
  local fps=stats.fps_exact
  local bucket=fps>=165 and "active" or fps>=100 and "info" or fps>=60 and "accent" or "danger"
  if owner.accentImg and bucket~=owner.lastAccentBucket then
    owner.accentImg.color=owner.ink(bucket)
    owner.lastAccentBucket=bucket
  end
end

local function chooseTier(owner)
  local chosen
  if owner.cfg.adaptive_presets~=false then
    chosen = owner.manualTier or mapGradeNameToTier(readCurrentGradeName()) or tostring(owner.cfg.default_tier):lower()
  end
  if chosen and TIER_PROFILES[chosen] then
    local ok,err=applyTierProfile(chosen,true)
    if not ok then
      owner.pendingSceneReapply=2
      owner.retryTier=chosen
      owner.lastTierReport={tier=chosen,errors={quality=err}}
    end
  else
    useCustom(owner)
  end
end

local function applyConfig(owner,cfg,raw)
  local old=owner.cfg
  local rebuild=old.position~=cfg.position or old.opacity~=cfg.opacity
    or old.show_frametime~=cfg.show_frametime or old.show_1pct_low~=cfg.show_1pct_low
    or owner.sw~=tonumber(UnityEngine.Screen.width) or owner.sh~=tonumber(UnityEngine.Screen.height)
  local reset=old.native_uncap~=cfg.native_uncap or old.target_fps~=cfg.target_fps
    or old.adaptive_presets~=cfg.adaptive_presets or old.default_tier~=cfg.default_tier
    or old.enforce_optimal_runtime~=cfg.enforce_optimal_runtime
  if reset then assert(restoreAll(owner)) end
  owner.cfg,owner.cfgRaw=cfg,raw
  if reset then
    if old.adaptive_presets~=cfg.adaptive_presets or old.default_tier~=cfg.default_tier then
      owner.manualTier=nil
    end
    chooseTier(owner)
  end
  if rebuild or (cfg.enabled and not owner.root) then
    removeUi(owner)
    if cfg.enabled then buildUi(owner) end
  elseif old.enabled~=cfg.enabled and owner.root then
    owner.root:SetActive(cfg.enabled==true)
  end
end

local function pollConfig(owner)
  local raw=readFile(owner.cfgPath)
  if raw and raw~=owner.cfgRaw then
    local cfg=decodeConfig(raw)
    if cfg then applyConfig(owner,cfg,raw) end
  elseif owner.cfg.enabled and (owner.sw~=tonumber(UnityEngine.Screen.width)
      or owner.sh~=tonumber(UnityEngine.Screen.height)) then
    applyConfig(owner,owner.cfg,owner.cfgRaw)
  end
end

local function watchGrade(owner)
  if owner.cfg.adaptive_presets~=false then
    local grade=readCurrentGradeName()
    if grade and grade~=owner.lastObservedGrade then
      owner.manualTier=nil
      local mapped=mapGradeNameToTier(grade)
      if mapped then
        applyTierProfile(mapped,true)
      elseif grade=="ECustom" then
        assert(restoreAll(owner))
        useCustom(owner)
      end
    end
  end
  -- Only check the cap at the grade cadence, never from every UpdateBeat.
  if owner.target and UnityEngine.Application.targetFrameRate~=owner.target then
    local wanted={targetFrameRate=owner.target,["UQ.vSyncCount"]=0,EnableVSync=false}
    applySettings(owner,wanted,{applied={},errors={}})
    owner.lastObservedGrade=readCurrentGradeName()
  end
end

local function watchScene(owner)
  local key=readCurrentSceneKey()
  if key and key~=owner.lastSceneKey then
    owner.lastSceneKey=key
    clearSamples(owner)
    if owner.cfg.adaptive_presets~=false and TIER_PROFILES[owner.activeTier] then
      owner.pendingSceneReapply=1.5
    end
  end
end

local function reapply(owner)
  owner.pendingSceneReapply=nil
  local tier=owner.retryTier or owner.activeTier
  if owner.cfg.adaptive_presets~=false and TIER_PROFILES[tier] then
    local ok=applyTierProfile(tier,false)
    if ok then
      owner.retryTier=nil
      owner.sceneReapplies=owner.sceneReapplies+1
    elseif not owner.activeTier then owner.pendingSceneReapply=3 end
  end
end

local function telemetry(owner)
  local s=owner.lastStats
  local out=owner.out
  out.timestamp,out.realtime=os.time(),tonumber(UnityEngine.Time.realtimeSinceStartup)
  out.build=BUILD
  out.fps,out.frametime_ms,out.low_1pct,out.low_01pct=s.fps_exact,s.frametime_ms,s.low_1pct,s.low_01pct
  out.samples=s.samples
  out.interval_frames,out.spikes_over_16ms,out.max_frame_ms=owner.frames,owner.spikes,rounded(owner.frameMax*1000,1000)
  out.interval_fps=owner.frames>0 and rounded(owner.frames/owner.frameSum,2) or 0
  out.active_tier,out.active_tier_label=owner.activeTier,owner.activeTierLabel
  out.scene,out.scene_reapplies=owner.lastSceneKey,owner.sceneReapplies
  out.last_tier_report=owner.lastTierReport
  out.cmd_tag,out.last_cmd_applied=owner.lastCmdTag,owner.lastAppliedCmd
  out.quality,out.engine=owner.cachedQualitySnap,owner.engine
  out.cpu_boost=owner.cpuBoost
  out.lua_kb=math.floor(collectgarbage("count"))
  out.capture=owner.captureResult
  out.vfx_stripped,out.vfx_sweep_ms=0,0
  out.last_error=owner.lastError
  out.previous_write_ms=owner.writeMs
  local start=os.clock()
  if saveJson(owner.telemetryPath,out) then
    owner.frameMax,owner.frameSum,owner.frames,owner.spikes=0,0,0,0
  else owner.lastError="telemetry write failed" end
  owner.writeMs=rounded(1000*(os.clock()-start),1000)
end

local function runMaintenance(owner,fn,name)
  local c=owner.capture
  local start=c and os.clock()
  local ok,why=pcall(fn,owner)
  if not ok then owner.lastError=tostring(why) end
  if c and c.frames>0 then
    local ms=rounded((os.clock()-start)*1000,1000)
    c.previousTask,c.previousMs=name,ms
    if ms>c.peakTaskMs then c.peakTaskMs,c.peakTask=ms,name end
  end
end

local function onFrame(owner)
  if not owner.active then return end
  local dt=deltaTime()
  if not dt then return end
  local i=owner.sampleIdx%240+1
  owner.sampleIdx,owner.samples[i]=i,dt
  if owner.sampleCount<240 then owner.sampleCount=owner.sampleCount+1 end
  owner.frames=owner.frames+1
  owner.frameSum=owner.frameSum+dt
  if dt>owner.frameMax then owner.frameMax=dt end
  if dt>=.016 then owner.spikes=owner.spikes+1 end
  if owner.capture then captureFrame(owner,dt) end
  local now=owner.elapsed+dt
  owner.elapsed=now
  local cb = getCombatBoost()
  if cb then cb.Tick(dt, now) end
  if owner.pendingSceneReapply then owner.pendingSceneReapply=owner.pendingSceneReapply-dt end
  -- Never do two disk operations, a tier change and a redraw on the same beat.
  if now>=owner.nextCmd then
    local benchActive = owner.capture ~= nil or owner._bpActive or owner._upActive or (owner.telemetryArmedUntil and now < owner.telemetryArmedUntil)
    owner.nextCmd=now + (benchActive and 1.5 or 10.0)
    runMaintenance(owner,pollCommand,"pollCommand")
  elseif now>=owner.nextTelemetry then
    owner.nextTelemetry=now+3
    if owner.cfg.write_telemetry == true or owner.capture ~= nil or owner._bpActive or owner._upActive
        or (owner.telemetryArmedUntil and now < owner.telemetryArmedUntil) then
      runMaintenance(owner,telemetry,"telemetry")
    end
  elseif now>=owner.nextConfig then
    owner.nextConfig=now+5.0
    if owner.cfg.poll_config_disk == true then
      runMaintenance(owner,pollConfig,"pollConfig")
    elseif owner.cfg.enabled and (owner.sw~=tonumber(UnityEngine.Screen.width) or owner.sh~=tonumber(UnityEngine.Screen.height)) then
      runMaintenance(owner,pollConfig,"pollConfig")
    end
  elseif owner.pendingGcTune and now >= (owner.nextGcCheck or 0) then
    owner.nextGcCheck = now + 1.0
    owner.gcTuneAttempts = (owner.gcTuneAttempts or 0) + 1
    if owner.gcTuneAttempts > 30 then
      owner.pendingGcTune = false
    else
      pcall(tuneLua, owner)
    end
  elseif now>=owner.nextGrade then
    owner.nextGrade=now+.35
    runMaintenance(owner,watchGrade,"watchGrade")
  elseif now>=owner.nextScene then
    owner.nextScene=now+1.5
    runMaintenance(owner,watchScene,"watchScene")
  elseif owner.pendingSceneReapply and owner.pendingSceneReapply<=0 then
    runMaintenance(owner,reapply,"reapply")
  elseif now>=owner.nextUI then
    owner.nextUI=now+.5
    computeStats(owner.samples,owner.sampleCount,owner.lastStats)
    if owner.cfg.enabled then runMaintenance(owner,updateLabel,"updateLabel") end
  end
end

function M.Destroy()
  local owner=rawget(_G,KEY)
  if not owner then return true end
  owner.active=false
  if owner.listener and owner.beat then
    local ok,removed=pcall(owner.beat.RemoveListener,owner.beat,owner.listener)
    if ok and removed~=false then owner.listener=nil end
  end
  removeUi(owner)
  local cb = getCombatBoost()
  if cb then pcall(cb.Destroy) end
  local ok,err=restoreAll(owner)
  if not ok then return false,err end
  if owner.listener then return false,"FPS listener removal pending" end
  -- Pass an explicit F1 selection through the next F4 only. Do not leave
  -- active settings behind or overwrite the configured startup preference.
  if owner.manualTier and rawget(_G,"__EXT_RELOADING") then
    rawset(_G,"__STARFORGE_FPS_RELOAD_TIER",{id=owner.manualTier,at=os.time()})
  end
  rawset(_G,KEY,nil)
  return true
end

function M.GetConfig()
  local owner=rawget(_G,KEY)
  return owner and owner.cfg or loadConfig()
end

function M.SetConfig(patch)
  local cfg=loadConfig()
  if type(patch)=="table" then for k,v in pairs(patch) do cfg[k]=v end end
  local path=paths.Runtime(CFG_FILE)
  if not saveJson(path,cfg) then return M.GetConfig(),"config write failed" end
  local owner=rawget(_G,KEY)
  if owner then applyConfig(owner,cfg,readFile(path)) else M.Init() end
  return cfg
end

function M.Toggle() return M.SetConfig({enabled=not M.GetConfig().enabled}) end

function M.GetLastStats()
  local owner=rawget(_G,KEY)
  return owner and owner.lastStats or {fps=0,frametime_ms=0,low_1pct=0,low_01pct=0}
end

function M.GetActiveTier()
  local owner=rawget(_G,KEY)
  if owner then return owner.activeTier,owner.activeTierLabel end
end

function M.ApplyTier(id)
  local tierId = tostring(id or ""):lower()
  if not TIER_PROFILES[tierId] then return false, "unknown tier: " .. tostring(id) end
  local owner = rawget(_G, KEY)
  if not owner or not owner.active then return false, "overlay unavailable" end
  -- Explicit user click opts into adaptive presets + native uncap and persists their chosen tier.
  local cfg = loadConfig()
  cfg.adaptive_presets = true
  cfg.native_uncap = true
  cfg.default_tier = tierId
  local path = paths.Runtime(CFG_FILE)
  if saveJson(path, cfg) then
    owner.cfg = cfg
    owner.cfgRaw = readFile(path)
  else
    owner.cfg.adaptive_presets = true
    owner.cfg.native_uncap = true
    owner.cfg.default_tier = tierId
  end
  local ok,report=applyTierProfile(tierId,false)
  if ok then owner.manualTier=report.tier end
  return ok,report
end

function M.DisablePresets()
  local owner = rawget(_G, KEY)
  local cfg = loadConfig()
  cfg.adaptive_presets = false
  cfg.native_uncap = false
  local path = paths.Runtime(CFG_FILE)
  saveJson(path, cfg)
  if not owner then return true, "Stock graphics defaults saved" end
  local ok, err = restoreAll(owner)
  local cb = getCombatBoost()
  if cb then pcall(cb.RestoreAll) end
  if not ok then return false, err end
  owner.manualTier = nil
  owner.pendingSceneReapply, owner.retryTier = nil, nil
  owner.cfg = cfg
  owner.cfgRaw = readFile(path)
  useCustom(owner)
  return true, "Restored stock in-game graphics (presets OFF)"
end
function M.GetTierProfiles() return TIER_PROFILES end

function M.GetCombatBoost()
  return getCombatBoost()
end

function M.StartCombatProfile(durationSec, onDone)
  local cb = getCombatBoost()
  if not cb then return false, "Combat boost module unavailable" end
  local outPath = paths.Runtime("combat_profile.json")
  return cb.StartCombatProfile(durationSec or 10.0, outPath, onDone)
end

function M.GetDisplaySummary()
  local out = { upScale = "ENone", renderScale = "E100Percent", fsMode = "FullScreenWindow", dlss = false }
  pcall(function()
    local q = qualitySettings()
    if q then
      out.upScale = tostring(q.UpScaleGrade or "ENone"):gsub("^.*%.", "")
      out.renderScale = tostring(q.RenderScale or "E100Percent"):gsub("^.*%.", "")
      out.dlss = (q.IsSupportDLSS == true)
    end
  end)
  pcall(function()
    out.fsMode = tostring(UnityEngine.Screen.fullScreenMode or "FullScreenWindow"):gsub("^.*%.", "")
  end)
  return out
end

function M.SetUpscaler(mode)
  local owner = rawget(_G, KEY)
  if not owner or not owner.active then return false, "overlay unavailable" end
  local allowed = { ENone = true, ESGSR = true, EEASU = true, EDLSS = true, EFSR3 = true, EXESS = true }
  local key = tostring(mode or "ENone")
  if not allowed[key] then return false, "unknown upscaler: " .. key end
  if key == "EDLSS" and owner.engine and owner.engine.dlss_supported ~= true then
    return false, "DLSS not supported on this GPU"
  end
  owner.upscalerOverride = key
  local report = { applied = {}, errors = {} }
  applySettings(owner, { UpScaleGrade = key }, report)
  local prof = TIER_PROFILES[owner.activeTier]
  if prof and prof.disablePasses then
    applyRenderPassesForTier(owner, effectiveDisablePasses(prof.disablePasses, key))
  end
  owner.cachedQualitySnap = readCurrentQualitySnapshot()
  clearSamples(owner)
  return true, key
end

function M.SetRenderScale(scaleEnum)
  local owner = rawget(_G, KEY)
  if not owner or not owner.active then return false, "overlay unavailable" end
  local allowed = { E50Percent = true, E75Percent = true, E100Percent = true }
  local key = tostring(scaleEnum or "E100Percent")
  if not allowed[key] then return false, "unknown scale: " .. key end
  owner.scaleOverride = key
  local report = { applied = {}, errors = {} }
  applySettings(owner, { RenderScale = key }, report)
  owner.cachedQualitySnap = readCurrentQualitySnapshot()
  clearSamples(owner)
  return true, key
end

function M.ToggleFullscreen()
  local cur = "FullScreenWindow"
  pcall(function() cur = tostring(UnityEngine.Screen.fullScreenMode):gsub("^.*%.", "") end)
  local wantExclusive = (cur ~= "ExclusiveFullScreen")
  local ok = pcall(function()
    local tScr = typeof("UnityEngine.Screen")
    local tFsm = typeof("UnityEngine.FullScreenMode")
    local target = System.Enum.ToObject(tFsm, wantExclusive and 0 or 1)
    local mSetRes = tolua.getmethod(tScr, "SetResolution", typeof("System.Int32"), typeof("System.Int32"), tFsm)
    local sw = tonumber(UnityEngine.Screen.width) or 2560
    local sh = tonumber(UnityEngine.Screen.height) or 1440
    if mSetRes then
      mSetRes:Call(sw, sh, target)
    else
      UnityEngine.Screen.fullScreenMode = target
    end
  end)
  local after = cur
  pcall(function() after = tostring(UnityEngine.Screen.fullScreenMode):gsub("^.*%.", "") end)
  return ok, after
end

function M.Init()
  assert(M.Destroy())
  local cfgPath=paths.Runtime(CFG_FILE)
  local raw=readFile(cfgPath)
  local owner={
    active=true, samples={}, out={}, sceneReapplies=0, elapsed=0,
    nextUI=.5,nextCmd=1.25,nextConfig=2.1,nextTelemetry=3,nextGrade=.35,nextScene=1.5,
    cfgPath=cfgPath,cfg=decodeConfig(raw) or decodeConfig(nil),cfgRaw=raw,
    telemetryPath=paths.Runtime(TELEMETRY_FILE),cmdPath=paths.Runtime(BENCH_CMD_FILE),
    lastCmdTag=rawget(_G,"__STARFORGE_LAST_FPS_CMD") or "",
    cpuBoost={source="Studio / OS",managed_by_overlay=false},
    lastSceneKey=readCurrentSceneKey(),enums=getEnumMap(),
  }
  local pending=rawget(_G,"__STARFORGE_FPS_RELOAD_TIER")
  rawset(_G,"__STARFORGE_FPS_RELOAD_TIER",nil)
  if pending and os.time()-pending.at<30 and owner.cfg.adaptive_presets~=false then
    owner.manualTier=pending.id
  end
  clearSamples(owner)
  rawset(_G,KEY,owner)
  local ok,err=xpcall(function()
    lifecycle.AddCleanup(function()
      if rawget(_G,KEY)==owner then return M.Destroy() end
      return true
    end,"StarForge FPS Overlay","ext.ui.fps_overlay")
    owner.beat=assert(UpdateBeat)
    owner.listener=assert(owner.beat:CreateListener(function() onFrame(owner) end,nil))
    assert(owner.beat:AddListener(owner.listener)~=false)
    getQsReflect()
    owner.engine=engineSnapshot()
    chooseTier(owner)
    if owner.cfg.enabled then runMaintenance(owner,buildUi,"buildUi") end
  end,debug.traceback)
  if not ok then M.Destroy(); error(err) end
  return true
end

return M

