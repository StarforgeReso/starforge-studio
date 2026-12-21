-- StarForge Live Memory, GC & Clock Guard (`starforge_perf_guard`)
-- Live anti-lag stability plugin for Global BPSR (100% Pure Lua + Managed Reflection):
--   1. Incremental Lua GC pacing (`setpause=115`, `setstepmul=200`, bounded micro-steps) so Lua heap
--      never leaks into multi-hundred-MB stop-the-world lag spikes.
--   2. Live Clock & TimeScale Guard: clamps `UnityEngine.Time.maximumDeltaTime` to 0.05s (stops
--      physics/animation spiral-of-death hitches) and detects/repairs stuck `Time.timeScale` or
--      frame-rate cap mismatches.
--   3. 1-Click & Idle-Safe Live Memory Purge: Lua GC + .NET Gen0 optimized collect + async
--      `UnityEngine.Resources.UnloadUnusedAssets()` (only out of combat!).
--   4. Live Input Unstick (`Z.IgnoreMgr` + `ZInputMapModeMgr`) for stuck Q/F/movement keys.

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
  lastNote = "Monitoring",
}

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
    local gcT = typeof("System.GC")
    if gcT then
      local m = tolua.getmethod(gcT, "GetTotalMemory", typeof("System.Boolean"))
      if m then
        local bytes = tonumber(m:Call(false)) or 0
        S.managedMb = bytes / (1024.0 * 1024.0)
      end
    end
  end)

  pcall(function()
    if UnityEngine and UnityEngine.Time then
      local rt = tonumber(UnityEngine.Time.realtimeSinceStartup) or 0
      local ut = tonumber(UnityEngine.Time.unscaledTime) or 0
      S.timeScale = tonumber(UnityEngine.Time.timeScale) or 1.0
      S.maxDt = tonumber(UnityEngine.Time.maximumDeltaTime) or 0.1
      if S.lastRealtime and S.lastUnscaled then
        local dr = rt - S.lastRealtime
        local du = ut - S.lastUnscaled
        S.driftMs = (dr - du) * 1000.0
      end
      S.lastRealtime = rt
      S.lastUnscaled = ut
    end
    if UnityEngine and UnityEngine.Application then
      S.targetFps = tonumber(UnityEngine.Application.targetFrameRate) or -1
    end
  end)
end

local function fixClockAndTiming(manual)
  local fixed = {}
  pcall(function()
    if not (UnityEngine and UnityEngine.Time) then return end
    -- Clamp maximumDeltaTime to 0.05s to stop physics/cloth/animation spiral-of-death lag after a hitch
    local curMax = tonumber(UnityEngine.Time.maximumDeltaTime) or 0.333
    if curMax > 0.055 then
      UnityEngine.Time.maximumDeltaTime = 0.05
      fixed[#fixed + 1] = string.format("maxDt %.3f->0.050", curMax)
    end
    -- Repair stuck Time.timeScale (e.g. left at 0.0 or slow-mo after a menu/cutscene glitch)
    local ts = tonumber(UnityEngine.Time.timeScale) or 1.0
    if (manual or (not isInCameraOrCutscene())) and (ts <= 0.01 or ts > 1.05 or (ts < 0.95 and manual)) then
      UnityEngine.Time.timeScale = 1.0
      fixed[#fixed + 1] = string.format("timeScale %.2f->1.00", ts)
    end
    -- Clear VSync mismatch if targetFrameRate was throttled to 30/60 unexpectedly on manual fix
    if manual and UnityEngine.Application then
      local tf = tonumber(UnityEngine.Application.targetFrameRate) or -1
      if tf > 0 and tf < 120 then
        UnityEngine.Application.targetFrameRate = -1
        fixed[#fixed + 1] = string.format("targetFPS %d->uncapped", tf)
      end
    end
  end)
  if #fixed > 0 then
    S.clockFixCount = S.clockFixCount + 1
    S.lastNote = "Clock fixed: " .. table.concat(fixed, ", ")
    return true, S.lastNote
  end
  if manual then
    S.lastNote = string.format("Clock OK (timeScale=%.2f, maxDt=%.3fs, drift=%.1fms)", S.timeScale, S.maxDt, S.driftMs)
    return true, S.lastNote
  end
  return false, nil
end

local function purgeMemory(fullUnityUnload)
  local beforeLua = (tonumber(collectgarbage("count")) or 0) / 1024.0

  -- 1. Lua full garbage collection pass + re-apply smooth incremental tuning
  pcall(function()
    collectgarbage("collect")
    collectgarbage("setpause", 115)
    collectgarbage("setstepmul", 200)
  end)

  -- 2. Gentle .NET Gen0 / Gen1 managed GC (avoids long Gen2 freeze unless fullUnityUnload)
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

  -- 3. Async Unity unused asset release (clears leaked textures/meshes/bundles from long sessions)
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
  S.lastNote = string.format("Purged %.1f MB Lua (now %.1f MB Lua · %.0f MB .NET)%s",
    freed, afterLua, S.managedMb, fullUnityUnload and " + UnloadUnusedAssets" or "")
  return true, S.lastNote
end

local function fixStuckInput()
  local cleared = 0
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
          cleared = cleared + 1
        end
      end
    end
    if Panda and Panda.ZGame and Panda.ZGame.EIgnoreType and type(Z.IgnoreMgr.ClearIgnore) == "function" then
      Z.IgnoreMgr:ClearIgnore(Panda.ZGame.EIgnoreType.InputMask, 0)
      cleared = cleared + 1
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

  -- Configure smooth incremental Lua GC immediately on load
  pcall(function()
    collectgarbage("setpause", 115)
    collectgarbage("setstepmul", 200)
  end)
  readTelemetry()
  if api.GetConfig("auto_clock_guard", true) then
    fixClockAndTiming(false)
  end

  -- Lightweight 2.0s guard tick (0 per-frame overhead!)
  api.Every(2.0, function()
    readTelemetry()
    if api.GetConfig("auto_gc_pacing", true) then
      local thresh = tonumber(api.GetConfig("lua_gc_threshold_mb", 80)) or 80
      if S.luaMb > thresh then
        -- Bounded micro-step keeps Lua heap flat without frame hitching
        pcall(collectgarbage, "step", 24)
      end
    end
    if api.GetConfig("auto_clock_guard", true) then
      fixClockAndTiming(false)
    end
    if api.GetConfig("auto_idle_purge", true) and api.IsWorldReady() then
      local now = tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0
      if (now - S.lastPurgeAt) >= 600 and (not isInCombat()) and (not isInCameraOrCutscene()) then
        purgeMemory(true)
      end
    end
  end)

  api.RegisterAction("Purge Memory & Unused Assets Now", function()
    local _, msg = purgeMemory(true)
    api.Toast(msg)
    return msg
  end, "perf_guard.purge")

  api.RegisterAction("Quick Lua + Gen0 GC Sweep", function()
    local _, msg = purgeMemory(false)
    return msg
  end, "perf_guard.gc_quick")

  api.RegisterAction("Fix Clock / TimeScale / MaxDT", function()
    local _, msg = fixClockAndTiming(true)
    api.Toast(msg)
    return msg
  end, "perf_guard.fix_clock")

  api.RegisterAction("Fix Stuck Keys (Q / F / Input)", function()
    local _, msg = fixStuckInput()
    api.Toast(msg)
    return msg
  end, "perf_guard.fix_input")

  api.SetStatusProvider(function()
    return string.format("Lua: %.1f MB | .NET: %.0f MB | TS: %.2f | %s",
      S.luaMb, S.managedMb, S.timeScale, S.lastNote)
  end)

  api.Log("Live Memory, GC & Clock Guard loaded")
end

function Plugin.OnUnload() end
return Plugin
