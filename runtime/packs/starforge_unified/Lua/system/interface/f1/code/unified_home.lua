-- Home reads the modules already loaded by the pack. Opening F1 never enables one.
-- Clean Quick Access dashboard with customizable workspaces and pinned Plugin Workspaces.
local M = {}

local function getPrefs()
  local ok, p = pcall(require, "ext.ui.menu_prefs")
  return ok and p or nil
end

local function baseCards(ctx)
  local sandbox = package.loaded["ext.misc.local_wardrobe_emotes"]
  local suit, status
  if type(sandbox) == "table" then
    if sandbox.GetCurrentSuitInfo then
      local ok, current = pcall(sandbox.GetCurrentSuitInfo)
      if ok then suit = current end
    end
    if sandbox.GetStatus then
      local ok, value = pcall(sandbox.GetStatus)
      if ok then status = value end
    end
  end
  local counts = ctx.header
  local poser = package.loaded["ext.camera.poser"]
  local dance = ctx.pageAvailable("dance")
  local installedDances = 0
  local cast = package.loaded["ext.dances.dance_cast"]
  if type(cast) == "table" and type(cast.Presets) == "function" then
    local okP, list = pcall(cast.Presets, false)
    if okP and type(list) == "table" then
      for _, p in ipairs(list) do if not p.unavailable then installedDances = installedDances + 1 end end
    end
  end
  local emotes = status and status.catalogCount
  local okSuite, enabled, total = pcall(function() return require("ext.ui.global_suite_panel").Count() end)

  local tierLbl = "Stock"
  local fps = package.loaded["ext.ui.fps_overlay"]
  if type(fps) == "table" and type(fps.GetActiveTier) == "function" then
    local okT, _, lbl = pcall(fps.GetActiveTier)
    if okT and lbl and lbl ~= "" then tierLbl = tostring(lbl) end
  end

  local danceSub = installedDances > 0
    and ("%d dance pack%s installed"):format(installedDances, installedDances == 1 and "" or "s")
    or (emotes and ("%d emotes · Get packs in Plugins"):format(emotes) or "Get dance packs in Plugins")

  return {
    { id = "graphics", icon = "graphics", title = "Graphics & FPS", page = "graphics",
      sub = "Preset  ·  " .. tierLbl .. " (opt-in)" },
    { id = "plugins", icon = "plugins", title = "Plugins & Packs", page = "plugins_hub",
      sub = counts.active and ("%d active  ·  Download & Packs"):format(counts.active) or "Workspaces & downloads" },
    { id = "wardrobe", icon = "wardrobe", title = "Wardrobe & Dyes", page = "local_sandbox",
      sub = suit and suit.name or "Outfits, dyes & loadouts" },
    { id = "capture", icon = "capture", title = "Poser & Photo", page = "reflection_studio",
      sub = type(poser) == "table" and (poser.enabled and "Poser active  ·  F6" or "Poser ready  ·  F6") or "Poser & lighting · F6" },
    { id = "appearance", icon = "appearance", title = "Dances & Emotes", page = (installedDances > 0 and dance) and "dance" or "local_sandbox",
      sub = danceSub },
    { id = "tools", icon = "tools", title = "Gameplay & HUD", page = "global_suite",
      sub = okSuite and ("%d of %d modules on"):format(enabled, total) or "View modules" },
  }
end

local function buildCards(ctx)
  local prefs = getPrefs()
  local out = {}
  for _, c in ipairs(baseCards(ctx)) do
    if (not prefs) or prefs.IsQuickVisible(c.id) then
      out[#out + 1] = c
    end
  end

  -- Append any pinned plugins so they open directly into their dedicated Plugin Workspace!
  local pinned = prefs and prefs.PinnedPlugins() or {}
  if #pinned > 0 then
    local okHost, host = pcall(require, "ext.plugins.host")
    if okHost and type(host) == "table" then
      local byId = {}
      for _, p in ipairs(host.List()) do byId[p.id] = p end
      for _, pid in ipairs(pinned) do
        local p = byId[pid]
        if p then
          out[#out + 1] = {
            id = "plugin:" .. p.id,
            icon = "plugins",
            title = p.name,
            page = "plugins_hub",
            pluginId = p.id,
            sub = p.active and "Pinned workspace  ·  Active" or "Pinned workspace  ·  Off",
          }
        end
      end
    end
  end
  return out
end

local CUSTOMIZABLE_WORKSPACES = {
  { id = "graphics",   label = "Graphics" },
  { id = "wardrobe",   label = "Wardrobe" },
  { id = "capture",    label = "Photo & Poser" },
  { id = "appearance", label = "Looks & Dance" },
  { id = "tools",      label = "Gameplay & HUD" },
}

local function renderCustomize(ctx)
  local root, x, top, w = ctx.root, ctx.contentX, ctx.contentTop, ctx.width
  local box, text, button, ink = ctx.box, ctx.text, ctx.button, ctx.ink
  local fg, muted, activeCol = ink("text"), ink("secondary"), ink("active")
  local prefs = getPrefs()

  text(root, x, top, w - 240, 32, "Customize F1 Menu", 21, fg)
  button(root, x + w - 226, top, 124, 32, "Reset Defaults", function()
    if prefs then prefs.Reset() end
    ctx.show("Menu layout reset to defaults")
    ctx.render()
  end, { size = 12 })
  button(root, x + w - 94, top, 94, 32, "Done", function()
    ctx.state.homeCustomize = false
    ctx.render()
  end, { selected = true, size = 13 })

  -- Section 1: Sidebar Workspaces
  local y = top + 48
  text(root, x, y, w, 18, "SIDEBAR WORKSPACES (SHOW / HIDE TO REMOVE OVERLAPS)", 11, muted)
  y = y + 24
  local colW = math.floor((w - 16) / 3)
  for i, ws in ipairs(CUSTOMIZABLE_WORKSPACES) do
    local col = (i - 1) % 3
    local row = math.floor((i - 1) / 3)
    local bx = x + col * (colW + 8)
    local by = y + row * 40
    local vis = (not prefs) or prefs.IsGroupVisible(ws.id)
    local wid = ws.id
    button(root, bx, by, colW, 34, ws.label .. (vis and "   ·   Shown" or "   ·   Hidden"), function()
      if prefs then prefs.ToggleGroup(wid) end
      ctx.render()
    end, {
      size = 12,
      background = vis and ink("active", 0.14) or ink("card"),
      textColor = vis and activeCol or muted,
    })
  end

  -- Section 2: Home Quick Access Built-In Cards
  y = y + math.ceil(#CUSTOMIZABLE_WORKSPACES / 3) * 40 + 16
  text(root, x, y, w, 18, "HOME QUICK ACCESS CARDS", 11, muted)
  y = y + 24
  local bc = baseCards(ctx)
  for i, card in ipairs(bc) do
    local col = (i - 1) % 3
    local row = math.floor((i - 1) / 3)
    local bx = x + col * (colW + 8)
    local by = y + row * 40
    local vis = (not prefs) or prefs.IsQuickVisible(card.id)
    local cid = card.id
    button(root, bx, by, colW, 34, card.title .. (vis and "   ·   On" or "   ·   Off"), function()
      if prefs then prefs.ToggleQuick(cid) end
      ctx.render()
    end, {
      size = 12,
      background = vis and ink("active", 0.14) or ink("card"),
      textColor = vis and activeCol or muted,
    })
  end

  -- Section 3: Pin Plugins Directly to Home Quick Access
  y = y + math.ceil(#bc / 3) * 40 + 16
  text(root, x, y, w, 18, "PIN PLUGIN WORKSPACES TO HOME (1-CLICK ACCESS)", 11, muted)
  y = y + 24
  local okHost, host = pcall(require, "ext.plugins.host")
  local plist = (okHost and type(host) == "table") and host.List() or {}
  local half = math.floor((w - 8) / 2)
  local maxRows = math.max(1, math.floor((ctx.contentBottom - y - 38) / 36))
  local perPage = maxRows * 2
  local pages = math.max(1, math.ceil(#plist / perPage))
  local page = math.max(1, math.min(pages, ctx.state.homePinPage or 1))
  ctx.state.homePinPage = page
  local startIdx = (page - 1) * perPage + 1
  for i = startIdx, math.min(#plist, startIdx + perPage - 1) do
    local p = plist[i]
    local slot = i - startIdx
    local bx = x + (slot % 2) * (half + 8)
    local by = y + math.floor(slot / 2) * 36
    local pinned = prefs and prefs.IsPluginPinned(p.id)
    local pid = p.id
    button(root, bx, by, half, 30, p.name .. (pinned and "   ·   Pinned" or ""), function()
      if prefs then prefs.TogglePinPlugin(pid) end
      ctx.render()
    end, {
      size = 12,
      background = pinned and ink("accent", 0.16) or ink("card"),
      textColor = pinned and ink("accent") or fg,
    })
  end
  if pages > 1 then
    local fy = ctx.contentBottom - 32
    text(root, x, fy, 120, 32, page .. " / " .. pages, 12, muted)
    button(root, x + w - 156, fy, 74, 32, "Prev", function() ctx.state.homePinPage = page - 1; ctx.render() end, { disabled = page <= 1, size = 12 })
    button(root, x + w - 74, fy, 74, 32, "Next", function() ctx.state.homePinPage = page + 1; ctx.render() end, { disabled = page >= pages, size = 12 })
  end
end

function M.Render(ctx)
  if ctx.state.homeCustomize then
    renderCustomize(ctx)
    return
  end

  local root, x, top, w = ctx.root, ctx.contentX, ctx.contentTop, ctx.width
  local box, text, button, ink = ctx.box, ctx.text, ctx.button, ctx.ink
  local fg, muted, gold = ink("text"), ink("secondary"), ink("accent")
  local cards = buildCards(ctx)

  text(root, x, top, w - 140, 32, "Home", 22, fg)
  button(root, x + w - 122, top, 122, 32, "Customize", function()
    ctx.state.homeCustomize = true
    ctx.render()
  end, { size = 13 })

  text(root, x, top + 46, w, 18, "QUICK ACCESS", 11, muted)
  local grid, footer = top + 72, ctx.contentBottom - 38
  local gap = 12
  local cw = math.floor((w - gap) / 2)

  if #cards == 0 then
    box(root, x, grid, w, 72, ink("card"))
    text(root, x + 18, grid + 22, w - 36, 28, "All Quick Access cards are hidden. Click Customize to show workspaces.", 13, muted)
  else
    local visibleCount = math.min(8, #cards)
    local rows = math.max(3, math.ceil(visibleCount / 2))
    local ch = math.max(58, math.floor((footer - grid - 16 - (rows - 1) * gap) / rows))
    local function navigate(item)
      if item.pluginId then
        ctx.state.selectedPluginId = item.pluginId
        ctx.state.pluginWorkspaceOpen = true
        ctx.navigatePage("plugins_hub")
        return
      end
      if item.id == "wardrobe" then
        ctx.state.localSandboxTab = "outfits"
      elseif item.id == "appearance" and item.page == "local_sandbox" then
        ctx.state.localSandboxTab = "emotes"
      elseif item.id == "capture" then
        ctx.state.reflectionStudioTab = "poser"
      end
      ctx.navigatePage(item.page)
    end

    local labels = {}
    for i = 1, visibleCount do
      local item = cards[i]
      local bx = x + (i - 1) % 2 * (cw + gap)
      local by = grid + math.floor((i - 1) / 2) * (ch + gap)
      local mid = by + math.floor(ch / 2)
      box(root, bx, by, cw, ch, ink("border"))
      button(root, bx + 1, by + 1, cw - 2, ch - 2, "", function() navigate(item) end, { background = ink("card") })
      box(root, bx + 18, mid - 19, 38, 38, ink("accent", 0.10))
      ctx.icon(root, item.icon, bx + 29, mid - 8, gold)
      text(root, bx + 72, mid - 22, cw - 112, 22, item.title, 16, fg)
      labels[i] = text(root, bx + 72, mid + 3, cw - 112, 20, item.sub, 12, muted)
      text(root, bx + cw - 34, mid - 16, 20, 32, "›", 22, muted, ctx.center)
    end
    ctx.state.liveUpdate = function()
      local fresh = buildCards(ctx)
      for i = 1, math.min(visibleCount, #fresh) do
        if labels[i] and cards[i] and cards[i].sub ~= fresh[i].sub then
          labels[i].text = fresh[i].sub
          cards[i].sub = fresh[i].sub
        end
      end
    end
  end

  box(root, x, footer, w, 1, ink("border"))
  text(root, x, footer + 10, w, 28, "F1   Menu       ·       F4   Reload       ·       F6   Poser (in Photo Mode)", 13, muted, ctx.center)
end

return M
