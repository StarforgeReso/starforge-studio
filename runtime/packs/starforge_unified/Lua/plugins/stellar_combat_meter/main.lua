-- Combat Meter & Party Leader Bar (Ported from StellarProtocol/StellarCombatMeterPlugin)
local Plugin = {}
local api = nil
local encounter = { active = false, startAt = 0, lastHit = 0, totalDmg = 0, dps = 0, peakDps = 0 }

local function toggleSceneMarks()
  pcall(function()
    local k = "main_place_window"
    if not Z.UIMgr:IsActive(k) then
      pcall(function() Z.UIMgr:CloseView("main_copy_punctuate_teammate") end)
      local ok = pcall(function() Z.UIMgr:OpenView(k) end)
      if not ok then pcall(function() Z.UIMgr:OpenView("main_copy_punctuate") end) end
    else
      Z.UIMgr:CloseView(k)
    end
  end)
  return "Toggled Scene Marks"
end

local function leaderConvene()
  api.RunCoro(function()
    local vm = Z.VMMgr.GetVM("team")
    if vm and type(vm.AsyncTeamLeaderCall) == "function" then
      local cs = Z.CancelSource.Rent()
      pcall(vm.AsyncTeamLeaderCall, cs:CreateToken())
      cs:Recycle()
    end
  end)
  return "Sent Party Convene"
end

local function startPullCountdown()
  api.RunCoro(function()
    local vm = Z.VMMgr.GetVM("team")
    if vm and type(vm.AsyncStartCountDown) == "function" then
      local cs = Z.CancelSource.Rent()
      pcall(vm.AsyncStartCountDown, cs:CreateToken())
      cs:Recycle()
    end
  end)
  return "Started Pull Countdown"
end

local function startReadyCheck()
  api.RunCoro(function()
    local vm = Z.VMMgr.GetVM("team")
    if vm and type(vm.AsyncStartReadyCheck) == "function" then
      local cs = Z.CancelSource.Rent()
      pcall(vm.AsyncStartReadyCheck, cs:CreateToken())
      cs:Recycle()
    end
  end)
  return "Sent Ready Check"
end

local function toggleNativeDpsWindow()
  if not api.IsWorldReady() then return false, "Enter the world first" end
  local ui, key = Z.UIMgr, "dps_view"
  if ui:IsActive(key) then
    if ui:CloseView(key) == false then return false, "DPS view refused to close" end
    return "DPS close requested"
  end
  if ui:OpenView(key) == false then return false, "Native DPS view unavailable" end
  return "DPS open requested"
end

function Plugin.OnLoad(a)
  api = a

  -- Poll native combat/DPS stats safely
  api.Every(0.5, function()
    if not api.IsWorldReady() then return end
    pcall(function()
      local d = Z.DataMgr and Z.DataMgr.Get("damage_data")
      if d and type(d.GetTotalDamage) == "function" then
        local dmg = tonumber(d:GetTotalDamage()) or 0
        if dmg > encounter.totalDmg then
          local now = os.clock()
          if not encounter.active then
            encounter.active = true
            encounter.startAt = now
          end
          encounter.totalDmg = dmg
          encounter.lastHit = now
          local dt = math.max(1, now - encounter.startAt)
          encounter.dps = math.floor(dmg / dt)
          if encounter.dps > encounter.peakDps then encounter.peakDps = encounter.dps end
        elseif encounter.active and (os.clock() - encounter.lastHit) > 12 then
          encounter.active = false
        end
      end
    end)
  end)

  api.RegisterAction("Toggle Meter", toggleNativeDpsWindow, "toggle_meter")
  api.RegisterAction("Ready Check", startReadyCheck)
  api.RegisterAction("Pull Timer", startPullCountdown)
  api.RegisterAction("Scene Marks", toggleSceneMarks)

  api.SetStatusProvider(function()
    if encounter.dps > 0 then
      return string.format("DPS: %d (Peak %d) | Leader Tools Ready", encounter.dps, encounter.peakDps)
    end
    return "Ready | Leader Tools: Ready Check, Pull Timer, Marks"
  end)
end

function Plugin.OnUnload() end
return Plugin
