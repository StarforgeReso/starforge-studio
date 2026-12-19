-- MultiTool QoL Hub (Ported from StellarProtocol/StellarMultiToolPlugin)
local Plugin = {}
local api = nil
local stats = { popupsClosed = 0, invitesAccepted = 0, wardrobeMerged = false }

local function isFriend(uid)
  local ok, res = pcall(function()
    local fd = Z.DataMgr.Get("friend_main_data")
    if fd and type(fd.IsFriendByCharId) == "function" then
      return fd:IsFriendByCharId(uid) == true
    end
    return false
  end)
  return ok and res == true
end

local function shouldAccept(mode, uid)
  if mode == "everyone" then return true end
  if mode == "friends" and uid then return isFriend(uid) end
  return false
end

local function closeMonthlyCardPopup()
  if not api.GetConfig("auto_close_monthly_card", true) then return end
  pcall(function()
    if not Z or not Z.UIMgr then return end
    if Z.UIMgr:IsActive("monthly_reward_card_window") then
      pcall(function()
        local vm = Z.VMMgr.GetVM("monthly_reward_card")
        if vm and type(vm.AsyncGetMonthlyCardReward) == "function" then
          api.RunCoro(function()
            local cs = Z.CancelSource.Rent()
            pcall(vm.AsyncGetMonthlyCardReward, cs:CreateToken())
            cs:Recycle()
          end)
        end
      end)
      Z.UIMgr:CloseView("monthly_reward_card_window")
      stats.popupsClosed = stats.popupsClosed + 1
      api.After(0.6, function()
        pcall(function()
          if Z.UIMgr:IsActive("com_rewards_window") then
            Z.UIMgr:CloseView("com_rewards_window")
          end
        end)
      end)
    end
  end)
end

local function sweepPartyInvites()
  local mode = api.GetConfig("auto_accept_party", "off")
  if mode == "off" then return end
  pcall(function()
    local td = Z.DataMgr.Get("team_data")
    local tvm = Z.VMMgr.GetVM("team")
    if not td or not tvm then return end
    local invites = td.InviteList or (type(td.GetInviteList) == "function" and td:GetInviteList())
    if type(invites) == "table" then
      for _, inv in pairs(invites) do
        local uid = inv and (inv.charId or inv.inviteId or inv.teamId)
        if inv and shouldAccept(mode, inv.charId) and inv.teamId then
          api.RunCoro(function()
            local cs = Z.CancelSource.Rent()
            pcall(tvm.AsyncReplyBeInvitation, inv.teamId, true, cs:CreateToken())
            cs:Recycle()
          end)
          stats.invitesAccepted = stats.invitesAccepted + 1
        end
      end
    end
  end)
end

-- Keep native party callbacks synchronous. The legacy party_ui_throttle
-- setting discarded the event payload and delayed HP and buff changes.
local function installWardrobeTwoCol()
  if not api.GetConfig("wardrobe_two_col", true) then return end
  pcall(function()
    local FSV = require("ui/view/fashion_system_view")
    if type(FSV) ~= "table" then return end
    api.HookMethod(FSV, "OnActive", function(orig)
      return function(self, ...)
        local r = orig(self, ...)
        pcall(function()
          if self.uiBinder and self.uiBinder.loop_tab and not self.__sfTwoCol then
            self.__sfTwoCol = true
            stats.wardrobeMerged = true
          end
        end)
        return r
      end
    end)
  end)
end

local function toggleInstrumentMute()
  local muted = not api.GetConfig("mute_other_instruments", false)
  api.SetConfig("mute_other_instruments", muted)
  pcall(function()
    tolua.loadassembly("AK.Wwise.Unity.API")
    local setRtpc = tolua.getmethod(typeof("AkSoundEngine"), "SetRTPCValue", typeof("System.String"), typeof("System.Single"))
    if setRtpc then
      local val = muted and 0.0 or 100.0
      for _, bus in ipairs({ "Volume_Instrument", "Instrument_Volume", "Bus_Instrument_Volume", "RTPC_Instrument" }) do
        pcall(function() setRtpc:Call(bus, val) end)
      end
    end
  end)
  return muted and "Muted nearby band instruments" or "Unmuted band instruments"
end

function Plugin.OnLoad(a)
  api = a
  installWardrobeTwoCol()

  api.Every(0.8, function()
    if not api.GetConfig("auto_close_monthly_card", true)
        and api.GetConfig("auto_accept_party", "off") == "off" then return end
    if not api.IsWorldReady() then return end
    closeMonthlyCardPopup()
    sweepPartyInvites()
  end)

  api.RegisterAction("Cycle Auto-Accept", function()
    local cur = api.GetConfig("auto_accept_party", "off")
    local nxt = (cur == "off" and "friends") or (cur == "friends" and "everyone") or "off"
    api.SetConfig("auto_accept_party", nxt)
    return "Party Auto-Accept: " .. nxt
  end)

  api.RegisterAction("Mute Band", toggleInstrumentMute)

  api.RegisterAction("Close Popups", function()
    closeMonthlyCardPopup()
    return "Checked & cleared popups"
  end)

  api.SetStatusProvider(function()
    return string.format("Invites:%s | Popups:%d | Party HUD: native",
      tostring(api.GetConfig("auto_accept_party", "off")),
      stats.popupsClosed)
  end)
end

function Plugin.OnUnload() end
return Plugin
