-- Dungeon Hub & Fast Confirm v2.0.0 (Ported from StellarProtocol/StellarDungeonHubPlugin)
-- Full Hero Dungeon (Normal/Hard/Master + Unstable) & Raid (all groups + Easy/Hard/Nightmare/Backtrack) switcher
-- with floating picker window, F1 quick-cycle actions, direct Solo/Party entry, and Auto-Ready queue accept.

local Plugin = {}
local api = nil

local okWin, uiWindow = pcall(require, "ext.ui.window")
if not okWin then uiWindow = nil end

local hubWin = nil
local autoAcceptedCount = 0
local activityStatus = nil
local requestSerial = 0

local S = {
  tab = "hero",       -- "hero" | "raid" | "boss"
  heroIdx = 1,
  heroStar = 1,       -- 1=Normal, 2=Hard, 3=Master
  raidIdx = 1,
  raidDiff = 1,       -- 1=Easy, 2=Hard, 3=Nightmare
  heroPage = 1,
  raidPage = 1,
  showAll = false,
  status = "Select any Hero Dungeon or Raid below to open or enter.",
}

local function vm(name)
  local ok, v = pcall(function() return Z and Z.VMMgr and Z.VMMgr.GetVM(name) end)
  return ok and v or nil
end

local function tbl(name)
  local ok, t = pcall(function() return Z and Z.TableMgr and Z.TableMgr.GetTable(name) end)
  return ok and t or nil
end

local function try(fn, fallback)
  local ok, res = pcall(fn)
  if ok and res ~= nil then return res end
  return fallback
end

local function currentSeason()
  return try(function()
    local svm = vm("season")
    return svm and tonumber(svm.GetCurrentSeasonId()) or nil
  end, nil)
end

local function rowInSeason(row, sid)
  if not row or not sid then return false end
  if tonumber(row.SeasonId or row.SeasonID) == sid then return true end
  if type(row.Season) == "table" then
    for _, v in pairs(row.Season) do
      if tonumber(v) == sid then return true end
    end
  end
  return false
end

local function funcOn(fid)
  if not fid or fid <= 0 then return false end
  return try(function()
    local sw = vm("switch")
    return sw and sw.CheckFuncSwitch(fid) == true or false
  end, false)
end

local function limAt(arr, idx)
  local v = try(function() return tonumber(arr[idx]) end, nil)
  return (v and v > 0) and v or nil
end

-- ---------------------------------------------------------------------------
-- Dynamic Hero Dungeon Catalog (Regular Hero Groups + Today's Unstable Space)
-- ---------------------------------------------------------------------------

local function getHeroCatalog(includeAll)
  local DT = tbl("DungeonsTableMgr")
  local HT = tbl("ChallengeHeroDungeonTableMgr")
  if not (DT and HT) then return {} end

  local sid = currentSeason()
  local hvm = vm("hero_dungeon_main")
  local groups, order = {}, {}

  for _, r in pairs(try(function() return HT.GetDatas() end, {}) or {}) do
    local gid = tonumber(r.DungeonGroup)
    local star = tonumber(r.StarLevel)
    local did = tonumber(r.DungeonId)
    if gid and gid > 0 and star and star > 0 and did and did > 0 then
      local g = groups[gid]
      if not g then
        g = { group = gid, levels = {}, cur = false }
        groups[gid] = g
        order[#order + 1] = gid
      end
      g.levels[star] = r
      local drow = try(function() return DT.GetRow(did, true) end, nil)
      if rowInSeason(drow, sid) then g.cur = true end
    end
  end
  table.sort(order)

  local function baseRow(g)
    return g.levels[1] or g.levels[2] or g.levels[3]
  end

  local show = {}
  if includeAll then
    for _, gid in ipairs(order) do show[gid] = true end
  else
    local anyCur = false
    for _, gid in ipairs(order) do
      if groups[gid].cur then show[gid] = true; anyCur = true end
    end
    if not anyCur then
      -- Tier 2 fallback: newest season found across groups
      local maxS, gs = nil, {}
      for _, gid in ipairs(order) do
        local set = {}
        gs[gid] = set
        for _, r in pairs(groups[gid].levels) do
          pcall(function()
            local drow = DT.GetRow(r.DungeonId, true)
            if drow and type(drow.Season) == "table" then
              for _, v in pairs(drow.Season) do
                local s = tonumber(v)
                if s then
                  set[s] = true
                  if not maxS or s > maxS then maxS = s end
                end
              end
            end
          end)
        end
      end
      if maxS then
        for _, gid in ipairs(order) do if gs[gid][maxS] then show[gid] = true end end
      else
        for _, gid in ipairs(order) do
          local b = baseRow(groups[gid])
          local d = b and try(function() return DT.GetRow(b.DungeonId, true) end, nil)
          if d and funcOn(d.FunctionID) then show[gid] = true end
        end
      end
    end
  end

  local list = {}

  -- Today's Unstable Space dungeons first (NormalHeroDungeonTableMgr + live dungeon_data list)
  pcall(function()
    local NT = tbl("NormalHeroDungeonTableMgr")
    local ddata = Z.DataMgr and Z.DataMgr.Get("dungeon_data")
    local live = ddata and type(ddata.GetDungeonList) == "function" and ddata:GetDungeonList() or nil
    local seenU = {}
    if NT and type(live) == "table" then
      for _, id in ipairs(live) do
        local nr = NT.GetRow(id, true)
        local d = nr and (includeAll or nr.SeasonId == sid) and (not seenU[id]) and DT.GetRow(id, true)
        if d then
          seenU[id] = true
          local on = funcOn(d.FunctionID)
          list[#list + 1] = {
            kind = "unstable",
            key = "u" .. tostring(id),
            dungeonId = id,
            group = 0,
            name = tostring(d.Name or ("Unstable #" .. tostring(id))),
            functionId = tonumber(d.FunctionID) or 0,
            unlocked = on,
            stars = { 0 },
            levels = { [0] = { DungeonId = id } },
          }
        end
      end
    end
  end)

  -- All Hero Dungeon groups
  for _, gid in ipairs(order) do
    if show[gid] then
      local g = groups[gid]
      local b = baseRow(g)
      local nd = b and try(function() return DT.GetRow(b.DungeonId, true) end, nil)
      if nd then
        local stars = {}
        for star = 1, 3 do
          if g.levels[star] then stars[#stars + 1] = star end
        end
        local unlocked = funcOn(nd.FunctionID) and try(function()
          return (not hvm) or (not hvm.IsUnlockDungeonId) or (hvm.IsUnlockDungeonId(b.DungeonId) == true)
        end, true)
        local masterId = g.levels[3] and tonumber(g.levels[3].DungeonId) or 0
        local masterMax = (masterId > 0 and hvm and type(hvm.GetMasterDungeonMaxDiff) == "function")
          and try(function() return tonumber(hvm.GetMasterDungeonMaxDiff(masterId)) or 0 end, 0) or 0
        list[#list + 1] = {
          kind = "hero",
          key = "g" .. tostring(gid),
          group = gid,
          dungeonId = tonumber(b.DungeonId) or 0,
          name = tostring(nd.Name or ("Hero Dungeon #" .. tostring(gid))),
          functionId = tonumber(nd.FunctionID) or 0,
          unlocked = unlocked,
          stars = stars,
          levels = g.levels,
          masterId = masterId,
          masterMax = masterMax,
          currentSeason = g.cur,
        }
      end
    end
  end

  return list
end

-- ---------------------------------------------------------------------------
-- Dynamic Raid Catalog (All Raid Groups + Difficulties + Backtrack)
-- ---------------------------------------------------------------------------

local RAID_DIFF_LABELS = { [1] = "Easy", [2] = "Hard", [3] = "Nightmare" }

local function getRaidCatalog(includeAll)
  local DT = tbl("DungeonsTableMgr")
  local RT = tbl("RaidDungeonTableMgr")
  local RB = tbl("RaidBossTableMgr")
  if not (DT and RT) then return {} end

  local sid = currentSeason()
  local groups, order, isCur = {}, {}, {}

  for _, r in pairs(try(function() return RT.GetDatas() end, {}) or {}) do
    local gid = tonumber(r.GroupId)
    local diff = tonumber(r.Difficult)
    local did = tonumber(r.DungeonId)
    if gid and gid > 0 and diff and diff > 0 and did and did > 0 then
      if not groups[gid] then
        groups[gid] = {}
        order[#order + 1] = gid
      end
      groups[gid][diff] = r
      local drow = try(function() return DT.GetRow(did, true) end, nil)
      if rowInSeason(drow, sid) then isCur[gid] = true end
    end
  end

  table.sort(order, function(a, b)
    local ka = isCur[a] and 0 or 1
    local kb = isCur[b] and 0 or 1
    if ka ~= kb then return ka < kb end
    return a < b
  end)

  local list = {}
  for _, gid in ipairs(order) do
    local g = groups[gid]
    local first = g[1] or g[2] or g[3]
    local fd = first and try(function() return DT.GetRow(first.DungeonId, true) end, nil)
    if first and fd then
      local diffs = {}
      local anyOn = false
      for d = 1, 3 do
        local rr = g[d]
        local drow = rr and try(function() return DT.GetRow(rr.DungeonId, true) end, nil)
        if rr and drow then
          local open = funcOn(drow.FunctionID) and try(function()
            if not RB or type(rr.BossId) ~= "table" then return true end
            for _, boss in ipairs(rr.BossId) do
              local br = RB.GetRow(boss, true)
              if br and Z.TimeTools and Z.TimeTools.CheckIsInTimeByTimeId(br.OpenTimerId) then
                return true
              end
            end
            return false
          end, false)
          if open then anyOn = true end
          diffs[#diffs + 1] = {
            diff = d,
            dungeonId = tonumber(rr.DungeonId) or 0,
            open = open,
            row = rr,
            drow = drow,
          }
        end
      end
      if includeAll or isCur[gid] or anyOn then
        local singleDiff = (#diffs == 1)
        for _, df in ipairs(diffs) do
          df.label = singleDiff and "Normal" or (RAID_DIFF_LABELS[df.diff] or ("Diff " .. tostring(df.diff)))
        end
        local name = (singleDiff and fd.Name and fd.Name ~= "") and tostring(fd.Name)
          or tostring(first.Name or fd.Name or ("Raid #" .. tostring(gid)))
        list[#list + 1] = {
          group = gid,
          name = name,
          diffs = diffs,
          anyOn = anyOn,
          currentSeason = isCur[gid] == true,
        }
      end
    end
  end

  return list
end

-- ---------------------------------------------------------------------------
-- Open / Switch / Direct Enter Helpers
-- ---------------------------------------------------------------------------

local function setHubStatus(msg)
  S.status = tostring(msg or "")
  activityStatus = S.status
  if hubWin and hubWin.state and hubWin.state.open then
    pcall(hubWin.Render)
  end
end

local function openHeroEntry(entry)
  if not api.IsWorldReady() then return false, "Enter the world first" end
  if not entry then return false, "No Hero Dungeon selected" end

  local dungeon, switch, go = vm("dungeon"), vm("switch"), vm("gotofunc")
  local DT = tbl("DungeonsTableMgr")
  local hd = Z.DataMgr and Z.DataMgr.Get("hero_dungeon_main_data")
  if not (dungeon and switch and go and DT and hd) then
    return false, "Dungeon VMs unavailable"
  end

  -- Close existing view first so swapping to a DIFFERENT Hero Dungeon always refreshes cleanly!
  pcall(function()
    if Z.UIMgr:IsActive("hero_dungeon_main") then Z.UIMgr:CloseView("hero_dungeon_main") end
    if Z.UIMgr:IsActive("hero_dungeon_instability_main") then Z.UIMgr:CloseView("hero_dungeon_instability_main") end
  end)

  if entry.kind == "unstable" then
    local row = DT.GetRow(entry.dungeonId, true)
    local fid = row and tonumber(row.FunctionID) or entry.functionId
    if not fid or fid <= 0 or (not switch.CheckFuncSwitch(fid)) or (not go.CheckFuncCanUse(fid, true)) then
      return false, entry.name .. " is currently unavailable"
    end
    local kind = Z.PbEnum("EFunctionType", "FunctionTypeHeroDungeonNormal")
    hd:SetScenceId(entry.dungeonId)
    hd:SetFunctionId(kind)
    if go.GoToFunc(fid) == false then return false, "Game refused to open " .. entry.name end
    setHubStatus("Opened Unstable: " .. entry.name)
    return true, "Opened " .. entry.name
  end

  local grp = dungeon.GetHeroDungeonGroup(entry.group)
  local first = grp and (grp[1] or grp[2] or grp[3])
  local row = first and DT.GetRow(first.DungeonId, true)
  local fid = row and tonumber(row.FunctionID) or entry.functionId
  if not fid or fid <= 0 or (not switch.CheckFuncSwitch(fid)) or (not go.CheckFuncCanUse(fid, true)) then
    return false, entry.name .. " is locked or unavailable right now"
  end
  local kind = assert(Z.PbEnum("EFunctionType", "FunctionTypeHeroDungeonChallenge"), "Hero dungeon type unavailable")
  hd:SetChallengeScenceId(grp)
  hd:SetFunctionId(kind)
  if go.GoToFunc(fid) == false then return false, "Game refused to open " .. entry.name end
  setHubStatus("Opened Hero Dungeon: " .. entry.name)
  return true, "Opened " .. entry.name
end

local function enterHeroDirect(entry, starLevel, solo)
  if not api.IsWorldReady() then return false, "Enter the world first" end
  if not entry then return false, "No Hero Dungeon selected" end

  local tv = vm("team")
  local inTeam = tv and try(function() return tv.CheckIsInTeam() == true end, false)
  if inTeam and tv and not try(function() return tv.GetYouIsLeader() == true end, false) then
    return false, "Only party leader can start entry"
  end
  local count = try(function()
    local td = Z.DataMgr.Get("team_data")
    local n = 0
    for _ in pairs(td.TeamInfo.members or {}) do n = n + 1 end
    return n
  end, 0)

  local DT = tbl("DungeonsTableMgr")
  local hd = Z.DataMgr.Get("hero_dungeon_main_data")
  local evm = vm("ui_enterdungeonscene")
  if not (DT and hd and evm) then return openHeroEntry(entry) end

  local playType, enterId, affix, sel, keyUuid, masterDiff = nil, nil, nil, 2, 0, 0
  if entry.kind == "unstable" then
    local id = entry.dungeonId
    local row = DT.GetRow(id, true)
    if not row then return openHeroEntry(entry) end
    if not vm("gotofunc").CheckFuncCanUse(row.FunctionID, false) then
      return false, "Not allowed here right now"
    end
    if solo then
      if row.SingleAiMode ~= 1 then return false, "No solo mode on this dungeon" end
      local srow = DT.GetRow(row.SingleModeDungeonId or 0, true) or row
      local maxC = limAt(srow.SingleModeLimitNum, 2) or 5
      if count > maxC then return false, "Party too big for solo" end
      sel = 1
    else
      local minC = limAt(row.LimitedNum, 1) or 1
      if count < minC then return false, "Needs " .. tostring(minC) .. "+ in party (or use Open Page)" end
    end
    playType = Z.PbEnum("EFunctionType", "FunctionTypeHeroDungeonNormal")
    enterId = id
    affix = try(function() return vm("hero_dungeon_main").GetAffix(id) end, nil)
    masterDiff = nil
    hd:SetScenceId(id)
    hd:SetFunctionId(playType)
  else
    local grp = vm("dungeon").GetHeroDungeonGroup(entry.group)
    local star = starLevel or 1
    local ent = grp and (grp[star] or grp[1] or grp[2] or grp[3])
    local g0 = grp and (grp[1] or grp[2] or grp[3])
    if not (ent and g0) then return openHeroEntry(entry) end
    local id = ent.DungeonId
    local row = DT.GetRow(id, true)
    local row0 = DT.GetRow(g0.DungeonId, true)
    if not (row and row0) then return openHeroEntry(entry) end
    if not vm("gotofunc").CheckFuncCanUse(row0.FunctionID, false) then
      return false, "Not allowed here right now"
    end
    local isMaster = (star == 3)
    enterId = id
    if solo then
      if isMaster then return openHeroEntry(entry) end
      if (row.SingleModeDungeonId or 0) == 0 then return false, "No solo mode on this difficulty" end
      enterId = row.SingleModeDungeonId
      local erow = DT.GetRow(enterId, true) or row
      local maxC = limAt(erow.SingleModeLimitNum, 2) or 5
      if count > maxC then return false, "Party too big for solo" end
      sel = (erow.SingleAiMode == 1) and 1 or 2
    else
      local minC = limAt(row.LimitedNum, 1) or 5
      if (row.SingleModeDungeonId or 0) ~= 0 and count < minC then
        return false, "Needs " .. tostring(minC) .. "+ in party (use Open Page to Match)"
      end
    end
    playType = Z.PbEnum("EFunctionType", "FunctionTypeHeroDungeonChallenge")
    masterDiff = isMaster and math.max(1, (entry.masterMax or 0)) or 0
    hd:SetChallengeScenceId(grp)
    hd:SetFunctionId(playType)
  end

  api.RunCoro(function()
    local tok = Z.DataMgr.Get("team_data").CancelSource:CreateToken()
    evm.AsyncCreateLevel(playType, enterId, tok, affix, nil, sel, keyUuid, masterDiff)
  end)
  if hubWin and hubWin.state and hubWin.state.open then hubWin.Close() end
  local msg = string.format("Entering %s (%s)...", entry.name, solo and "Solo" or "Party")
  setHubStatus(msg)
  return true, msg
end

local function openRaidEntry(entry, diffOverride)
  if not api.IsWorldReady() then return false, "Enter the world first" end
  if not entry then return false, "No Raid selected" end
  local raid = vm("raid")
  if not raid then return false, "Raid VM unavailable" end

  local chosenDiff = nil
  if diffOverride then
    for _, df in ipairs(entry.diffs or {}) do
      if df.diff == diffOverride then chosenDiff = df; break end
    end
  end
  if not chosenDiff then
    for _, df in ipairs(entry.diffs or {}) do
      if df.open then chosenDiff = df; break end
    end
    chosenDiff = chosenDiff or (entry.diffs and entry.diffs[1])
  end
  if not chosenDiff then return false, "No difficulty rows for " .. entry.name end

  -- Close raid_main first so swapping between different raids refreshes cleanly!
  pcall(function()
    if Z.UIMgr:IsActive("raid_main") then Z.UIMgr:CloseView("raid_main") end
  end)

  if raid:OpenRaidMainView(entry.group, chosenDiff.diff) == false then
    return false, "Game refused to open " .. entry.name
  end
  local msg = string.format("Opened Raid: %s (%s)", entry.name, chosenDiff.label)
  setHubStatus(msg)
  return true, msg
end

local function enterRaidDirect(entry, diffObj, solo)
  if not api.IsWorldReady() then return false, "Enter the world first" end
  if not (entry and diffObj) then return false, "No Raid difficulty selected" end
  local DT = tbl("DungeonsTableMgr")
  local evm = vm("ui_enterdungeonscene")
  local row = DT and DT.GetRow(diffObj.dungeonId, true)
  if not (row and evm) then return openRaidEntry(entry, diffObj.diff) end

  local tv = vm("team")
  local inTeam = tv and try(function() return tv.CheckIsInTeam() == true end, false)
  if inTeam and tv and not try(function() return tv.GetYouIsLeader() == true end, false) then
    return false, "Only party leader can start raid entry"
  end
  if not vm("gotofunc").CheckFuncCanUse(row.FunctionID, false) then
    return false, "Not allowed here right now"
  end
  local sel = 2
  if solo then
    if row.SingleAiMode ~= 1 then return false, "No solo mode on " .. diffObj.label end
    sel = 1
  elseif not inTeam then
    return openRaidEntry(entry, diffObj.diff)
  end

  local affix = try(function() return vm("hero_dungeon_main").GetAffix(diffObj.dungeonId) end, nil)
  api.RunCoro(function()
    local tok = Z.DataMgr.Get("team_data").CancelSource:CreateToken()
    evm.AsyncCreateLevel(row.FunctionID, diffObj.dungeonId, tok, affix, nil, sel, nil, nil)
  end)
  if hubWin and hubWin.state and hubWin.state.open then hubWin.Close() end
  local msg = string.format("Entering Raid %s (%s · %s)...", entry.name, diffObj.label, solo and "Solo" or "Party")
  setHubStatus(msg)
  return true, msg
end

local function openWorldBoss()
  if not api.IsWorldReady() then return false, "Enter the world first" end
  local go, id = vm("gotofunc"), E and E.FunctionID and E.FunctionID.WorldBoss
  if not id or not go or not go.CheckFuncCanUse(id, true) then
    return false, "World Boss is unavailable for this character"
  end
  if go.GoToFunc(id) == false then return false, "Game refused to open World Boss" end
  setHubStatus("Opened World Boss")
  return true, "Opened World Boss"
end

-- ---------------------------------------------------------------------------
-- Fast Confirm / Auto-Ready Queue Watcher
-- ---------------------------------------------------------------------------

local function acceptPendingEntry()
  pcall(function()
    if not (Z and Z.UIMgr) then return end
    if Z.UIMgr:IsActive("team_enter") then
      local tvm = Z.VMMgr.GetVM("team_enter")
      if tvm and type(tvm.AsyncReplyJoinActivity) == "function" then
        api.RunCoro(function()
          local cs = Z.CancelSource.Rent()
          pcall(tvm.AsyncReplyJoinActivity, true, cs:CreateToken())
          cs:Recycle()
        end)
        autoAcceptedCount = autoAcceptedCount + 1
      end
    end
  end)
end

-- ---------------------------------------------------------------------------
-- Floating Dungeon & Raid Switcher Window
-- ---------------------------------------------------------------------------

local function paintHubWindow(W, root, x, y, w, h)
  local draw = W.draw
  local left = draw.Api().left
  local center = draw.Api().center
  local C_CARD   = draw.Color(0.094, 0.106, 0.135, 0.98)
  local C_CARD2  = draw.Color(0.130, 0.148, 0.190, 0.98)
  local C_BORDER = draw.Color(0.200, 0.228, 0.290, 1.00)
  local C_BLUE   = draw.Color(0.180, 0.455, 0.880, 1.00)
  local C_TEAL   = draw.Color(0.110, 0.560, 0.440, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)
  local C_WARN   = draw.Color(0.980, 0.740, 0.340, 1.00)

  local showAll = api.GetConfig("show_all_seasons", false) == true
  local autoReady = api.GetConfig("auto_accept_queue", false) == true

  -- Top Tab Bar + Quick Toggles
  local tabs = {
    { id = "hero", label = "Hero Dungeons" },
    { id = "raid", label = "Raids" },
    { id = "boss", label = "World Boss" },
  }
  local tw = 114
  for i, tb in ipairs(tabs) do
    local active = (S.tab == tb.id)
    draw.Button(root, x + (i - 1) * (tw + 6), y, tw, 30, tb.label, function()
      S.tab = tb.id
      W.Render()
    end, { size = 12, background = active and C_BLUE or C_CARD2, textColor = C_TEXT })
  end

  draw.Button(root, x + w - 216, y, 104, 30, showAll and "All: ON" or "Season Only", function()
    api.SetConfig("show_all_seasons", not showAll)
    S.heroPage = 1; S.raidPage = 1
    W.Render()
  end, { size = 11, background = showAll and C_TEAL or C_CARD2, textColor = C_TEXT })

  draw.Button(root, x + w - 106, y, 106, 30, autoReady and "Auto-Ready ON" or "Auto-Ready", function()
    api.SetConfig("auto_accept_queue", not autoReady)
    W.Render()
  end, { size = 11, background = autoReady and C_TEAL or C_CARD2, textColor = C_TEXT })

  local bodyY = y + 38
  local listH = math.max(160, h - 74)
  draw.Box(root, x, bodyY, w, listH, C_BORDER)
  draw.Box(root, x + 1, bodyY + 1, w - 2, listH - 2, C_CARD)

  if S.tab == "boss" then
    draw.Text(root, x + 16, bodyY + 18, w - 32, 24, "World Boss Activity", 15, C_TEXT, left)
    draw.Text(root, x + 16, bodyY + 46, w - 32, 24, "Jump directly to the World Boss activity page from anywhere.", 12, C_MUTED, left)
    draw.Button(root, x + 16, bodyY + 86, 180, 34, "Open World Boss", function()
      local _, msg = openWorldBoss()
      setHubStatus(msg)
    end, { size = 13, background = C_BLUE, textColor = C_TEXT })
  elseif S.tab == "hero" then
    local items = getHeroCatalog(showAll)
    local rowH = 52
    local cap = math.max(1, math.floor((listH - 44) / (rowH + 6)))
    local pages = math.max(1, math.ceil(#items / cap))
    S.heroPage = math.max(1, math.min(S.heroPage, pages))
    local first = (S.heroPage - 1) * cap + 1
    local last = math.min(#items, first + cap - 1)

    if #items == 0 then
      draw.Text(root, x + 16, bodyY + 20, w - 32, 26, "No Hero Dungeons found. Try toggling 'All: ON' or entering the world.", 12, C_WARN, left)
    end

    for i = first, last do
      local item = items[i]
      local ry = bodyY + 10 + (i - first) * (rowH + 6)
      local isSel = (S.heroIdx == i)
      draw.Box(root, x + 8, ry, w - 16, rowH, isSel and C_CARD2 or draw.Color(0.112, 0.126, 0.160, 0.96))
      if isSel then draw.Box(root, x + 8, ry, 3, rowH, C_BLUE) end

      local tag = item.kind == "unstable" and "[Unstable] " or ""
      local sub = item.kind == "unstable" and "Daily Unstable Space"
        or string.format("Group #%d · %s", item.group, item.unlocked and "Unlocked" or "Locked")
      draw.Text(root, x + 18, ry + 6, w - 260, 22, tag .. item.name, 13, C_TEXT, left)
      draw.Text(root, x + 18, ry + 28, w - 260, 18, sub, 11, item.unlocked and C_OK or C_MUTED, left)

      draw.Button(root, x + w - 236, ry + 11, 74, 30, "Open", function()
        S.heroIdx = i
        local _, msg = openHeroEntry(item)
        setHubStatus(msg)
      end, { size = 11, background = C_BLUE, textColor = C_TEXT })

      draw.Button(root, x + w - 156, ry + 11, 68, 30, "Solo", function()
        S.heroIdx = i
        local _, msg = enterHeroDirect(item, 1, true)
        setHubStatus(msg)
      end, { size = 11, background = C_TEAL, textColor = C_TEXT })

      draw.Button(root, x + w - 82, ry + 11, 68, 30, "Party", function()
        S.heroIdx = i
        local _, msg = enterHeroDirect(item, 2, false)
        setHubStatus(msg)
      end, { size = 11, background = C_CARD2, textColor = C_TEXT })
    end

    -- Pagination footer
    local fy = bodyY + listH - 34
    draw.Text(root, x + 12, fy, 200, 26, string.format("%d Hero Dungeons · Page %d/%d", #items, S.heroPage, pages), 11, C_MUTED, left)
    if pages > 1 then
      draw.Button(root, x + w - 148, fy, 64, 24, "Prev", function() S.heroPage = S.heroPage - 1; W.Render() end, { size = 11, disabled = S.heroPage <= 1 })
      draw.Button(root, x + w - 78, fy, 64, 24, "Next", function() S.heroPage = S.heroPage + 1; W.Render() end, { size = 11, disabled = S.heroPage >= pages })
    end
  else
    -- Raids tab: every Raid group + difficulty buttons (Easy / Hard / Nightmare)
    local items = getRaidCatalog(showAll)
    local rowH = 60
    local cap = math.max(1, math.floor((listH - 44) / (rowH + 6)))
    local pages = math.max(1, math.ceil(#items / cap))
    S.raidPage = math.max(1, math.min(S.raidPage, pages))
    local first = (S.raidPage - 1) * cap + 1
    local last = math.min(#items, first + cap - 1)

    if #items == 0 then
      draw.Text(root, x + 16, bodyY + 20, w - 32, 26, "No Raids found. Try toggling 'All: ON' or entering the world.", 12, C_WARN, left)
    end

    for i = first, last do
      local item = items[i]
      local ry = bodyY + 10 + (i - first) * (rowH + 6)
      local isSel = (S.raidIdx == i)
      draw.Box(root, x + 8, ry, w - 16, rowH, isSel and C_CARD2 or draw.Color(0.112, 0.126, 0.160, 0.96))
      if isSel then draw.Box(root, x + 8, ry, 3, rowH, C_BLUE) end

      draw.Text(root, x + 18, ry + 6, w - 300, 22, item.name, 13, C_TEXT, left)
      draw.Text(root, x + 18, ry + 30, w - 300, 18,
        string.format("Raid Group #%d · %s", item.group, item.anyOn and "Open" or "Closed / Off-schedule"),
        11, item.anyOn and C_OK or C_MUTED, left)

      -- Render 1 button per difficulty (Easy / Hard / Nightmare / Normal) to open that exact Raid + difficulty!
      local bx = x + w - 14
      for di = #item.diffs, 1, -1 do
        local df = item.diffs[di]
        local bw = 82
        bx = bx - bw
        draw.Button(root, bx, ry + 15, bw, 30, df.label, function()
          S.raidIdx = i
          S.raidDiff = df.diff
          local _, msg = openRaidEntry(item, df.diff)
          setHubStatus(msg)
        end, { size = 11, background = df.open and C_BLUE or C_CARD2, textColor = C_TEXT })
        bx = bx - 6
      end
    end

    local fy = bodyY + listH - 34
    draw.Text(root, x + 12, fy, 220, 26, string.format("%d Raids · Page %d/%d", #items, S.raidPage, pages), 11, C_MUTED, left)
    if pages > 1 then
      draw.Button(root, x + w - 148, fy, 64, 24, "Prev", function() S.raidPage = S.raidPage - 1; W.Render() end, { size = 11, disabled = S.raidPage <= 1 })
      draw.Button(root, x + w - 78, fy, 64, 24, "Next", function() S.raidPage = S.raidPage + 1; W.Render() end, { size = 11, disabled = S.raidPage >= pages })
    end
  end

  -- Bottom Status Bar
  draw.Text(root, x + 4, y + h - 24, w - 8, 22, S.status, 11, C_MUTED, left)
end

local function openHubWindow(tab)
  if tab then S.tab = tab end
  if not uiWindow then
    return false, "Window library unavailable — use F1 quick-cycle actions below"
  end
  if not hubWin or (hubWin.IsDisposed and hubWin.IsDisposed()) then
    hubWin = uiWindow.New("StarForgeDungeonHub", "__STARFORGE_DUNGEON_HUB_WIN", paintHubWindow)
    hubWin.title = "Dungeon & Raid Hub"
    hubWin.ResumeParentOnClose = false
    hubWin.Measure = function() return 620, 480 end
    hubWin.ResizeLimits = { min_width = 520, min_height = 380 }
  end
  hubWin.Open()
  return true, "Opened Dungeon & Raid Hub"
end

-- ---------------------------------------------------------------------------
-- Quick-cycle helpers for F1 -> Plugins -> Dungeon Hub
-- ---------------------------------------------------------------------------

local function cycleHero(delta)
  local items = getHeroCatalog(api.GetConfig("show_all_seasons", false))
  if #items == 0 then return false, "No Hero Dungeons available" end
  S.heroIdx = ((S.heroIdx - 1 + delta) % #items) + 1
  local it = items[S.heroIdx]
  local msg = string.format("Selected Hero [%d/%d]: %s", S.heroIdx, #items, it.name)
  setHubStatus(msg)
  return true, msg
end

local function openSelectedHero()
  local items = getHeroCatalog(api.GetConfig("show_all_seasons", false))
  if #items == 0 then return false, "No Hero Dungeons available" end
  S.heroIdx = math.max(1, math.min(S.heroIdx, #items))
  return openHeroEntry(items[S.heroIdx])
end

local function cycleRaid(delta)
  local items = getRaidCatalog(api.GetConfig("show_all_seasons", false))
  if #items == 0 then return false, "No Raids available" end
  S.raidIdx = ((S.raidIdx - 1 + delta) % #items) + 1
  local it = items[S.raidIdx]
  local msg = string.format("Selected Raid [%d/%d]: %s (%s)", S.raidIdx, #items, it.name, RAID_DIFF_LABELS[S.raidDiff] or "Easy")
  setHubStatus(msg)
  return true, msg
end

local function cycleRaidDiff()
  S.raidDiff = (S.raidDiff % 3) + 1
  local msg = "Selected Raid Difficulty: " .. (RAID_DIFF_LABELS[S.raidDiff] or tostring(S.raidDiff))
  setHubStatus(msg)
  return true, msg
end

local function openSelectedRaid()
  local items = getRaidCatalog(api.GetConfig("show_all_seasons", false))
  if #items == 0 then return false, "No Raids available" end
  S.raidIdx = math.max(1, math.min(S.raidIdx, #items))
  return openRaidEntry(items[S.raidIdx], S.raidDiff)
end

-- ---------------------------------------------------------------------------
-- Plugin Lifecycle
-- ---------------------------------------------------------------------------

function Plugin.OnLoad(a)
  api = a

  api.Every(0.5, function()
    if not api.IsWorldReady() then return end
    if api.GetConfig("auto_accept_queue", false) then
      acceptPendingEntry()
    end
  end)

  api.OnCleanup(function()
    if hubWin then
      pcall(hubWin.Destroy)
      hubWin = nil
    end
  end)

  api.RegisterAction("Open Dungeon & Raid Hub", function()
    local _, msg = openHubWindow("hero")
    return msg
  end, "dungeon_hub.open")

  api.RegisterAction("Open Raid Switcher", function()
    local _, msg = openHubWindow("raid")
    return msg
  end, "dungeon_hub.open_raids")

  api.RegisterAction("Prev Hero Dungeon", function()
    local _, msg = cycleHero(-1)
    return msg
  end)

  api.RegisterAction("Next Hero Dungeon", function()
    local _, msg = cycleHero(1)
    return msg
  end)

  api.RegisterAction("Open Selected Hero Dungeon", function()
    local _, msg = openSelectedHero()
    return msg
  end, "dungeon_hub.hero_open")

  api.RegisterAction("Prev Raid", function()
    local _, msg = cycleRaid(-1)
    return msg
  end)

  api.RegisterAction("Next Raid", function()
    local _, msg = cycleRaid(1)
    return msg
  end)

  api.RegisterAction("Cycle Raid Difficulty", function()
    local _, msg = cycleRaidDiff()
    return msg
  end)

  api.RegisterAction("Open Selected Raid", function()
    local _, msg = openSelectedRaid()
    return msg
  end, "dungeon_hub.raid_open")

  api.RegisterAction("World Boss", function()
    local _, msg = openWorldBoss()
    return msg
  end, "dungeon_hub.world_boss")

  api.RegisterAction("Toggle Auto-Ready", function()
    local nxt = not api.GetConfig("auto_accept_queue", false)
    local saved, why = api.SetConfig("auto_accept_queue", nxt)
    if saved == false then return false, why end
    activityStatus = nil
    requestSerial = requestSerial + 1
    return "Auto-Ready Queue: " .. (nxt and "ON" or "OFF")
  end, "dungeon_hub.auto_ready")

  api.SetStatusProvider(function()
    if activityStatus then return activityStatus end
    return string.format("Auto-Ready: %s | Accepted: %d",
      api.GetConfig("auto_accept_queue", false) and "ON" or "OFF",
      autoAcceptedCount)
  end)
end

function Plugin.OnUnload()
  if hubWin then
    pcall(hubWin.Destroy)
    hubWin = nil
  end
end

return Plugin
