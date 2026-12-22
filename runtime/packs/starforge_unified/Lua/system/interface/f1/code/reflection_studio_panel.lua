-- StarForge F1 Panel: Poser & Reflection Studio (`ext.ui.reflection_studio_panel`)
-- Unified in-game F1 controls for:
--   1. Ported Archive 5 Pure-Lua Poser · F6
--   2. JP/SEA StellarPhotoStudioPlugin Pure-Reflection Model Visibility & Scene Hides
--   3. Pure-Reflection 3-Point MultiLight Studio Lamps + Time-of-Day & FOV
--   4. Pure-Reflection Render Scale / Quality + External Control Bridge (`127.0.0.1:17420`)

local M = {}

local function safeReq(name)
  local m = package.loaded[name]
  if m ~= nil then return m end
  local ok, res = pcall(require, name)
  return ok and res or nil
end

local TABS = {
  { id = "poser",      label = "Poser · F6" },
  { id = "visibility", label = "Visibility" },
  { id = "lights",     label = "Lighting" },
  { id = "quality",    label = "Quality & Bridge" },
}

function M.Render(ctx)
  local root   = ctx.root
  local x      = ctx.contentX
  local w      = ctx.width
  local box    = ctx.box
  local text   = ctx.text
  local button = ctx.button
  local left   = ctx.left
  local state  = ctx.state
  local show   = ctx.show
  local render = ctx.render

  state.reflectionStudioTab = state.reflectionStudioTab or "poser"

  local C_CARD = ctx.ink("card")
  local C_CARD2 = ctx.ink("button")
  local C_BORDER = ctx.ink("border")
  local C_ACCENT = ctx.ink("accent")
  local C_ACTIVE = ctx.ink("active")
  local C_RED = ctx.ink("danger")
  local C_TEXT = ctx.ink("text")
  local C_MUTED = ctx.ink("secondary")

  local topY = ctx.contentTop
  text(root, x, topY, w, 26, "Poser & Lights", 20, C_TEXT, left)
  local tabY = topY + 36
  local tabW = math.floor((w - (#TABS - 1) * 6) / #TABS)
  for i, tb in ipairs(TABS) do
    local isAct = state.reflectionStudioTab == tb.id
    local tid = tb.id
    button(root, x + (i - 1) * (tabW + 6), tabY, tabW, 32, tb.label, function()
      state.reflectionStudioTab = tid
      render()
    end, {
      size = 13,
      background = isAct and ctx.ink("accent",.14) or C_CARD,
      textColor = isAct and C_ACCENT or C_MUTED,
    })
  end

  local cy = tabY + 46
  local tab = state.reflectionStudioTab

  if tab == "poser" then
    local poser = package.loaded["ext.camera.poser"]
    local loaded = type(poser) == "table"
    local active = loaded and poser.enabled == true
    state.liveUpdate=function()
      local current=package.loaded["ext.camera.poser"]
      if current~=poser or (loaded and current.enabled==true)~=active then render() end
    end

    box(root, x, cy, w, 72, C_BORDER)
    box(root, x + 1, cy + 1, w - 2, 70, C_CARD)
    box(root, x + 1, cy + 1, 4, 70, active and C_ACTIVE or C_ACCENT)
    text(root, x + 14, cy + 8, w - 160, 22,
      "Poser · " .. (active and "ACTIVE" or (loaded and "STANDBY" or "NOT LOADED")),
      15, C_TEXT, left)
    text(root, x + 14, cy + 34, w - 160, 22, "F6 toggle · Shift+F6 release", 12, C_MUTED, left)
    button(root, x + w - 142, cy + 18, 130, 36, active and "Disable (F6)" or "Enable (F6)", function()
      local p = safeReq("ext.camera.poser")
      if type(p) ~= "table" then
        show("Poser unavailable. Check poser.log.")
        return
      end
      local enable=not p.enabled
      local ok,why=pcall(enable and p.Enable or p.Disable,p)
      if not ok then show(tostring(why))
      elseif enable and not p.enabled then show("Enter Photo mode to use Poser.")
      else show(p.enabled and "Poser enabled" or "Poser disabled") end
      render()
    end, { size = 13, selected = not active, textColor = active and C_RED or nil })

    cy = cy + 84
    text(root, x, cy, w, 18, "POSE TOOLS", 11, C_MUTED, left)
    cy = cy + 28
    local actions = {
      { label = "Pose Library",    closeF1 = true, fn = function(p) p:TogglePoseLib() end },
      { label = "Spawn Character", closeF1 = true, fn = function(p) p:ToggleChars() end },
      { label = "Scene Effects",   closeF1 = true, fn = function(p) p:ToggleFx() end },
      { label = "Add Poser Light", closeF1 = true, fn = function(p) p:AddLight() end },
      { label = "Furniture Props", closeF1 = true, fn = function(p) p:ToggleFurniture() end },
      { label = "Particles",       closeF1 = true, fn = function(p) p:ToggleParticles() end },
      { label = "Release Pose",    noEnable = true, fn = function(p) p:ReleaseCurrent() end },
      { label = "Toggle Weapon",   fn = function(p) p:ToggleWeapon() end },
    }
    local bw = math.floor((w - 18) / 4)
    for i, act in ipairs(actions) do
      local col = (i - 1) % 4
      local row = math.floor((i - 1) / 4)
      local fn = act.fn
      local lbl = act.label
      local noEnable = act.noEnable
      local closeF1 = act.closeF1
      button(root, x + col * (bw + 6), cy + row * 44, bw, 38, lbl, function()
        local p = safeReq("ext.camera.poser")
        if type(p) ~= "table" then show("Poser Studio not loaded"); return end
        local inPhoto = false
        pcall(function() inPhoto = Z and Z.UIMgr and Z.UIMgr:IsActive("camerasys_main_pc") == true end)
        if not inPhoto then
          show("Enter Photo Mode first, then open " .. lbl)
          return
        end
        if not noEnable and not p.enabled then
          pcall(p.Enable, p)
        end
        local ok, err = pcall(fn, p)
        if not ok then
          show("Poser error: " .. tostring(err))
          render()
          return
        end
        show("Poser: " .. lbl)
        if closeF1 then
          local fm = package.loaded["ext.ui.feature_menu"]
          if type(fm) == "table" and type(fm.Close) == "function" then fm.Close(); return end
        end
        render()
      end, { size = 12, background = C_CARD2, textColor = C_TEXT })
    end

    cy = cy + 98
    box(root, x, cy, w, 166, C_BORDER)
    box(root, x + 1, cy + 1, w - 2, 164, C_CARD)
    text(root, x + 14, cy + 8, w - 28, 20, "Photo & Poser Shortcuts (Conflict-Free · Photo Mode)", 13, C_TEXT, left)
    local shortcuts = {
      "F6  Poser (Shift+F6 release)   ·   F7  Save   ·   F8  Load   ·   F9  Record   ·   F10  Help",
      "`  FreeCam (WASD/Q/E)   ·   Alt+Wheel  Tilt   ·   Ctrl+Wheel  FOV   ·   Alt+MidClick  Reset Tilt",
      "Drag  Pose   ·   Ctrl+Drag  Free Rot   ·   Shift+Drag  Twist   ·   [ ] , . /  Select Bone",
      "=  IK   ·   '  Markers   ·   \\  Mirror   ·   ;  Axes   ·   Bksp  Reset Bone   ·   Ctrl+Bksp  Reset All",
      "Alt+G  Gizmo   ·   Alt+N  Light   ·   Alt+Y  Effects   ·   Alt+B  Props   ·   Alt+M  Timeline",
      "Alt+P  Poses   ·   Alt+K  Spawn   ·   Alt+V  Weapon   ·   Shift+F2 / F2  Save / Load Scene",
    }
    for idx, line in ipairs(shortcuts) do
      text(root, x + 14, cy + 32 + (idx - 1) * 21, w - 28, 20, line, 12, C_MUTED, left)
    end

  elseif tab == "visibility" then
    local mv = safeReq("ext.reflection.model_visibility")
    local sh = safeReq("ext.reflection.scene_hides")
    local mvSt = mv and mv.GetStatus() or { hideMe = false, trackedGhosts = 0, playerLayer = 10 }
    local shSt = sh and sh.GetStatus() or { categories = {}, hiddenCount = 0 }

    box(root, x, cy, w, 78, C_BORDER)
    box(root, x + 1, cy + 1, w - 2, 76, C_CARD)
    box(root, x + 1, cy + 1, 4, 76, C_ACCENT)
    text(root, x + 14, cy + 8, w - 28, 20, "Player visibility", 14, C_TEXT, left)
    text(root, x + 14, cy + 30, w - 28, 18,
      string.format("Layer %d · Clones %d · Passes %d",
        mvSt.playerLayer or 10, mvSt.trackedGhosts or 0, mvSt.passCount or 0),
      11, C_ACTIVE, left)

    local btnW = math.floor((w - 36) / 3)
    button(root, x + 14, cy + 48, btnW - 6, 24,
      mvSt.hideMe and "Player hidden" or "Player visible",
      function()
        if not mv then return end
        local ok, err = mv.SetHideMe(not mv.IsHideMe())
        show(ok and ("Hide Me: " .. (mv.IsHideMe() and "ON" or "OFF")) or tostring(err))
        render()
      end, { size = 12, selected = mvSt.hideMe })

    button(root, x + 14 + btnW, cy + 48, btnW - 6, 24, "Fix clones", function()
      if not mv then return end
      local n = mv.FixCameraMembers({ track = true })
      show("Restored visibility for " .. tostring(n) .. " actor(s)")
      render()
    end, { size = 12, background = C_CARD2, textColor = C_TEXT })

    button(root, x + 14 + btnW * 2, cy + 48, btnW - 6, 24, "Clear tracked clones", function()
      if not mv then return end
      mv.ClearGhosts()
      show("Cleared ghost visibility keepalive list")
      render()
    end, { size = 12, background = C_CARD2, textColor = C_TEXT })

    cy = cy + 92
    text(root, x, cy, w, 18, "HIDE IN SCENE", 11, C_MUTED, left)
    cy = cy + 22

    local cats = {
      { id = "me",            label = "My character" },
      { id = "other_players", label = "Other Players" },
      { id = "friends",       label = "Friends" },
      { id = "party",         label = "Party Members" },
      { id = "guild",         label = "Guild Members" },
      { id = "npcs",          label = "NPCs" },
      { id = "enemies",       label = "Enemies" },
      { id = "weapons",       label = "Weapons" },
    }
    local cw = math.floor((w - 18) / 4)
    for i, c in ipairs(cats) do
      local col = (i - 1) % 4
      local row = math.floor((i - 1) / 4)
      local isOn = shSt.categories and shSt.categories[c.id] == true
      local cid, clbl = c.id, c.label
      button(root, x + col * (cw + 6), cy + row * 38, cw, 32,
        clbl,
        function()
          if not sh then return end
          sh.ToggleCategory(cid)
          show(clbl .. ": " .. (sh.GetStatus().categories[cid] and "HIDDEN" or "SHOWN"))
          render()
        end, { size = 12, selected = isOn })
    end

    cy = cy + 84
    button(root, x, cy, 180, 30, "Show all", function()
      if sh then sh.ResetAll() end
      if mv and mv.IsHideMe() then mv.SetHideMe(false) end
      show("Scene visibility restored.")
      render()
    end, { size = 12, background = C_CARD2, textColor = C_TEXT })
    text(root, x + 194, cy + 6, w - 194, 20,
      "Hidden · " .. tostring(shSt.hiddenCount or 0), 11, C_MUTED, left)

  elseif tab == "lights" then
    local sl = safeReq("ext.reflection.studio_lights")
    local tl = safeReq("ext.reflection.time_look")
    local slSt = sl and sl.GetStatus() or { count = 0, max = 8 }
    local tlSt = tl and tl.GetStatus() or { fov = 45, freeCamActive = false }

    text(root, x, cy, w, 18,
      string.format("LIGHTS   %d / %d", slSt.count or 0, slSt.max or 8),
      11, C_MUTED, left)
    cy = cy + 20

    local lightBtns = {
      { label = "Warm portrait",  fn = function() return sl and sl.ApplyPreset("warm_portrait") end },
      { label = "Soft light",   fn = function() return sl and sl.ApplyPreset("soft_anime") end },
      { label = "Cool rim",  fn = function() return sl and sl.ApplyPreset("cool_night") end },
      { label = "Warm rim",   fn = function() return sl and sl.ApplyPreset("golden_rim") end },
      { label = "Add key light",      fn = function() return sl and sl.AddLight({ aroundDeg = 35, height = 1.8, distance = 2.2 }) end },
      { label = "Clear All Lamps",     fn = function() return sl and sl.ClearAll(), "Cleared all studio lamps" end },
    }
    local lbw = math.floor((w - 12) / 3)
    for i, b in ipairs(lightBtns) do
      local col = (i - 1) % 3
      local row = math.floor((i - 1) / 3)
      local fn, lbl = b.fn, b.label
      button(root, x + col * (lbw + 6), cy + row * 38, lbw, 32, lbl, function()
        local ok, msg = fn()
        show(tostring(msg or lbl))
        render()
      end, { size = 12, textColor = i == 6 and C_RED or C_TEXT })
    end

    cy = cy + 88
    text(root, x, cy, w, 18,
      string.format("FIELD OF VIEW   %.1f°", tonumber(tlSt.fov) or 45),
      11, C_MUTED, left)
    cy = cy + 20
    local fovBtns = {
      { label = "24° Telephoto", fov = 24 },
      { label = "35° Portrait",  fov = 35 },
      { label = "45° Stock",     fov = 45 },
      { label = "65° Wide",      fov = 65 },
      { label = "Reset FOV",     reset = true },
    }
    local fbw = math.floor((w - 24) / 5)
    for i, fb in ipairs(fovBtns) do
      local item = fb
      button(root, x + (i - 1) * (fbw + 6), cy, fbw, 30, item.label, function()
        if not tl then return end
        local _, msg = (item.reset and tl.ResetFov or tl.SetFov)(item.fov)
        show(tostring(msg))
        render()
      end, { size = 12, background = C_CARD2, textColor = C_TEXT })
    end

    cy = cy + 44
    text(root, x, cy, w, 18,
      "TIME   (" .. (tlSt.pinnedHour and string.format("%02d:00 Pinned", math.floor(tlSt.pinnedHour)) or "Server Clock") .. ")",
      11, C_MUTED, left)
    cy = cy + 20
    local todBtns = {
      { label = "Dawn 06:00",   h = 6.0 },
      { label = "Noon 12:00",   h = 12.0 },
      { label = "Golden 17:30", h = 17.5 },
      { label = "Night 22:30",  h = 22.5 },
      { label = "Server Clock", clear = true },
    }
    for i, tb in ipairs(todBtns) do
      local item = tb
      button(root, x + (i - 1) * (fbw + 6), cy, fbw, 30, item.label, function()
        if not tl then return end
        local _, msg = (item.clear and tl.ClearTimeOfDay or tl.SetTimeOfDay)(item.h)
        show(tostring(msg))
        render()
      end, { size = 12, background = C_CARD2, textColor = C_TEXT })
    end

  elseif tab == "quality" then
    local rq = safeReq("ext.reflection.render_quality")
    local br = safeReq("ext.reflection.remote_bridge")
    local rqSt = rq and rq.GetStatus() or { renderScale = 1.0, shadowDistance = 60, targetFps = 60 }
    local brSt = br and br.GetStatus() or { running = false, host = "127.0.0.1", port = 17420, clients = 0, requests = 0 }

    text(root, x, cy, w, 18,
      string.format("RENDER   %.2fx  ·  Shadows %.0f m  ·  Cap %d FPS",
        tonumber(rqSt.renderScale) or 1.0, tonumber(rqSt.shadowDistance) or 0, tonumber(rqSt.targetFps) or 0),
      11, C_MUTED, left)
    cy = cy + 22

    local qBtns = {
      { id = "low_fps",        label = "Low · 0.8x FPS" },
      { id = "balanced",       label = "Balanced · 1.0x" },
      { id = "high_quality",   label = "High · 1.25x" },
      { id = "ultra_photo",    label = "Photo · 1.5x SSAA" },
      { id = "supersample_2x", label = "Ultra · 2.0x SSAA" },
    }
    local qbw = math.floor((w - 24) / 5)
    for i, qb in ipairs(qBtns) do
      local id, lbl = qb.id, qb.label
      local isAct = rqSt.activePreset == id
      button(root, x + (i - 1) * (qbw + 6), cy, qbw, 32, lbl, function()
        if not rq then return end
        local ok, msg = rq.ApplyPreset(id)
        show(ok and ("Quality: " .. tostring(msg)) or tostring(msg))
        render()
      end, { size = 12, selected = isAct })
    end

    cy = cy + 40
    button(root, x, cy, 180, 28, "Restore", function()
      if not rq then return end
      local _, msg = rq.Restore()
      show(tostring(msg))
      render()
    end, { size = 12, background = C_CARD2, textColor = C_TEXT })

    cy = cy + 44
    box(root, x, cy, w, 96, C_BORDER)
    box(root, x + 1, cy + 1, w - 2, 94, C_CARD)
    box(root, x + 1, cy + 1, 4, 94, brSt.running and C_ACTIVE or C_MUTED)
    text(root, x + 14, cy + 10, w - 150, 22,
      "Bridge · " .. (brSt.running and "ONLINE" or "STOPPED"),
      14, C_TEXT, left)
    text(root, x + 14, cy + 34, w - 150, 18,
      string.format("tcp://%s:%d  ·  Clients %d  ·  Calls %d",
        tostring(brSt.host), tonumber(brSt.port) or 17420, tonumber(brSt.clients) or 0, tonumber(brSt.requests) or 0),
      11, C_ACTIVE, left)
    text(root, x + 14, cy + 56, w - 150, 22, "http://127.0.0.1:17421", 11, C_MUTED, left)
    button(root, x + w - 134, cy + 28, 120, 36, brSt.running and "Stop Bridge" or "Start Bridge", function()
      if not br then return end
      if brSt.running then
        br.Stop()
        show("External Control Bridge stopped")
      else
        local ok, msg = br.Start(17420)
        show(tostring(msg))
      end
      render()
    end, { size = 12, textColor = brSt.running and C_RED or C_TEXT })
  end
end

return M
