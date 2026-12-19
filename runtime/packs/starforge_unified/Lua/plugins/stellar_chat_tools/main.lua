-- Chat Tools & Quick Phrases (Ported from StellarProtocol/StellarChatToolsPlugin)
local Plugin = {}
local api = nil
local msgSent = 0

local function sendPartyChat(text)
  api.RunCoro(function()
    local vm = Z.VMMgr and Z.VMMgr.GetVM("chat_main")
    if vm and type(vm.AsyncSendMessage) == "function" then
      local cs = Z.CancelSource.Rent()
      pcall(vm.AsyncSendMessage, E.ChatChannelType.EChannelTeam, nil, tostring(text), 0, nil, cs:CreateToken())
      cs:Recycle()
      msgSent = msgSent + 1
    end
  end)
  return "Sent: " .. tostring(text)
end

function Plugin.OnLoad(a)
  api = a

  api.RegisterAction("GG / Tyfp", function() return sendPartyChat("gg tyfp!") end)
  api.RegisterAction("Ready!", function() return sendPartyChat("Ready!") end)
  api.RegisterAction("1 sec", function() return sendPartyChat("1 sec please!") end)

  api.SetStatusProvider(function()
    return string.format("Timestamps:%s | Macros sent: %d",
      api.GetConfig("show_timestamps", true) and "ON" or "OFF", msgSent)
  end)
end

function Plugin.OnUnload() end
return Plugin
