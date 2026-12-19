-- Minimal Nameplates (Ported from StellarProtocol/StellarMinimalNameplatePlugin)
local Plugin = {}
local api = nil
local cleaned = 0

local function applyNameplateFilter()
  if not (Z and Z.SettingVM and E and E.SettingID and E.SettingID.PlayerTitle) then
    return false, "Title setting unavailable"
  end
  local hideTitles = api.GetConfig("hide_titles", true)
  local ok, applied = pcall(Z.SettingVM.Set, E.SettingID.PlayerTitle, hideTitles and 0 or 1)
  if not ok or applied == false then return false, "Game did not accept the title setting" end
  cleaned = cleaned + 1
  return true
end

function Plugin.OnLoad(a)
  api = a
  api.After(1.5, function()
    local ok, why = applyNameplateFilter()
    if not ok then error(why, 0) end
  end)

  api.RegisterAction("Toggle Titles", function()
    local nxt = not api.GetConfig("hide_titles", true)
    local saved, reason = api.SetConfig("hide_titles", nxt)
    if not saved then return false, reason end
    local ok, why = applyNameplateFilter()
    if not ok then return false, why end
    return nxt and "Overhead titles: hide requested" or "Overhead titles: show requested"
  end, "toggle_titles")

  api.SetStatusProvider(function()
    return string.format("Titles:%s | Guild Tags:%s",
      api.GetConfig("hide_titles", true) and "Hidden" or "Shown",
      api.GetConfig("hide_guild_tags", true) and "Hidden" or "Shown")
  end)
end

function Plugin.OnUnload() end
return Plugin
