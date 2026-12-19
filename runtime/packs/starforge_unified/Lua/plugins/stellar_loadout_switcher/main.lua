-- Quick Loadout Switcher (Ported from StellarProtocol/StellarLoadoutSwitcherPlugin)
local Plugin = {}
local api = nil
local lastSlot = 1

local function switchBuildSlot(slotIdx)
  lastSlot = slotIdx
  api.RunCoro(function()
    local vm = Z.VMMgr and Z.VMMgr.GetVM("talent_skill")
    if vm and type(vm.AsyncChangeTalentScheme) == "function" then
      local cs = Z.CancelSource.Rent()
      pcall(vm.AsyncChangeTalentScheme, slotIdx, cs:CreateToken())
      cs:Recycle()
    end
  end)
  if api.GetConfig("toast_feedback", true) then
    api.Toast("Switched build preset -> #" .. tostring(slotIdx))
  end
  return "Switched to Loadout #" .. tostring(slotIdx)
end

function Plugin.OnLoad(a)
  api = a
  api.RegisterAction("Build #1", function() return switchBuildSlot(1) end)
  api.RegisterAction("Build #2", function() return switchBuildSlot(2) end)
  api.RegisterAction("Build #3", function() return switchBuildSlot(3) end)
  api.RegisterAction("Build #4", function() return switchBuildSlot(4) end)

  api.SetStatusProvider(function()
    return "Active Build Preset: #" .. tostring(lastSlot)
  end)
end

function Plugin.OnUnload() end
return Plugin
