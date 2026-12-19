-- Entity & Gear Inspector (Ported from StellarProtocol/StellarEntityInspectorPlugin)
local Plugin = {}
local api = nil
local lastReport = "Ready to inspect"

local function inspectSelf()
  pcall(function()
    local ent = api.GetPlayer()
    local name = api.GetPlayerName()
    local cid = tostring(api.GetPlayerCharId() or "?")
    local posStr = ""
    if ent and ent.Model then
      local p = ent.Model:GetAttrPosition()
      if p then
        posStr = string.format(" (%.1f, %.1f, %.1f)", p.x or 0, p.y or 0, p.z or 0)
      end
    end
    local score = 0
    if ent then
      local a = ent:GetLuaAttr(Z.PbAttrEnum("AttrFightPoint"))
      if a then score = tonumber(a.Value) or 0 end
    end
    lastReport = string.format("%s | UID:%s | AS:%d%s", name, cid, score, posStr)
  end)
  return lastReport
end

local function inspectTargetCard()
  local ok = pcall(function()
    local ent = api.GetPlayer()
    local lockAttr = ent and ent:GetLuaAttr(Z.PbAttrEnum("AttrTargetId"))
    local tid = lockAttr and tonumber(lockAttr.Value) or 0
    if tid > 0 then
      local vm = Z.VMMgr.GetVM("idcard")
      if vm and type(vm.AsyncGetCardData) == "function" then
        api.RunCoro(function()
          local cs = Z.CancelSource.Rent()
          pcall(vm.AsyncGetCardData, tid, cs:CreateToken())
          cs:Recycle()
        end)
      end
      lastReport = "Opened IDCard for target " .. tostring(tid)
    else
      lastReport = "No player targeted"
    end
  end)
  return ok and lastReport or "Inspect unavailable"
end

function Plugin.OnLoad(a)
  api = a
  api.Every(2.0, function()
    if api.IsWorldReady() then inspectSelf() end
  end)

  api.RegisterAction("Inspect Self", function()
    if not api.IsWorldReady() then return false, "Enter the world first" end
    return inspectSelf()
  end, "inspect_self")
  api.RegisterAction("Inspect Target", inspectTargetCard)

  api.SetStatusProvider(function() return lastReport end)
end

function Plugin.OnUnload() end
return Plugin
