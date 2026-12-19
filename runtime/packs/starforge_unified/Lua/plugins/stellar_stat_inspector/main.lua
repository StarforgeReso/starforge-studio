-- Live Stat Inspector HUD (Ported from StellarProtocol/StellarStatInspectorPlugin)
local Plugin = {}
local api = nil
local statLine = "Reading character stats..."

local function readAttr(ent, key)
  local ok, val = pcall(function()
    local attrId = Z.PbAttrEnum(key)
    if not attrId then return nil end
    local a = ent:GetLuaAttr(attrId)
    return a and tonumber(a.Value) or nil
  end)
  return ok and val or nil
end

local function refreshStats()
  local ent = api.GetPlayer()
  if not ent then return end
  local atk = readAttr(ent, "AttrAttack") or readAttr(ent, "AttrMAttack") or 0
  local crit = readAttr(ent, "AttrCrit") or 0
  local haste = readAttr(ent, "AttrHaste") or 0
  local mastery = readAttr(ent, "AttrMastery") or 0
  local luck = readAttr(ent, "AttrLucky") or 0
  statLine = string.format("ATK:%d  CRIT:%d  HASTE:%d  MAST:%d  LUCK:%d", atk, crit, haste, mastery, luck)
end

function Plugin.OnLoad(a)
  api = a
  api.Every(0.5, function()
    if not api.IsWorldReady() then return end
    refreshStats()
  end)

  api.RegisterAction("Print Live Stats", function()
    if not api.IsWorldReady() then return false, "Enter the world first" end
    refreshStats()
    return statLine
  end, "live_stats")

  api.SetStatusProvider(function() return statLine end)
end

function Plugin.OnUnload() end
return Plugin
