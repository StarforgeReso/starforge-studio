-- StarForge FPS Presets, Memory & Clock Guard v1.2.0 (`starforge_perf_guard`)
-- 100% Pure Lua + Managed Reflection performance hub for Global BPSR:
--   1. Opt-In 1-Click FPS Preset Switcher (Stock / Low 200+ Max FPS / Medium / High DLSS / Max Photo)
--      wired directly into `ext.ui.fps_overlay` (`pacing4-maxfps`, 43 stripped heavy passes on Low).
--      Leaves users' stock in-game graphics, VSync & FPS cap untouched until they opt in.
--   2. Zero-Conflict High-Watermark Lua GC Guard: preserves Codex's tuned Lua GC (`110 / 240`)
--      and only steps when Lua heap genuinely spikes past threshold (default 300 MB; normal BPSR
--      heap is ~170-250 MB so it has ZERO idle overhead!).
--   3. Live Clock & TimeScale Guard: clamps `UnityEngine.Time.maximumDeltaTime` to 0.05s and
--      repairs stuck `Time.timeScale` without overriding user FPS caps unless explicitly requested.
--   4. 1-Click Manual Memory Purge + 12-Source Stuck Input (`Q` / `F`) Recovery.

local Plugin = {}
local api = nil

local S = {
  luaMb = 0,
  managedMb = 0,
  timeScale = 1.0,
  maxDt = 0.05,
  targetFps = -1,
  driftMs = 0,
  lastRealtime = nil,
  lastUnscaled = nil,
  lastPurgeAt = 0,
  purgeCount = 0,
  clockFixCount = 0,
  lastNote = "Ready",
}

local function getFpsOverlay()
  local ok, m = pcall(require, "ext.ui.fps_overlay")
  if ok and type(m) == "table" then return m end
  return package.loaded["ext.ui.fps_overlay"]
end

local function applyFpsTier(tierId, label)
  local ov = getFpsOverlay()
  if not ov or type(ov.ApplyTier) ~= "function" then
    S.lastNote = "FPS overlay module unavailable"
    return false, S.lastNote
  end
  local ok, res = pcall(ov.ApplyTier, tierId)
  if not ok or res == false then
    S.lastNote = "Tier error: " .. tostring(res)
    return false, S.lastNote
  end
  S.lastNote = "Applied " .. label
  return true, S.lastNote
end

local function restoreStockGraphics()
  local ov = getFpsOverlay()
  if not ov then
    S.lastNote = "FPS overlay module unavailable"
    return false, S.lastNote
  end
  local ok, res
  if type(ov.DisablePresets) == "function" then
    ok, res = pcall(ov.DisablePresets)
  elseif type(ov.SetConfig) == "function" then
    ok, res = pcall(ov.SetConfig, { adaptive_presets = false, native_uncap = false })
  else
    S.lastNote = "Restore API unavailable"
    return false, S.lastNote
  end
  if not ok or res == false then
    S.lastNote = "Restore error: " .. tostring(res)
    return false, S.lastNote
  end
  S.lastNote = "Restored Stock In-Game Graphics (Presets OFF)"
  return true, S.lastNote
end

local function isInCombat()
  local ok, c = pcall(function()
    local ent = Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt
    return ent and type(ent.GetLuaIsInCombat) == "function" and ent:GetLuaIsInCombat() == true
  end)
  return ok and c == true
end

local function isInCameraOrCutscene()
  local ok, busy = pcall(function()
    if not (Z and Z.UIMgr) then return false end
    return Z.UIMgr:IsActive("camerasys_main_pc") == true
      or Z.UIMgr:IsActive("camerasys") == true
      or Z.UIMgr:IsActive("cutscene") == true
  end)
  return ok and busy == true
end

local function readTelemetry()
  S.luaMb = (tonumber(collectgarbage("count")) or 0) / 1024.0

  pcall(function()
    if UnityEngine and UnityEngine.Time then
      local rt = tonumber(UnityEngine.Time.realtimeSinceStartup) or 0
      local ut = tonumber(UnityEngine.Time.unscaledTime) or 0
      S.timeScale = tonumber(UnityEngine.Time.timeScale) or 1.0
      S.maxDt = tonumber(UnityEngine.Time.maximumDeltaTime) or 0.1
      if S.lastRealtime and S.lastUnscaled then
        S.driftMs = ((rt - S.lastRealtime) - (ut - S.lastUnscaled)) * 1000.0
      end
      S.lastRealtime = rt
      S.lastUnscaled = ut
    end
    if UnityEngine and UnityEngine.Application then
      S.targetFps = tonumber(UnityEngine.Application.targetFrameRate) or -1
    end
  end)
end

local function readManagedMb()
  pcall(function()
    local gcT = typeof("System.GC")
    if gcT then
      local m = tolua.getmethod(gcT, "GetTotalMemory", typeof("System.Boolean"))
      if m then
        local bytes = tonumber(m:Call(false)) or 0
        S.managedMb = bytes / (1024.0 * 1024.0)
      end
    end
  end)
end

local function fixClockAndTiming(manual)
  local fixed = {}
  pcall(function()
    if not (UnityEngine and UnityEngine.Time) then return end
    local curMax = tonumber(UnityEngine.Time.maximumDeltaTime) or 0.333
    if curMax > 0.055 then
      UnityEngine.Time.maximumDeltaTime = 0.05
      fixed[#fixed + 1] = string.format("maxDt %.3f->0.050", curMax)
    end
    local ts = tonumber(UnityEngine.Time.timeScale) or 1.0
    if (manual or (not isInCameraOrCutscene())) and (ts <= 0.01 or ts > 1.05 or (ts < 0.95 and manual)) then
      UnityEngine.Time.timeScale = 1.0
      fixed[#fixed + 1] = string.format("timeScale %.2f->1.00", ts)
    end
    if manual and UnityEngine.Application then
      local tf = tonumber(UnityEngine.Application.targetFrameRate) or -1
      if tf > 0 and tf < 240 then
        UnityEngine.Application.targetFrameRate = 300
        fixed[#fixed + 1] = string.format("targetFPS %d->300", tf)
      end
      if UnityEngine.QualitySettings and tonumber(UnityEngine.QualitySettings.vSyncCount) ~= 0 then
        UnityEngine.QualitySettings.vSyncCount = 0
        fixed[#fixed + 1] = "vSync->OFF"
      end
    end
  end)
  if #fixed > 0 then
    S.clockFixCount = S.clockFixCount + 1
    S.lastNote = "Clock fixed: " .. table.concat(fixed, ", ")
    return true, S.lastNote
  end
  if manual then
    S.lastNote = string.format("Clock OK (TS=%.2f, maxDt=%.3fs, cap=%d)", S.timeScale, S.maxDt, S.targetFps)
    return true, S.lastNote
  end
  return false, nil
end

local function purgeMemory(fullUnityUnload)
  local beforeLua = (tonumber(collectgarbage("count")) or 0) / 1024.0

  -- Full Lua GC pass + restore Codex's tuned pause=110 / stepmul=240
  pcall(function()
    collectgarbage("collect")
    collectgarbage("setpause", 110)
    collectgarbage("setstepmul", 240)
  end)

  pcall(function()
    local gcT = typeof("System.GC")
    if not gcT then return end
    if fullUnityUnload then
      local m2 = tolua.getmethod(gcT, "Collect")
      if m2 then m2:Call() end
    else
      local m0 = tolua.getmethod(gcT, "Collect", typeof("System.Int32"))
      if m0 then m0:Call(0) end
    end
  end)

  if fullUnityUnload then
    pcall(function()
      if UnityEngine and UnityEngine.Resources and type(UnityEngine.Resources.UnloadUnusedAssets) == "function" then
        UnityEngine.Resources.UnloadUnusedAssets()
      end
    end)
  end

  local afterLua = (tonumber(collectgarbage("count")) or 0) / 1024.0
  local freed = math.max(0, beforeLua - afterLua)
  S.purgeCount = S.purgeCount + 1
  S.lastPurgeAt = tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0
  readTelemetry()
  readManagedMb()
  S.lastNote = string.format("Purged %.1f MB Lua (now %.1f MB Lua · %.0f MB .NET)%s",
    freed, afterLua, S.managedMb, fullUnityUnload and " + UnloadUnusedAssets" or "")
  return true, S.lastNote
end

local function fixStuckInput()
  pcall(function()
    local t = typeof("UnityEngine.EventSystems.EventSystem")
    if t then
      local es = tolua.getmethod(t, "get_current"):Call()
      if es and not tolua.getmethod(t, "get_alreadySelecting"):Call(es) then
        tolua.getmethod(t, "SetSelectedGameObject", typeof("UnityEngine.GameObject")):Call(es, nil)
      end
    end
  end)
  pcall(function()
    local pcm = package.loaded["ext.camera.player_custom_move"]
    if type(pcm) == "table" and pcm.running and type(pcm.Stop) == "function" then pcm:Stop() end
  end)
  pcall(function()
    if not (Z and Z.IgnoreMgr) then return end
    local maskAll = (E and E.InputMask and E.InputMask.All) or 0xFFFFFFFF
    local srcEnum = Panda and Panda.ZGame and Panda.ZGame.EIgnoreMaskSource
    if srcEnum and type(Z.IgnoreMgr.SetInputIgnore) == "function" then
      local sources = {
        "EUIView", "EUIMask", "EPhoto", "EPayWebView", "EGm",
        "EInteraction", "EGlide", "EFlow", "EDefault", "EUITalk", "ECutScene", "EBigSkill",
      }
      for _, name in ipairs(sources) do
        local s = srcEnum[name]
        if s ~= nil then
          pcall(function() Z.IgnoreMgr:SetInputIgnore(maskAll, false, s) end)
          pcall(function() Z.IgnoreMgr:SetInputIgnore(4294967295, false, s) end)
        end
      end
    end
    if Panda and Panda.ZGame and Panda.ZGame.EIgnoreType and type(Z.IgnoreMgr.ClearIgnore) == "function" then
      Z.IgnoreMgr:ClearIgnore(Panda.ZGame.EIgnoreType.InputMask, 0)
    end
  end)
  pcall(function()
    local interop = api and api.Reflection and api.Reflection()
    if not interop then return end
    local mgr = interop.GetSingleton("Panda.ZInput.ZInputMapModeMgr")
    if mgr then
      local mClear = interop.FindMethodByArity("Panda.ZInput.ZInputMapModeMgr", "ClearInputMode", 1)
      local mChange = interop.FindMethodByArity("Panda.ZInput.ZInputMapModeMgr", "ChangeInputMode", 2)
      for _, modeName in ipairs({ "UI", "TakePhotoCommon", "Expression" }) do
        local em = interop.EnumValue("Panda.ZInput.EInputMode", modeName)
        if mClear and em then pcall(function() mClear:Invoke(mgr, tolua.toarray({ em }, typeof(System.Object))) end) end
      end
      local ePlayer = interop.EnumValue("Panda.ZInput.EInputMode", "Player")
      if mChange and ePlayer then pcall(function() mChange:Invoke(mgr, tolua.toarray({ ePlayer, true }, typeof(System.Object))) end) end
    end
    local pic = interop.GetSingleton("Panda.ZInput.PlayerInputController")
    if pic then interop.SetMember(pic, "IgnoreKeyboard", false) end
  end)
  S.lastNote = "Reset InputMask + ZInputMapModeMgr -> Player (Q / F restored)"
  return true, S.lastNote
end

function Plugin.OnLoad(a)
  api = a

  -- Respect Codex's proven pause=110 / stepmul=240 Lua GC tuning (never fight fps_overlay.lua!)
  pcall(function()
    collectgarbage("setpause", 110)
    collectgarbage("setstepmul", 240)
  end)
  readTelemetry()
  if api.GetConfig("auto_clock_guard", true) then
    fixClockAndTiming(false)
  end

  -- Ultra-lightweight 5.0s guard tick (0 per-frame overhead, no reflection GC polling!)
  api.Every(5.0, function()
    readTelemetry()
    if api.GetConfig("auto_gc_pacing", true) then
      local thresh = tonumber(api.GetConfig("lua_gc_threshold_mb", 300)) or 300
      if S.luaMb > thresh then
        pcall(collectgarbage, "step", 16)
      end
    end
    if api.GetConfig("auto_clock_guard", true) then
      fixClockAndTiming(false)
    end
    if api.GetConfig("auto_idle_purge", false) and api.IsWorldReady() then
      local now = tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0
      if (now - S.lastPurgeAt) >= 900 and (not isInCombat()) and (not isInCameraOrCutscene()) then
        purgeMemory(true)
      end
    end
  end)

  -- Opt-In 1-Click FPS Tier Switcher Actions right in F1!
  api.RegisterAction("Restore Stock In-Game Graphics (Turn Presets OFF)", function()
    local _, msg = restoreStockGraphics()
    return msg
  end, "perf_guard.tier_off")

  api.RegisterAction("Apply MAX FPS (Low · 200+ FPS · Heavy Passes OFF)", function()
    local _, msg = applyFpsTier("low", "MAX FPS (Low · 43 Passes OFF · 300 Cap)")
    return msg
  end, "perf_guard.tier_low")

  api.RegisterAction("Apply Balanced (Medium · 100% Scale)", function()
    local _, msg = applyFpsTier("medium", "Balanced (Medium · 100% Scale)")
    return msg
  end, "perf_guard.tier_med")

  api.RegisterAction("Apply High (DLSS 4 · 75% Scale)", function()
    local _, msg = applyFpsTier("high", "High (DLSS 4)")
    return msg
  end, "perf_guard.tier_high")

  api.RegisterAction("Apply Max (Photo / Screenshot Mode)", function()
    local _, msg = applyFpsTier("max", "Max (Photo Mode)")
    return msg
  end, "perf_guard.tier_max")

  api.RegisterAction("Purge Memory & Unused Assets Now", function()
    local _, msg = purgeMemory(true)
    return msg
  end, "perf_guard.purge")

  api.RegisterAction("Fix Clock / TimeScale / 300 Cap", function()
    local _, msg = fixClockAndTiming(true)
    return msg
  end, "perf_guard.fix_clock")

  api.RegisterAction("Fix Stuck Keys (Q / F / Input)", function()
    local _, msg = fixStuckInput()
    return msg
  end, "perf_guard.fix_input")

  api.SetStatusProvider(function()
    local tierTag = "STOCK"
    local fpsVal = 0
    local ov = getFpsOverlay()
    if ov then
      pcall(function()
        local _, lbl = ov.GetActiveTier()
        if lbl and lbl ~= "" then tierTag = tostring(lbl):upper() end
        local st = ov.GetLastStats()
        if st and tonumber(st.fps) then fpsVal = math.floor(tonumber(st.fps)) end
      end)
    end
    return string.format("Tier: %s (%d FPS) | Lua: %.0f MB | TS: %.2f | %s",
      tierTag, fpsVal, S.luaMb, S.timeScale, S.lastNote)
  end)

  api.Log("FPS Presets, Memory & Clock Guard v1.2.0 loaded (opt-in presets)")
end

function Plugin.OnUnload() end
return Plugin
