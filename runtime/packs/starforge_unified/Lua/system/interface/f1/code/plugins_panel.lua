-- StarForge F1 Panel: Plugins & Dedicated Plugin Workspaces (`ext.ui.plugins_panel`)
-- Clicking any plugin (or "Open ›") opens a full-width dedicated Workspace for that
-- plugin with spacious action buttons, keybinds, Pin-to-Home, and overlap jump links.
local M = {}

local WORKSPACE_LINKS = {
  starforge_perf_guard     = { page = "graphics",          label = "Open Graphics Tab" },
  stellar_wardrobe_loadout = { page = "local_sandbox",     label = "Open Wardrobe (Built-In)", overlap = "Built into Wardrobe -> Loadouts" },
  starforge_cloud_outfits  = { page = "local_sandbox",     label = "Open Wardrobe Outfits" },
  stellar_photo_essentials = { page = "reflection_studio", label = "Open Photo & Poser" },
}

local function getPrefs()
  local ok, p = pcall(require, "ext.ui.menu_prefs")
  return ok and p or nil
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
  local prefs = getPrefs()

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
    local current = nil
    for _, p in ipairs(installed) do
      if p.id == state.selectedPluginId then current = p; break end
    end
    if not current then
      state.pluginWorkspaceOpen = false
    else
      local tag, tone = badge(current)
      local link = WORKSPACE_LINKS[current.id]
      local pinned = prefs and prefs.IsPluginPinned(current.id)

      -- Breadcrumb & Header Controls
      button(root, x, top, 114, "‹ All Plugins", function()
        reset()
        state.pluginWorkspaceOpen = false
        redraw()
      end, { size = 13 })

      label(x + 126, top - 2, w - 410, 26, current.name, 20)
      label(x + 126, top + 24, w - 410, 18,
        "v" .. tostring(current.version or "1.0.0") .. (link and link.overlap and ("   ·   " .. link.overlap) or ""),
        12, link and link.overlap and "accent" or "secondary")

      button(root, x + w - 278, top, 102, pinned and "Pinned" or "Pin to Home", function()
        if prefs then
          local nowPinned = prefs.TogglePinPlugin(current.id)
          ctx.show(nowPinned and ("Pinned " .. current.name .. " to Home") or ("Unpinned " .. current.name))
          redraw()
        end
      end, { size = 12, selected = pinned })

      button(root, x + w - 168, top, 82, current.enabled and "Disable" or "Enable", function()
        toggle(current)
      end, { size = 12, selected = not current.enabled, background = current.enabled and ink("border") or nil })

      button(root, x + w - 78, top, 78, "Reload", function()
        reset()
        local ok, why = host.ReloadPlugin(current.id)
        result(ok, why or "Plugin reloaded")
      end, { size = 12, disabled = not current.enabled })

      -- Live Status Card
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
        button(root, x + w - linkW - 10, body + 17, linkW, link.label, function()
          if link.page == "local_sandbox" and current.id == "stellar_wardrobe_loadout" then
            state.localSandboxTab = "loadouts"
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

      -- Spacious Full-Width Actions Grid
      local actTop = body + 82
      local actions = current.actions or {}
      label(x, actTop, w, 18, "WORKSPACE ACTIONS (" .. tostring(#actions) .. ")", 11, "secondary")

      if not current.enabled then
        box(root, x, actTop + 26, w, 68, ink("card"))
        label(x + 18, actTop + 44, w - 160, 28, "This plugin is currently disabled. Enable it to use its workspace actions.", 13, "secondary")
        button(root, x + w - 124, actTop + 44, 108, "Enable Now", function() toggle(current) end, { selected = true })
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
        button(root, bx, by, half - (bindW > 0 and bindW + 6 or 0), action.label, function()
          result(host.RunAction(current.id, action.id))
        end, { size = 13, background = ink("card"), align = ctx.left })

        if action.bindable then
          local binding = host.GetBinding(current.id, action.id)
          local capturing = state.pluginKeyCapture and state.bindingAction == action.id
          local title = capturing and "Listening…" or (binding and ("Ctrl+Shift+" .. binding) or "Bind")
          button(root, bx + half - bindW, by, bindW, title, function()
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
  -- MODE B: CLEAN PLUGIN DIRECTORY (CLICK ANY PLUGIN TO OPEN ITS WORKSPACE)
  -- =========================================================================
  local filter = state.pluginsFilter or "All"
  local active, filtered = 0, {}
  for _, p in ipairs(installed) do
    if p.active then active = active + 1 end
    if filter == "All" or (filter == "Active" and p.active) or (filter == "Disabled" and not p.enabled) then
      filtered[#filtered + 1] = p
    end
  end

  label(x, top, w - 396, 26, "Plugins", 21)
  label(x, top + 28, w - 396, 20, ("%d active  ·  %d installed  ·  Click a plugin to open its workspace"):format(active, #installed), 13, "secondary")

  local offset = x + w - 390
  for i, name in ipairs({ "All", "Active", "Disabled" }) do
    button(offset, top + 8, i == 1 and 48 or 74, name, function()
      reset()
      state.pluginsPage, state.pluginsFilter = nil, name
      redraw()
    end, { selected = filter == name, size = 12 })
    offset = offset + (i == 1 and 54 or 80)
  end
  button(x + w - 166, top + 8, 76, "Refresh", function() reset(); redraw() end, { size = 12 })
  button(x + w - 84, top + 8, 84, "Reload All", function()
    reset()
    local called, ok, why = pcall(function() host.Shutdown(); return host.Init() end)
    if not called then result(false, ok) else result(ok, why or "Plugins reloaded") end
  end, { size = 12 })

  local issue = host.RegistryError()
  local body, bottom = top + 64, ctx.contentBottom
  if issue or #filtered == 0 then
    box(root, x, body, w, 88, ink("card"))
    local msg = issue or (#installed == 0 and "Sync plugins from Studio to get started."
      or "No " .. filter:lower() .. " plugins. Choose All to see the full list.")
    label(x + 18, body + 12, w - 36, 64, msg, 14, issue and "danger" or "secondary")
    return
  end

  -- 2-Column Workspace Cards Grid
  local cardH = 66
  local gap = 8
  local rowsPerPage = math.max(2, math.floor((bottom - 40 - body) / (cardH + gap)))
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
    local by = body + math.floor(slot / 2) * (cardH + gap)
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
    label(bx + 12, by + 34, colW - 166, 20, tag .. "  ·  " .. sub, 11, link and link.overlap and "accent" or tone)

    button(root, bx + colW - 142, by + 17, 68, "Open ›", function()
      reset()
      state.selectedPluginId = p.id
      state.pluginWorkspaceOpen = true
      redraw()
    end, { size = 12, background = ink("border") })

    button(root, bx + colW - 68, by + 17, 60, p.enabled and "Off" or "On", function()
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
