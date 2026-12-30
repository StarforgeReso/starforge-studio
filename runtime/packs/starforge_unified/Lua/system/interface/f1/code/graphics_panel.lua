-- StarForge F1 Panel: Graphics & FPS Presets (`ext.ui.graphics_panel`)
-- Dedicated opt-in graphics preset workspace, FPS HUD pill configuration,
-- and 1-click runtime recovery (Memory Purge, Clock Guard, Stuck Keys).
local M = {}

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

local function runPerfGuardAction(actionId, fallbackFn)
  local okHost, host = pcall(require, "ext.plugins.host")
  if okHost and type(host) == "table" and type(host.RunAction) == "function" then
    local ok, msg = host.RunAction("starforge_perf_guard", actionId)
    if ok then return msg end
  end
  if type(fallbackFn) == "function" then return fallbackFn() end
  return "Perf Guard plugin not active"
end

function M.Render(ctx)
  local root, x, top, w = ctx.root, ctx.contentX, ctx.contentTop, ctx.width
  local box, text, button, ink = ctx.box, ctx.text, ctx.button, ctx.ink
  local fg, muted, accent, activeCol = ink("text"), ink("secondary"), ink("accent"), ink("active")
  local ov = getFpsOverlay()
  local cfg = (ov and type(ov.GetConfig) == "function" and ov.GetConfig()) or {}
  local tierId, tierLabel = "custom", "Stock"
  if ov and type(ov.GetActiveTier) == "function" then
    local ok, tid, tlbl = pcall(ov.GetActiveTier)
    if ok and tid then tierId = tostring(tid):lower() end
    if ok and tlbl and tlbl ~= "" then tierLabel = tostring(tlbl) end
  end
  local stats = (ov and type(ov.GetLastStats) == "function" and ov.GetLastStats()) or {}

  -- Header
  text(root, x, top, w - 210, 28, "Graphics & FPS", 21, fg, ctx.left)
  local subText = (tierId == "custom" and cfg.adaptive_presets == false)
    and "Stock game graphics active (presets OFF)"
    or ("Active preset  ·  " .. tierLabel)
  text(root, x, top + 30, w - 210, 20, subText, 13, tierId == "custom" and muted or activeCol, ctx.left)

  -- Live Telemetry Strip
  local telY = top + 60
  box(root, x, telY, w, 58, ink("border"))
  box(root, x + 1, telY + 1, w - 2, 56, ink("card"))
  box(root, x + 1, telY + 1, 3, 56, tierId == "custom" and muted or activeCol)

  local function formatMetrics()
    local s = (ov and type(ov.GetLastStats) == "function" and ov.GetLastStats()) or stats
    local fps = math.floor(tonumber(s.fps) or 0)
    local ft = tonumber(s.frametime_ms) or 0
    local low1 = math.floor(tonumber(s.low_1pct) or 0)
    local luaMb = math.floor((tonumber(collectgarbage("count")) or 0) / 1024)
    local ts = tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.timeScale) or 1.0
    return string.format("FPS: %d   ·   Frame: %.1f ms   ·   1%% Low: %d   ·   Lua: %d MB   ·   TimeScale: %.2f",
      fps, ft, low1, luaMb, ts)
  end

  text(root, x + 16, telY + 8, w - 190, 20, "LIVE PERFORMANCE TELEMETRY", 11, muted, ctx.left)
  local metricsLabel = text(root, x + 16, telY + 30, w - 190, 22, formatMetrics(), 14, fg, ctx.left)
  button(root, x + w - 164, telY + 13, 150, 32, cfg.enabled and "FPS Pill   On" or "FPS Pill   Off", function()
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

  ctx.state.liveUpdate = function()
    if metricsLabel then
      local nextTxt = formatMetrics()
      if metricsLabel.text ~= nextTxt then metricsLabel.text = nextTxt end
    end
  end

  -- Opt-In Graphics Presets Section
  local secY = telY + 68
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

return M
