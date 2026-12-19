-- StarForge Global Suite Panel (Integrated into F1 Menu)
-- Manages all Global Community client modules + live MMD Camera Track controls!
local selection = require("ext.activation.selection")
local M = {}

local CATEGORIES = {
  { id = "camera", label = "Camera" },
  { id = "social", label = "Social" },
  { id = "qol",    label = "Gameplay" },
}

local MODULES = {
  camera = {
    { id = "ext.camera.poser_loader", name = "Poser", desc = "F6 opens the editor" },
    { id = "ext.reflection.remote_bridge", name = "Control bridge", desc = "127.0.0.1:17420" },
    { id = "ext.camera.mmd_camera", name = "MMD camera", desc = "Alt+F9 play · Alt+F8 pause · Alt+F7 loop" },
    { id = "ext.camera_hooks.all_emotes", name = "Camera emotes", desc = "Show all emotes in Photo mode" },
    { id = "ext.camera_hooks.fashion_view", name = "Wardrobe", desc = "Edit photo participants’ outfits" },
    { id = "ext.camera_hooks.face_view", name = "Face editor", desc = "Edit the selected photo participant" },
    { id = "ext.camera_hooks.save_model_fashion_info", name = "Save outfits", desc = "Include dyes in camera presets" },
    { id = "ext.camera_hooks.fashion_advanced_show_all", name = "Hidden items", desc = "Show hidden wardrobe entries" },
  },
  social = {
    { id = "ext.misc_hooks.idcard_ability_score", name = "Ability score", desc = "Hold Left Ctrl on a player card" },
    { id = "ext.misc_hooks.idcard_age", name = "Account age", desc = "Hold Left Ctrl on a player card" },
    { id = "ext.misc_hooks.idcard_clipboard", name = "Copy name and UID", desc = "Ctrl+C · Ctrl+U · Ctrl+N" },
    { id = "ext.misc_hooks.idcard_guild_id", name = "Guild ID", desc = "Hold Left Ctrl on a player card" },
    { id = "ext.misc_hooks.team_composition", name = "Party composition", desc = "Player card roles and classes" },
    { id = "ext.misc_hooks.team_join_notification", name = "Party invites", desc = "Notifications and optional auto-accept" },
    { id = "ext.misc_hooks.team_match_join_notification", name = "Match ready", desc = "Show a matchmaking notification" },
  },
  qol = {
    { id = "ext.misc.local_wardrobe_emotes", name = "Wardrobe and emotes", desc = "Local changes outside Photo mode" },
    { id = "ext.misc.custom_emote_slots", name = "Custom emote slots", desc = "Modifier and number key shortcuts" },
    { id = "ext.misc.auto_battle_preset", name = "Auto-battle presets", desc = "Switch skill slots with shortcuts" },
    { id = "ext.misc_hooks.equip_weapon", name = "Quick equip", desc = "Allow equipment changes during ready checks" },
    { id = "ext.misc_hooks.fix_map", name = "Map zoom", desc = "World map and minimap" },
    { id = "ext.misc_hooks.hide_esc_menu_ad_banner", name = "Hide promotions", desc = "Remove the main menu banner" },
    { id = "ext.misc_hooks.line_switch_focus_input", name = "Channel input", desc = "Focus the channel number field" },
    { id = "ext.misc.skip_cutscene", name = "Skip cutscenes", desc = "Allow immediate skipping" },
    { id = "ext.misc_hooks.auto_revive", name = "Auto-revive", desc = "Revive after defeat" },
  },
}

local function toggle_module(mod_id, show, render)
  local snap = selection.Applied()
  local list = {}
  local was_on = false
  for _, name in ipairs(snap.explicit or {}) do
    if name == mod_id then
      was_on = true
    else
      list[#list + 1] = name
    end
  end
  if not was_on then
    list[#list + 1] = mod_id
  end
  local next_snap, err = selection.Resolve(list, snap.options)
  if not next_snap then
    show("Toggle failed: " .. tostring(err))
    return
  end
  local ok, perr = selection.Persist(next_snap)
  if not ok then
    show("Save failed: " .. tostring(perr))
    return
  end
  selection.Commit(next_snap)
  local preload = rawget(_G, "__EXT_MANAGED_BOOTSTRAP") or rawget(_G, "__EXT_PRELOAD")
  if type(preload) == "table" then
    preload.i18n_reload = true
    show("Reloading modules…")
  else
    show("Press F4 to reload")
  end
  render()
end

function M.Count()
  local enabled,total=0,0
  for _,rows in pairs(MODULES) do
    for _,mod in ipairs(rows) do
      total=total+1
      if selection.IsEffective(mod.id) then enabled=enabled+1 end
    end
  end
  return enabled,total
end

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

  state.globalSuiteTab = state.globalSuiteTab or "camera"

  local C_CARD = ctx.ink("card")
  local C_BORDER = ctx.ink("border")
  local C_ACCENT = ctx.ink("accent")
  local C_ACTIVE = ctx.ink("active")
  local C_TEXT = ctx.ink("text")
  local C_MUTED = ctx.ink("secondary")

  local topY = ctx.contentTop
  local enabled,total=M.Count()
  text(root,x,topY,w-190,26,"Modules",20,C_TEXT,left)
  text(root,x+w-184,topY,184,26,enabled.." of "..total.." on",13,C_MUTED,ctx.right)
  local camY = topY + 36
  local mmdCam = package.loaded["ext.camera.mmd_camera"]
  local camEnabled = selection.IsEffective("ext.camera.mmd_camera") and type(mmdCam) == "table"
  local camStatus = camEnabled and type(mmdCam.GetStatus) == "function" and mmdCam:GetStatus() or nil

  box(root, x, camY, w, 64, C_BORDER)
  box(root, x + 1, camY + 1, w - 2, 62, C_CARD)
  box(root, x + 1, camY + 1, 3, 62, camStatus and camStatus.playing and C_ACTIVE or C_ACCENT)

  local camTitle = "MMD camera · Alt+F9"
  local camSub = "Enable MMD camera to play tracks."
  if camStatus then
    if camStatus.playing then
      camTitle = string.format("MMD Camera: %s  (%.1fs / %.1fs)",
        camStatus.paused and "PAUSED" or "PLAYING", camStatus.elapsed or 0, camStatus.duration or 0)
      camSub = string.format("Track: %s  |  %d frames  |  Loop: %s",
        tostring(camStatus.source or "active"), camStatus.frames or 0, camStatus.loop and "ON" or "OFF")
    elseif camStatus.has_track then
      camTitle = "Ready · " .. tostring(camStatus.source or "mmd_camera_active.lua")
      camSub = string.format("%.1f s · %d frames · Alt+F9", camStatus.duration or 0, camStatus.frames or 0)
    else
      camSub = "Import a camera track in Studio."
    end
  end

  local titleLabel=text(root, x + 14, camY + 8, w - 220, 22, camTitle, 14, C_TEXT, left)
  text(root, x + 14, camY + 34, w - 220, 20, camSub, 12, C_MUTED, left)

  button(root, x + w - 202, camY + 16, 66, 32, camStatus and camStatus.playing and "Stop" or "Play", function()
    if not camEnabled then show("Enable MMD camera first."); return end
    if camStatus and camStatus.playing then mmdCam:StopPlayback() else mmdCam:StartPlayback() end
    render()
  end, {
    size = 12,
    disabled = not camEnabled,
    textColor = camStatus and camStatus.playing and ctx.ink("danger") or nil,
  })
  button(root, x + w - 130, camY + 16, 58, 32, camStatus and camStatus.paused and "Resume" or "Pause", function()
    if camEnabled and mmdCam.TogglePause then mmdCam:TogglePause(); render() end
  end, { size = 11, disabled = not (camStatus and camStatus.playing) })
  button(root, x + w - 66, camY + 16, 54, 32, camStatus and camStatus.loop and "Loop" or "Once", function()
    if camEnabled and mmdCam.ToggleLoop then mmdCam:ToggleLoop(); render() end
  end, { size = 11, disabled = not camEnabled, selected = camStatus and camStatus.loop })

  if camStatus then
    state.liveUpdate=function()
      if mmdCam.playing or camStatus.playing then
        local now=mmdCam:GetStatus()
        if now.playing~=camStatus.playing or now.paused~=camStatus.paused or now.loop~=camStatus.loop then
          render()
        elseif now.playing and titleLabel then
          titleLabel.text=string.format("MMD camera   ·   %s   %.1f / %.1f s",
            now.paused and "Paused" or "Playing",now.elapsed or 0,now.duration or 0)
        end
      end
    end
  end
  -- Category Sub-Tabs
  local tabY = camY + 76
  local tabGap = 8
  local tabW = math.floor((w - tabGap * (#CATEGORIES - 1)) / #CATEGORIES)
  for i, cat in ipairs(CATEGORIES) do
    local cid = cat.id
    button(root, x + (i - 1) * (tabW + tabGap), tabY, tabW, 30, cat.label, function()
      state.globalSuiteTab = cid
      render()
    end, { selected = state.globalSuiteTab == cid, size = 12 })
  end

  -- Module Toggle Rows
  local rows = MODULES[state.globalSuiteTab] or MODULES.camera
  local rowY = tabY + 42
  local maxBottom = ctx.contentBottom
  local rowH = math.min(44, math.floor((maxBottom - rowY + 4) / #rows) - 4)

  for _, mod in ipairs(rows) do
    local enabled = selection.IsEffective(mod.id)
    box(root, x, rowY, w, rowH, C_CARD)
    if enabled then box(root, x + 1, rowY + 8, 2, rowH - 16, C_ACTIVE) end

    text(root, x + 14, rowY, 182, rowH, mod.name, 14, C_TEXT, left)
    text(root, x + 202, rowY, w - 298, rowH, mod.desc, 12, C_MUTED, left)

    local targetId = mod.id
    button(root, x + w - 82, rowY + math.floor((rowH - 28)/2), 70, 28, enabled and "On" or "Off", function()
      toggle_module(targetId, show, render)
    end, {
      size = 12,
      background = enabled and ctx.ink("active",.14) or C_BORDER,
      textColor = enabled and C_ACTIVE or C_MUTED,
    })

    rowY = rowY + rowH + 4
  end
end

return M
