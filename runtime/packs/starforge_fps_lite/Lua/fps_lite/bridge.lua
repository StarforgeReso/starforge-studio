-- StarForge FPS Lite — Cached Unity / Panda / ZRenderPipeline / Jobs Bridge (`fps_lite.bridge`)
-- Binds reflection handles ONCE at startup, captures true stock originals ONCE across reloads,
-- applies & restores every touched property cleanly, and performs ZERO idle disk I/O.

local presets = require("fps_lite.presets")

local M = {}

local ORIG_KEY = "__STARFORGE_FPS_LITE_ORIG"
local origStore = rawget(_G, ORIG_KEY)
if type(origStore) ~= "table" then
  origStore = { captured = false, panda = {}, unity = {}, physics = {}, passes = {}, app = {}, jobWorkers = nil, gc = nil }
  rawset(_G, ORIG_KEY, origStore)
end

local B = { bound = false }

local function safeType(name)
  local ok, t = pcall(typeof, name)
  return (ok and t ~= nil) and t or nil
end

local function bindOnce()
  if B.bound then return true end
  B.bound = true
  pcall(require, "tolua.reflection")
  pcall(tolua.loadassembly, "mscorlib")
  pcall(tolua.loadassembly, "UnityEngine")
  pcall(tolua.loadassembly, "UnityEngine.CoreModule")
  pcall(tolua.loadassembly, "UnityEngine.PhysicsModule")
  pcall(tolua.loadassembly, "UnityEngine.InputLegacyModule")
  pcall(tolua.loadassembly, "ZRenderPipeline")

  -- Keyboard (cached zero-alloc direct LuaMethod)
  pcall(function()
    local tIn = safeType("UnityEngine.Input")
    local tKc = safeType("UnityEngine.KeyCode")
    if tIn and tKc then
      B.mGetKeyDown = tolua.getmethod(tIn, "GetKeyDown", tKc)
      B.kcF4 = System.Enum.ToObject(tKc, 285)
      B.kcF6 = System.Enum.ToObject(tKc, 287)
      B.kcF7 = System.Enum.ToObject(tKc, 288)
      B.kcF8 = System.Enum.ToObject(tKc, 289)
      B.kcF9 = System.Enum.ToObject(tKc, 290)
      B.kcF10 = System.Enum.ToObject(tKc, 291)
      B.kcF11 = System.Enum.ToObject(tKc, 292)
      B.kcF12 = System.Enum.ToObject(tKc, 293)
    end
  end)

  -- Unity Screen.fullScreenMode reflection (for F10 Exclusive Fullscreen <-> Borderless toggle)
  pcall(function()
    local tScr = safeType("UnityEngine.Screen")
    local tFsm = safeType("UnityEngine.FullScreenMode")
    if tScr and tFsm then
      B.tScr = tScr
      B.tFsm = tFsm
      B.pFsMode = tolua.getproperty(tScr, "fullScreenMode")
      B.mSetRes = tolua.getmethod(tScr, "SetResolution", typeof("System.Int32"), typeof("System.Int32"), tFsm)
      B.fsmExclusive = System.Enum.ToObject(tFsm, 0) -- ExclusiveFullScreen
      B.fsmBorderless = System.Enum.ToObject(tFsm, 1) -- FullScreenWindow
    end
  end)

  -- Unity QualitySettings
  B.tQs = safeType("UnityEngine.QualitySettings")
  B.qsProps = {}

  -- Unity Physics
  B.tPhys = safeType("UnityEngine.Physics")
  B.physProps = {}

  -- Unity JobsUtility
  pcall(function()
    local tJobs = safeType("Unity.Jobs.LowLevel.Unsafe.JobsUtility")
    if tJobs then
      B.pJobWorkers = tolua.getproperty(tJobs, "JobWorkerCount")
      B.mGetJobWorkers = tolua.getmethod(tJobs, "get_JobWorkerCount")
      B.mSetJobWorkers = tolua.getmethod(tJobs, "set_JobWorkerCount", typeof("System.Int32"))
      B.mResetJobWorkers = tolua.getmethod(tJobs, "ResetJobWorkerCount")
    end
  end)

  -- ZRenderPipeline pass reflection
  pcall(function()
    local tPass = nil
    pcall(function()
      if Bokura and Bokura.Rendering and Bokura.Rendering.ZScriptableRendererPass then
        tPass = typeof(Bokura.Rendering.ZScriptableRendererPass)
      end
    end)
    tPass = tPass or safeType("Bokura.Rendering.ZScriptableRendererPass")
    if not tPass then return end
    local tType = typeof(System.Type)
    local tBF = typeof("System.Reflection.BindingFlags")
    local bfAll = System.Enum.ToObject(tBF, 62)
    local mGetField = tolua.getmethod(tType, "GetField", typeof("System.String"), tBF)
    local lfCtor = tolua.getconstructor(typeof(LuaInterface.LuaField), typeof("System.Reflection.FieldInfo"), tType)
    local function wrapField(nm)
      local fi = mGetField and mGetField:Call(tPass, nm, bfAll)
      return (fi and lfCtor) and lfCtor:Call(fi, tPass) or nil
    end
    B.tPass = tPass
    B.lfPassActive = wrapField("m_RuntimeActive") or wrapField("m_Active")
    B.mPassSetActive = tolua.getmethod(tPass, "SetActive", typeof("System.Boolean"))
    local tRes = safeType("UnityEngine.Resources")
    B.mFindAll = tRes and tolua.getmethod(tRes, "FindObjectsOfTypeAll", tType) or nil
  end)

  -- Panda Quality enum tables
  local pq = Panda and Panda.Utility and Panda.Utility.Quality or {}
  local pc = Panda and Panda.Core or {}
  B.enums = {
    FrameRate = { tbl = pq.EFrameRate, clr = "Panda.Utility.Quality.EFrameRate" },
    ShadowGrade = { tbl = pq.EShadowGrade, clr = "Panda.Utility.Quality.EShadowGrade" },
    PostEffectGrade = { tbl = pq.EPostEffectGrade, clr = "Panda.Utility.Quality.EPostEffectGrade" },
    SceneDetailGrade = { tbl = pq.ESceneDetailGrade, clr = "Panda.Utility.Quality.ESceneDetailGrade" },
    CharDetailGrade = { tbl = pq.ECharDetailGrade, clr = "Panda.Utility.Quality.ECharDetailGrade" },
    EffectDetailGrade = { tbl = pq.EEffectDetailGrade, clr = "Panda.Utility.Quality.EEffectDetailGrade" },
    UpScaleGrade = { tbl = pq.EUpScaleGrade, clr = "Panda.Utility.Quality.EUpScaleGrade" },
    RenderScale = { tbl = pq.ERenderScale, clr = "Panda.Utility.Quality.ERenderScale" },
    TextureQuality = { tbl = pc.ETextureQuality, clr = "Panda.Core.ETextureQuality" },
  }
  return true
end

function M.Init()
  return bindOnce()
end

function M.IsKeyDown(name)
  if not B.mGetKeyDown then return false end
  local kc = (name == "F4" and B.kcF4)
    or (name == "F6" and B.kcF6)
    or (name == "F7" and B.kcF7)
    or (name == "F8" and B.kcF8)
    or (name == "F9" and B.kcF9)
    or (name == "F10" and B.kcF10)
    or (name == "F11" and B.kcF11)
    or (name == "F12" and B.kcF12)
  if not kc then return false end
  local ok, v = pcall(B.mGetKeyDown.Call, B.mGetKeyDown, kc)
  return ok and v == true
end

function M.ToggleExclusiveFullscreen()
  bindOnce()
  local cur = "?"
  pcall(function() cur = tostring(UnityEngine.Screen.fullScreenMode) end)
  local wantExclusive = (cur ~= "ExclusiveFullScreen")
  local targetEnum = wantExclusive and B.fsmExclusive or B.fsmBorderless
  if not targetEnum then return false, cur end
  local sw = tonumber(UnityEngine.Screen.width) or 2560
  local sh = tonumber(UnityEngine.Screen.height) or 1440
  local ok = false
  if B.mSetRes then
    ok = pcall(B.mSetRes.Call, B.mSetRes, sw, sh, targetEnum)
  end
  if (not ok) and B.pFsMode then
    ok = pcall(B.pFsMode.Set, B.pFsMode, nil, targetEnum, nil)
  end
  if not ok then
    ok = pcall(function() UnityEngine.Screen.fullScreenMode = targetEnum end)
  end
  local after = "?"
  pcall(function() after = tostring(UnityEngine.Screen.fullScreenMode) end)
  return ok, after
end

function M.Toast(msg, durationSec)
  -- Render cleanly inside the FPS Lite HUD banner (avoids broken Z.TipsVM config id=1 logError spam!)
  local okH, hudMod = pcall(require, "fps_lite.hud")
  if okH and type(hudMod) == "table" and type(hudMod.ShowToast) == "function" then
    pcall(hudMod.ShowToast, "[FPS Lite] " .. tostring(msg), durationSec or 5.5)
  end
end

function M.ReadSceneKey()
  local sid = 0
  pcall(function()
    if Z and Z.StageMgr and type(Z.StageMgr.GetCurrentSceneId) == "function" then
      sid = tonumber(Z.StageMgr.GetCurrentSceneId()) or 0
    end
  end)
  return sid
end

local function parseEnum(spec, val)
  if type(val) == "userdata" then return val end
  local nm = tostring(val)
  if spec and spec.tbl then
    local okD, d = pcall(function() return spec.tbl[nm] end)
    if okD and d ~= nil then return d end
  end
  local t = spec and safeType(spec.clr) or nil
  if not t then return nil end
  local okP, parsed = pcall(System.Enum.Parse, t, nm, false)
  if okP and parsed ~= nil then return parsed end
  return nil
end

local function getQsProp(name)
  if not B.tQs then return nil end
  local prop = B.qsProps[name]
  if prop == nil then
    prop = tolua.getproperty(B.tQs, name) or false
    B.qsProps[name] = prop
  end
  if not prop then return nil end
  local ok, v = pcall(prop.Get, prop, nil, nil)
  return ok and v or nil
end

local function setQsProp(name, val)
  if not B.tQs then return false end
  local prop = B.qsProps[name]
  if prop == nil then
    prop = tolua.getproperty(B.tQs, name) or false
    B.qsProps[name] = prop
  end
  if not prop then return false end
  local setVal = val
  if type(val) == "string" then
    local etMap = {
      skinWeights = "UnityEngine.SkinWeights",
      anisotropicFiltering = "UnityEngine.AnisotropicFiltering",
      shadows = "UnityEngine.ShadowQuality",
    }
    local et = etMap[name] and safeType(etMap[name]) or nil
    if et then
      local okE, parsed = pcall(System.Enum.Parse, et, val, true)
      if okE and parsed ~= nil then setVal = parsed end
    end
  end
  return pcall(prop.Set, prop, nil, setVal, nil)
end

local function getPhysProp(name)
  if not B.tPhys then return nil end
  local prop = B.physProps[name]
  if prop == nil then
    prop = tolua.getproperty(B.tPhys, name) or false
    B.physProps[name] = prop
  end
  if not prop then return nil end
  local ok, v = pcall(prop.Get, prop, nil, nil)
  return ok and v or nil
end

local function setPhysProp(name, val)
  if not B.tPhys then return false end
  local prop = B.physProps[name]
  if prop == nil then
    prop = tolua.getproperty(B.tPhys, name) or false
    B.physProps[name] = prop
  end
  if not prop then return false end
  return pcall(prop.Set, prop, nil, val, nil)
end

local function pandaSettings()
  return Panda and Panda.Utility and Panda.Utility.Quality and Panda.Utility.Quality.QualityGradeSetting or nil
end

local function captureOriginalsOnce()
  if origStore.captured then return end
  bindOnce()
  local q = pandaSettings()
  if q then
    local pKeys = {
      "FrameRate", "SrpBatchSwitch", "UpScaleGrade", "RenderScale", "ShadowGrade", "CSMShadowDistance",
      "PostEffectGrade", "SceneDetailGrade", "CharDetailGrade", "EffectDetailGrade",
      "TextureQuality", "LodBias", "CharLimit", "EnableOutline", "EnableAA", "EnableBloom",
      "EnableBloomLensflare", "EnableMotionBlur", "EnableSsr", "EnableVolumeFog",
      "EnableLightScattering", "ApplySharpness", "EnableVSync",
    }
    for _, k in ipairs(pKeys) do
      local ok, v = pcall(function() return q[k] end)
      if ok and v ~= nil then origStore.panda[k] = v end
    end
  end
  for _, k in ipairs({
    "realtimeReflectionProbes", "shadowDistance", "shadowCascades", "shadows", "skinWeights", "pixelLightCount",
    "enableLODCrossFade", "billboardsFaceCameraPosition", "particleRaycastBudget", "softParticles", "softVegetation",
    "streamingMipmapsActive", "asyncUploadTimeSlice", "anisotropicFiltering", "lodBias", "vSyncCount", "maxQueuedFrames",
  }) do
    local v = getQsProp(k)
    if v ~= nil then origStore.unity[k] = v end
  end
  for _, k in ipairs({ "defaultSolverIterations", "defaultSolverVelocityIterations", "reuseCollisionCallbacks" }) do
    local v = getPhysProp(k)
    if v ~= nil then origStore.physics[k] = v end
  end
  pcall(function()
    local tApp = safeType("UnityEngine.Application")
    local p = tApp and tolua.getproperty(tApp, "backgroundLoadingPriority") or nil
    if p then origStore.app.bgLoadPriority = p:Get(nil, nil) end
  end)
  pcall(function()
    if UnityEngine and UnityEngine.Application then
      origStore.app.targetFrameRate = UnityEngine.Application.targetFrameRate
    end
    if UnityEngine and UnityEngine.Time then
      origStore.app.maximumDeltaTime = UnityEngine.Time.maximumDeltaTime
    end
  end)
  if B.mGetJobWorkers or B.pJobWorkers then
    local ok, jw = pcall(function()
      return B.mGetJobWorkers and B.mGetJobWorkers:Call() or B.pJobWorkers:Get(nil, nil)
    end)
    if ok and tonumber(jw) then origStore.jobWorkers = math.floor(tonumber(jw)) end
  end
  origStore.captured = true
end

local function applyRenderPasses(disableMap)
  if not (B.tPass and B.mFindAll) then return 0, 0 end
  local disabled, kept = 0, 0
  pcall(function()
    local objs = B.mFindAll:Call(B.tPass)
    if not objs then return end
    for i = 0, objs.Length - 1 do
      local p = objs[i]
      if p then
        local nm = tostring(p.name or "")
        if nm ~= "" and (presets.HEAVY_STRIP_PASSES[nm] or presets.ALWAYS_KEEP_PASSES[nm]) then
          if origStore.passes[nm] == nil and B.lfPassActive then
            local okG, v = pcall(B.lfPassActive.Get, B.lfPassActive, p)
            if okG and v ~= nil then origStore.passes[nm] = v end
          end
          local want
          if presets.ALWAYS_KEEP_PASSES[nm] then
            want = true
          elseif disableMap and disableMap[nm] == true then
            want = false
          else
            want = (origStore.passes[nm] ~= nil) and origStore.passes[nm] or true
          end
          local okS = B.lfPassActive and pcall(B.lfPassActive.Set, B.lfPassActive, p, want) or false
          if not okS and B.mPassSetActive then
            okS = pcall(B.mPassSetActive.Call, B.mPassSetActive, p, want)
          end
          if okS then
            if want then kept = kept + 1 else disabled = disabled + 1 end
          end
        end
      end
    end
  end)
  return disabled, kept
end

function M.TryTuneLuaGC()
  if origStore.gc ~= nil or _VERSION ~= "Lua 5.3" then return true end
  if not collectgarbage("isrunning") then return false end
  origStore.gc = {
    pause = collectgarbage("setpause", 110),
    step = collectgarbage("setstepmul", 240),
  }
  return true
end

function M.RestoreLuaGC()
  local saved = origStore.gc
  if not saved then return end
  if saved.step then
    local cur = collectgarbage("setstepmul", saved.step)
    if cur ~= 240 then collectgarbage("setstepmul", cur) end
  end
  if saved.pause then
    local cur = collectgarbage("setpause", saved.pause)
    if cur ~= 110 then collectgarbage("setpause", cur) end
  end
  origStore.gc = nil
end

local function setBackgroundLoadLow(enableLow)
  pcall(function()
    local tApp = safeType("UnityEngine.Application")
    local tPrio = safeType("UnityEngine.ThreadPriority")
    local p = tApp and tolua.getproperty(tApp, "backgroundLoadingPriority") or nil
    if not (p and tPrio) then return end
    if enableLow then
      p:Set(nil, System.Enum.ToObject(tPrio, 0), nil)
    elseif origStore.app.bgLoadPriority ~= nil then
      p:Set(nil, origStore.app.bgLoadPriority, nil)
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

function M.RestoreAll()
  bindOnce()
  M.RestoreLuaGC()
  setBackgroundLoadLow(false)
  applyRenderPasses(nil)
  if (B.mSetJobWorkers or B.pJobWorkers) and origStore.jobWorkers then
    pcall(function()
      if B.mResetJobWorkers then B.mResetJobWorkers:Call()
      elseif B.mSetJobWorkers then B.mSetJobWorkers:Call(origStore.jobWorkers)
      else B.pJobWorkers:Set(nil, origStore.jobWorkers, nil) end
    end)
  end
  local q = pandaSettings()
  if q then
    for k, v in pairs(origStore.panda) do
      pcall(function() q[k] = v end)
    end
    pcall(function() if type(q.applyLodBias) == "function" then q.applyLodBias() end end)
    pcall(function() if type(q.applyEnableOutline) == "function" then q.applyEnableOutline() end end)
    pcall(function() if type(q.applyEffectDetailGrade) == "function" then q.applyEffectDetailGrade() end end)
  end
  for k, v in pairs(origStore.unity) do setQsProp(k, v) end
  for k, v in pairs(origStore.physics) do setPhysProp(k, v) end
  pcall(function()
    if origStore.app.targetFrameRate ~= nil and UnityEngine and UnityEngine.Application then
      UnityEngine.Application.targetFrameRate = origStore.app.targetFrameRate
    end
    if origStore.app.maximumDeltaTime ~= nil and UnityEngine and UnityEngine.Time then
      UnityEngine.Time.maximumDeltaTime = origStore.app.maximumDeltaTime
    end
  end)
  return true
end

function M.ApplyPreset(presetId)
  bindOnce()
  local prof = presets.PROFILES[presetId]
  if not prof then return false, "Unknown preset" end
  captureOriginalsOnce()
  if prof.restoreOnly then
    M.RestoreAll()
    return true, prof
  end

  local q = pandaSettings()
  if q and type(prof.panda) == "table" then
    local dlssOk = false
    pcall(function() dlssOk = (q.IsSupportDLSS == true) end)
    -- Ordered application: coarse Panda grades FIRST so they never clobber fine overrides (LodBias, RenderScale, etc.)!
    local orderedKeys = {
      "PostEffectGrade", "SceneDetailGrade", "CharDetailGrade", "EffectDetailGrade",
      "FrameRate", "SrpBatchSwitch", "UpScaleGrade", "RenderScale", "ShadowGrade", "CSMShadowDistance",
      "TextureQuality", "LodBias", "CharLimit", "EnableOutline", "EnableAA", "EnableBloom",
      "EnableBloomLensflare", "EnableMotionBlur", "EnableSsr", "EnableVolumeFog",
      "EnableLightScattering", "ApplySharpness",
    }
    for _, k in ipairs(orderedKeys) do
      local v = prof.panda[k]
      if v ~= nil then
        local actual = v
        if k == "UpScaleGrade" and v == "EDLSS" and not dlssOk then actual = "ENone" end
        if B.enums[k] then
          actual = parseEnum(B.enums[k], actual)
        end
        if actual ~= nil then
          pcall(function() q[k] = actual end)
        end
      end
    end
    pcall(function() q.EnableVSync = false end)
    pcall(function() if type(q.applyLodBias) == "function" then q.applyLodBias() end end)
    pcall(function() if type(q.applyEnableOutline) == "function" then q.applyEnableOutline() end end)
    pcall(function() if type(q.applyEffectDetailGrade) == "function" then q.applyEffectDetailGrade() end end)
  end

  if type(prof.unity) == "table" then
    for k, v in pairs(prof.unity) do setQsProp(k, v) end
  end
  setQsProp("streamingMipmapsActive", false)
  if prof.aniso then setQsProp("anisotropicFiltering", prof.aniso) end
  if prof.panda and prof.panda.LodBias then setQsProp("lodBias", prof.panda.LodBias) end
  setQsProp("vSyncCount", 0)

  if type(prof.physics) == "table" then
    for k, v in pairs(prof.physics) do setPhysProp(k, v) end
  end

  pcall(function()
    if UnityEngine and UnityEngine.Application and prof.targetFps then
      UnityEngine.Application.targetFrameRate = prof.targetFps
    end
    if UnityEngine and UnityEngine.Time then
      local curMax = tonumber(UnityEngine.Time.maximumDeltaTime) or 0.333
      if curMax > 0.055 then UnityEngine.Time.maximumDeltaTime = 0.05 end
    end
  end)

  -- Tune Unity JobWorkerCount on >12-thread dual-CCD CPUs (e.g. Ryzen 9 5900X: 23 -> 11)
  if (B.mSetJobWorkers or B.pJobWorkers) and origStore.jobWorkers then
    pcall(function()
      if prof.jobWorkers and origStore.jobWorkers > 12 then
        local target = math.max(4, math.min(origStore.jobWorkers, prof.jobWorkers))
        if B.mSetJobWorkers then B.mSetJobWorkers:Call(target) else B.pJobWorkers:Set(nil, target, nil) end
      elseif B.mResetJobWorkers then
        B.mResetJobWorkers:Call()
      elseif B.mSetJobWorkers then
        B.mSetJobWorkers:Call(origStore.jobWorkers)
      else
        B.pJobWorkers:Set(nil, origStore.jobWorkers, nil)
      end
    end)
  end

  local disabled, kept = applyRenderPasses(effectiveDisablePasses(prof.disablePasses, prof.panda and prof.panda.UpScaleGrade))
  B.lastPassesDisabled = disabled
  B.lastPassesKept = kept
  setBackgroundLoadLow(prof.bgLoadLow == true)
  M.TryTuneLuaGC()
  return true, prof, disabled
end

function M.CycleUpscaler(presetId)
  bindOnce()
  local q = pandaSettings()
  if not q then return false, "Quality unavailable" end
  local cur = "ENone"
  pcall(function() cur = tostring(q.UpScaleGrade or "ENone"):gsub("^.*%.", "") end)
  local dlssOk = false
  pcall(function() dlssOk = (q.IsSupportDLSS == true) end)
  local order = presets.UPSCALER_ORDER
  local idx = 1
  for i = 1, #order do if order[i] == cur then idx = i; break end end
  local nextKey = order[(idx % #order) + 1]
  if nextKey == "EDLSS" and not dlssOk then
    nextKey = order[((idx + 1) % #order) + 1]
  end
  local enumVal = parseEnum(B.enums.UpScaleGrade, nextKey)
  if enumVal == nil then return false, "Unsupported upscaler: " .. nextKey end
  pcall(function() q.UpScaleGrade = enumVal end)
  local prof = presets.PROFILES[presetId]
  if prof and not prof.restoreOnly and prof.disablePasses then
    applyRenderPasses(effectiveDisablePasses(prof.disablePasses, nextKey))
  end
  return true, presets.UPSCALER_LABELS[nextKey] or nextKey
end

function M.ReapplyPassesOnly(presetId)
  local prof = presets.PROFILES[presetId]
  if not prof or prof.restoreOnly then return end
  -- Full preset reapply on scene entry so BPSR's scene-load quality reset never leaves shadows/detail/passes ON!
  M.ApplyPreset(presetId)
end

-- Lightweight drift guard (called at 2s cadence, never per-frame): keeps game from re-enabling VSync or 120 FPS cap
function M.EnforceUncap(presetId)
  local prof = presets.PROFILES[presetId]
  if not prof or prof.restoreOnly then return end
  local target = prof.targetFps
  local needFix = false
  pcall(function()
    if target ~= nil and UnityEngine and UnityEngine.Application and UnityEngine.Application.targetFrameRate ~= target then
      needFix = true
    end
  end)
  if not needFix then
    local vs = getQsProp("vSyncCount")
    if vs ~= nil and vs ~= 0 then needFix = true end
  end
  if not needFix then
    local q = pandaSettings()
    if q then
      pcall(function() if q.EnableVSync == true then needFix = true end end)
    end
  end
  if not needFix then return end
  local q = pandaSettings()
  if q then
    local unlim = parseEnum(B.enums.FrameRate, "EUnlimit")
    if unlim ~= nil then pcall(function() q.FrameRate = unlim end) end
    pcall(function() q.EnableVSync = false end)
  end
  setQsProp("vSyncCount", 0)
  pcall(function()
    if target ~= nil and UnityEngine and UnityEngine.Application then
      UnityEngine.Application.targetFrameRate = target
    end
  end)
end

function M.ReadCapStatus()
  local st = { targetFps = "?", vSync = "?", pandaVSync = "?", pandaRate = "?", fsMode = "?", passesOff = tostring(B.lastPassesDisabled or -1) }
  pcall(function() st.targetFps = tostring(UnityEngine.Application.targetFrameRate) end)
  local vs = getQsProp("vSyncCount")
  if vs ~= nil then st.vSync = tostring(vs) end
  local q = pandaSettings()
  if q then
    pcall(function() st.pandaVSync = tostring(q.EnableVSync) end)
    pcall(function() st.pandaRate = tostring(q.FrameRate) end)
  end
  pcall(function() st.fsMode = tostring(UnityEngine.Screen.fullScreenMode) end)
  return st
end

-- Simple state persistence (called ONLY when user explicitly presses F8 / F9 — ZERO idle disk I/O!)
function M.LoadSavedState(root)
  local presetId, hudOn = "raid", true
  local f = io.open(root .. "/fps_lite_state.txt", "r")
  if f then
    local raw = f:read("*a")
    f:close()
    local p = raw:match("preset=([%w_]+)")
    local h = raw:match("hud=([01])")
    if p and presets.PROFILES[p] then presetId = p end
    if h then hudOn = (h == "1") end
  end
  return presetId, hudOn
end

function M.SaveState(root, presetId, hudOn)
  local f = io.open(root .. "/fps_lite_state.txt", "wb")
  if not f then return false end
  f:write("preset=" .. tostring(presetId) .. "\nhud=" .. (hudOn and "1" or "0") .. "\n")
  f:close()
  return true
end

return M
