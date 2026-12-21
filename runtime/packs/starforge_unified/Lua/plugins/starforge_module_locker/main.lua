-- StarForge Smart Module Auto-Locker & Combo Scanner (`starforge_module_locker`)
-- Scans your entire BPSR Power Module inventory (`E.BackPackItemPackageType.Mod` = 5),
-- reads every module's exact rarity, ModType, rolled effects (`ModNewAttr.ModParts`), and
-- Link Levels (`ModPartLevel.Levels` + `ModInfos[uuid].InitLinkNums` fallback), runs a
-- cross-inventory combo/breakpoint evaluation, and lets you preview & safely Lock Keepers
-- or Unlock pointless trash for effortless dismantling.
--
-- Protection guarantees:
--   * ALWAYS keeps & locks any module containing `Life Wave` or `DMG Stack` (configurable, ON by default)
--   * ALWAYS protects currently equipped modules (`CharSerialize.Mod.ModSlots`)
--   * Evaluates cross-bag Link Level 5/6 (16+/20+) synergy combos across all meta DPS/Support/Tank effects
--   * Dry-Run Scanner Window lets you inspect every single KEEP / TRASH reason before touching any lock!

local Plugin = {}
local api = nil

local okWin, uiWindow = pcall(require, "ext.ui.window")
if not okWin then uiWindow = nil end

local scanWin = nil
local MOD_PACKAGE_KEY = 5 -- E.BackPackItemPackageType.Mod

-- Core & Meta effect keyword tables (case-insensitive substring matching on localized ModEffectTable names)
local MUST_KEEP_KEYWORDS = {
  life_wave = { "life wave", "lifewave", "生命波动", "生命之波" },
  dmg_stack = { "dmg stack", "damage stack", "dmgstack", "伤害叠加", "增伤叠加" },
}

-- High-value meta combo effects across DPS / Support / Tank builds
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
  modules = {},    -- evaluated list
  stats = { total = 0, keep = 0, trash = 0, must = 0, needLock = 0, needUnlock = 0, equipped = 0 },
  busy = false,
  status = "Click 'Scan Inventory' to analyze all Power Modules in your bag.",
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
    -- Primary: ModEffectTableMgr (try GetRow(eid) or scan GetDatas() once)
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

-- ---------------------------------------------------------------------------
-- Live Inventory Reader (CharSerialize.itemPackage.packages[5] + modSlots)
-- ---------------------------------------------------------------------------

local function isItemLockedSafe(uuid, itemObj)
  local locked = false
  local pkgType = getModPackageType()
  pcall(function()
    local lvm = Z and Z.VMMgr and Z.VMMgr.GetVM("item_lock")
    if lvm and type(lvm.IsItemLocked) == "function" then
      locked = lvm.IsItemLocked(uuid, pkgType) == true
      return
    end
    if itemObj and itemObj.bindFlag ~= nil then
      -- Fallback only if item_lock VM absent
      if itemObj.isLock == true then locked = true end
    end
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
  local pkgType = getModPackageType()
  local equipped = readEquippedModuleSet()
  local cs = Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize
  if not cs then return out, "Character inventory not loaded yet." end

  local pkg = cs.itemPackage and cs.itemPackage.packages and cs.itemPackage.packages[pkgType]
  local items = pkg and pkg.items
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
          tier = "trash", -- "must" | "combo" | "trash"
          reason = "",
        }
      end
    end
  end

  return out, nil
end

-- ---------------------------------------------------------------------------
-- Smart Evaluation & Cross-Inventory Combo Synergy Pass
-- ---------------------------------------------------------------------------

local function evaluateModules(list)
  local keepLifeWave = api.GetConfig("always_keep_life_wave", true) ~= false
  local keepDmgStack = api.GetConfig("always_keep_dmg_stack", true) ~= false
  local keepGoldTriple = api.GetConfig("keep_gold_triple_effect", true) ~= false
  local minTotalLink = tonumber(api.GetConfig("min_combo_link_total", 10)) or 10
  local minQuality = tonumber(api.GetConfig("min_quality_keep", 4)) or 4
  local protectEquipped = api.GetConfig("protect_equipped", true) ~= false

  -- Pass 1: Cross-bag synergy tracking — for each meta effect ID, find the top 4 highest-Link
  -- modules in the player's bag that can combine to reach Lv.5/Lv.6 (16+/20+) breakpoints!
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
    -- Check if the top 4 modules for this effect can reach a real Link breakpoint (>= 16 = Lv.5+)
    local topSum = 0
    local topN = math.min(4, #rows)
    for i = 1, topN do topSum = topSum + rows[i].level end
    if topSum >= 16 then
      local ename = lookupEffectName(eid)
      for i = 1, topN do
        -- Only mark modules with a strong contribution (>= 4 link or high dual-meta roll)
        if rows[i].level >= 4 or rows[i].metaLink >= 7 then
          local u = rows[i].mod.uuidStr
          if not comboContributors[u] then
            comboContributors[u] = string.format("%s Lv.5/6 Combo (+%d)", ename, rows[i].level)
          end
        end
      end
    end
  end

  -- Pass 2: Assign final KEEP / TRASH verdicts
  local stats = { total = #list, keep = 0, trash = 0, must = 0, needLock = 0, needUnlock = 0, equipped = 0 }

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
    "Scanned %d modules: %d KEEP (%d Life Wave/DMG Stack/Eq, %d need lock) · %d TRASH (%d locked).",
    st.total, st.keep, st.must, st.needLock, st.trash, st.needUnlock
  )
  if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
  return true, S.status
end

-- ---------------------------------------------------------------------------
-- Safe Rate-Limited Lock / Unlock Execution via BPSR item_lock VM
-- ---------------------------------------------------------------------------

local function invokeLockRpc(uuid, wantLock, token)
  local pkgType = getModPackageType()
  local lvm = Z and Z.VMMgr and Z.VMMgr.GetVM("item_lock")
  if lvm then
    if wantLock then
      for _, fnName in ipairs({ "AsyncLockItem", "AsyncReqLockItem", "LockItem" }) do
        if type(lvm[fnName]) == "function" then
          local ok = pcall(lvm[fnName], uuid, pkgType, token)
          if ok then return true end
        end
      end
    else
      for _, fnName in ipairs({ "AsyncUnlockItem", "AsyncUnLockItem", "AsyncReqUnlockItem", "UnlockItem" }) do
        if type(lvm[fnName]) == "function" then
          local ok = pcall(lvm[fnName], uuid, pkgType, token)
          if ok then return true end
        end
      end
    end
    for _, fnName in ipairs({ "AsyncSetItemLock", "AsyncChangeItemLock", "SetItemLock" }) do
      if type(lvm[fnName]) == "function" then
        local ok = pcall(lvm[fnName], uuid, pkgType, wantLock, token)
        if ok then return true end
      end
    end
  end
  -- Fallback via worldProxy if present
  local okWp, wp = pcall(require, "zproxy.world_proxy")
  if okWp and type(wp) == "table" then
    local fn = wantLock and wp.LockItem or wp.UnlockItem
    if type(fn) == "function" then
      local ok = pcall(fn, { itemUuid = uuid, packageType = pkgType }, token)
      if ok then return true end
    end
  end
  return false
end

local function applyLocks(doLockKeepers, doUnlockTrash)
  if S.busy then return false, "Lock sync already running..." end
  if #S.modules == 0 then
    local ok, err = scanInventory()
    if not ok then return false, err end
  end

  local queue = {}
  for _, m in ipairs(S.modules) do
    if doLockKeepers and m.keep and (not m.locked) then
      queue[#queue + 1] = { mod = m, wantLock = true }
    elseif doUnlockTrash and (not m.keep) and m.locked and (not m.equipped) then
      -- Triple safety guard: NEVER unlock Life Wave, DMG Stack, or Equipped!
      if (not m.hasLifeWave) and (not m.hasDmgStack) then
        queue[#queue + 1] = { mod = m, wantLock = false }
      end
    end
  end

  if #queue == 0 then
    S.status = "All modules are already in the desired lock state!"
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
    return true, S.status
  end

  S.busy = true
  S.status = string.format("Applying lock changes to %d module(s)...", #queue)
  if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end

  api.RunCoro(function()
    local done, failed = 0, 0
    local cs = Z.CancelSource.Rent()
    local tok = cs:CreateToken()
    for i, job in ipairs(queue) do
      local ok = invokeLockRpc(job.mod.uuid, job.wantLock, tok)
      if ok then
        job.mod.locked = job.wantLock
        done = done + 1
      else
        failed = failed + 1
      end
      if i % 5 == 0 then
        S.status = string.format("Syncing locks... %d / %d", i, #queue)
        if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
      end
      -- Gentle 120ms pacing so the game server never rate-limits lock RPCs
      pcall(function() Z.Delay(0.12, tok) end)
    end
    cs:Recycle()
    S.busy = false
    scanInventory()
    S.status = string.format("Lock sync finished: %d updated%s. Open Dismantle to clear unlocked trash!",
      done, failed > 0 and (", " .. tostring(failed) .. " failed — check item_lock VM") or "")
    api.Toast(S.status)
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
  end)

  return true, S.status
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
  local C_RED    = draw.Color(0.560, 0.200, 0.220, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)

  -- Action Bar
  draw.Button(root, x, y, 126, 30, "Scan Bag", function() scanInventory() end,
    { size = 11, background = C_BLUE, textColor = C_TEXT, disabled = S.busy })
  draw.Button(root, x + 132, y, 134, 30, "Lock Keepers", function() applyLocks(true, false) end,
    { size = 11, background = C_TEAL, textColor = C_TEXT, disabled = S.busy or S.stats.needLock == 0 })
  draw.Button(root, x + 272, y, 134, 30, "Unlock Trash", function() applyLocks(false, true) end,
    { size = 11, background = C_RED, textColor = C_TEXT, disabled = S.busy or S.stats.needUnlock == 0 })
  draw.Button(root, x + 412, y, w - 412, 30, "Auto-Sync All", function() applyLocks(true, true) end,
    { size = 11, background = C_CARD2, textColor = C_TEXT, disabled = S.busy or (S.stats.needLock == 0 and S.stats.needUnlock == 0) })

  -- Summary Status Line
  draw.Text(root, x + 2, y + 36, w - 4, 22, S.status, 11, C_OK, left)

  -- Filter Tabs
  local ty = y + 62
  local tabs = {
    { id = "all",   label = string.format("All (%d)", S.stats.total) },
    { id = "must",  label = string.format("Life Wave / DMG (%d)", S.stats.must) },
    { id = "keep",  label = string.format("All Keep (%d)", S.stats.keep) },
    { id = "trash", label = string.format("Dismantle Trash (%d)", S.stats.trash) },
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

  -- Filtered List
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
  local listH = math.max(160, h - (ly - y) - 36)
  draw.Box(root, x, ly, w, listH, C_BORDER)
  draw.Box(root, x + 1, ly + 1, w - 2, listH - 2, C_CARD)

  local rowH = 48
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
    draw.Text(root, x + 18, ry + 4, w - 190, 18, head, 11, C_TEXT, left)
    draw.Text(root, x + 18, ry + 24, w - 190, 18, formatPartsLine(m.parts), 10, C_MUTED, left)
    draw.Text(root, x + w - 170, ry + 14, 156, 20, m.keep and "KEEP" or "DISMANTLE", 11, accent, left)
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
    scanWin.title = "Smart Module Auto-Locker & Combo Scanner"
    scanWin.ResumeParentOnClose = false
    scanWin.Measure = function() return 640, 520 end
    scanWin.ResizeLimits = { min_width = 540, min_height = 420 }
  end
  scanInventory()
  scanWin.Open()
  return "Opened Module Scanner"
end

function Plugin.OnLoad(a)
  api = a

  api.OnCleanup(function()
    if scanWin then
      pcall(scanWin.Destroy)
      scanWin = nil
    end
  end)

  api.RegisterAction("Open Module Scanner", openScannerWindow, "mod_locker.open")
  api.RegisterAction("Scan Bag (Dry Run)", function()
    local _, msg = scanInventory()
    api.Toast(msg)
    return msg
  end, "mod_locker.scan")
  api.RegisterAction("Lock All Keepers (Life Wave / DMG / Combos)", function()
    local _, msg = applyLocks(true, false)
    return msg
  end, "mod_locker.lock_keepers")
  api.RegisterAction("Unlock Pointless Trash (For Dismantle)", function()
    local _, msg = applyLocks(false, true)
    return msg
  end, "mod_locker.unlock_trash")
  api.RegisterAction("Auto-Sync All Module Locks", function()
    local _, msg = applyLocks(true, true)
    return msg
  end, "mod_locker.sync_all")

  api.SetStatusProvider(function()
    if S.stats.total == 0 then return "Not scanned yet — click Open Module Scanner" end
    return string.format("Bag: %d | Keep: %d (%d LW/DMG) | Trash: %d",
      S.stats.total, S.stats.keep, S.stats.must, S.stats.trash)
  end)

  api.Log("Smart Module Auto-Locker & Combo Scanner loaded (Life Wave + DMG Stack always protected)")
end

function Plugin.OnUnload()
  if scanWin then
    pcall(scanWin.Destroy)
    scanWin = nil
  end
end

return Plugin
