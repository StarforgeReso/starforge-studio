-- StarForge Custom Outfits Pack (Supabase) v1.0.0 (`starforge_cloud_outfits`)
-- Pure-Lua companion plugin for the opt-in Supabase Custom Outfits pack.
-- Zero game assets are modified unless the user enables & syncs this plugin in StarForge Studio.

local Plugin = {}
local api = nil
local lastNote = "Ready"

local function getSandbox()
  local ok, m = pcall(require, "ext.misc.local_wardrobe_emotes")
  if ok and type(m) == "table" then return m end
  return package.loaded["ext.misc.local_wardrobe_emotes"]
end

local function getCloudSync()
  local ok, m = pcall(require, "ext.reflection.cloud_sync")
  if ok and type(m) == "table" then return m end
  return package.loaded["ext.reflection.cloud_sync"]
end

local function refreshCatalog()
  local sb = getSandbox()
  if not sb or type(sb.GetCustomOutfits) ~= "function" then
    lastNote = "Wardrobe module unavailable"
    return lastNote
  end
  local ok, items = pcall(sb.GetCustomOutfits, true)
  local n = (ok and type(items) == "table") and #items or 0
  if n == 0 then
    lastNote = "0 outfits installed — click Sync Pack in StarForge Studio"
  else
    lastNote = string.format("Loaded %d Supabase custom outfit%s", n, n == 1 and "" or "s")
  end
  return lastNote
end

function Plugin.OnLoad(a)
  api = a
  refreshCatalog()

  api.RegisterAction("Refresh Custom Outfits Catalog", function()
    return refreshCatalog()
  end, "cloud_outfits.refresh")

  api.RegisterAction("Open Custom Wardrobe & Dyes", function()
    local sb = getSandbox()
    if sb and type(sb.OpenLocalWardrobe) == "function" then
      local ok, res = pcall(sb.OpenLocalWardrobe)
      lastNote = ok and "Opened Local Wardrobe" or ("Wardrobe error: " .. tostring(res))
      return lastNote
    end
    lastNote = "Local Wardrobe unavailable"
    return lastNote
  end, "cloud_outfits.wardrobe")

  api.RegisterAction("Sync Nearby Modded Peer Outfits", function()
    local cs = getCloudSync()
    if cs and type(cs.PollPeers) == "function" then
      local ok, cnt = pcall(cs.PollPeers)
      lastNote = ok and string.format("Synced %d nearby peer(s)", tonumber(cnt) or 0) or "Peer sync sidecar offline"
      return lastNote
    end
    lastNote = "Cloud sync bridge unavailable"
    return lastNote
  end, "cloud_outfits.peers")

  api.SetStatusProvider(function()
    local sb = getSandbox()
    local n = 0
    if sb and type(sb.GetCustomOutfits) == "function" then
      local ok, items = pcall(sb.GetCustomOutfits, false)
      if ok and type(items) == "table" then n = #items end
    end
    if n == 0 then
      return "Supabase Pack: Not synced yet (Enable & Sync in StarForge Studio)"
    end
    return string.format("Supabase Pack: %d custom outfit%s installed · %s", n, n == 1 and "" or "s", lastNote)
  end)

  api.Log("Custom Outfits Pack (Supabase) v1.0.0 loaded")
end

function Plugin.OnUnload() end
return Plugin
