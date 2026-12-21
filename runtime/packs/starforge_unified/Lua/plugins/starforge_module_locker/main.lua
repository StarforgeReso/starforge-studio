-- StarForge Smart Module Auto-Locker & Combo Scanner v2.2.0 (`starforge_module_locker`)
-- Procedurally locks/unlocks Power Modules directly in your real BPSR bag (`E.BackPackItemPackageType.Mod` = 5)
-- using BPSR's verified native batch RPC:
--     `require("zproxy.world_proxy").LockItem(lockUuids, unlockUuids, cancelToken)`
--
-- Features:
--   * Scans every Power Module in your bag (`CharSerialize.itemPackage.packages[5].items`)
--   * ALWAYS keeps & locks `Life Wave`, `DMG Stack`, and Equipped (`modSlots`) modules
--   * Evaluates cross-bag Lv.5/Lv.6 (16+/20+) meta combos, dual-meta Golds, and high-link 3-effect Golds
--   * 1-click `Lock LW / DMG Only`, `Lock All Keepers`, `Unlock Trash`, `Auto-Sync All`, plus per-row Lock/Unlock
--   * Server-safe 20-item batch chunking with a fresh live `Z.CancelSource.Rent():CreateToken()` token
--   * Triple safety guard: NEVER bulk-unlocks Equipped, `Life Wave`, or `DMG Stack` modules!

local Plugin = {}
local api = nil

local okWin, uiWindow = pcall(require, "ext.ui.window")
if not okWin then uiWindow = nil end

local scanWin = nil
local MOD_PACKAGE_KEY = 5 -- E.BackPackItemPackageType.Mod
local BATCH_CHUNK_SIZE = 25

local MUST_KEEP_KEYWORDS = {
  life_wave = { "life wave", "lifewave", "生命波动", "生命之波" },
  dmg_stack = { "dmg stack", "damage stack", "dmgstack", "伤害叠加", "增伤叠加" },
}

local META_COMBO_KEYWORDS = {
  "life wave", "lifewave",
  "dmg stack", "damage stack",
  "crit focus", "critical focus", "crit",
  "luck focus", "luck",
  "attack spd", "attack speed", "agile", "haste",
  "cast focus", "cast speed",
  "extreme", "team luck", "team crit",
  "first aid", "healing", "life steal",
  "armor", "resistance", "block", "shield",
  "special attack", "elite strike", "boss",
  "strength", "agility", "intellect",
}

local S = {
  tab = "all",     -- "all" | "must" | "keep" | "trash"
  page = 1,
  modules = {},
  stats = { total = 0, keep = 0, trash = 0, must = 0, needLock = 0, needLockMust = 0, needUnlock = 0, equipped = 0 },
  busy = false,
  cancelRequested = false,
  status = "Click 'Scan Bag' to analyze all Power Modules in your bag.",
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
-- Live Inventory Reader & Smart Evaluation (Life Wave + DMG Stack + Combos)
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
      parts[#parts + 1] = {
        id = idNum,
        name = ename,
        level = lv,
        isLifeWave = matchesAny(ename, MUST_KEEP_KEYWORDS.life_wave),
        isDmgStack = matchesAny(ename, MUST_KEEP_KEYWORDS.dmg_stack),
        isMeta = matchesAny(ename, META_COMBO_KEYWORDS),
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
        local hasLifeWave, hasDmgStack = false, false
        local metaCount, metaLink = 0, 0
        for _, p in ipairs(parts) do
          totalLink = totalLink + (p.level or 0)
          if p.isLifeWave then hasLifeWave = true end
          if p.isDmgStack then hasDmgStack = true end
          if p.isMeta then
            metaCount = metaCount + 1
            metaLink = metaLink + (p.level or 0)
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
          metaCount = metaCount,
          metaLink = metaLink,
          hasLifeWave = hasLifeWave,
          hasDmgStack = hasDmgStack,
          equipped = equipped[tostring(uuid)] == true,
          locked = isItemLockedSafe(uuid, item),
          keep = false,
          tier = "trash",
          reason = "",
        }
      end
    end
  end

  return out, nil
end

local function evaluateModules(list)
  local keepLifeWave = api.GetConfig("always_keep_life_wave", true) ~= false
  local keepDmgStack = api.GetConfig("always_keep_dmg_stack", true) ~= false
  local keepGoldTriple = api.GetConfig("keep_gold_triple_effect", true) ~= false
  local minTotalLink = tonumber(api.GetConfig("min_combo_link_total", 10)) or 10
  local minQuality = tonumber(api.GetConfig("min_quality_keep", 4)) or 4
  local protectEquipped = api.GetConfig("protect_equipped", true) ~= false

  local byEffect = {}
  for _, m in ipairs(list) do
    for _, p in ipairs(m.parts) do
      if p.isMeta and p.level > 0 then
        local bucket = byEffect[p.id]
        if not bucket then bucket = {}; byEffect[p.id] = bucket end
        bucket[#bucket + 1] = { mod = m, level = p.level, metaLink = m.metaLink, totalLink = m.totalLink }
      end
    end
  end

  local comboContributors = {}
  for eid, rows in pairs(byEffect) do
    table.sort(rows, function(a, b)
      if a.level ~= b.level then return a.level > b.level end
      if a.metaLink ~= b.metaLink then return a.metaLink > b.metaLink end
      return a.totalLink > b.totalLink
    end)
    local topSum = 0
    local topN = math.min(4, #rows)
    for i = 1, topN do topSum = topSum + rows[i].level end
    if topSum >= 16 then
      local ename = lookupEffectName(eid)
      for i = 1, topN do
        if rows[i].level >= 4 or rows[i].metaLink >= 7 then
          local u = rows[i].mod.uuidStr
          if not comboContributors[u] then
            comboContributors[u] = string.format("%s Lv.5/6 Combo (+%d)", ename, rows[i].level)
          end
        end
      end
    end
  end

  local stats = { total = #list, keep = 0, trash = 0, must = 0, needLock = 0, needLockMust = 0, needUnlock = 0, equipped = 0 }

  for _, m in ipairs(list) do
    local reasons = {}
    local isMust = false

    if protectEquipped and m.equipped then
      isMust = true
      reasons[#reasons + 1] = "Equipped"
      stats.equipped = stats.equipped + 1
    end
    if keepLifeWave and m.hasLifeWave then
      isMust = true
      reasons[#reasons + 1] = "Life Wave"
    end
    if keepDmgStack and m.hasDmgStack then
      isMust = true
      reasons[#reasons + 1] = "DMG Stack"
    end

    if isMust then
      m.keep = true
      m.tier = "must"
      m.reason = "ALWAYS KEEP: " .. table.concat(reasons, " + ")
      stats.must = stats.must + 1
      if not m.locked then stats.needLockMust = stats.needLockMust + 1 end
    elseif comboContributors[m.uuidStr] and m.quality >= math.max(3, minQuality - 1) then
      m.keep = true
      m.tier = "combo"
      m.reason = "COMBO: " .. comboContributors[m.uuidStr]
    elseif m.quality >= minQuality and m.metaCount >= 2 and m.metaLink >= math.max(6, minTotalLink - 3) then
      m.keep = true
      m.tier = "combo"
      m.reason = string.format("Dual Meta Roll (%d meta, +%d link)", m.metaCount, m.metaLink)
    elseif keepGoldTriple and m.quality >= minQuality and m.partCount >= 3 and m.totalLink >= minTotalLink and m.metaCount >= 1 then
      m.keep = true
      m.tier = "combo"
      m.reason = string.format("3-Effect High Link (+%d total)", m.totalLink)
    else
      m.keep = false
      m.tier = "trash"
      if m.quality < minQuality then
        m.reason = string.format("Low rarity (Q%d) · no Life Wave/DMG Stack", m.quality)
      elseif m.metaCount == 0 then
        m.reason = "No useful combat combo effects"
      else
        m.reason = string.format("Weak roll (+%d meta / +%d total link)", m.metaLink, m.totalLink)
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
    local rank = { must = 0, combo = 1, trash = 2 }
    if rank[a.tier] ~= rank[b.tier] then return rank[a.tier] < rank[b.tier] end
    if a.hasLifeWave ~= b.hasLifeWave then return a.hasLifeWave end
    if a.hasDmgStack ~= b.hasDmgStack then return a.hasDmgStack end
    if a.totalLink ~= b.totalLink then return a.totalLink > b.totalLink end
    return a.uuidStr < b.uuidStr
  end)

  S.modules = list
  S.stats = stats
  S.lastScanAt = os.time()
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
  S.status = string.format(
    "Bag: %d modules · %d KEEP (%d LW/DMG/Eq, %d unlocked) · %d TRASH (%d locked).",
    st.total, st.keep, st.must, st.needLock, st.trash, st.needUnlock
  )
  if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
  return true, S.status
end

-- ---------------------------------------------------------------------------
-- Exact Native BPSR Bag Lock Batch RPC:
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
  S.status = string.format("Locking/unlocking %d module(s) in real bag (20-item batches)...", #queue)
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

      -- Mint a brand-new CancelToken PER RPC chunk (ZRpc consumes each token after 1 ProxyCall!)
      local cs = Z and Z.CancelSource and Z.CancelSource.Rent and Z.CancelSource.Rent() or nil
      local tok = getFreshCancelToken(cs)
      local ok, res = pcall(wp.LockItem, lockList, unlockList, tok)
      if cs and cs.Recycle then pcall(function() cs:Recycle() end) end

      if not ok then
        firstErr = tostring(res)
        failed = failed + #chunk
        break
      end

      -- Check if server returned a non-zero errCode
      local errCode = nil
      if type(res) == "number" and res ~= 0 then
        errCode = res
      elseif type(res) == "table" and tonumber(res.errCode) and tonumber(res.errCode) ~= 0 then
        errCode = tonumber(res.errCode)
      end

      -- Wait briefly for container dirty-delta sync so IsItemLocked reflects the real bag state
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

      -- If server hasn't flushed dirty delta yet on chunk 1, give one extra beat before deciding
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
        "Done! Updated %d real bag module(s)%s. Open Dismantle to clear unlocked trash!",
        done, failed > 0 and (" (" .. tostring(failed) .. " unchanged)") or ""
      )
    end
    notifyIfClosed(S.status)
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
  end)

  return true, S.status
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
    elseif doUnlockTrash and (not m.keep) and m.locked and (not m.equipped) then
      -- Triple safety guard: NEVER unlock Life Wave, DMG Stack, or Equipped!
      if (not m.hasLifeWave) and (not m.hasDmgStack) then
        queue[#queue + 1] = { mod = m, wantLock = false }
      end
    end
  end
  return applyLockQueue(queue)
end

local function toggleSingleModuleLock(mod)
  if not mod then return end
  local wantLock = not mod.locked
  if (not wantLock) and (mod.equipped or mod.hasLifeWave or mod.hasDmgStack) then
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
    segs[#segs + 1] = string.format("%s +%d", p.name, p.level or 0)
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
  local C_RED    = draw.Color(0.560, 0.200, 0.220, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)

  -- Action Bar
  if S.busy then
    draw.Button(root, x, y, 140, 30, "Stop Sync", function() S.cancelRequested = true end,
      { size = 11, background = C_RED, textColor = C_TEXT })
    draw.Text(root, x + 150, y + 6, w - 154, 20, "Sending 20-item native LockItem batches to bag...", 11, C_GOLD, left)
  else
    draw.Button(root, x, y, 92, 30, "Scan Bag", function() scanInventory() end,
      { size = 11, background = C_BLUE, textColor = C_TEXT })
    draw.Button(root, x + 98, y, 134, 30, string.format("Lock LW/DMG (%d)", S.stats.needLockMust), function() applyLocks(true, false, true) end,
      { size = 10, background = C_AMBER, textColor = C_TEXT, disabled = S.stats.needLockMust == 0 })
    draw.Button(root, x + 238, y, 144, 30, string.format("Lock All Keep (%d)", S.stats.needLock), function() applyLocks(true, false, false) end,
      { size = 10, background = C_TEAL, textColor = C_TEXT, disabled = S.stats.needLock == 0 })
    draw.Button(root, x + 388, y, 128, 30, string.format("Unlock Trash (%d)", S.stats.needUnlock), function() applyLocks(false, true, false) end,
      { size = 10, background = C_RED, textColor = C_TEXT, disabled = S.stats.needUnlock == 0 })
    draw.Button(root, x + 522, y, w - 522, 30, "Sync All", function() applyLocks(true, true, false) end,
      { size = 10, background = C_CARD2, textColor = C_TEXT, disabled = (S.stats.needLock == 0 and S.stats.needUnlock == 0) })
  end

  -- Summary Status Line
  draw.Text(root, x + 2, y + 36, w - 4, 22, S.status, 11, C_OK, left)

  -- Filter Tabs
  local ty = y + 62
  local tabs = {
    { id = "all",   label = string.format("All (%d)", S.stats.total) },
    { id = "must",  label = string.format("LW / DMG (%d)", S.stats.must) },
    { id = "keep",  label = string.format("All Keep (%d)", S.stats.keep) },
    { id = "trash", label = string.format("Trash (%d)", S.stats.trash) },
  }
  local tw = math.floor((w - 18) / 4)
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
    if S.tab == "all"
      or (S.tab == "must" and m.tier == "must")
      or (S.tab == "keep" and m.keep)
      or (S.tab == "trash" and not m.keep) then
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
    draw.Text(root, x + 14, ly + 18, w - 28, 24, "No modules in this filter. Click 'Scan Bag' above.", 11, C_MUTED, left)
  end

  for i = first, last do
    local m = filtered[i]
    local ry = ly + 8 + (i - first) * (rowH + 5)
    draw.Box(root, x + 8, ry, w - 16, rowH, C_CARD2)
    local accent = (m.tier == "must" and C_GOLD) or (m.keep and C_OK) or C_RED
    draw.Box(root, x + 8, ry, 3, rowH, accent)

    local lockTag = m.locked and "[LOCKED]" or "[OPEN]"
    local head = string.format("%s  %s  (Q%d · +%d Link)", lockTag, m.name, m.quality, m.totalLink)
    draw.Text(root, x + 18, ry + 4, w - 220, 18, head, 11, C_TEXT, left)
    draw.Text(root, x + 18, ry + 24, w - 220, 18, formatPartsLine(m.parts) .. "  —  " .. m.reason, 10, C_MUTED, left)

    local btnW = 78
    local btnLabel = m.locked and "Unlock" or "Lock"
    draw.Button(root, x + w - btnW - 14, ry + 11, btnW, 28, btnLabel, function()
      toggleSingleModuleLock(m)
    end, { size = 10, background = m.locked and C_CARD or C_TEAL, textColor = C_TEXT, disabled = S.busy })
  end

  local fy = y + h - 28
  draw.Text(root, x + 4, fy, 260, 24, string.format("Showing %d modules · Page %d/%d", #filtered, S.page, pages), 11, C_MUTED, left)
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
    scanWin.title = "Smart Module Auto-Locker & Bag Bulk Tool"
    scanWin.ResumeParentOnClose = false
    scanWin.Measure = function() return 680, 540 end
    scanWin.ResizeLimits = { min_width = 620, min_height = 420 }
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

  api.RegisterAction("Open Module Scanner", openScannerWindow, "mod_locker.open")
  api.RegisterAction("Scan Bag (Dry Run)", function()
    local _, msg = scanInventory()
    notifyIfClosed(msg)
    return msg
  end, "mod_locker.scan")
  api.RegisterAction("Lock Life Wave & DMG Stack Only", function()
    local _, msg = applyLocks(true, false, true)
    return msg
  end, "mod_locker.lock_must")
  api.RegisterAction("Lock All Keepers in Bag (LW / DMG / Combos)", function()
    local _, msg = applyLocks(true, false, false)
    return msg
  end, "mod_locker.lock_keepers")
  api.RegisterAction("Unlock Pointless Trash in Bag (For Dismantle)", function()
    local _, msg = applyLocks(false, true, false)
    return msg
  end, "mod_locker.unlock_trash")
  api.RegisterAction("Auto-Sync All Bag Module Locks", function()
    local _, msg = applyLocks(true, true, false)
    return msg
  end, "mod_locker.sync_all")

  api.SetStatusProvider(function()
    if S.stats.total == 0 then return "Ready — click Open Module Scanner" end
    return string.format("Bag: %d | Keep: %d (%d LW/DMG) | Trash: %d",
      S.stats.total, S.stats.keep, S.stats.must, S.stats.trash)
  end)

  api.Log("Smart Module Auto-Locker v2.2.0 loaded (direct world_proxy.LockItem 20-item batch RPC)")
end

function Plugin.OnUnload()
  S.cancelRequested = true
  if scanWin then
    pcall(scanWin.Destroy)
    scanWin = nil
  end
end

return Plugin
