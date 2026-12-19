-- Cooldown & Buff Tracker (Ported from StellarProtocol/StellarCooldownBarPlugin)
local Plugin = {}
local api = nil
local lastSummary = "Waiting for combat..."

local function pollCooldowns()
  local readyCount, cdCount = 0, 0
  pcall(function()
    local ent = api.GetPlayer()
    if not ent then return end
    local vm = Z.VMMgr and Z.VMMgr.GetVM("weapon_skill")
    if vm and type(vm.GetSkillCDInfo) == "function" then
      for slot = 1, 8 do
        local ok, cd = pcall(vm.GetSkillCDInfo, slot)
        if ok and tonumber(cd) then
          if tonumber(cd) > 0.05 then cdCount = cdCount + 1 else readyCount = readyCount + 1 end
        end
      end
    end
  end)
  if readyCount + cdCount > 0 then
    lastSummary = string.format("Skills Ready: %d | On CD: %d", readyCount, cdCount)
  else
    lastSummary = "Tracker Active (Decimal CD enabled)"
  end
end

function Plugin.OnLoad(a)
  api = a
  api.Every(0.25, function()
    if not api.IsWorldReady() then return end
    pollCooldowns()
  end)

  api.RegisterAction("Toggle Combat-Only", function()
    local nxt = not api.GetConfig("combat_only", false)
    api.SetConfig("combat_only", nxt)
    return "Combat-Only: " .. (nxt and "ON" or "OFF")
  end)

  api.SetStatusProvider(function() return lastSummary end)
end

function Plugin.OnUnload() end
return Plugin
