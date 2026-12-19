-- Dungeon Hub & Fast Confirm (Ported from StellarProtocol/StellarDungeonHubPlugin)
local Plugin = {}
local api = nil
local autoAcceptedCount = 0

local activityStatus, requestSerial = nil, 0

local function vm(name) return Z.VMMgr.GetVM(name) end
local function tbl(name) return Z.TableMgr.GetTable(name) end

local function currentSeason()
  local ok, id = pcall(function() return vm("season").GetCurrentSeasonId() end)
  return ok and tonumber(id) or nil
end

local function isCurrent(row, season)
  if not row or not season then return false end
  if tonumber(row.SeasonId or row.SeasonID) == season then return true end
  if type(row.Season) == "table" then
    for _, id in pairs(row.Season) do if tonumber(id) == season then return true end end
  end
  return false
end

local function catalog(tableName, groupKey, rankKey)
  local season, rows = currentSeason(), {}
  local dungeon = tbl("DungeonsTableMgr")
  for _, entry in pairs(tbl(tableName).GetDatas() or {}) do
    local group, rank, id = tonumber(entry[groupKey]), tonumber(entry[rankKey]), tonumber(entry.DungeonId)
    if group and group > 0 and rank and rank > 0 and id and id > 0 then
      local base = dungeon.GetRow(id, true)
      if base then rows[#rows + 1] = { group = group, rank = rank, current = isCurrent(base, season) } end
    end
  end
  table.sort(rows, function(a, b)
    if a.current ~= b.current then return a.current end
    if a.group ~= b.group then return a.group < b.group end
    return a.rank < b.rank
  end)
  return rows
end

local function openHero()
  local dungeon, switch, go = vm("dungeon"), vm("switch"), vm("gotofunc")
  local seen = {}
  for _, candidate in ipairs(catalog("ChallengeHeroDungeonTableMgr", "DungeonGroup", "StarLevel")) do
    if not seen[candidate.group] then
      seen[candidate.group] = true
      local group = dungeon.GetHeroDungeonGroup(candidate.group)
      local first = group and (group[1] or group[2] or group[3])
      local row = first and tbl("DungeonsTableMgr").GetRow(first.DungeonId, true)
      local id = row and tonumber(row.FunctionID)
      if id and id > 0 and switch.CheckFuncSwitch(id) and go.CheckFuncCanUse(id, true) then
        local data = Z.DataMgr.Get("hero_dungeon_main_data")
        local kind = assert(Z.PbEnum("EFunctionType", "FunctionTypeHeroDungeonChallenge"), "Hero dungeon type unavailable")
        data:SetChallengeScenceId(group)
        data:SetFunctionId(kind)
        if go.GoToFunc(id) == false then return false, "Game refused to open Hero Dungeons" end
        return true
      end
    end
  end
  return false, "No accessible Hero Dungeon found for this character"
end

local function openRaid()
  local raid = vm("raid")
  local openGroups = {}
  for _, candidate in ipairs(catalog("RaidDungeonTableMgr", "GroupId", "Difficult")) do
    local group, rank = candidate.group, candidate.rank
    local open = openGroups[group]
    if open == nil then
      open = raid:CheckAnyDiffRaidDungeonOpen(group, true) and true or false
      openGroups[group] = open
    end
    if open then
      if raid:OpenRaidMainView(group, rank) == false then return false, "Game refused to open Raids" end
      return true
    end
  end
  return false, "No accessible raid found for this character"
end

local function openWorldBoss()
  local go, id = vm("gotofunc"), E and E.FunctionID and E.FunctionID.WorldBoss
  if not id or not go.CheckFuncCanUse(id, true) then return false, "World Boss is unavailable for this character" end
  if go.GoToFunc(id) == false then return false, "Game refused to open World Boss" end
  return true
end

local function launch(label, view, opener)
  requestSerial = requestSerial + 1
  local serial = requestSerial
  activityStatus = nil
  if not api.IsWorldReady() then return false, "Enter the world first" end
  if view and Z.UIMgr:IsActive(view) then return label .. " is already open" end
  local ok, why = opener()
  if not ok then return false, why end
  if Z.UIMgr:IsActive(view) then activityStatus = label .. " opened"; return activityStatus end
  activityStatus = "Waiting for " .. label .. "…"
  api.After(2, function()
    if requestSerial ~= serial then return end
    local opened = api.IsWorldReady() and Z.UIMgr:IsActive(view)
    activityStatus = opened and (label .. " opened") or (label .. " did not open. Check the game's activity requirements.")
    if not opened then api.Warn(activityStatus) end
  end)
  return activityStatus
end

local function acceptPendingEntry()
  pcall(function()
    if not Z or not Z.UIMgr then return end
    if Z.UIMgr:IsActive("team_enter") then
      local vm = Z.VMMgr.GetVM("team_enter")
      if vm and type(vm.AsyncReplyJoinActivity) == "function" then
        api.RunCoro(function()
          local cs = Z.CancelSource.Rent()
          pcall(vm.AsyncReplyJoinActivity, true, cs:CreateToken())
          cs:Recycle()
        end)
        autoAcceptedCount = autoAcceptedCount + 1
      end
    end
  end)
end

function Plugin.OnLoad(a)
  api = a

  api.Every(0.5, function()
    if not api.IsWorldReady() then return end
    if api.GetConfig("auto_accept_queue", false) then
      acceptPendingEntry()
    end
  end)

  api.RegisterAction("Hero Dungeons", function() return launch("Hero Dungeons", "hero_dungeon_main", openHero) end)
  api.RegisterAction("Raids", function() return launch("Raids", "raid_main", openRaid) end)
  api.RegisterAction("World Boss", function() return launch("World Boss", "world_boss_main", openWorldBoss) end)
  api.RegisterAction("Toggle Auto-Ready", function()
    local nxt = not api.GetConfig("auto_accept_queue", false)
    local saved, why = api.SetConfig("auto_accept_queue", nxt)
    if saved == false then return false, why end
    activityStatus = nil
    requestSerial = requestSerial + 1
    return "Auto-Ready Queue: " .. (nxt and "ON" or "OFF")
  end)

  api.SetStatusProvider(function()
    if activityStatus then return activityStatus end
    return string.format("Auto-Ready: %s | Requests: %d",
      api.GetConfig("auto_accept_queue", false) and "ON" or "OFF",
      autoAcceptedCount)
  end)
end

function Plugin.OnUnload() end
return Plugin
