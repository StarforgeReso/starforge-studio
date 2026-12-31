-- StarForge F1 Panel: Graphics, FPS Presets & Combat/Raid Optimizer (`ext.ui.graphics_panel`)
-- Two clean sub-workspaces:
--   1. Presets & Display: Opt-in graphics tiers, native upscaler/scale/FSE, FPS pill & recovery.
--   2. Combat & Raid Boost: Layer A (Combat Safe), Layer B (Combat VFX Budget),
--      and 10-second Release-IL2CPP Live Combat Profiler.
local M = {}

local activeSubTab = "presets" -- "presets" | "combat"

local PRESETS = {
  { id = "custom", label = "Stock",  tag = "Game Defaults",     desc = "Leaves your in-game graphics, render passes, VSync & FPS cap untouched." },
  { id = "low",    label = "Low",    tag = "Max FPS · Uncapped",desc = "Strips 43 heavy passes, DX11 queue=1, 75% scale, true EUnlimit uncap." },
  { id = "medium", label = "Medium", tag = "Balanced · 100%",   desc = "Native 100% scale, DX11 queue=1, heavy volumetric fog off, uncapped." },
  { id = "high",   label = "High",   tag = "DLSS 4 · 75%",      desc = "High fidelity with DLSS 4 (RTX Preset K), motion blur & DoF off." },
  { id = "max",    label = "Max",    tag = "Photo Mode",        desc = "Maximum scene detail and shadows for screenshots & recording." },
}

local UPSCALERS = {
  { id = "ENone", label = "Off (Fastest)" },
  { id = "ESGSR", label = "SGSR Spatial" },
  { id = "EEASU", label = "FSR1 Spatial" },
  { id = "EDLSS", label = "DLSS 4" },
  { id = "EFSR3", label = "FSR 3" },
  { id = "EXESS", label = "XeSS" },
}

local SCALES = {
  { id = "E50Percent",  label = "50%" },
  { id = "E75Percent",  label = "75%" },
  { id = "E100Percent", label = "100%" },
}

local POSITIONS = {
  { id = "top_left",     label = "Top Left" },
  { id = "top_right",    label = "Top Right" },
  { id = "bottom_left",  label = "Bottom Left" },
  { id = "bottom_right", label = "Bottom Right" },
}

local function getFpsOverlay()
  local ok, m = pcall(require, "ext.ui.fps_overlay")
  if ok and type(m) == "table" then return m end
  return package.loaded["ext.ui.fps_overlay"]
end

local function getCombatBoost(ov)
  if ov and type(ov.GetCombatBoost) == "function" then
    local ok, m = pcall(ov.GetCombatBoost)
    if ok and type(m) == "table" then return m end
  end
  local ok, m = pcall(require, "ext.ui.combat_boost")
  if not (ok and type(m) == "table") then
    ok, m = pcall(require, "system.interface.f1.code.combat_boost")
  end
  if ok and type(m) == "table" then return m end
  return package.loaded["ext.ui.combat_boost"] or package.loaded["system.interface.f1.code.combat_boost"]
end

local function runPerfGuardAction(actionId, fallbackFn)
  local okHost, host = pcall(require, "ext.plugins.host")
  if okHost and type(host) == "table" and type(host.RunAction) == "function" then
    local ok, msg = host.RunAction("starforge_perf_guard", actionId)
    if ok then return msg end
  end
  if type(fallbackFn) == "function" then return fallbackFn() end
  return "Perf Guard plugin not active"
end

local function renderCombatTab(ctx, ov, cb, startY)
  local root, x, w = ctx.root, ctx.contentX, ctx.width
  local box, text, button, ink = ctx.box, ctx.text, ctx.button, ctx.ink
  local fg, muted, accent, activeCol = ink("text"), ink("secondary"), ink("accent"), ink("active")
  local st = (cb and cb.GetStatus and cb.GetStatus()) or {}

  -- 1. Quick 1-Click Combat Profiles
  local y = startY
  text(root, x, y, w, 16, "1-CLICK COMBAT & RAID PROFILES (100% REVERSIBLE · TELEGRAPHS PROTECTED)", 11, muted, ctx.left)
  y = y + 20
  local quick = {
    { id = "stock",      label = "Stock Combat" },
    { id = "raid_safe",  label = "Raid Safe" },
    { id = "combat_med", label = "Combat Med" },
    { id = "solo_max",   label = "Solo Max Test" },
  }
  local qStep = math.floor((w + 8) / #quick)
  for i, qp in ipairs(quick) do
    local qid, qlbl = qp.id, qp.label
    local qw = (i == #quick) and (w - qStep * (#quick - 1)) or (qStep - 8)
    local isCur = (qid == "stock" and st.numbersMode == "stock" and not st.raidClutterOff and st.remoteClothMode == "stock" and st.effectGradeMode == "stock" and not st.stripOutlinePasses)
      or (qid == "raid_safe" and st.numbersMode == "simple" and st.raidClutterOff and st.remoteClothMode == "cull" and st.effectGradeMode == "stock" and not st.stripOutlinePasses)
      or (qid == "combat_med" and st.numbersMode == "simple" and st.raidClutterOff and st.remoteClothMode == "cull" and st.effectGradeMode == "EMiddle" and st.stripOutlinePasses)
      or (qid == "solo_max" and st.numbersMode == "off" and st.raidClutterOff and st.remoteClothMode == "cull" and st.effectGradeMode == "ELow" and st.stripOutlinePasses)
    button(root, x + (i - 1) * qStep, y, qw, 30, qlbl, function()
      if not cb then ctx.show("Combat boost unavailable"); return end
      local ok, res = cb.ApplyCombatPreset(qid)
      ctx.show(ok and ("Applied " .. (type(res) == "table" and res.label or qlbl)) or tostring(res))
      ctx.render()
    end, { size = 12, selected = isCur })
  end

  -- 2. Layer A: Combat Safe Controls
  y = y + 40
  text(root, x, y, w, 16, "LAYER A — COMBAT SAFE (ZERO MECHANIC RISK · PRESERVES ALL BOSS TELEGRAPHS & SELF CLOTH)", 11, activeCol, ctx.left)
  y = y + 20

  -- Floating Damage Numbers row (Native SettingID 3010/3011 + HudMgr)
  box(root, x, y, w, 46, ink("border"))
  box(root, x + 1, y + 1, w - 2, 44, ink("card"))
  text(root, x + 12, y + 5, 290, 17, "Floating Damage Numbers (Native 3010/3011)", 13, fg, ctx.left)
  text(root, x + 12, y + 23, 295, 16, "Cuts multi-target & raid number storm; keeps HP bars.", 11, muted, ctx.left)
  local numModes = { { id = "stock", label = "Stock" }, { id = "simple", label = "Simple" }, { id = "off", label = "Off" } }
  local bx = x + w - 252
  for i, nm in ipairs(numModes) do
    local nid = nm.id
    button(root, bx + (i - 1) * 82, y + 9, 76, 28, nm.label, function()
      if not cb then return end
      local _, msg = cb.SetDamageNumbersMode(nid)
      ctx.show(tostring(msg))
      ctx.render()
    end, { size = 11, selected = (st.numbersMode == nid) })
  end

  -- Remote-Player ECS Cloth row
  y = y + 52
  box(root, x, y, w, 46, ink("border"))
  box(root, x + 1, y + 1, w - 2, 44, ink("card"))
  text(root, x + 12, y + 5, 295, 17, "Remote-Player Cloth Physics (DOTS/ECS)", 13, fg, ctx.left)
  local clothSub = st.ecsError and ("Status: " .. tostring(st.ecsError))
    or string.format("Self & bosses 100%% untouched · Remote: %d players / %d chains", st.ecsRemotePlayers or 0, st.ecsAffected or 0)
  text(root, x + 12, y + 23, 305, 16, clothSub, 11, muted, ctx.left)
  local clothModes = { { id = "stock", label = "Stock" }, { id = "throttle", label = "15 Hz" }, { id = "cull", label = "Cull" } }
  for i, cm in ipairs(clothModes) do
    local cid = cm.id
    button(root, bx + (i - 1) * 82, y + 9, 76, 28, cm.label, function()
      if not cb then return end
      local _, msg = cb.SetRemoteClothMode(cid)
      ctx.show(tostring(msg))
      ctx.render()
    end, { size = 11, selected = (st.remoteClothMode == cid) })
  end

  -- 3. Layer B: Combat VFX Budget (Opt-In, Verify Telegraphs!)
  y = y + 56
  text(root, x, y, w, 16, "LAYER B — COMBAT VFX BUDGET (OPT-IN · BIGGEST SOLO & RAID GAIN · VERIFY TELEGRAPHS)", 11, accent, ctx.left)
  y = y + 20

  -- EffectDetailGrade row
  box(root, x, y, w, 46, ink("border"))
  box(root, x + 1, y + 1, w - 2, 44, ink("card"))
  text(root, x + 12, y + 5, 295, 17, "Combat Skill VFX Detail (EffectDetailGrade)", 13, fg, ctx.left)
  text(root, x + 12, y + 23, 305, 16, "Drops cosmetic particle/DX11 draw load; flushes natively.", 11, muted, ctx.left)
  local fxModes = { { id = "stock", label = "High (Stock)" }, { id = "EMiddle", label = "Medium" }, { id = "ELow", label = "Low" } }
  local fbx = x + w - 270
  for i, fm in ipairs(fxModes) do
    local fid = fm.id
    local fw = (i == 1) and 92 or 80
    local fxX = (i == 1) and fbx or (fbx + 98 + (i - 2) * 86)
    button(root, fxX, y + 9, fw, 28, fm.label, function()
      if not cb then return end
      local _, msg = cb.SetEffectGradeMode(fid)
      ctx.show(tostring(msg))
      ctx.render()
    end, { size = 11, selected = (st.effectGradeMode == fid) })
  end

  -- Outline + SobelOutlineFinal + Raid Clutter strip row
  y = y + 52
  box(root, x, y, w, 44, ink("border"))
  box(root, x + 1, y + 1, w - 2, 42, ink("card"))
  text(root, x + 12, y + 4, 285, 17, "Raid Clutter & Outline Strip", 13, fg, ctx.left)
  text(root, x + 12, y + 22, 295, 16, "Hides other VFX/Aoyi/names/pets/shake + Sobel outline.", 11, muted, ctx.left)
  button(root, x + w - 318, y + 8, 150, 28, st.raidClutterOff and "Raid Strip   ON" or "Raid Strip   OFF", function()
    if not cb then return end
    local _, msg = cb.SetRaidClutterOff(not st.raidClutterOff)
    ctx.show(tostring(msg))
    ctx.render()
  end, {
    size = 11,
    background = st.raidClutterOff and ink("active", 0.16) or ink("border"),
    textColor = st.raidClutterOff and activeCol or fg,
  })
  button(root, x + w - 162, y + 8, 150, 28, st.stripOutlinePasses and "Outline Strip   ON" or "Outline Strip   OFF", function()
    if not cb then return end
    local _, msg = cb.SetStripOutlinePasses(not st.stripOutlinePasses)
    ctx.show(tostring(msg))
    ctx.render()
  end, {
    size = 11,
    background = st.stripOutlinePasses and ink("active", 0.16) or ink("border"),
    textColor = st.stripOutlinePasses and activeCol or fg,
  })

  -- 4. Live 10-Second Release-IL2CPP Combat Profiler Card
  y = y + 54
  local cardH = 82
  box(root, x, y, w, cardH, ink("border"))
  box(root, x + 1, y + 1, w - 2, cardH - 2, ink("card"))
  box(root, x + 1, y + 1, 3, cardH - 2, st.profActive and accent or activeCol)

  text(root, x + 14, y + 7, w - 250, 18, "LIVE 10-SECOND COMBAT PROFILER (RELEASE IL2CPP · SAVES combat_profile.json)", 11, muted, ctx.left)
  local profLine = text(root, x + 14, y + 29, w - 26, 20, tostring(st.profSummary or "Idle"), 12, fg, ctx.left)
  text(root, x + 14, y + 54, w - 26, 18, "Unified Lua fixes active: Single-snapshot DPS · Smart HP-drop buff scan · Zero-churn RectTransform & party buffs", 11, muted, ctx.left)

  button(root, x + w - 236, y + 6, 114, 24, st.profActive and "Stop Capture" or "Run 10s Profile", function()
    if not (ov and cb) then ctx.show("Profiler unavailable"); return end
    if st.profActive then
      local _, sum = cb.StopCombatProfile()
      ctx.show(tostring(sum))
    else
      local ok, msg = ov.StartCombatProfile(10.0, function(_, summary)
        pcall(function()
          if Z and Z.TipsVM and type(Z.TipsVM.OpenViewByContent) == "function" then
            Z.TipsVM.OpenViewByContent("[Combat Profiler] " .. tostring(summary))
          end
        end)
      end)
      ctx.show(tostring(msg))
    end
    ctx.render()
  end, {
    size = 11,
    selected = st.profActive == true,
    background = st.profActive and ink("accent", 0.25) or ink("active", 0.16),
    textColor = st.profActive and accent or activeCol,
  })

  button(root, x + w - 116, y + 6, 104, 24, "Restore Stock", function()
    if not cb then return end
    local _, msg = cb.RestoreAll()
    ctx.show(tostring(msg))
    ctx.render()
  end, { size = 11, background = ink("border") })

  return profLine
end

function M.Render(ctx)
  local root, x, top, w = ctx.root, ctx.contentX, ctx.contentTop, ctx.width
  local box, text, button, ink = ctx.box, ctx.text, ctx.button, ctx.ink
  local fg, muted, accent, activeCol = ink("text"), ink("secondary"), ink("accent"), ink("active")
  local ov = getFpsOverlay()
  local cb = getCombatBoost(ov)
  local cfg = (ov and type(ov.GetConfig) == "function" and ov.GetConfig()) or {}
  local tierId, tierLabel = "custom", "Stock"
  if ov and type(ov.GetActiveTier) == "function" then
    local ok, tid, tlbl = pcall(ov.GetActiveTier)
    if ok and tid then tierId = tostring(tid):lower() end
    if ok and tlbl and tlbl ~= "" then tierLabel = tostring(tlbl) end
  end
  local stats = (ov and type(ov.GetLastStats) == "function" and ov.GetLastStats()) or {}

  -- Header + Sub-Tab Switcher
  text(root, x, top, w - 310, 28, "Graphics & FPS", 21, fg, ctx.left)
  local subText = (tierId == "custom" and cfg.adaptive_presets == false)
    and "Stock game graphics active (presets OFF)"
    or ("Active preset  ·  " .. tierLabel)
  text(root, x, top + 30, w - 310, 20, subText, 13, tierId == "custom" and muted or activeCol, ctx.left)

  button(root, x + w - 294, top + 6, 140, 30, "Presets & Display", function()
    activeSubTab = "presets"
    ctx.render()
  end, { size = 12, selected = (activeSubTab == "presets") })

  button(root, x + w - 148, top + 6, 148, 30, "Combat & Raid Boost", function()
    activeSubTab = "combat"
    ctx.render()
  end, { size = 12, selected = (activeSubTab == "combat") })

  -- Live Telemetry Strip
  local telY = top + 58
  box(root, x, telY, w, 54, ink("border"))
  box(root, x + 1, telY + 1, w - 2, 52, ink("card"))
  box(root, x + 1, telY + 1, 3, 52, tierId == "custom" and muted or activeCol)

  local function formatMetrics()
    local s = (ov and type(ov.GetLastStats) == "function" and ov.GetLastStats()) or stats
    local fps = math.floor(tonumber(s.fps) or 0)
    local ft = tonumber(s.frametime_ms) or 0
    local low1 = math.floor(tonumber(s.low_1pct) or 0)
    local luaMb = math.floor((tonumber(collectgarbage("count")) or 0) / 1024)
    local cst = (cb and cb.GetStatus and cb.GetStatus()) or {}
    if cst.profActive then
      return string.format("FPS: %d  ·  %.1f ms  ·  1%%: %d  ·  Lua: %d MB  ·  PROFILING %.1fs LEFT",
        fps, ft, low1, luaMb, tonumber(cst.profRemaining) or 0)
    end
    local ts = tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.timeScale) or 1.0
    return string.format("FPS: %d   ·   Frame: %.1f ms   ·   1%% Low: %d   ·   Lua: %d MB   ·   TimeScale: %.2f",
      fps, ft, low1, luaMb, ts)
  end

  text(root, x + 16, telY + 6, w - 190, 18, "LIVE PERFORMANCE TELEMETRY", 11, muted, ctx.left)
  local metricsLabel = text(root, x + 16, telY + 26, w - 190, 22, formatMetrics(), 14, fg, ctx.left)
  button(root, x + w - 164, telY + 11, 150, 32, cfg.enabled and "FPS Pill   On" or "FPS Pill   Off", function()
    if ov and ov.Toggle then
      local nextCfg = ov.Toggle()
      ctx.show(nextCfg and nextCfg.enabled and "FPS overlay ON" or "FPS overlay OFF")
      ctx.render()
    end
  end, {
    size = 12,
    background = cfg.enabled and ink("active", 0.15) or ink("border"),
    textColor = cfg.enabled and activeCol or muted,
  })

  local profLine = nil
  if activeSubTab == "combat" then
    profLine = renderCombatTab(ctx, ov, cb, telY + 64)
  else
    -- Opt-In Graphics Presets Section
    local secY = telY + 64
    text(root, x, secY, w, 16, "OPT-IN GRAPHICS PRESETS (CLICK ANY PRESET TO APPLY · STOCK REVERTS ALL)", 11, muted, ctx.left)

    local cardY = secY + 20
    local rowH = 42
    for _, p in ipairs(PRESETS) do
      local isSelected = (tierId == p.id)
      box(root, x, cardY, w, rowH, ink("border"))
      box(root, x + 1, cardY + 1, w - 2, rowH - 2, isSelected and ink("accent", 0.12) or ink("card"))
      if isSelected then box(root, x + 1, cardY + 1, 3, rowH - 2, accent) end

      text(root, x + 14, cardY + 3, 210, 18, p.label .. "  ·  " .. p.tag, 13, isSelected and accent or fg, ctx.left)
      text(root, x + 14, cardY + 22, w - 140, 16, p.desc, 11, muted, ctx.left)

      local pid, plbl = p.id, p.label
      button(root, x + w - 112, cardY + 7, 100, 28, isSelected and "Active" or (pid == "custom" and "Restore" or "Apply"), function()
        if not ov then ctx.show("FPS overlay module unavailable"); return end
        if pid == "custom" then
          local ok, why = ov.DisablePresets()
          ctx.show(ok == false and tostring(why or "Restore failed") or "Restored Stock In-Game Graphics")
        else
          local ok, why = ov.ApplyTier(pid)
          ctx.show(ok == false and tostring(why or "Preset failed") or ("Applied Graphics · " .. plbl))
        end
        ctx.render()
      end, {
        size = 12,
        selected = isSelected,
        background = isSelected and nil or ink("border"),
      })
      cardY = cardY + rowH + 5
    end

    -- Upscaler, Render Scale & Display Mode (Zero-DLL Native Controls)
    local disp = (ov and type(ov.GetDisplaySummary) == "function" and ov.GetDisplaySummary())
      or { upScale = "ENone", renderScale = "E100Percent", fsMode = "FullScreenWindow" }
    local upY = cardY + 8
    text(root, x, upY, w, 16, "UPSCALER & LOW-LATENCY DISPLAY (OFF/SGSR = ZERO TEMPORAL LAG · DLSS 4 USES RTX DRIVER OVERRIDE)", 11, muted, ctx.left)

    local upRowY = upY + 20
    local upStep = math.floor((w + 6) / #UPSCALERS)
    for i, u in ipairs(UPSCALERS) do
      local uid, ulbl = u.id, u.label
      local uw = (i == #UPSCALERS) and (w - upStep * (#UPSCALERS - 1)) or (upStep - 6)
      button(root, x + (i - 1) * upStep, upRowY, uw, 28, ulbl, function()
        if ov and ov.SetUpscaler then
          local ok, msg = ov.SetUpscaler(uid)
          ctx.show(ok and ("Upscaler -> " .. ulbl) or tostring(msg))
          ctx.render()
        end
      end, { size = 11, selected = (disp.upScale == uid) })
    end

    local scRowY = upRowY + 34
    local scW = 74
    for i, sc in ipairs(SCALES) do
      local sid, slbl = sc.id, sc.label
      button(root, x + (i - 1) * (scW + 6), scRowY, scW, 28, "Scale " .. slbl, function()
        if ov and ov.SetRenderScale then
          local ok, msg = ov.SetRenderScale(sid)
          ctx.show(ok and ("Render Scale -> " .. slbl) or tostring(msg))
          ctx.render()
        end
      end, { size = 11, selected = (disp.renderScale == sid) })
    end
    local fseX = x + (#SCALES * (scW + 6)) + 8
    local fseW = w - (fseX - x)
    local isFse = (disp.fsMode == "ExclusiveFullScreen")
    button(root, fseX, scRowY, fseW, 28, isFse and "Display: Exclusive Fullscreen (Zero DWM Lag)" or "Display: Borderless -> Switch to Exclusive Fullscreen", function()
      if ov and ov.ToggleFullscreen then
        local ok, after = ov.ToggleFullscreen()
        ctx.show(ok and ("Display -> " .. tostring(after)) or "Display toggle unavailable")
        ctx.render()
      end
    end, {
      size = 11,
      background = isFse and ink("active", 0.16) or ink("card"),
      textColor = isFse and activeCol or fg,
    })

    -- Overlay Position & Display Options
    local hudY = scRowY + 36
    text(root, x, hudY, w, 16, "FPS OVERLAY DISPLAY", 11, muted, ctx.left)
    local posY = hudY + 20
    local posStep = math.floor((w + 8) / 4)
    for i, pos in ipairs(POSITIONS) do
      local pid = pos.id
      local pw = (i == 4) and (w - posStep * 3) or (posStep - 8)
      button(root, x + (i - 1) * posStep, posY, pw, 26, pos.label, function()
        if ov and ov.SetConfig then
          ov.SetConfig({ position = pid })
          ctx.show("FPS Pill -> " .. pos.label)
          ctx.render()
        end
      end, { size = 11, selected = (cfg.position == pid) })
    end

    local optY = posY + 32
    local half = math.floor((w - 8) / 2)
    button(root, x, optY, half, 26, cfg.show_frametime ~= false and "Frametime (ms)   On" or "Frametime (ms)   Off", function()
      if ov and ov.SetConfig then
        ov.SetConfig({ show_frametime = not (cfg.show_frametime ~= false) })
        ctx.render()
      end
    end, { size = 11, background = ink("card"), textColor = cfg.show_frametime ~= false and activeCol or muted })

    button(root, x + half + 8, optY, w - half - 8, 26, cfg.show_1pct_low ~= false and "1% Low FPS   On" or "1% Low FPS   Off", function()
      if ov and ov.SetConfig then
        ov.SetConfig({ show_1pct_low = not (cfg.show_1pct_low ~= false) })
        ctx.render()
      end
    end, { size = 11, background = ink("card"), textColor = cfg.show_1pct_low ~= false and activeCol or muted })

    -- Runtime Recovery Row
    local recY = optY + 34
    if recY + 30 <= ctx.contentBottom then
      local third = math.floor((w - 16) / 3)
      button(root, x, recY, third, 28, "Purge Memory Now", function()
        local msg = runPerfGuardAction("perf_guard.purge", function()
          collectgarbage("collect")
          return "Lua memory collected"
        end)
        ctx.show(tostring(msg))
        ctx.render()
      end, { size = 11 })

      button(root, x + third + 8, recY, third, 28, "Fix Clock / TimeScale", function()
        local msg = runPerfGuardAction("perf_guard.fix_clock", function()
          if UnityEngine and UnityEngine.Time then
            UnityEngine.Time.maximumDeltaTime = 0.05
            UnityEngine.Time.timeScale = 1.0
          end
          return "Clock & TimeScale reset"
        end)
        ctx.show(tostring(msg))
        ctx.render()
      end, { size = 11 })

      button(root, x + (third + 8) * 2, recY, w - (third + 8) * 2, 28, "Fix Stuck Keys (Q / F)", function()
        local msg = runPerfGuardAction("perf_guard.fix_input", function()
          return "Enable Perf Guard plugin for 12-source key recovery"
        end)
        ctx.show(tostring(msg))
        ctx.render()
      end, { size = 11 })
    end
  end

  ctx.state.liveUpdate = function()
    if metricsLabel then
      local nextTxt = formatMetrics()
      if metricsLabel.text ~= nextTxt then metricsLabel.text = nextTxt end
    end
    if profLine and cb and cb.GetStatus then
      local cst = cb.GetStatus()
      local nextSum = tostring(cst.profSummary or "Idle")
      if profLine.text ~= nextSum then profLine.text = nextSum end
    end
  end
end

return M
