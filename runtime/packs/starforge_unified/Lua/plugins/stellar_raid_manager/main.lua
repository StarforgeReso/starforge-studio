-- Raid Manager & Pull Timer (Ported from StellarProtocol/StellarRaidManagerPlugin)
local Plugin = {}
local api = nil
local timerState = { running = false, endsAt = 0, total = 10, deaths = 0 }

local function startLocalCountdown(sec)
  sec = tonumber(sec) or tonumber(api.GetConfig("countdown_seconds", 10)) or 10
  timerState.running = true
  timerState.total = sec
  timerState.endsAt = os.clock() + sec
  api.Toast(string.format("Pull in %ds!", sec))
  -- Also fire server party countdown if user is leader
  api.RunCoro(function()
    local vm = Z.VMMgr and Z.VMMgr.GetVM("team")
    if vm and type(vm.AsyncStartCountDown) == "function" then
      local cs = Z.CancelSource.Rent()
      pcall(vm.AsyncStartCountDown, cs:CreateToken())
      cs:Recycle()
    end
  end)
  return string.format("Pull countdown started (%ds)", sec)
end

local function cancelCountdown()
  timerState.running = false
  timerState.endsAt = 0
  api.Toast("Pull countdown cancelled.")
  return "Countdown cancelled"
end

function Plugin.OnLoad(a)
  api = a

  -- Hook TeamData countdown start/stop so party pull timers mirror into our enhanced HUD
  pcall(function()
    local TD = require("ui.model.team_data")
    if type(TD) == "table" then
      api.HookMethod(TD, "StartTeamConfirmTimer", function(orig)
        return function(self, startSec, ...)
          local sec = tonumber(startSec) or 10
          timerState.running = true
          timerState.total = sec
          timerState.endsAt = os.clock() + sec
          if api.GetConfig("replace_game_countdown", true) then
            api.Toast(string.format("RAID PULL: %ds", sec))
          end
          return orig(self, startSec, ...)
        end
      end)
      api.HookMethod(TD, "StopTeamConfirmTimer", function(orig)
        return function(self, ...)
          timerState.running = false
          return orig(self, ...)
        end
      end)
    end
  end)

  local lastAnnounced = -1
  api.Every(0.25, function()
    if not timerState.running then return end
    local rem = math.ceil(timerState.endsAt - os.clock())
    if rem <= 0 then
      timerState.running = false
      lastAnnounced = -1
      api.Toast(">>> PULL NOW! <<<")
    elseif rem <= 5 and rem ~= lastAnnounced then
      lastAnnounced = rem
      api.Toast(string.format("Pull in %d...", rem))
    end
  end)

  api.RegisterAction("Pull 10s", function() return startLocalCountdown(10) end)
  api.RegisterAction("Pull 5s", function() return startLocalCountdown(5) end)
  api.RegisterAction("Cancel", cancelCountdown)

  api.SetStatusProvider(function()
    if timerState.running then
      local rem = math.max(0, timerState.endsAt - os.clock())
      return string.format("PULL IN %.1fs", rem)
    end
    return string.format("Idle | Default Timer: %ds", tonumber(api.GetConfig("countdown_seconds", 10)) or 10)
  end)
end

function Plugin.OnUnload()
  timerState.running = false
end
return Plugin
