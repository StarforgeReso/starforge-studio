-- StarForge F1 Panel: Plugins, Dedicated Workspaces & In-Client Store (`ext.ui.plugins_panel`)
-- Two clean top-level views:
--   1. Installed — 2-column directory; clicking any plugin opens its full-width Workspace.
--   2. Download & Packs — live in-client catalog for StarForge Lua plugins, opt-in Content
--      Packs (Supabase Outfits/Emotes & Stage Dances), and StellarProtocol interop.
local M = {}

local WORKSPACE_LINKS = {
  starforge_emote_sync     = { page = "local_sandbox",     label = "Open Wardrobe Emotes" },
  starforge_perf_guard     = { page = "graphics",          label = "Open Graphics Tab",        overlap = "Presets live in Graphics tab" },
  stellar_wardrobe_loadout = { page = "local_sandbox",     label = "Open Wardrobe (Built-In)", overlap = "Built into Wardrobe -> Loadouts" },
  starforge_cloud_outfits  = { page = "local_sandbox",     label = "Open Wardrobe Outfits" },
  stellar_photo_essentials = { page = "reflection_studio", label = "Open Photo & Poser",       overlap = "Built into Photo & Poser" },
  stellar_dungeon_hub      = { page = "daily_experience",  label = "Open Quest Finder",        overlap = "Built into Quest Finder" },
}

local function getPrefs()
  local ok, p = pcall(require, "ext.ui.menu_prefs")
  return ok and p or nil
end

local function getStore()
  local ok, s = pcall(require, "ext.ui.plugin_store")
  return ok and s or nil
end

local function badge(plugin)
  if not plugin.enabled then return "OFF", "secondary" end
  if not plugin.active or plugin.lastError then return "ERR", "danger" end
  return "ON", "active"
end

function M.Render(ctx)
  local root, x, top, w = ctx.root, ctx.contentX, ctx.contentTop, ctx.width
  local state, redraw = ctx.state, ctx.render
  local ink, box = ctx.ink, ctx.box
  local host = require("ext.plugins.host")
  local installed = host.List()
  local byId = {}
  local active = 0
  for _, p in ipairs(installed) do
    byId[p.id] = p
    if p.active then active = active + 1 end
  end
  local prefs = getPrefs()
  local store = getStore()

  local function label(lx, ly, lw, lh, value, size, role, align)
    return ctx.text(root, lx, ly, lw, lh, value, size or 13, ink(role or "text"), align or ctx.left)
  end
  local function button(bx, by, bw, title, callback, options)
    ctx.button(root, bx, by, bw, 32, title, callback, options)
  end
  local function reset()
    state.pluginKeyCapture, state.pluginsNotice, state.bindingAction = nil, nil, nil
    state.pluginsActionPage = 1
  end
  local function result(ok, message)
    state.pluginKeyCapture, state.bindingAction = nil, nil
    state.pluginsNotice = { ok = ok, message = message or (ok and "Done" or "Action failed") }
    redraw()
  end
  local function toggle(p)
    reset()
    state.selectedPluginId = p.id
    local enable = not p.enabled
    local ok, why = host.SetEnabled(p.id, enable)
    result(ok, why or (p.name .. (enable and " enabled" or " disabled")))
  end
  local function pager(px, py, pw, n, total, change)
    if total <= 1 then return end
    button(px, py, 68, "Prev", function() change(n - 1) end, { disabled = n <= 1, size = 12 })
    label(px + 72, py, pw - 144, 32, n .. " / " .. total, 12, "secondary", ctx.center)
    button(px + pw - 68, py, 68, "Next", function() change(n + 1) end, { disabled = n >= total, size = 12 })
  end

  -- =========================================================================
  -- MODE A: FULL-WIDTH DEDICATED PLUGIN WORKSPACE
  -- =========================================================================
  if state.pluginWorkspaceOpen and state.selectedPluginId then
    local current = byId[state.selectedPluginId]
    if not current then
      state.pluginWorkspaceOpen = false
    else
      local tag, tone = badge(current)
      local link = WORKSPACE_LINKS[current.id]
      local pinned = prefs and prefs.IsPluginPinned(current.id)

      button(x, top, 114, "‹ All Plugins", function()
        reset()
        state.pluginWorkspaceOpen = false
        redraw()
      end, { size = 13 })

      label(x + 126, top - 2, w - 410, 26, current.name, 20)
      label(x + 126, top + 24, w - 410, 18,
        "v" .. tostring(current.version or "1.0.0") .. (link and link.overlap and ("   ·   " .. link.overlap) or ""),
        12, link and link.overlap and "accent" or "secondary")

      button(x + w - 278, top, 102, pinned and "Pinned" or "Pin to Home", function()
        if prefs then
          local nowPinned = prefs.TogglePinPlugin(current.id)
          ctx.show(nowPinned and ("Pinned " .. current.name .. " to Home") or ("Unpinned " .. current.name))
          redraw()
        end
      end, { size = 12, selected = pinned })

      button(x + w - 168, top, 82, current.enabled and "Disable" or "Enable", function()
        toggle(current)
      end, { size = 12, selected = not current.enabled, background = current.enabled and ink("border") or nil })

      button(x + w - 78, top, 78, "Reload", function()
        reset()
        local ok, why = host.ReloadPlugin(current.id)
        result(ok, why or "Plugin reloaded")
      end, { size = 12, disabled = not current.enabled })

      local body = top + 54
      local bottom = ctx.contentBottom
      box(root, x, body, w, 66, ink("border"))
      box(root, x + 1, body + 1, w - 2, 64, ink("card"))
      box(root, x + 1, body + 1, 3, 64, ink(tone))

      box(root, x + 14, body + 10, 44, 22, ink(tone, 0.14))
      label(x + 14, body + 10, 44, 22, tag, 11, tone, ctx.center)

      local detail, role = host.GetStatusText(current), "secondary"
      local initialError = current.lastError
      local notice = state.pluginsNotice
      if current.lastError or tag == "ERR" then role = "danger"
      elseif host.ShortcutsError() then detail, role = host.ShortcutsError(), "danger" end
      if notice and (not notice.ok or tag ~= "ERR") then
        detail, role = tostring(notice.message), notice.ok and "text" or "danger"
      end
      if state.pluginKeyCapture then
        detail, role = "Press A–Z or 0–9 to bind Ctrl+Shift+<Key>. Esc cancels. Backspace clears.", "accent"
      end

      local linkW = link and 190 or 0
      local readout = label(x + 68, body + 8, w - 84 - linkW, 50, detail, 13, role)
      if link then
        button(x + w - linkW - 10, body + 17, linkW, link.label, function()
          if link.page == "local_sandbox" and current.id == "stellar_wardrobe_loadout" then
            state.localSandboxTab = "loadouts"
          elseif link.page == "local_sandbox" and current.id == "starforge_emote_sync" then
            state.localSandboxTab = "emotes"
          end
          ctx.navigatePage(link.page)
        end, { size = 12, selected = true })
      end

      state.liveUpdate = function()
        if initialError ~= current.lastError then redraw(); return end
        if not notice and not initialError and not state.pluginKeyCapture and not host.ShortcutsError() then
          local value = host.GetStatusText(current)
          if readout and value ~= detail then readout.text = value; detail = value end
        end
      end

      local actTop = body + 82
      local actions = current.actions or {}
      label(x, actTop, w, 18, "WORKSPACE ACTIONS (" .. tostring(#actions) .. ")", 11, "secondary")

      if not current.enabled then
        box(root, x, actTop + 26, w, 68, ink("card"))
        label(x + 18, actTop + 44, w - 160, 28, "This plugin is currently disabled. Enable it to use its workspace actions.", 13, "secondary")
        button(x + w - 124, actTop + 44, 108, "Enable Now", function() toggle(current) end, { selected = true })
        return
      end

      if not current.active or #actions == 0 then
        box(root, x, actTop + 26, w, 68, ink("card"))
        label(x + 18, actTop + 44, w - 36, 28,
          tag == "ERR" and "Load error — open Logs for details." or "This plugin runs automatically in the background (no manual buttons).",
          13, tag == "ERR" and "danger" or "secondary")
        return
      end

      local gridY = actTop + 26
      local rowH = 44
      local rowsPerPage = math.max(2, math.floor((bottom - 42 - gridY) / rowH))
      local perPage = rowsPerPage * 2
      local totalPages = math.max(1, math.ceil(#actions / perPage))
      local curPage = math.max(1, math.min(totalPages, state.pluginsActionPage or 1))
      state.pluginsActionPage = curPage
      local startIdx = (curPage - 1) * perPage + 1
      local half = math.floor((w - 10) / 2)

      for i = startIdx, math.min(#actions, startIdx + perPage - 1) do
        local action = actions[i]
        local slot = i - startIdx
        local col = slot % 2
        local row = math.floor(slot / 2)
        local bx = x + col * (half + 10)
        local by = gridY + row * rowH
        local bindW = action.bindable and 108 or 0
        button(bx, by, half - (bindW > 0 and bindW + 6 or 0), action.label, function()
          result(host.RunAction(current.id, action.id))
        end, { size = 13, background = ink("card"), align = ctx.left })

        if action.bindable then
          local binding = host.GetBinding(current.id, action.id)
          local capturing = state.pluginKeyCapture and state.bindingAction == action.id
          local title = capturing and "Listening…" or (binding and ("Ctrl+Shift+" .. binding) or "Bind")
          button(bx + half - bindW, by, bindW, title, function()
            state.bindingAction = action.id
            state.pluginKeyCapture = function()
              local verb, key = host.CaptureBindingKey()
              if not verb then return false end
              state.pluginKeyCapture, state.bindingAction = nil, nil
              if verb == "cancel" then redraw() else result(host.SetBinding(current.id, action.id, key)) end
              return true
            end
            redraw()
          end, { size = 11, selected = capturing, textColor = not capturing and ink("accent") or nil })
        end
      end

      pager(x, bottom - 34, w, curPage, totalPages, function(nextPage)
        reset()
        state.pluginsActionPage = nextPage
        redraw()
      end)
      return
    end
  end

  -- =========================================================================
  -- SHARED TOP HEADER: INSTALLED vs DOWNLOAD & PACKS
  -- =========================================================================
  local mode = state.pluginsMode or "installed"
  label(x, top, w - 340, 26, "Plugins", 21)
  label(x, top + 28, w - 340, 20, ("%d active  ·  %d installed"):format(active, #installed), 13, "secondary")

  button(x + w - 324, top + 6, 146, "Installed (" .. tostring(#installed) .. ")", function()
    reset()
    state.pluginsMode = "installed"
    redraw()
  end, { selected = mode == "installed", size = 13 })

  button(x + w - 170, top + 6, 170, "Download & Packs", function()
    reset()
    state.pluginsMode = "store"
    if store and store.GetState().fetchedAt == 0 and not store.GetState().fetching then
      store.RefreshCatalog(function() redraw() end)
    end
    redraw()
  end, { selected = mode == "store", size = 13 })

  local body, bottom = top + 58, ctx.contentBottom

  -- =========================================================================
  -- MODE B: IN-CLIENT DOWNLOAD & PACKS STORE (STARFORGE + PACKS + STELLAR)
  -- =========================================================================
  if mode == "store" then
    if not store then
      box(root, x, body, w, 72, ink("card"))
      label(x + 18, body + 22, w - 36, 28, "Plugin Store module unavailable. Press F4 to reload.", 13, "danger")
      return
    end
    local subTab = state.storeTab or "lua"
    local st = store.GetState()
    local cat = store.GetCatalog()

    -- Sub-tab bar
    local tabs = {
      { id = "lua",     label = "StarForge Lua (" .. tostring(#(cat.plugins or {})) .. ")" },
      { id = "packs",   label = "Content Packs (" .. tostring(#(cat.packs or {})) .. ")" },
      { id = "stellar", label = "Stellar Ecosystem (" .. tostring(#(cat.stellar_ecosystem or {})) .. ")" },
    }
    local tx = x
    for _, t in ipairs(tabs) do
      local tw = t.id == "stellar" and 172 or 158
      button(tx, body, tw, t.label, function()
        state.storeTab = t.id
        state.storePage = 1
        redraw()
      end, { selected = subTab == t.id, size = 12 })
      tx = tx + tw + 8
    end
    button(x + w - 118, body, 118, st.fetching and "Fetching…" or "Refresh List", function()
      store.RefreshCatalog(function(ok, msg)
        ctx.show(tostring(msg or (ok and "Catalog updated" or "Fetch failed")))
        redraw()
      end)
      redraw()
    end, { size = 12, disabled = st.fetching })

    -- Status line
    local infoY = body + 40
    label(x, infoY, w, 20, st.lastError or st.statusText or "Live catalog: StarforgeReso/StarForgePlugins", 12,
      st.lastError and "danger" or "secondary")
    local listY = infoY + 26

    -- SUB-TAB 1: STARFORGE LUA PLUGINS (DIRECT LIVE DOWNLOAD + AUDIT)
    if subTab == "lua" then
      local items = cat.plugins or {}
      if #items == 0 then
        box(root, x, listY, w, 82, ink("card"))
        label(x + 18, listY + 14, w - 36, 24, st.fetching and "Loading StarForgePlugins catalog from GitHub…" or "No catalog entries loaded yet.", 14)
        label(x + 18, listY + 42, w - 36, 22, "Click Refresh List to fetch the latest plugins from StarforgeReso/StarForgePlugins.", 12, "secondary")
        return
      end

      local rowH = 56
      local cap = math.max(2, math.floor((bottom - 38 - listY) / (rowH + 6)))
      local pages = math.max(1, math.ceil(#items / cap))
      local page = math.max(1, math.min(pages, state.storePage or 1))
      state.storePage = page
      local first = (page - 1) * cap + 1

      for i = first, math.min(#items, first + cap - 1) do
        local entry = items[i]
        local by = listY + (i - first) * (rowH + 6)
        local loc = byId[entry.id]
        local isUpdate = loc and tostring(loc.version or "") ~= tostring(entry.version or "")
        local isBusy = st.downloading == entry.id

        box(root, x, by, w, rowH, ink("border"))
        box(root, x + 1, by + 1, w - 2, rowH - 2, ink("card"))
        box(root, x + 1, by + 1, 3, rowH - 2, loc and ink("active") or ink("accent"))

        label(x + 14, by + 6, w - 230, 22, tostring(entry.name) .. "   v" .. tostring(entry.version or "1.0.0"), 14)
        label(x + 14, by + 30, w - 230, 20, tostring(entry.description or ""), 12, "secondary")

        if loc and not isUpdate then
          button(x + w - 196, by + 12, 92, "Re-Download", function()
            store.InstallPlugin(entry, function(ok, msg) ctx.show(tostring(msg)); redraw() end)
            redraw()
          end, { size = 11, disabled = st.downloading ~= nil, background = ink("border") })
          button(x + w - 98, by + 12, 86, "Open ›", function()
            state.selectedPluginId = entry.id
            state.pluginWorkspaceOpen = true
            redraw()
          end, { size = 12, selected = true })
        else
          button(x + w - 134, by + 12, 122, isBusy and "Downloading…" or (isUpdate and "Update Live" or "Download Live"), function()
            store.InstallPlugin(entry, function(ok, msg)
              ctx.show(tostring(msg))
              if ok then
                state.selectedPluginId = entry.id
                state.pluginWorkspaceOpen = true
              end
              redraw()
            end)
            redraw()
          end, { size = 12, selected = true, disabled = st.downloading ~= nil })
        end
      end

      pager(x, bottom - 34, w, page, pages, function(n) state.storePage = n; redraw() end)
      return
    end

    -- SUB-TAB 2: OPT-IN CONTENT PACKS (SUPABASE STAGE DANCES, OUTFITS & EMOTES)
    if subTab == "packs" then
      local stagePacks = store.GetStageDances()
      local py = listY

      -- 1) Live Supabase Stage Dance Packs (1-click in-client download & remove!)
      for _, sp in ipairs(stagePacks) do
        local isInst = store.IsStageDanceInstalled(sp)
        local isEnabled = isInst and (type(store.IsStageDanceEnabled) ~= "function" or store.IsStageDanceEnabled(sp))
        local isBusy = st.downloading == sp.id
        local sizeMb = math.floor(((tonumber(sp.total_size_bytes) or 0) / 1048576) * 10 + 0.5) / 10
        local cardH = 74
        box(root, x, py, w, cardH, ink("border"))
        box(root, x + 1, py + 1, w - 2, cardH - 2, ink("card"))
        box(root, x + 1, py + 1, 3, cardH - 2, isEnabled and ink("active") or ink("accent"))

        label(x + 16, py + 6, w - 260, 22, tostring(sp.name) .. "  ·  " .. tostring(sp.people or 1) .. " dancers  (" .. tostring(sizeMb) .. " MB)", 14)
        label(x + 16, py + 28, w - 260, 18,
          isBusy and (st.statusText or "Downloading from Supabase…")
          or (isEnabled and "Installed & Active · Ready in Looks & Dance -> Dance"
            or (isInst and "Downloaded · Click Activate in Dance to enable"
            or "Supabase Stage Dance Pack · Opt-in download")),
          12, isEnabled and "active" or "accent")
        label(x + 16, py + 48, w - 260, 18, tostring(sp.description or ""), 11, "secondary")

        if isInst then
          button(x + w - 236, py + 20, 120, isEnabled and "Open Dance ›" or "Activate in Dance", function()
            if not isEnabled and type(store.EnsureStageDanceActive) == "function" then
              local okAct, msg = store.EnsureStageDanceActive(sp)
              ctx.show(tostring(msg or (okAct and "Activating dance pack…" or "Activation failed")))
              redraw()
            else
              local reg = package.loaded["ext.dances.registry"]
              if type(reg) == "table" then
                if type(reg.Rediscover) == "function" then pcall(reg.Rediscover)
                elseif type(reg.Discover) == "function" then pcall(reg.Discover) end
              end
              ctx.navigatePage("dance")
            end
          end, { size = 12, selected = true })
          button(x + w - 108, py + 20, 96, "Remove", function()
            local _, msg = store.RemoveStageDance(sp)
            ctx.show(tostring(msg))
            redraw()
          end, { size = 12, textColor = ink("danger") })
        else
          button(x + w - 156, py + 20, 144, isBusy and "Downloading…" or "Download Live", function()
            store.DownloadStageDance(sp, function() redraw() end, function(ok, msg)
              ctx.show(tostring(msg))
              redraw()
            end)
            redraw()
          end, { size = 12, selected = true, disabled = st.downloading ~= nil })
        end
        py = py + cardH + 8
      end

      -- 2) Supabase Custom Outfits & Emotes Packs
      for _, pack in ipairs(cat.packs or {}) do
        if pack.kind ~= "stage_dances" and py + 72 <= bottom then
          local pst = store.GetPackStatus(pack)
          local cardH = 70
          box(root, x, py, w, cardH, ink("border"))
          box(root, x + 1, py + 1, w - 2, cardH - 2, ink("card"))
          box(root, x + 1, py + 1, 3, cardH - 2, pst.installed and ink("active") or ink("accent"))

          label(x + 16, py + 6, w - 260, 22, tostring(pack.name), 14)
          label(x + 16, py + 28, w - 260, 18, pst.label, 12, pst.installed and "active" or "accent")
          label(x + 16, py + 47, w - 260, 18, tostring(pack.description or ""), 11, "secondary")

          button(x + w - 244, py + 19, 122, "Sync in Studio", function()
            local _, msg = store.OpenStudioOrUrl(pack.repo_url)
            ctx.show(msg .. " (Enable Custom Outfits Pack in Studio -> Plugins)")
          end, { size = 12, selected = not pst.installed, background = pst.installed and ink("border") or nil })
          button(x + w - 116, py + 19, 104, pst.installed and "Open Wardrobe" or "GitHub ›", function()
            if pst.installed then
              state.localSandboxTab = pack.kind == "supabase_emotes" and "emotes" or "outfits"
              ctx.navigatePage("local_sandbox")
            else
              local _, msg = store.OpenStudioOrUrl(pack.repo_url)
              ctx.show(msg)
            end
          end, { size = 12, selected = pst.installed })
          py = py + cardH + 8
        end
      end

      label(x, py + 2, w, 30,
        "Uninstalled stage dances & outfits stay hidden in Dance and Wardrobe until downloaded here or in StarForge Studio.",
        11, "secondary")
      return
    end

    -- SUB-TAB 3: STELLARPROTOCOL / STELLARRESONANCE ECOSYSTEM INTEROP
    local stellar = cat.stellar_ecosystem or {}
    local rowH = 54
    local cap = math.max(2, math.floor((bottom - 38 - listY) / (rowH + 6)))
    local pages = math.max(1, math.ceil(#stellar / cap))
    local page = math.max(1, math.min(pages, state.storePage or 1))
    state.storePage = page
    local first = (page - 1) * cap + 1

    for i = first, math.min(#stellar, first + cap - 1) do
      local item = stellar[i]
      local by = listY + (i - first) * (rowH + 6)
      local portId = item.starforge_port_id
      local installedPort = portId and byId[portId]

      box(root, x, by, w, rowH, ink("border"))
      box(root, x + 1, by + 1, w - 2, rowH - 2, ink("card"))
      box(root, x + 1, by + 1, 3, rowH - 2, portId and ink("active") or ink("secondary"))

      local tagTxt = portId and "StarForge Lua Port" or "Stellar C# (JP/SEA)"
      label(x + 14, by + 6, w - 240, 22, tostring(item.name) .. "   ·   " .. tagTxt, 14, portId and "text" or "secondary")
      label(x + 14, by + 29, w - 240, 20, tostring(item.desc or ""), 12, "secondary")

      if installedPort then
        button(x + w - 146, by + 11, 134, "Open Workspace ›", function()
          state.selectedPluginId = portId
          state.pluginWorkspaceOpen = true
          redraw()
        end, { size = 12, selected = true })
      elseif portId then
        button(x + w - 146, by + 11, 134, "Download Port", function()
          local foundEntry = nil
          for _, pe in ipairs(cat.plugins or {}) do
            if pe.id == portId then foundEntry = pe; break end
          end
          if foundEntry then
            store.InstallPlugin(foundEntry, function(ok, msg) ctx.show(tostring(msg)); redraw() end)
          else
            ctx.show("Click Refresh List first to load download info")
          end
          redraw()
        end, { size = 12, selected = true })
      else
        button(x + w - 122, by + 11, 110, "GitHub ›", function()
          pcall(function() UnityEngine.Application.OpenURL(item.repo_url) end)
          ctx.show("Opened " .. tostring(item.name) .. " (StellarProtocol C# repo)")
        end, { size = 12, background = ink("border") })
      end
    end

    pager(x, bottom - 34, w, page, pages, function(n) state.storePage = n; redraw() end)
    return
  end

  -- =========================================================================
  -- MODE C: INSTALLED PLUGINS DIRECTORY (CLICK ANY PLUGIN TO OPEN WORKSPACE)
  -- =========================================================================
  local filter = state.pluginsFilter or "All"
  local filtered = {}
  for _, p in ipairs(installed) do
    if filter == "All" or (filter == "Active" and p.active) or (filter == "Disabled" and not p.enabled) then
      filtered[#filtered + 1] = p
    end
  end

  local offset = x
  for i, name in ipairs({ "All", "Active", "Disabled" }) do
    button(offset, body, i == 1 and 52 or 76, name, function()
      reset()
      state.pluginsPage, state.pluginsFilter = nil, name
      redraw()
    end, { selected = filter == name, size = 12 })
    offset = offset + (i == 1 and 58 or 82)
  end
  button(x + w - 168, body, 76, "Refresh", function() reset(); redraw() end, { size = 12 })
  button(x + w - 84, body, 84, "Reload All", function()
    reset()
    local called, ok, why = pcall(function() host.Shutdown(); return host.Init() end)
    if not called then result(false, ok) else result(ok, why or "Plugins reloaded") end
  end, { size = 12 })

  local gridTop = body + 42
  local issue = host.RegistryError()
  if issue or #filtered == 0 then
    box(root, x, gridTop, w, 88, ink("card"))
    local msg = issue or (#installed == 0 and "Open Download & Packs to install StarForge plugins."
      or "No " .. filter:lower() .. " plugins. Choose All to see the full list.")
    label(x + 18, gridTop + 12, w - 36, 64, msg, 14, issue and "danger" or "secondary")
    return
  end

  local cardH = 64
  local gap = 8
  local rowsPerPage = math.max(2, math.floor((bottom - 40 - gridTop) / (cardH + gap)))
  local perPage = rowsPerPage * 2
  local pages = math.max(1, math.ceil(#filtered / perPage))
  local page = math.max(1, math.min(pages, state.pluginsPage or 1))
  state.pluginsPage = page
  local first = (page - 1) * perPage + 1
  local colW = math.floor((w - 10) / 2)

  for i = first, math.min(#filtered, first + perPage - 1) do
    local p = filtered[i]
    local slot = i - first
    local bx = x + (slot % 2) * (colW + 10)
    local by = gridTop + math.floor(slot / 2) * (cardH + gap)
    local tag, tone = badge(p)
    local link = WORKSPACE_LINKS[p.id]

    box(root, bx, by, colW, cardH, ink("border"))
    ctx.button(root, bx + 1, by + 1, colW - 148, cardH - 2, "", function()
      reset()
      state.selectedPluginId = p.id
      state.pluginWorkspaceOpen = true
      redraw()
    end, { background = ink("card") })
    box(root, bx + 1, by + 1, 3, cardH - 2, ink(tone))

    label(bx + 12, by + 8, colW - 166, 22, p.name, 14, "text")
    local sub = (link and link.overlap) or (p.active and (tostring(#(p.actions or {})) .. " actions · Open workspace") or "Disabled")
    label(bx + 12, by + 33, colW - 166, 20, tag .. "  ·  " .. sub, 11, link and link.overlap and "accent" or tone)

    button(bx + colW - 142, by + 16, 68, "Open ›", function()
      reset()
      state.selectedPluginId = p.id
      state.pluginWorkspaceOpen = true
      redraw()
    end, { size = 12, background = ink("border") })

    button(bx + colW - 68, by + 16, 60, p.enabled and "Off" or "On", function()
      toggle(p)
    end, { size = 12, textColor = p.enabled and ink("text") or ink("active") })
  end

  pager(x, bottom - 34, w, page, pages, function(n)
    reset()
    state.pluginsPage = n
    redraw()
  end)
end

return M
