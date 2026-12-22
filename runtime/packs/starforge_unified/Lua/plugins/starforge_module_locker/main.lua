-- StarForge Smart Module Auto-Locker & 6/6/6+ Combo Solver v3.1.0 (`starforge_module_locker`)
-- Endgame DPSDayo / ZDPS-style 4-slot Power Module combo optimizer + real bag bulk locker:
--   * Strictly EXCLUDES all 9 dead affixes from combo & future math:
--       Healing Boost, Healing Enhance, Resistance, Armor, Life Condense,
--       First Aid, Final Protection, Life Steal, and Agile (EXCEPT Agile +10!)
--   * ALWAYS protects (Must-Keep, never bulk-unlocked):
--       Equipped (`modSlots`), `Life Wave +10`, `DMG Stack +10`, `Team Luck +10`, and `Agile +10`
--   * Exact 4-Slot Branch-and-Bound Core-Gated Combo Solver:
--       - Every `6/6/6/6` combo MUST include at least `Life Wave Lv.6 (20+)` OR `DMG Stack Lv.6 (20+)`
--       - Every `6/6/6/5` combo MUST include BOTH `Life Wave` & `DMG Stack` (at least one Lv.6 + one Lv.5+)
--       - Every `6/6/6`   combo MUST include BOTH `Life Wave Lv.6 (20+)` AND `DMG Stack Lv.6 (20+)`
--   * High-Value Pareto-Pruned Future Candidates:
--       Dual `Life Wave + DMG Stack` pieces, high `Life Wave / DMG Stack / Team Luck` (>= +7 with useful stats),
--       non-dominated `+10` useful DPS affixes, Dual useful >= 16, Triple useful >= 17.
--   * Bulk locks/unlocks directly in your real bag via BPSR's native 25-item batch RPC:
--       `require("zproxy.world_proxy").LockItem(lockUuids, unlockUuids, freshToken)`

local Plugin = {}
local api = nil

local okWin, uiWindow = pcall(require, "ext.ui.window")
if not okWin then uiWindow = nil end

local scanWin = nil
local MOD_PACKAGE_KEY = 5 -- E.BackPackItemPackageType.Mod
local BATCH_CHUNK_SIZE = 25

local SPECIAL_KEYWORDS = {
  life_wave = { "life wave", "lifewave", "生命波动", "生命之波" },
  dmg_stack = { "dmg stack", "damage stack", "dmgstack", "伤害叠加", "增伤叠加" },
  team_luck = { "team luck", "teamluck", "team crit", "团队幸运", "队伍幸运" },
  agile     = { "agile", "灵动", "迅捷", "敏捷移动" },
}

-- Strictly blacklisted dead/defensive/healing affixes (0 value in ALL combo & future math!)
local IGNORED_AFFIX_KEYWORDS = {
  "healing boost", "healingboost", "治疗加成", "治疗提升",
  "healing enhance", "healingenhance", "治疗强化", "治疗增强",
  "resistance", "抗性", "元素抗性",
  "armor", "护甲", "防御",
  "life condense", "lifecondense", "生命凝聚",
  "first aid", "firstaid", "急救",
  "final protection", "finalprotection", "终极防护", "最终防护", "绝境防护",
  "life steal", "lifesteal", "生命偷取", "吸血",
  "agile", "灵动", "迅捷",
}

local S = {
  tab = "all", -- "all" | "must" | "combo" | "future" | "trash"
  page = 1,
  modules = {},
  stats = {
    total = 0, keep = 0, trash = 0,
    must = 0, combo = 0, future = 0,
    c6666 = 0, c6665 = 0, c666 = 0,
    needLock = 0, needLockMust = 0, needUnlock = 0, equipped = 0,
  },
  bestComboSummary = "",
  topCombos = {},
  solveMs = 0,
  busy = false,
  cancelRequested = false,
  status = "Click 'Scan Bag' to run the endgame 6/6/6+ (LW/DMG) module solver.",
  lastScanAt = 0,
}

-- ---------------------------------------------------------------------------
-- Safe Table & Effect Name Lookups (Cached O(1))
-- ---------------------------------------------------------------------------

local effectNameCache = {}
local modRowCache = {}

local function getModTableRow(configId)
  if not configId or configId <= 0 then return nil end
  if modRowCache[configId] ~= nil then return modRowCache[configId] or nil end
  local row = nil
  pcall(function()
    local tbl = Z and Z.TableMgr and Z.TableMgr.GetTable("ModTableMgr")
    if tbl and type(tbl.GetRow) == "function" then
      row = tbl.GetRow(configId, true)
    end
  end)
  modRowCache[configId] = row or false
  return row
end

local function getItemTableRow(configId)
  local row = nil
  pcall(function()
    local tbl = Z and Z.TableMgr and Z.TableMgr.GetTable("ItemTableMgr")
    if tbl and type(tbl.GetRow) == "function" then
      row = tbl.GetRow(configId, true)
    end
  end)
  return row
end

local function lookupEffectName(effectId)
  local eid = tonumber(effectId)
  if not eid or eid <= 0 then return "Effect #" .. tostring(effectId) end
  if effectNameCache[eid] then return effectNameCache[eid] end

  local found = nil
  pcall(function()
    local t1 = Z and Z.TableMgr and Z.TableMgr.GetTable("ModEffectTableMgr")
    if t1 then
      if type(t1.GetRow) == "function" then
        local r = t1.GetRow(eid, true)
        if r and (r.EffectName or r.Name) and tostring(r.EffectName or r.Name) ~= "" then
          found = tostring(r.EffectName or r.Name)
        end
      end
      if not found and type(t1.GetDatas) == "function" then
        for _, r in pairs(t1.GetDatas() or {}) do
          local rid = tonumber(r.EffectID or r.EffectId or r.Id)
          local nm = r.EffectName or r.Name
          if rid and nm and tostring(nm) ~= "" and not effectNameCache[rid] then
            effectNameCache[rid] = tostring(nm)
          end
        end
        found = effectNameCache[eid]
      end
    end
  end)

  if not found then
    pcall(function()
      local t2 = Z and Z.TableMgr and Z.TableMgr.GetTable("ModLinkEffectTableMgr")
      if t2 and type(t2.GetRow) == "function" then
        local r = t2.GetRow(eid, true)
        if r and (r.EffectName or r.Name) and tostring(r.EffectName or r.Name) ~= "" then
          found = tostring(r.EffectName or r.Name)
        end
      end
    end)
  end

  found = found or ("Effect #" .. tostring(eid))
  effectNameCache[eid] = found
  return found
end

local function matchesAny(str, keywords)
  local low = tostring(str or ""):lower()
  for _, kw in ipairs(keywords) do
    if low:find(kw, 1, true) then return true end
  end
  return false
end

local function getModPackageType()
  local ok, v = pcall(function()
    return E and E.BackPackItemPackageType and E.BackPackItemPackageType.Mod
  end)
  if ok and tonumber(v) then return tonumber(v) end
  return MOD_PACKAGE_KEY
end

local function getBagItemsMap()
  local pkgType = getModPackageType()
  local cs = Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize
  if not cs then return nil end
  local pkg = cs.itemPackage and cs.itemPackage.packages and cs.itemPackage.packages[pkgType]
  return pkg and pkg.items or nil
end

local function isItemLockedSafe(uuid, itemObj)
  local locked = false
  local pkgType = getModPackageType()
  pcall(function()
    local lvm = Z and Z.VMMgr and Z.VMMgr.GetVM("item_lock")
    if lvm and type(lvm.IsItemLocked) == "function" then
      locked = lvm.IsItemLocked(uuid, pkgType) == true
      return
    end
    if itemObj and itemObj.isLock == true then locked = true end
  end)
  return locked
end

local function readEquippedModuleSet()
  local eq = {}
  pcall(function()
    local slots = Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize
      and Z.ContainerMgr.CharSerialize.mod and Z.ContainerMgr.CharSerialize.mod.modSlots
    if type(slots) == "table" then
      for _, uid in pairs(slots) do
        local k = tostring(uid)
        if k ~= "" and k ~= "0" then eq[k] = true end
      end
    end
  end)
  return eq
end

-- ---------------------------------------------------------------------------
-- Live Inventory Reader (Separates Useful Affixes vs Blacklisted Dead Affixes)
-- ---------------------------------------------------------------------------

local function readModuleParts(item, uuid, modInfosMap)
  local parts = {}
  local partIds = nil
  pcall(function()
    if item.modNewAttr and item.modNewAttr.modParts then
      partIds = item.modNewAttr.modParts
    end
  end)
  if type(partIds) ~= "table" then return parts end

  local levelMap = nil
  pcall(function()
    if item.modPartLevel and type(item.modPartLevel.levels) == "table" then
      levelMap = item.modPartLevel.levels
    end
  end)
  local initLinks = nil
  pcall(function()
    if type(modInfosMap) == "table" and modInfosMap[uuid] and type(modInfosMap[uuid].initLinkNums) == "table" then
      initLinks = modInfosMap[uuid].initLinkNums
    end
  end)

  for idx, eid in ipairs(partIds) do
    local idNum = tonumber(eid) or 0
    if idNum > 0 then
      local lv = 0
      if type(levelMap) == "table" and tonumber(levelMap[idNum]) then
        lv = math.floor(tonumber(levelMap[idNum]))
      elseif type(initLinks) == "table" and tonumber(initLinks[idx]) then
        lv = math.floor(tonumber(initLinks[idx]))
      end
      local ename = lookupEffectName(idNum)
      local isLW = matchesAny(ename, SPECIAL_KEYWORDS.life_wave)
      local isDS = matchesAny(ename, SPECIAL_KEYWORDS.dmg_stack)
      local isTL = matchesAny(ename, SPECIAL_KEYWORDS.team_luck)
      local isAg = matchesAny(ename, SPECIAL_KEYWORDS.agile)
      local isIgnored = (not isLW) and (not isDS) and (not isTL) and matchesAny(ename, IGNORED_AFFIX_KEYWORDS)
      parts[#parts + 1] = {
        id = idNum,
        name = ename,
        level = lv,
        isLifeWave = isLW,
        isDmgStack = isDS,
        isTeamLuck = isTL,
        isAgile = isAg,
        isIgnored = isIgnored,
      }
    end
  end
  return parts
end

local function readAllModulesFromBag()
  local out = {}
  local equipped = readEquippedModuleSet()
  local cs = Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize
  if not cs then return out, "Character inventory not loaded yet." end

  local items = getBagItemsMap()
  if type(items) ~= "table" then
    return out, "Module bag is empty or unavailable."
  end
  local modInfos = cs.mod and cs.mod.modInfos

  for k, item in pairs(items) do
    if type(item) == "table" then
      local uuid = item.uuid or k
      local parts = readModuleParts(item, uuid, modInfos)
      if #parts > 0 then
        local cfgId = tonumber(item.configId) or 0
        local itemRow = getItemTableRow(cfgId)
        local modRow = getModTableRow(cfgId)
        local quality = tonumber(item.quality) or (itemRow and tonumber(itemRow.Quality)) or 0
        local name = (itemRow and itemRow.Name and tostring(itemRow.Name) ~= "" and tostring(itemRow.Name))
          or ("Module #" .. tostring(cfgId))
        local modType = modRow and tonumber(modRow.ModType) or 0

        local totalLink = 0
        local usefulParts = {}
        local usefulMap = {}
        local usefulTotal, usefulMax = 0, 0
        local lwLv, dsLv, tlLv, agLv = 0, 0, 0, 0

        for _, p in ipairs(parts) do
          local lv = p.level or 0
          totalLink = totalLink + lv
          if p.isLifeWave then lwLv = lwLv + lv end
          if p.isDmgStack then dsLv = dsLv + lv end
          if p.isTeamLuck then tlLv = tlLv + lv end
          if p.isAgile then agLv = agLv + lv end
          if not p.isIgnored and lv > 0 then
            usefulParts[#usefulParts + 1] = p
            usefulMap[p.id] = (usefulMap[p.id] or 0) + lv
            usefulTotal = usefulTotal + lv
            if lv > usefulMax then usefulMax = lv end
          end
        end

        out[#out + 1] = {
          uuid = uuid,
          uuidStr = tostring(uuid),
          configId = cfgId,
          name = name,
          quality = quality,
          modType = modType,
          parts = parts,
          partCount = #parts,
          totalLink = totalLink,
          usefulParts = usefulParts,
          usefulMap = usefulMap,
          usefulCount = #usefulParts,
          usefulTotal = usefulTotal,
          usefulMax = usefulMax,
          lwLv = lwLv,
          dsLv = dsLv,
          tlLv = tlLv,
          agLv = agLv,
          hasLW10 = (lwLv >= 10),
          hasDS10 = (dsLv >= 10),
          hasTL10 = (tlLv >= 10),
          hasAgile10 = (agLv >= 10),
          equipped = equipped[tostring(uuid)] == true,
          locked = isItemLockedSafe(uuid, item),
          keep = false,
          tier = "trash",       -- "must" | "combo" | "future" | "trash"
          comboRank = 0,        -- 3 = 6/6/6/6, 2 = 6/6/6/5, 1 = 6/6/6
          comboLabel = nil,
          reason = "",
        }
      end
    end
  end

  return out, nil
end

-- ---------------------------------------------------------------------------
-- Exact 5-Slot Core-Indexed 6/6/6 -> 6/6/6/5 -> 6/6/6/6 Combo Solver
--   BPSR has 5 equipped Power Module slots (modSlots[1..5])!
--   * 6/6/6/6: c20 >= 4 AND (Life Wave >= 20 OR DMG Stack >= 20)
--   * 6/6/6/5: c20 >= 3 AND c16 >= 4 AND (Life Wave >= 20 OR DMG Stack >= 20)
--   * 6/6/6:   c20 >= 3 AND Life Wave >= 20 AND DMG Stack >= 20
-- ---------------------------------------------------------------------------

local function dominatesUseful(b, a)
  if b.usefulTotal < a.usefulTotal or b.usefulCount < a.usefulCount then return false end
  for eid, lvA in pairs(a.usefulMap) do
    if (b.usefulMap[eid] or 0) < lvA then return false end
  end
  if b.usefulTotal == a.usefulTotal and b.usefulCount == a.usefulCount then
    if b.quality ~= a.quality then return b.quality > a.quality end
    return b.uuidStr < a.uuidStr
  end
  return true
end

local function solveEndgameCombos(list, requireCore)
  local t0 = os.clock()
  local BUDGET_SEC = 0.35

  local eidToIdx = {}
  local idxToName = {}
  local K = 0
  local allUseful = {}

  for _, m in ipairs(list) do
    if m.usefulTotal > 0 then
      local vec, ids, vals = {}, {}, {}
      for eid, lv in pairs(m.usefulMap) do
        local idx = eidToIdx[eid]
        if not idx then
          K = K + 1
          eidToIdx[eid] = K
          idxToName[K] = lookupEffectName(eid)
          idx = K
        end
        vec[idx] = lv
        ids[#ids + 1] = idx
        vals[#vals + 1] = lv
      end
      m._vec = vec
      m._ids = ids
      m._vals = vals
      m._len = #ids
      allUseful[#allUseful + 1] = m
    end
  end

  if #allUseful < 5 or K < 3 then
    return 0, "", {}, (os.clock() - t0) * 1000.0
  end

  table.sort(allUseful, function(a, b)
    if a.usefulTotal ~= b.usefulTotal then return a.usefulTotal > b.usefulTotal end
    if a.usefulMax ~= b.usefulMax then return a.usefulMax > b.usefulMax end
    return a.uuidStr < b.uuidStr
  end)

  local lwMods, dsMods = {}, {}
  for _, m in ipairs(allUseful) do
    if m.lwLv > 0 then lwMods[#lwMods + 1] = m end
    if m.dsLv > 0 then dsMods[#dsMods + 1] = m end
  end

  local acc = {}
  for idx = 1, K do acc[idx] = 0 end

  local globalBestRank = 0
  local globalBestSummary = ""
  local topCombos = {}
  local seenComboSig = {}

  local function formatActiveAffixes(tierName)
    local lv6, lv5 = {}, {}
    for idx = 1, K do
      local v = acc[idx]
      if v >= 20 then lv6[#lv6 + 1] = idxToName[idx]
      elseif v >= 16 then lv5[#lv5 + 1] = idxToName[idx] end
    end
    table.sort(lv6)
    table.sort(lv5)
    local s = tierName .. " (" .. table.concat(lv6, " / ")
    if #lv5 > 0 then s = s .. " + Lv5:" .. table.concat(lv5, "/") end
    return s .. ")"
  end

  local function recordCombo5(m1, m2, m3, m4, m5, r, tierName)
    local label = formatActiveAffixes(tierName)
    if r > globalBestRank then
      globalBestRank = r
      globalBestSummary = label
    end
    if not seenComboSig[label] and #topCombos < 30 then
      seenComboSig[label] = true
      topCombos[#topCombos + 1] = {
        rank = r,
        tier = tierName,
        label = label,
        mods = { m1, m2, m3, m4, m5 },
      }
    end
    for _, xm in ipairs({ m1, m2, m3, m4, m5 }) do
      if r > xm.comboRank then
        xm.comboRank = r
        xm.comboLabel = label
      end
    end
  end

  local function addModAcc(m, sign)
    local ids, vals, len = m._ids, m._vals, m._len
    if sign > 0 then
      for t = 1, len do local k = ids[t]; acc[k] = acc[k] + vals[t] end
    else
      for t = 1, len do local k = ids[t]; acc[k] = acc[k] - vals[t] end
    end
  end

  local function evalAcc5(m1, m2, m3, m4, m5, minRank, needBothCore)
    local c20, c16 = 0, 0
    for idx = 1, K do
      local v = acc[idx]
      if v >= 20 then c20 = c20 + 1; c16 = c16 + 1
      elseif v >= 16 then c16 = c16 + 1 end
    end
    if c20 < 3 then return 0 end

    local lwS = m1.lwLv + m2.lwLv + m3.lwLv + m4.lwLv + m5.lwLv
    local dsS = m1.dsLv + m2.dsLv + m3.dsLv + m4.dsLv + m5.dsLv

    local r, tierName = 0, nil
    if c20 >= 4 and ((not requireCore) or lwS >= 20 or dsS >= 20) then
      r, tierName = 3, "6/6/6/6"
    elseif c20 >= 3 and c16 >= 4 and ((not requireCore) or (not needBothCore and (lwS >= 20 or dsS >= 20)) or (lwS >= 20 and dsS >= 16) or (dsS >= 20 and lwS >= 16)) then
      r, tierName = 2, "6/6/6/5"
    elseif c20 >= 3 and ((not requireCore) or (lwS >= 20 and dsS >= 20)) then
      r, tierName = 1, "6/6/6"
    end

    if r >= minRank and r > 0 then
      recordCombo5(m1, m2, m3, m4, m5, r, tierName)
    end
    return r
  end

  -- Build core-2 pairs summing >= 20 (LW>=20 and DS>=20)
  local lwPairs, dsPairs = {}, {}
  for i = 1, #lwMods - 1 do
    for j = i + 1, #lwMods do
      if lwMods[i].lwLv + lwMods[j].lwLv >= 20 then
        lwPairs[#lwPairs + 1] = { lwMods[i], lwMods[j] }
      end
    end
  end
  for i = 1, #dsMods - 1 do
    for j = i + 1, #dsMods do
      if dsMods[i].dsLv + dsMods[j].dsLv >= 20 then
        dsPairs[#dsPairs + 1] = { dsMods[i], dsMods[j] }
      end
    end
  end

  -- Top high-firepower pool for filling remaining slots (Pareto-pruned to <= 90)
  local topPool = {}
  for i = 1, math.min(#allUseful, 180) do
    local m = allUseful[i]
    if m.usefulTotal < 14 then break end
    local dom = 0
    for j = 1, #topPool do
      if dominatesUseful(topPool[j], m) then
        dom = dom + 1
        if dom >= 5 then break end
      end
    end
    if dom < 5 then
      topPool[#topPool + 1] = m
      if #topPool >= 85 then break end
    end
  end
  local NP = #topPool

  -- PASS 1: Exact 5-slot 6/6/6+ with BOTH LW Lv.6 (20+) AND DMG Stack Lv.6 (20+)
  -- (2 LW>=20 + 2 DS>=20 + 1 ANY, 3 LW>=20 + 2 DS>=20, 2 LW>=20 + 3 DS>=20)
  for _, lp in ipairs(lwPairs) do
    local la, lb = lp[1], lp[2]
    addModAcc(la, 1); addModAcc(lb, 1)
    for _, dp in ipairs(dsPairs) do
      local da, db = dp[1], dp[2]
      if da ~= la and da ~= lb and db ~= la and db ~= lb then
        addModAcc(da, 1); addModAcc(db, 1)
        for i = 1, math.min(#allUseful, 260) do
          local e = allUseful[i]
          if e ~= la and e ~= lb and e ~= da and e ~= db then
            addModAcc(e, 1)
            evalAcc5(la, lb, da, db, e, 1, true)
            addModAcc(e, -1)
          end
        end
        addModAcc(da, -1); addModAcc(db, -1)
      end
    end
    addModAcc(la, -1); addModAcc(lb, -1)
  end

  -- 3 LW>=20 + 2 DS>=20 (if dsPairs non-empty)
  if #dsPairs > 0 and (os.clock() - t0) < BUDGET_SEC then
    local nLw = math.min(#lwMods, 24)
    for i = 1, nLw - 2 do
      local a = lwMods[i]; addModAcc(a, 1)
      for j = i + 1, nLw - 1 do
        local b = lwMods[j]; addModAcc(b, 1)
        for k = j + 1, nLw do
          local c = lwMods[k]
          if a.lwLv + b.lwLv + c.lwLv >= 20 then
            addModAcc(c, 1)
            for _, dp in ipairs(dsPairs) do
              local da, db = dp[1], dp[2]
              if da ~= a and da ~= b and da ~= c and db ~= a and db ~= b and db ~= c then
                addModAcc(da, 1); addModAcc(db, 1)
                evalAcc5(a, b, c, da, db, 1, true)
                addModAcc(da, -1); addModAcc(db, -1)
              end
            end
            addModAcc(c, -1)
          end
        end
        addModAcc(b, -1)
      end
      addModAcc(a, -1)
      if (os.clock() - t0) > BUDGET_SEC then break end
    end
  end

  -- 2 LW>=20 + 3 DS>=20 (if lwPairs non-empty)
  if #lwPairs > 0 and (os.clock() - t0) < BUDGET_SEC then
    local nDs = math.min(#dsMods, 24)
    for i = 1, nDs - 2 do
      local a = dsMods[i]; addModAcc(a, 1)
      for j = i + 1, nDs - 1 do
        local b = dsMods[j]; addModAcc(b, 1)
        for k = j + 1, nDs do
          local c = dsMods[k]
          if a.dsLv + b.dsLv + c.dsLv >= 20 then
            addModAcc(c, 1)
            for _, lp in ipairs(lwPairs) do
              local la, lb = lp[1], lp[2]
              if la ~= a and la ~= b and la ~= c and lb ~= a and lb ~= b and lb ~= c then
                addModAcc(la, 1); addModAcc(lb, 1)
                evalAcc5(la, lb, a, b, c, 1, true)
                addModAcc(la, -1); addModAcc(lb, -1)
              end
            end
            addModAcc(c, -1)
          end
        end
        addModAcc(b, -1)
      end
      addModAcc(a, -1)
      if (os.clock() - t0) > BUDGET_SEC then break end
    end
  end

  -- PASS 2: 5-slot 6/6/6/6 & 6/6/6/5 with 2 Core>=20 (LW or DS) + 3 from topPool!
  local function scanCore2Plus3(pairsList)
    for _, cp in ipairs(pairsList) do
      if (os.clock() - t0) > BUDGET_SEC then return end
      local pa, pb = cp[1], cp[2]
      local s2 = pa.usefulTotal + pb.usefulTotal
      if NP >= 3 and s2 + topPool[1].usefulTotal + topPool[2].usefulTotal + topPool[3].usefulTotal >= 76 then
        addModAcc(pa, 1); addModAcc(pb, 1)
        for i = 1, NP - 2 do
          local mi = topPool[i]
          if mi ~= pa and mi ~= pb then
            local s3 = s2 + mi.usefulTotal
            if s3 + topPool[i + 1].usefulTotal + topPool[i + 2].usefulTotal < 76 then break end
            addModAcc(mi, 1)
            for j = i + 1, NP - 1 do
              local mj = topPool[j]
              if mj ~= pa and mj ~= pb then
                local s4 = s3 + mj.usefulTotal
                if s4 + topPool[j + 1].usefulTotal < 76 then break end
                addModAcc(mj, 1)
                local ge10 = 0
                for idx = 1, K do if acc[idx] >= 10 then ge10 = ge10 + 1 end end
                if ge10 >= 3 then
                  for k = j + 1, NP do
                    local mk = topPool[k]
                    if mk ~= pa and mk ~= pb then
                      if s4 + mk.usefulTotal < 76 then break end
                      addModAcc(mk, 1)
                      evalAcc5(pa, pb, mi, mj, mk, 2, false)
                      addModAcc(mk, -1)
                    end
                  end
                end
                addModAcc(mj, -1)
              end
            end
            addModAcc(mi, -1)
          end
          if (os.clock() - t0) > BUDGET_SEC then break end
        end
        addModAcc(pa, -1); addModAcc(pb, -1)
      end
    end
  end

  scanCore2Plus3(lwPairs)
  scanCore2Plus3(dsPairs)

  -- PASS 3: 5-slot 6/6/6/6 with 3 Core>=20 (LW or DS) + 2 from topPool (e.g., LW 7+7+6 + 2 gods!)
  local function scanCore3Plus2(coreList, fieldName)
    local nC = math.min(#coreList, 20)
    local nP = math.min(NP, 65)
    if nC < 3 or nP < 2 then return end
    for i = 1, nC - 2 do
      local a = coreList[i]; addModAcc(a, 1)
      for j = i + 1, nC - 1 do
        local b = coreList[j]; addModAcc(b, 1)
        for k = j + 1, nC do
          local c = coreList[k]
          if a[fieldName] + b[fieldName] + c[fieldName] >= 20 then
            local s3 = a.usefulTotal + b.usefulTotal + c.usefulTotal
            if s3 + topPool[1].usefulTotal + topPool[2].usefulTotal >= 80 then
              addModAcc(c, 1)
              for p1 = 1, nP - 1 do
                local m4 = topPool[p1]
                if m4 ~= a and m4 ~= b and m4 ~= c then
                  local s4 = s3 + m4.usefulTotal
                  if s4 + topPool[p1 + 1].usefulTotal < 80 then break end
                  addModAcc(m4, 1)
                  local ge10 = 0
                  for idx = 1, K do if acc[idx] >= 10 then ge10 = ge10 + 1 end end
                  if ge10 >= 4 then
                    for p2 = p1 + 1, nP do
                      local m5 = topPool[p2]
                      if m5 ~= a and m5 ~= b and m5 ~= c then
                        if s4 + m5.usefulTotal < 80 then break end
                        addModAcc(m5, 1)
                        evalAcc5(a, b, c, m4, m5, 3, false)
                        addModAcc(m5, -1)
                      end
                    end
                  end
                  addModAcc(m4, -1)
                end
              end
              addModAcc(c, -1)
            end
          end
        end
        addModAcc(b, -1)
        if (os.clock() - t0) > BUDGET_SEC then break end
      end
      addModAcc(a, -1)
      if (os.clock() - t0) > BUDGET_SEC then break end
    end
  end

  scanCore3Plus2(lwMods, "lwLv")
  scanCore3Plus2(dsMods, "dsLv")

  table.sort(topCombos, function(a, b)
    if a.rank ~= b.rank then return a.rank > b.rank end
    return a.label < b.label
  end)

  return globalBestRank, globalBestSummary, topCombos, (os.clock() - t0) * 1000.0
end

-- ---------------------------------------------------------------------------
-- Master Evaluator (Must +10s/LW/DMG -> Core-Gated 6/6/6+ -> Future -> Trash)
-- ---------------------------------------------------------------------------

local function writeComboReportFile(list, stats, topCombos)
  pcall(function()
    local lines = {}
    lines[#lines + 1] = string.format("=== StarForge Module 6/6/6+ Solver Report (Bag: %d modules · Solved in %.0fms) ===", stats.total, S.solveMs)
    lines[#lines + 1] = string.format("KEEP: %d (Must/LW/DMG/+10s: %d | 6/6/6+ Combos: %d | Future: %d)  |  TRASH: %d (%d currently locked)",
      stats.keep, stats.must, stats.combo, stats.future, stats.trash, stats.needUnlock)
    lines[#lines + 1] = string.format("Combo Breakdown: 6/6/6/6 pieces=%d | 6/6/6/5 pieces=%d | 6/6/6 pieces=%d | Best=%s",
      stats.c6666, stats.c6665, stats.c666, S.bestComboSummary ~= "" and S.bestComboSummary or "None")
    lines[#lines + 1] = ""

    -- Empirical Roll Breakdown by Module ConfigId / Name (ALL modules in bag, including Premium!)
    local byCfg = {}
    local cfgOrder = {}
    for _, m in ipairs(list) do
      local cid = m.configId or 0
      local g = byCfg[cid]
      if not g then
        g = {
          configId = cid, name = m.name, quality = m.quality, modType = m.modType,
          count = 0, lw = 0, ds = 0, tl = 0, lw10 = 0, ds10 = 0,
          sumTot = 0, minTot = 999, maxTot = 0, hist = {},
        }
        byCfg[cid] = g
        cfgOrder[#cfgOrder + 1] = cid
      end
      g.count = g.count + 1
      if m.lwLv > 0 then g.lw = g.lw + 1 end
      if m.dsLv > 0 then g.ds = g.ds + 1 end
      if m.tlLv > 0 then g.tl = g.tl + 1 end
      if m.lwLv >= 10 then g.lw10 = g.lw10 + 1 end
      if m.dsLv >= 10 then g.ds10 = g.ds10 + 1 end
      local tl = m.totalLink or 0
      g.sumTot = g.sumTot + tl
      if tl < g.minTot then g.minTot = tl end
      if tl > g.maxTot then g.maxTot = tl end
      g.hist[tl] = (g.hist[tl] or 0) + 1
    end
    table.sort(cfgOrder, function(a, b) return byCfg[a].count > byCfg[b].count end)

    lines[#lines + 1] = "--- Module Roll Distribution by ConfigId (All Bag Modules) ---"
    for _, cid in ipairs(cfgOrder) do
      local g = byCfg[cid]
      local avg = g.count > 0 and (g.sumTot / g.count) or 0
      local hKeys, hSegs = {}, {}
      for lv, _ in pairs(g.hist) do hKeys[#hKeys + 1] = lv end
      table.sort(hKeys)
      for _, lv in ipairs(hKeys) do hSegs[#hSegs + 1] = string.format("%d:%d", lv, g.hist[lv]) end
      lines[#lines + 1] = string.format(
        "  cfg=%d | %s (Q%d, type=%d) | n=%d | avg=%.2f (min=%d max=%d) | LW=%d(%.2f%%, 10s=%d) DS=%d(%.2f%%, 10s=%d) TL=%d",
        cid, tostring(g.name), g.quality, g.modType, g.count, avg, g.minTot, g.maxTot,
        g.lw, (g.lw / math.max(1, g.count)) * 100, g.lw10,
        g.ds, (g.ds / math.max(1, g.count)) * 100, g.ds10, g.tl
      )
      lines[#lines + 1] = "      TotalLink hist: " .. table.concat(hSegs, ", ")
      -- Also dump ModTableMgr / ItemTableMgr description fields if present
      pcall(function()
        local ir = getItemTableRow(cid)
        local mr = getModTableRow(cid)
        local desc = ir and (ir.Description or ir.Description2) or nil
        if desc and tostring(desc) ~= "" then
          lines[#lines + 1] = "      ItemDesc: " .. tostring(desc):gsub("[\r\n]+", " ")
        end
        if type(mr) == "table" then
          local mparts = {}
          for mk, mv in pairs(mr) do
            if type(mv) ~= "table" and type(mv) ~= "function" then
              mparts[#mparts + 1] = tostring(mk) .. "=" .. tostring(mv)
            end
          end
          table.sort(mparts)
          if #mparts > 0 then
            lines[#lines + 1] = "      ModRow: " .. table.concat(mparts, ", ")
          end
        end
      end)
    end

    -- Also inspect any unopened Module / Premium Module boxes in other bag packages!
    pcall(function()
      local cs = Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize
      local pkgs = cs and cs.itemPackage and cs.itemPackage.packages
      if type(pkgs) == "table" then
        local boxes = {}
        local seenBox = {}
        for pkgId, pkg in pairs(pkgs) do
          if pkgId ~= getModPackageType() and type(pkg) == "table" and type(pkg.items) == "table" then
            for _, it in pairs(pkg.items) do
              if type(it) == "table" and it.configId then
                local cid = tonumber(it.configId) or 0
                if cid > 0 and not seenBox[cid] then
                  local ir = getItemTableRow(cid)
                  local nm = ir and ir.Name and tostring(ir.Name) or ""
                  local low = nm:lower()
                  if low:find("module") or low:find("模组") then
                    seenBox[cid] = true
                    local desc = ir and (ir.Description or ir.Description2) or ""
                    boxes[#boxes + 1] = string.format("  pkg=%s cfg=%d | %s (Q%s, cnt=%s) | %s",
                      tostring(pkgId), cid, nm, tostring(ir and ir.Quality or "?"),
                      tostring(it.count or 1), tostring(desc):gsub("[\r\n]+", " "))
                  end
                end
              end
            end
          end
        end
        if #boxes > 0 then
          lines[#lines + 1] = ""
          lines[#lines + 1] = "--- Unopened Module Boxes / Items Found in Bag (" .. tostring(#boxes) .. ") ---"
          for _, b in ipairs(boxes) do lines[#lines + 1] = b end
        end
      end
    end)

    lines[#lines + 1] = ""
    lines[#lines + 1] = "--- Top Distinct 6/6/6+ Combos Found (" .. tostring(#topCombos) .. ") ---"
    for i, c in ipairs(topCombos) do
      local modStrs = {}
      for _, xm in ipairs(c.mods) do
        local ps = {}
        for _, p in ipairs(xm.parts) do
          if not p.isIgnored then ps[#ps + 1] = p.name .. "+" .. tostring(p.level) end
        end
        modStrs[#modStrs + 1] = "[" .. table.concat(ps, ", ") .. "]"
      end
      lines[#lines + 1] = string.format("%2d. %s  <=  %s", i, c.label, table.concat(modStrs, " + "))
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "--- Must-Keep (+10s / LW / DMG / Equipped) ---"
    local shownMust = 0
    for _, m in ipairs(list) do
      if m.tier == "must" then
        shownMust = shownMust + 1
        local ps = {}
        for _, p in ipairs(m.parts) do ps[#ps + 1] = p.name .. (p.isIgnored and "(x)" or "") .. "+" .. tostring(p.level) end
        lines[#lines + 1] = string.format("  [%s] Q%d %s | %s | %s",
          m.locked and "LOCKED" or "OPEN", m.quality, m.uuidStr, table.concat(ps, ", "), m.reason)
      end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "--- 6/6/6+ Combo Pieces (Non-Must) ---"
    for _, m in ipairs(list) do
      if m.tier == "combo" then
        local ps = {}
        for _, p in ipairs(m.parts) do ps[#ps + 1] = p.name .. (p.isIgnored and "(x)" or "") .. "+" .. tostring(p.level) end
        lines[#lines + 1] = string.format("  [%s] Q%d %s | %s | %s",
          m.locked and "LOCKED" or "OPEN", m.quality, m.uuidStr, table.concat(ps, ", "), m.reason)
      end
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "--- High-Value Future Candidates ---"
    for _, m in ipairs(list) do
      if m.tier == "future" then
        local ps = {}
        for _, p in ipairs(m.parts) do ps[#ps + 1] = p.name .. (p.isIgnored and "(x)" or "") .. "+" .. tostring(p.level) end
        lines[#lines + 1] = string.format("  [%s] Q%d %s | %s | %s",
          m.locked and "LOCKED" or "OPEN", m.quality, m.uuidStr, table.concat(ps, ", "), m.reason)
      end
    end

    local f = io.open("Lua/runtime/module_locker_report.txt", "w")
    if f then f:write(table.concat(lines, "\n") .. "\n"); f:close() end
  end)
end

local function evaluateModules(list)
  local keepAllLwDmg   = api.GetConfig("always_keep_all_lw_dmg", true) ~= false
  local keepCore10s    = api.GetConfig("always_keep_core_10s", true) ~= false
  local keepAgile10    = api.GetConfig("always_keep_agile_10", true) ~= false
  local requireCore    = api.GetConfig("require_lw_ds_in_combos", true) ~= false
  local keepFuture     = api.GetConfig("keep_future_candidates", true) ~= false
  local minDualUseful  = tonumber(api.GetConfig("future_min_dual_useful", 16)) or 16
  local minTripUseful  = tonumber(api.GetConfig("future_min_triple_useful", 17)) or 17
  local protectEq      = api.GetConfig("protect_equipped", true) ~= false

  -- 1. Run exact core-gated 4-slot 6/6/6/6 -> 6/6/6/5 -> 6/6/6 solver
  local _, bestSummary, topCombos, solveMs = solveEndgameCombos(list, requireCore)
  S.bestComboSummary = bestSummary or ""
  S.topCombos = topCombos or {}
  S.solveMs = solveMs or 0

  -- 2. High-Value Future Candidates (ONLY genuinely high-value non-dominated pieces!)
  local futureRaw = {}
  local futureReasonMap = {}
  if keepFuture then
    for _, m in ipairs(list) do
      if m.comboRank == 0 and m.usefulTotal > 0 then
        local reason = nil
        -- Dual-core enabler: BOTH Life Wave & DMG Stack on one module (enables 6/6/6 & 6/6/6/6!)
        if m.lwLv > 0 and m.dsLv > 0 and (m.lwLv + m.dsLv) >= 10 then
          reason = string.format("FUTURE: Dual LW+%d & DMG+%d Core", m.lwLv, m.dsLv)
        -- High single core affix (Life Wave / DMG Stack / Team Luck >= +7) with decent useful total
        elseif (m.lwLv >= 7 or m.dsLv >= 7 or m.tlLv >= 7) and (m.usefulTotal >= 12 or m.lwLv >= 8 or m.dsLv >= 8 or m.tlLv >= 8) then
          local tag = (m.lwLv >= 7 and ("LW+" .. m.lwLv)) or (m.dsLv >= 7 and ("DMG+" .. m.dsLv)) or ("TeamLuck+" .. m.tlLv)
          reason = string.format("FUTURE: High Core %s (+%d useful)", tag, m.usefulTotal)
        -- God-roll +10 on any useful DPS/support affix
        elseif m.usefulMax >= 10 then
          reason = string.format("FUTURE: +10 Useful Affix (+%d useful)", m.usefulTotal)
        -- Clean 3-useful-affix high-link bridge piece (0 dead affixes!)
        elseif m.usefulCount >= 3 and m.usefulTotal >= minTripUseful then
          reason = string.format("FUTURE: 3x Useful Bridge (+%d useful)", m.usefulTotal)
        -- High 2-useful-affix piece (e.g. 9+7, 8+8, 10+6)
        elseif m.usefulCount >= 2 and m.usefulTotal >= minDualUseful then
          reason = string.format("FUTURE: High Dual Useful (+%d useful)", m.usefulTotal)
        end

        if reason then
          futureRaw[#futureRaw + 1] = m
          futureReasonMap[m.uuidStr] = reason
        end
      end
    end
    table.sort(futureRaw, function(a, b)
      local ac = a.lwLv + a.dsLv + a.tlLv
      local bc = b.lwLv + b.dsLv + b.tlLv
      if ac ~= bc then return ac > bc end
      if a.usefulTotal ~= b.usefulTotal then return a.usefulTotal > b.usefulTotal end
      if a.usefulMax ~= b.usefulMax then return a.usefulMax > b.usefulMax end
      return a.uuidStr < b.uuidStr
    end)
  end

  -- Pareto-prune future candidates (max 4 dominated copies per useful affix profile)
  local strongPool = {}
  for _, m in ipairs(list) do
    if m.comboRank > 0 then strongPool[#strongPool + 1] = m end
  end
  local futureApproved = {}
  for _, m in ipairs(futureRaw) do
    local domCount = 0
    for j = 1, #strongPool do
      if dominatesUseful(strongPool[j], m) then
        domCount = domCount + 1
        if domCount >= 4 then break end
      end
    end
    if domCount < 4 then
      futureApproved[m.uuidStr] = true
      strongPool[#strongPool + 1] = m
    end
  end

  -- 3. Assign final surgical verdicts
  local stats = {
    total = #list, keep = 0, trash = 0,
    must = 0, combo = 0, future = 0,
    c6666 = 0, c6665 = 0, c666 = 0,
    needLock = 0, needLockMust = 0, needUnlock = 0, equipped = 0,
  }

  for _, m in ipairs(list) do
    local mustReasons = {}
    local isMust = false

    if protectEq and m.equipped then
      isMust = true; mustReasons[#mustReasons + 1] = "Equipped"; stats.equipped = stats.equipped + 1
    end
    if keepCore10s and m.hasLW10 then
      isMust = true; mustReasons[#mustReasons + 1] = "Life Wave +10"
    elseif keepAllLwDmg and m.lwLv > 0 then
      isMust = true; mustReasons[#mustReasons + 1] = "Life Wave +" .. tostring(m.lwLv)
    end
    if keepCore10s and m.hasDS10 then
      isMust = true; mustReasons[#mustReasons + 1] = "DMG Stack +10"
    elseif keepAllLwDmg and m.dsLv > 0 then
      isMust = true; mustReasons[#mustReasons + 1] = "DMG Stack +" .. tostring(m.dsLv)
    end
    if keepCore10s and m.hasTL10 then
      isMust = true; mustReasons[#mustReasons + 1] = "Team Luck +10"
    end
    if keepAgile10 and m.hasAgile10 then
      isMust = true; mustReasons[#mustReasons + 1] = "Agile +10"
    end

    if isMust then
      m.keep = true
      m.tier = "must"
      m.reason = "MUST KEEP: " .. table.concat(mustReasons, " + ")
      if m.comboRank > 0 and m.comboLabel then
        m.reason = m.reason .. " · " .. m.comboLabel
      end
      stats.must = stats.must + 1
      if not m.locked then stats.needLockMust = stats.needLockMust + 1 end
    elseif m.comboRank > 0 then
      m.keep = true
      m.tier = "combo"
      m.reason = "COMBO " .. tostring(m.comboLabel)
      stats.combo = stats.combo + 1
      if m.comboRank == 3 then stats.c6666 = stats.c6666 + 1
      elseif m.comboRank == 2 then stats.c6665 = stats.c6665 + 1
      else stats.c666 = stats.c666 + 1 end
    elseif futureApproved[m.uuidStr] then
      m.keep = true
      m.tier = "future"
      m.reason = futureReasonMap[m.uuidStr] or "FUTURE CANDIDATE"
      stats.future = stats.future + 1
    else
      m.keep = false
      m.tier = "trash"
      if m.usefulTotal == 0 then
        m.reason = "Dead/ignored affixes only (dismantle)"
      else
        m.reason = string.format("No LW/DMG 6/6/6+ combo & low future ceiling (+%d useful)", m.usefulTotal)
      end
    end

    if m.keep then
      stats.keep = stats.keep + 1
      if not m.locked then stats.needLock = stats.needLock + 1 end
    else
      stats.trash = stats.trash + 1
      if m.locked then stats.needUnlock = stats.needUnlock + 1 end
    end
  end

  table.sort(list, function(a, b)
    local rank = { must = 0, combo = 1, future = 2, trash = 3 }
    if rank[a.tier] ~= rank[b.tier] then return rank[a.tier] < rank[b.tier] end
    if a.comboRank ~= b.comboRank then return a.comboRank > b.comboRank end
    if (a.lwLv + a.dsLv + a.tlLv) ~= (b.lwLv + b.dsLv + b.tlLv) then
      return (a.lwLv + a.dsLv + a.tlLv) > (b.lwLv + b.dsLv + b.tlLv)
    end
    if a.usefulTotal ~= b.usefulTotal then return a.usefulTotal > b.usefulTotal end
    return a.uuidStr < b.uuidStr
  end)

  S.modules = list
  S.stats = stats
  S.lastScanAt = os.time()
  writeComboReportFile(list, stats, S.topCombos)
  return stats
end

local function scanInventory()
  if not api.IsWorldReady() then
    S.status = "Enter the world first."
    return false, S.status
  end
  local mods, err = readAllModulesFromBag()
  if err then
    S.status = err
    return false, err
  end
  local st = evaluateModules(mods)
  local bestTag = (S.bestComboSummary ~= "" and (" · Best: " .. S.bestComboSummary) or "")
  S.status = string.format(
    "Solved %d mods in %.0fms: %d KEEP (%d +10s/Eq · %d 6/6/6+ · %d Future) · %d TRASH (%d locked)%s",
    st.total, S.solveMs, st.keep, st.must, st.combo, st.future, st.trash, st.needUnlock, bestTag
  )
  if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
  return true, S.status
end

-- ---------------------------------------------------------------------------
-- Exact Native BPSR Bag Lock Batch RPC (Fresh Token Per 25-Item Chunk!)
--   world_proxy.LockItem(lockUuidsList, unlockUuidsList, freshCancelToken)
-- ---------------------------------------------------------------------------

local function getFreshCancelToken(cs)
  if cs and type(cs.CreateToken) == "function" then
    local ok, tok = pcall(function() return cs:CreateToken() end)
    if ok and tok ~= nil then return tok end
  end
  local neverTok = nil
  pcall(function()
    if ZUtil and ZUtil.ZCancelSource and ZUtil.ZCancelSource.NeverCancelToken then
      neverTok = ZUtil.ZCancelSource.NeverCancelToken
    end
  end)
  return neverTok
end

local function notifyIfClosed(msg)
  local isOpen = (scanWin and scanWin.state and scanWin.state.open) == true
  if not isOpen and api and api.Toast then
    pcall(api.Toast, msg)
  end
end

local function refreshOpenBagUi()
  pcall(function()
    if Z and Z.EventMgr and Z.ConstValue and Z.ConstValue.Backpack then
      local ev = Z.ConstValue.Backpack.ItemLockChange or Z.ConstValue.Backpack.AllChange
      if ev then Z.EventMgr:Dispatch(ev) end
    end
  end)
end

local function applyLockQueue(queue)
  if S.busy then return false, "Lock sync already running..." end
  if #queue == 0 then
    S.status = "All targeted modules are already in the desired lock state!"
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
    return true, S.status
  end

  local okWp, wp = pcall(require, "zproxy.world_proxy")
  if not (okWp and type(wp) == "table" and type(wp.LockItem) == "function") then
    S.status = "world_proxy.LockItem unavailable."
    return false, S.status
  end

  S.busy = true
  S.cancelRequested = false
  S.status = string.format("Syncing %d module(s) in real bag (25-item batches)...", #queue)
  if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end

  api.RunCoro(function()
    local done, failed = 0, 0
    local firstErr = nil

    local function sleepSec(sec)
      local dcs = Z and Z.CancelSource and Z.CancelSource.Rent and Z.CancelSource.Rent() or nil
      local dtok = getFreshCancelToken(dcs)
      pcall(function() Z.Delay(sec, dtok) end)
      if dcs and dcs.Recycle then pcall(function() dcs:Recycle() end) end
    end

    local idx = 1
    local total = #queue
    while idx <= total and (not S.cancelRequested) do
      local lastIdx = math.min(total, idx + BATCH_CHUNK_SIZE - 1)
      local lockList, unlockList = {}, {}
      local chunk = {}
      for j = idx, lastIdx do
        local jb = queue[j]
        chunk[#chunk + 1] = jb
        if jb.wantLock then
          lockList[#lockList + 1] = jb.mod.uuid
        else
          unlockList[#unlockList + 1] = jb.mod.uuid
        end
      end

      local cs = Z and Z.CancelSource and Z.CancelSource.Rent and Z.CancelSource.Rent() or nil
      local tok = getFreshCancelToken(cs)
      local ok, res = pcall(wp.LockItem, lockList, unlockList, tok)
      if cs and cs.Recycle then pcall(function() cs:Recycle() end) end

      if not ok then
        firstErr = tostring(res)
        failed = failed + #chunk
        break
      end

      local errCode = nil
      if type(res) == "number" and res ~= 0 then
        errCode = res
      elseif type(res) == "table" and tonumber(res.errCode) and tonumber(res.errCode) ~= 0 then
        errCode = tonumber(res.errCode)
      end

      sleepSec(0.16)

      local chunkUpdated = 0
      for _, jb in ipairs(chunk) do
        if isItemLockedSafe(jb.mod.uuid) == jb.wantLock then
          jb.mod.locked = jb.wantLock
          done = done + 1
          chunkUpdated = chunkUpdated + 1
        else
          failed = failed + 1
        end
      end

      if idx == 1 and chunkUpdated == 0 and errCode == nil then
        sleepSec(0.30)
        failed = failed - #chunk
        for _, jb in ipairs(chunk) do
          if isItemLockedSafe(jb.mod.uuid) == jb.wantLock then
            jb.mod.locked = jb.wantLock
            done = done + 1
            chunkUpdated = chunkUpdated + 1
          else
            failed = failed + 1
          end
        end
      end

      S.status = string.format("Bag sync: %d / %d (%d updated%s)",
        math.min(done + failed, total), total, done,
        errCode and (", errCode=" .. tostring(errCode)) or "")
      if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end

      if errCode ~= nil then
        firstErr = "Server returned errCode=" .. tostring(errCode)
        break
      end
      if idx == 1 and chunkUpdated == 0 then
        firstErr = "Chunk 1 did not change bag lock state (res=" .. tostring(res) .. ")"
        break
      end

      idx = lastIdx + 1
      if idx <= total then
        sleepSec(0.10)
      end
    end

    S.busy = false
    refreshOpenBagUi()
    scanInventory()

    if S.cancelRequested then
      S.status = string.format("Stopped by user (%d modules updated in bag).", done)
    elseif firstErr then
      S.status = string.format("Updated %d · Stopped: %s", done, firstErr)
    else
      S.status = string.format(
        "Done! Updated %d real bag module(s)%s. Open Dismantle to wipe unlocked trash!",
        done, failed > 0 and (" (" .. tostring(failed) .. " unchanged)") or ""
      )
    end
    notifyIfClosed(S.status)
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
  end)

  return true, S.status
end

local function isHardProtected(m)
  local keepAllLwDmg = (api and api.GetConfig and api.GetConfig("always_keep_all_lw_dmg", true) ~= false)
  if keepAllLwDmg and (m.lwLv > 0 or m.dsLv > 0) then return true end
  return m.equipped or m.hasLW10 or m.hasDS10 or m.hasTL10 or m.hasAgile10
end

local function applyLocks(doLockKeepers, doUnlockTrash, mustOnly)
  if #S.modules == 0 then
    local ok, err = scanInventory()
    if not ok then return false, err end
  end

  local queue = {}
  for _, m in ipairs(S.modules) do
    local wantKeep = false
    if mustOnly then
      wantKeep = (m.tier == "must")
    else
      wantKeep = m.keep
    end

    if doLockKeepers and wantKeep and (not m.locked) then
      queue[#queue + 1] = { mod = m, wantLock = true }
    elseif doUnlockTrash and (not m.keep) and m.locked and (not isHardProtected(m)) then
      queue[#queue + 1] = { mod = m, wantLock = false }
    end
  end
  return applyLockQueue(queue)
end

local function toggleSingleModuleLock(mod)
  if not mod then return end
  local wantLock = not mod.locked
  if (not wantLock) and isHardProtected(mod) then
    S.status = "Protected (" .. mod.reason .. ") — unlock manually in bag if you really want to unlock it."
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
    return
  end
  applyLockQueue({ { mod = mod, wantLock = wantLock } })
end

-- ---------------------------------------------------------------------------
-- Floating Module Scanner Window
-- ---------------------------------------------------------------------------

local function formatPartsLine(parts)
  local segs = {}
  for _, p in ipairs(parts or {}) do
    local tag = p.isIgnored and "(x)" or ""
    segs[#segs + 1] = string.format("%s%s +%d", p.name, tag, p.level or 0)
  end
  return table.concat(segs, "  ·  ")
end

local function paintScannerWindow(W, root, x, y, w, h)
  local draw = W.draw
  local left = draw.Api().left
  local C_CARD   = draw.Color(0.094, 0.106, 0.135, 0.98)
  local C_CARD2  = draw.Color(0.130, 0.148, 0.190, 0.98)
  local C_BORDER = draw.Color(0.195, 0.220, 0.280, 1.00)
  local C_BLUE   = draw.Color(0.180, 0.455, 0.880, 1.00)
  local C_TEAL   = draw.Color(0.110, 0.560, 0.440, 1.00)
  local C_GOLD   = draw.Color(0.950, 0.760, 0.280, 1.00)
  local C_AMBER  = draw.Color(0.580, 0.430, 0.120, 1.00)
  local C_CYAN   = draw.Color(0.280, 0.780, 0.960, 1.00)
  local C_RED    = draw.Color(0.560, 0.200, 0.220, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)

  if S.busy then
    draw.Button(root, x, y, 140, 30, "Stop Sync", function() S.cancelRequested = true end,
      { size = 11, background = C_RED, textColor = C_TEXT })
    draw.Text(root, x + 150, y + 6, w - 154, 20, "Sending 25-item native LockItem batches to bag...", 11, C_GOLD, left)
  else
    draw.Button(root, x, y, 88, 30, "Scan Bag", function() scanInventory() end,
      { size = 11, background = C_BLUE, textColor = C_TEXT })
    draw.Button(root, x + 94, y, 134, 30, string.format("Lock +10s (%d)", S.stats.needLockMust), function() applyLocks(true, false, true) end,
      { size = 10, background = C_AMBER, textColor = C_TEXT, disabled = S.stats.needLockMust == 0 })
    draw.Button(root, x + 234, y, 142, 30, string.format("Lock Keepers (%d)", S.stats.needLock), function() applyLocks(true, false, false) end,
      { size = 10, background = C_TEAL, textColor = C_TEXT, disabled = S.stats.needLock == 0 })
    draw.Button(root, x + 382, y, 136, 30, string.format("Unlock Trash (%d)", S.stats.needUnlock), function() applyLocks(false, true, false) end,
      { size = 10, background = C_RED, textColor = C_TEXT, disabled = S.stats.needUnlock == 0 })
    draw.Button(root, x + 524, y, w - 524, 30, "Sync All", function() applyLocks(true, true, false) end,
      { size = 10, background = C_CARD2, textColor = C_TEXT, disabled = (S.stats.needLock == 0 and S.stats.needUnlock == 0) })
  end

  draw.Text(root, x + 2, y + 36, w - 4, 22, S.status, 10, C_OK, left)

  local ty = y + 62
  local tabs = {
    { id = "all",    label = string.format("All (%d)", S.stats.total) },
    { id = "must",   label = string.format("+10s / Eq (%d)", S.stats.must) },
    { id = "combo",  label = string.format("LW/DMG 6/6/6+ (%d)", S.stats.combo) },
    { id = "future", label = string.format("Future (%d)", S.stats.future) },
    { id = "trash",  label = string.format("Trash (%d)", S.stats.trash) },
  }
  local tw = math.floor((w - 24) / 5)
  for i, tb in ipairs(tabs) do
    local active = (S.tab == tb.id)
    draw.Button(root, x + (i - 1) * (tw + 6), ty, tw, 28, tb.label, function()
      S.tab = tb.id
      S.page = 1
      W.Render()
    end, { size = 10, background = active and C_BLUE or C_CARD2, textColor = C_TEXT })
  end

  local filtered = {}
  for _, m in ipairs(S.modules) do
    if S.tab == "all" or S.tab == m.tier then
      filtered[#filtered + 1] = m
    end
  end

  local ly = ty + 34
  local listH = math.max(160, h - (ly - y) - 34)
  draw.Box(root, x, ly, w, listH, C_BORDER)
  draw.Box(root, x + 1, ly + 1, w - 2, listH - 2, C_CARD)

  local rowH = 50
  local cap = math.max(1, math.floor((listH - 14) / (rowH + 5)))
  local pages = math.max(1, math.ceil(#filtered / cap))
  S.page = math.max(1, math.min(S.page, pages))
  local first = (S.page - 1) * cap + 1
  local last = math.min(#filtered, first + cap - 1)

  if #filtered == 0 then
    draw.Text(root, x + 14, ly + 18, w - 28, 24, "No modules in this filter.", 11, C_MUTED, left)
  end

  for i = first, last do
    local m = filtered[i]
    local ry = ly + 8 + (i - first) * (rowH + 5)
    draw.Box(root, x + 8, ry, w - 16, rowH, C_CARD2)
    local accent = (m.tier == "must" and C_GOLD)
      or (m.tier == "combo" and C_OK)
      or (m.tier == "future" and C_CYAN)
      or C_RED
    draw.Box(root, x + 8, ry, 3, rowH, accent)

    local lockTag = m.locked and "[LOCKED]" or "[OPEN]"
    local head = string.format("%s  %s  (Q%d · +%d useful / +%d total)", lockTag, m.name, m.quality, m.usefulTotal, m.totalLink)
    draw.Text(root, x + 18, ry + 4, w - 114, 18, head, 11, C_TEXT, left)
    draw.Text(root, x + 18, ry + 24, w - 114, 18, formatPartsLine(m.parts) .. "  —  " .. m.reason, 10, C_MUTED, left)

    local btnW = 78
    local btnLabel = m.locked and "Unlock" or "Lock"
    draw.Button(root, x + w - btnW - 14, ry + 11, btnW, 28, btnLabel, function()
      toggleSingleModuleLock(m)
    end, { size = 10, background = m.locked and C_CARD or C_TEAL, textColor = C_TEXT, disabled = S.busy })
  end

  local fy = y + h - 28
  draw.Text(root, x + 4, fy, 330, 24, string.format("Showing %d modules · Page %d/%d  ((x) = ignored dead affix)", #filtered, S.page, pages), 10, C_MUTED, left)
  if pages > 1 then
    draw.Button(root, x + w - 134, fy, 62, 26, "Prev", function() S.page = S.page - 1; W.Render() end, { size = 11, disabled = S.page <= 1 })
    draw.Button(root, x + w - 66, fy, 66, 26, "Next", function() S.page = S.page + 1; W.Render() end, { size = 11, disabled = S.page >= pages })
  end
end

local function openScannerWindow()
  if not uiWindow then
    local _, msg = scanInventory()
    return msg
  end
  if not scanWin or (scanWin.IsDisposed and scanWin.IsDisposed()) then
    scanWin = uiWindow.New("StarForgeModuleScanner", "__STARFORGE_MOD_SCAN_WIN", paintScannerWindow)
    scanWin.title = "Smart Module Auto-Locker & 6/6/6+ Combo Solver"
    scanWin.ResumeParentOnClose = false
    scanWin.Measure = function() return 700, 560 end
    scanWin.ResizeLimits = { min_width = 640, min_height = 440 }
  end
  scanInventory()
  scanWin.Open()
  return "Opened Module Scanner"
end

function Plugin.OnLoad(a)
  api = a

  api.OnCleanup(function()
    S.cancelRequested = true
    if scanWin then
      pcall(scanWin.Destroy)
      scanWin = nil
    end
  end)

  api.RegisterAction("Open 6/6/6+ Module Solver & Locker", openScannerWindow, "mod_locker.open")
  api.RegisterAction("Scan Bag (LW/DMG 6/6/6+ Solve)", function()
    local _, msg = scanInventory()
    notifyIfClosed(msg)
    return msg
  end, "mod_locker.scan")
  api.RegisterAction("Lock +10s Only (LW / DMG / Team Luck / Agile +10)", function()
    local _, msg = applyLocks(true, false, true)
    return msg
  end, "mod_locker.lock_must")
  api.RegisterAction("Lock All Keepers (+10s + 6/6/6+ + Future)", function()
    local _, msg = applyLocks(true, false, false)
    return msg
  end, "mod_locker.lock_keepers")
  api.RegisterAction("Unlock Trash in Bag (Clean Dismantle)", function()
    local _, msg = applyLocks(false, true, false)
    return msg
  end, "mod_locker.unlock_trash")
  api.RegisterAction("Sync All (Lock Keepers + Unlock Trash)", function()
    local _, msg = applyLocks(true, true, false)
    return msg
  end, "mod_locker.sync_all")

  api.SetStatusProvider(function()
    if S.stats.total == 0 then return "Ready — click Open 6/6/6+ Module Solver" end
    return string.format("Bag: %d | +10s: %d | 6/6/6+: %d | Future: %d | Trash: %d",
      S.stats.total, S.stats.must, S.stats.combo, S.stats.future, S.stats.trash)
  end)

  api.Log("Smart Module Auto-Locker & 6/6/6+ Solver v3.1.0 loaded")
end

function Plugin.OnUnload()
  S.cancelRequested = true
  if scanWin then
    pcall(scanWin.Destroy)
    scanWin = nil
  end
end

return Plugin
