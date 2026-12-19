-- Target Lens & Cast Bar (Ported from StellarProtocol/StellarTargetLensPlugin)
local Plugin = {}
local api = nil
local targetInfo = "No target locked"

local function readTarget()
  pcall(function()
    local ent = api.GetPlayer()
    if not ent then return end
    local lockAttr = ent:GetLuaAttr(Z.PbAttrEnum("AttrTargetId"))
    local tid = lockAttr and tonumber(lockAttr.Value) or 0
    if tid <= 0 then
      targetInfo = "No target locked"
      return
    end
    local tent = Z.EntityMgr:GetEntity(tid)
    if not tent then
      targetInfo = "Target #" .. tostring(tid)
      return
    end
    local hp = tent:GetLuaAttr(Z.PbAttrEnum("AttrHp"))
    local maxHp = tent:GetLuaAttr(Z.PbAttrEnum("AttrMaxHp"))
    local nameAttr = tent:GetLuaAttr(Z.PbAttrEnum("AttrName"))
    local hv = hp and tonumber(hp.Value) or 0
    local mv = maxHp and tonumber(maxHp.Value) or 1
    local pct = (mv > 0) and (hv * 100.0 / mv) or 0
    local tname = (nameAttr and tostring(nameAttr.Value)) or ("Entity " .. tostring(tid))
    targetInfo = string.format("%s | %.1f%% (%d / %d)", tname, pct, hv, mv)
  end)
end

function Plugin.OnLoad(a)
  api = a
  api.Every(0.25, function()
    if not api.IsWorldReady() then return end
    readTarget()
  end)

  api.RegisterAction("Echo Target HP", function()
    if not api.IsWorldReady() then return false, "Enter the world first" end
    targetInfo = "No readable target"
    readTarget()
    return targetInfo
  end, "target_hp")

  api.SetStatusProvider(function() return targetInfo end)
end

function Plugin.OnUnload() end
return Plugin
