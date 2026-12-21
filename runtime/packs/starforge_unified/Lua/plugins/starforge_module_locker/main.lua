-- StarForge Smart Module Auto-Locker & Combo Scanner v2.1.0 (`starforge_module_locker`)
-- Procedurally locks/unlocks Power Modules directly in your real BPSR bag (`E.BackPackItemPackageType.Mod` = 5):
--   1. Scans every module in your bag, reads rarity, ModType, rolled effects (`modNewAttr.modParts`),
--      and live Link Levels (`modPartLevel.levels` + `modInfos[uuid].initLinkNums` fallback).
--   2. ALWAYS keeps & locks `Life Wave`, `DMG Stack`, and currently Equipped modules (`modSlots`),
--      plus cross-bag Lv.5/Lv.6 (16+/20+) meta combo contributors, dual-meta rolls, and high-link Golds.
--   3. Hooks BPSR's native bag lock process (`item_lock` VM + `zproxy.world_proxy` lock RPCs)
--      non-destructively: locking/unlocking ANY 1 module in your bag captures the exact native RPC
--      structure (single item, single list, dual lock/unlock lists, UUID map, or struct array),
--      replaces any UI cancelToken userdata with a fresh live token, and replays in server-safe
--      20-item chunks across your entire bag!

local Plugin = {}
local api = nil

local okWin, uiWindow = pcall(require, "ext.ui.window")
if not okWin then uiWindow = nil end

local scanWin = nil
local MOD_PACKAGE_KEY = 5 -- E.BackPackItemPackageType.Mod
local BATCH_CHUNK_SIZE = 20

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
  stats = { total = 0, keep = 0, trash = 0, must = 0, needLock = 0, needUnlock = 0, equipped = 0 },
  busy = false,
  cancelRequested = false,
  status = "Click 'Scan Bag' to analyze all Power Modules in your inventory.",
  lastScanAt = 0,
  -- Live Hook & Discovery State
  hooksInstalled = false,
  installedHooks = {},
  discoveredVmFns = {},
  discoveredProxyFns = {},
  capturedProxy = nil,
  capturedProxyLock = nil,
  capturedProxyUnlock = nil,
  capturedVm = nil,
  capturedVmLock = nil,
  capturedVmUnlock = nil,
  replaying = false,
  hookStatus = "Hook ready — lock/unlock 1 module in bag to capture exact native lock call.",
  lastDiagLog = "",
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

local function isBagModuleUuid(val)
  if val == nil then return false end
  local t = type(val)
  if t ~= "number" and t ~= "string" and t ~= "userdata" then return false end
  local s = tostring(val)
  if s == "" or s == "0" then return false end
  local items = getBagItemsMap()
  if type(items) ~= "table" then return false end
  if items[val] ~= nil then return true end
  local n = tonumber(s)
  if n and items[n] ~= nil then return true end
  for k, item in pairs(items) do
    if tostring(k) == s or (type(item) == "table" and tostring(item.uuid) == s) then
      return true
    end
  end
  return false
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
-- Compact Serializer for Diagnostics
-- ---------------------------------------------------------------------------

local function serializeShort(v, depth)
  depth = depth or 0
  if depth > 4 then return "..." end
  local tv = type(v)
  if tv == "table" then
    local parts = {}
    local n = 0
    for k, val in pairs(v) do
      n = n + 1
      if n > 12 then parts[#parts + 1] = "..."; break end
      parts[#parts + 1] = tostring(k) .. "=" .. serializeShort(val, depth + 1)
    end
    return "{" .. table.concat(parts, ", ") .. "}"
  elseif tv == "string" then
    return string.format("%q", v)
  else
    return tostring(v) .. "(" .. tv .. ")"
  end
end

local function writeDiagFile(extraLine)
  if extraLine and extraLine ~= "" then
    S.lastDiagLog = S.lastDiagLog .. "\n" .. extraLine
  end
  pcall(function()
    local lines = {
      "=== StarForge Module Locker v2.1.0 Diagnostics ===",
      "Hook Status: " .. tostring(S.hookStatus),
      "item_lock VM fns (" .. tostring(#S.discoveredVmFns) .. "): " .. table.concat(S.discoveredVmFns, ", "),
      "world_proxy lock fns (" .. tostring(#S.discoveredProxyFns) .. "): " .. table.concat(S.discoveredProxyFns, ", "),
    }
    if S.capturedProxy then lines[#lines + 1] = "capturedProxy: " .. S.capturedProxy.fnName .. " args=" .. serializeShort(S.capturedProxy.argTemplates) end
    if S.capturedProxyLock then lines[#lines + 1] = "capturedProxyLock: " .. S.capturedProxyLock.fnName .. " args=" .. serializeShort(S.capturedProxyLock.argTemplates) end
    if S.capturedProxyUnlock then lines[#lines + 1] = "capturedProxyUnlock: " .. S.capturedProxyUnlock.fnName .. " args=" .. serializeShort(S.capturedProxyUnlock.argTemplates) end
    if S.capturedVm then lines[#lines + 1] = "capturedVm: " .. S.capturedVm.fnName .. " args=" .. serializeShort(S.capturedVm.argTemplates) end
    if S.capturedVmLock then lines[#lines + 1] = "capturedVmLock: " .. S.capturedVmLock.fnName .. " args=" .. serializeShort(S.capturedVmLock.argTemplates) end
    if S.capturedVmUnlock then lines[#lines + 1] = "capturedVmUnlock: " .. S.capturedVmUnlock.fnName .. " args=" .. serializeShort(S.capturedVmUnlock.argTemplates) end
    if S.lastDiagLog ~= "" then lines[#lines + 1] = "--- Events ---" .. S.lastDiagLog end

    local f = io.open("Lua/runtime/module_locker_diag.txt", "w")
    if f then f:write(table.concat(lines, "\n") .. "\n"); f:close() end
  end)
end

-- ---------------------------------------------------------------------------
-- Live Native Bag Lock Hook & Template Capture (Single + All 4 Batch Shapes!)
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

local function deepCopyAndTag(val, meta, depth, parentKey)
  depth = depth or 0
  if depth > 5 then return val end
  local tv = type(val)

  if tv == "userdata" then
    if isBagModuleUuid(val) then
      meta.foundUuid = val
      return "__SF_UUID__"
    end
    -- Any non-UUID userdata in a lock RPC is almost always a ZCancelToken!
    -- NEVER retain a stale/disposed UI CancelToken; always replace with a fresh token on replay!
    meta.hasToken = true
    return "__SF_TOKEN__"
  end

  if tv == "number" or tv == "string" then
    if isBagModuleUuid(val) then
      meta.foundUuid = val
      return "__SF_UUID__"
    end
    if parentKey then
      local lk = tostring(parentKey):lower()
      if lk:find("lock") or lk:find("state") or lk:find("flag") or lk:find("op") or lk:find("type") then
        if val == 0 or val == 1 then
          meta.lockIntKey = parentKey
          meta.capturedLockVal = (val == 1)
          return "__SF_LOCK_INT__"
        end
      end
    end
    return val
  end

  if tv == "boolean" then
    meta.hasBool = true
    meta.capturedLockVal = val
    return "__SF_LOCK_BOOL__"
  end

  if tv == "table" then
    -- 1. Array of scalar UUIDs: { uuid1, uuid2, ... }
    if #val > 0 and isBagModuleUuid(val[1]) then
      meta.foundUuid = val[1]
      meta.isBatchList = true
      local lk = tostring(parentKey or ""):lower()
      if lk:find("unlock") then
        meta.batchUnlockListKey = parentKey
        return "__SF_UUID_UNLOCK_LIST__"
      else
        meta.batchLockListKey = parentKey
        return "__SF_UUID_LOCK_LIST__"
      end
    end

    -- 2. Array of per-item structs: { { itemUuid = 1001, isLock = true }, ... }
    if #val > 0 and type(val[1]) == "table" then
      local subMeta = { foundUuid = nil, hasBool = false, lockIntKey = nil }
      local elemTpl = deepCopyAndTag(val[1], subMeta, depth + 1, parentKey)
      if subMeta.foundUuid ~= nil then
        meta.foundUuid = subMeta.foundUuid
        meta.isStructArray = true
        if subMeta.hasBool then meta.hasBool = true end
        if subMeta.lockIntKey then meta.lockIntKey = subMeta.lockIntKey end
        return { __sf_kind = "STRUCT_ARRAY", elem = elemTpl }
      end
    end

    -- 3. Map keyed by UUID: { [uuid] = true | 1 | { ... } }
    local mapUuidSample = nil
    local mapValSample = nil
    for k, v in pairs(val) do
      if isBagModuleUuid(k) then
        mapUuidSample = k
        mapValSample = v
        break
      end
    end
    if mapUuidSample ~= nil then
      meta.foundUuid = mapUuidSample
      meta.isBatchMap = true
      local valTpl = nil
      if type(mapValSample) == "boolean" then
        meta.batchMapValMode = "bool"
      elseif type(mapValSample) == "number" then
        meta.batchMapValMode = "int"
      elseif type(mapValSample) == "table" then
        meta.batchMapValMode = "table"
        local subMeta = {}
        valTpl = deepCopyAndTag(mapValSample, subMeta, depth + 1, "mapVal")
      else
        meta.batchMapValMode = "raw"
        valTpl = mapValSample
      end
      return { __sf_kind = "UUID_MAP", mode = meta.batchMapValMode, valTpl = valTpl }
    end

    -- 4. Request struct table: recurse on all keys
    local copy = {}
    for k, v in pairs(val) do
      local lk = tostring(k):lower()
      if type(v) == "table" and next(v) == nil and (lk:find("lock") or lk:find("uuid") or lk:find("item")) then
        if lk:find("unlock") then
          copy[k] = "__SF_UUID_UNLOCK_LIST__"
          meta.hasDualBatchLists = true
        elseif lk:find("lock") then
          copy[k] = "__SF_UUID_LOCK_LIST__"
          meta.hasDualBatchLists = true
        else
          copy[k] = {}
        end
      else
        copy[k] = deepCopyAndTag(v, meta, depth + 1, k)
      end
    end
    return copy
  end

  return val
end

local function materializeTemplate(tpl, uuid, wantLock, tok, batchJobs, batchLockUuids, batchUnlockUuids, hasDual)
  if tpl == "__SF_UUID__" then return uuid end
  if tpl == "__SF_LOCK_BOOL__" then return wantLock == true end
  if tpl == "__SF_LOCK_INT__" then return wantLock and 1 or 0 end
  if tpl == "__SF_TOKEN__" then return tok end
  if tpl == "__SF_UUID_LOCK_LIST__" then
    if not hasDual and batchJobs then
      local all = {}
      for _, jb in ipairs(batchJobs) do all[#all + 1] = jb.mod.uuid end
      return all
    end
    if batchLockUuids then return batchLockUuids end
    return wantLock and { uuid } or {}
  end
  if tpl == "__SF_UUID_UNLOCK_LIST__" then
    if not hasDual and batchJobs then
      local all = {}
      for _, jb in ipairs(batchJobs) do all[#all + 1] = jb.mod.uuid end
      return all
    end
    if batchUnlockUuids then return batchUnlockUuids end
    return (not wantLock) and { uuid } or {}
  end
  if type(tpl) == "table" then
    if tpl.__sf_kind == "STRUCT_ARRAY" then
      local arr = {}
      if batchJobs then
        for _, job in ipairs(batchJobs) do
          arr[#arr + 1] = materializeTemplate(tpl.elem, job.mod.uuid, job.wantLock, tok, nil, nil, nil, hasDual)
        end
      else
        arr[1] = materializeTemplate(tpl.elem, uuid, wantLock, tok, nil, nil, nil, hasDual)
      end
      return arr
    elseif tpl.__sf_kind == "UUID_MAP" then
      local m = {}
      local function makeVal(u, wl)
        if tpl.mode == "bool" then return wl == true end
        if tpl.mode == "int" then return wl and 1 or 0 end
        if tpl.mode == "table" then return materializeTemplate(tpl.valTpl, u, wl, tok, nil, nil, nil, hasDual) end
        return tpl.valTpl
      end
      if batchJobs then
        for _, job in ipairs(batchJobs) do
          m[job.mod.uuid] = makeVal(job.mod.uuid, job.wantLock)
        end
      else
        m[uuid] = makeVal(uuid, wantLock)
      end
      return m
    end

    local out = {}
    for k, v in pairs(tpl) do
      out[k] = materializeTemplate(v, uuid, wantLock, tok, batchJobs, batchLockUuids, batchUnlockUuids, hasDual)
    end
    return out
  end
  return tpl
end

local function isReadOnlyLockFn(name)
  local low = tostring(name or ""):lower()
  if low:find("^is") or low:find("^get") or low:find("^check") or low:find("^can")
    or low:find("^has") or low:find("^open") or low:find("^close") or low:find("^enter")
    or low:find("^exit") or low:find("^show") or low:find("^hide") or low:find("^clear")
    or low:find("^init") or low:find("^uninit") then
    return true
  end
  return false
end

local function recordHookCapture(sourceTag, targetTbl, fnName, origFn, args, argc)
  local meta = {
    foundUuid = nil,
    hasBool = false,
    hasToken = false,
    isBatchList = false,
    isBatchMap = false,
    isStructArray = false,
    hasDualBatchLists = false,
    capturedLockVal = nil,
    lockIntKey = nil,
  }
  local argTemplates = {}
  local hasSelf = (argc >= 1 and args[1] == targetTbl)
  local startIdx = hasSelf and 2 or 1

  for i = startIdx, argc do
    argTemplates[#argTemplates + 1] = deepCopyAndTag(args[i], meta, 0, nil)
  end

  if meta.foundUuid == nil then return end

  local lowName = tostring(fnName):lower()
  local fnSpecificDirection = nil
  if lowName:find("unlock") then
    fnSpecificDirection = false
  elseif (not meta.hasBool) and (not meta.lockIntKey) and (not meta.isBatchMap) and (not meta.hasDualBatchLists) then
    fnSpecificDirection = true
  end

  local rec = {
    source = sourceTag,
    target = targetTbl,
    fnName = fnName,
    origFn = origFn,
    hasSelf = hasSelf,
    argTemplates = argTemplates,
    meta = meta,
    fnSpecificDirection = fnSpecificDirection,
  }

  if sourceTag == "world_proxy" then
    if fnSpecificDirection == false then
      S.capturedProxyUnlock = rec
    elseif fnSpecificDirection == true then
      S.capturedProxyLock = rec
    else
      S.capturedProxy = rec
    end
  else
    if fnSpecificDirection == false then
      S.capturedVmUnlock = rec
    elseif fnSpecificDirection == true then
      S.capturedVmLock = rec
    else
      S.capturedVm = rec
    end
  end

  local modeLabel = (meta.isStructArray and "BATCH-STRUCT")
    or (meta.isBatchMap and ("BATCH-MAP:" .. tostring(meta.batchMapValMode)))
    or (meta.hasDualBatchLists and "BATCH-DUAL")
    or (meta.isBatchList and "BATCH-LIST")
    or "SINGLE"
  S.hookStatus = string.format("Bag Hook CAPTURED: %s.%s (%s) — Ready for bulk!", sourceTag, fnName, modeLabel)
  writeDiagFile("CAPTURED " .. sourceTag .. "." .. fnName .. " mode=" .. modeLabel .. " tpl=" .. serializeShort(argTemplates))
  if api and api.Log then api.Log(S.hookStatus) end
  if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
end

local function installHooksOnTable(sourceTag, tbl, filterLockNameOnly, outList)
  if type(tbl) ~= "table" then return end
  local names = {}
  for k, v in pairs(tbl) do
    if type(k) == "string" and type(v) == "function" then
      local low = k:lower()
      local match = (not filterLockNameOnly) or (low:find("lock") ~= nil)
      if match then
        names[#names + 1] = k
        if not isReadOnlyLockFn(k) then
          local origFn = v
          tbl[k] = function(...)
            if not S.replaying then
              local args = table.pack(...)
              pcall(recordHookCapture, sourceTag, tbl, k, origFn, args, args.n)
            end
            return origFn(...)
          end
          S.installedHooks[#S.installedHooks + 1] = { target = tbl, key = k, orig = origFn }
        end
      end
    end
  end
  table.sort(names)
  for _, n in ipairs(names) do outList[#outList + 1] = n end
end

local function installNativeBagLockHooks()
  if S.hooksInstalled then return end
  if api and api.GetConfig and api.GetConfig("hook_bag_lock_process", true) == false then
    S.hookStatus = "Bag hook disabled in config (using direct VM/proxy calls)."
    return
  end
  S.discoveredVmFns = {}
  S.discoveredProxyFns = {}

  pcall(function()
    local lvm = Z and Z.VMMgr and Z.VMMgr.GetVM("item_lock")
    if type(lvm) == "table" then
      installHooksOnTable("item_lock", lvm, false, S.discoveredVmFns)
    end
  end)
  pcall(function()
    local okWp, wp = pcall(require, "zproxy.world_proxy")
    if okWp and type(wp) == "table" then
      installHooksOnTable("world_proxy", wp, true, S.discoveredProxyFns)
    end
  end)

  S.hooksInstalled = true
  S.hookStatus = string.format(
    "Bag Hook ACTIVE (%d item_lock · %d proxy fns) — lock 1 module in bag to capture exact call.",
    #S.discoveredVmFns, #S.discoveredProxyFns
  )
  writeDiagFile("Hooks installed")
end

local function uninstallNativeBagLockHooks()
  for i = #S.installedHooks, 1, -1 do
    local h = S.installedHooks[i]
    pcall(function()
      if type(h.target) == "table" and h.orig then
        h.target[h.key] = h.orig
      end
    end)
  end
  S.installedHooks = {}
  S.hooksInstalled = false
end

local function dumpLockDiagnostics()
  writeDiagFile("Manual diag dump")
  return string.format("Saved %d item_lock & %d proxy fns to Lua/runtime/module_locker_diag.txt",
    #S.discoveredVmFns, #S.discoveredProxyFns)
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
  if not S.hooksInstalled then installNativeBagLockHooks() end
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
-- Procedural Bulk Lock Execution (Chunked 20-Item Batch + Verified Per-Item)
-- ---------------------------------------------------------------------------

local function selectCapturedRecipe(wantLock)
  if S.capturedProxy then return S.capturedProxy end
  if wantLock and S.capturedProxyLock then return S.capturedProxyLock end
  if (not wantLock) and S.capturedProxyUnlock then return S.capturedProxyUnlock end
  if S.capturedVm then return S.capturedVm end
  if wantLock and S.capturedVmLock then return S.capturedVmLock end
  if (not wantLock) and S.capturedVmUnlock then return S.capturedVmUnlock end
  return nil
end

local function invokeCapturedRecipe(rec, uuid, wantLock, tok, batchJobs, batchLockUuids, batchUnlockUuids)
  local callArgs = {}
  local hasDual = rec.meta and rec.meta.hasDualBatchLists == true
  if rec.hasSelf then callArgs[#callArgs + 1] = rec.target end
  for _, tpl in ipairs(rec.argTemplates) do
    callArgs[#callArgs + 1] = materializeTemplate(tpl, uuid, wantLock, tok, batchJobs, batchLockUuids, batchUnlockUuids, hasDual)
  end
  S.replaying = true
  local ok, res = pcall(rec.origFn, table.unpack(callArgs, 1, #callArgs))
  S.replaying = false
  return ok, res, callArgs
end

local function invokeDirectFallback(uuid, wantLock, tok)
  local pkgType = getModPackageType()
  local lvm = Z and Z.VMMgr and Z.VMMgr.GetVM("item_lock")
  S.replaying = true

  if type(lvm) == "table" then
    local specificNames = wantLock
      and { "AsyncLockItem", "AsyncReqLockItem", "LockItem", "ReqLockItem" }
      or  { "AsyncUnlockItem", "AsyncUnLockItem", "AsyncReqUnlockItem", "UnlockItem", "ReqUnlockItem" }
    for _, fnName in ipairs(specificNames) do
      if type(lvm[fnName]) == "function" then
        pcall(lvm[fnName], uuid, pkgType, tok)
        if isItemLockedSafe(uuid) == wantLock then S.replaying = false; return true end
        pcall(lvm[fnName], uuid, tok)
        if isItemLockedSafe(uuid) == wantLock then S.replaying = false; return true end
      end
    end
    for _, fnName in ipairs({ "AsyncSetItemLock", "AsyncChangeItemLock", "SetItemLock", "AsyncLockItems", "AsyncSubmitLock" }) do
      if type(lvm[fnName]) == "function" then
        pcall(lvm[fnName], uuid, pkgType, wantLock, tok)
        if isItemLockedSafe(uuid) == wantLock then S.replaying = false; return true end
        pcall(lvm[fnName], uuid, wantLock, tok)
        if isItemLockedSafe(uuid) == wantLock then S.replaying = false; return true end
      end
    end
  end

  local okWp, wp = pcall(require, "zproxy.world_proxy")
  if okWp and type(wp) == "table" then
    local fn = wantLock and (wp.LockItem or wp.SetItemLock) or (wp.UnlockItem or wp.SetItemLock)
    if type(fn) == "function" then
      pcall(fn, { itemUuid = uuid, packageType = pkgType, isLock = wantLock }, tok)
      if isItemLockedSafe(uuid) == wantLock then S.replaying = false; return true end
    end
  end

  S.replaying = false
  return false
end

local function notifyIfClosed(msg)
  local isOpen = (scanWin and scanWin.state and scanWin.state.open) == true
  if not isOpen and api and api.Toast then
    pcall(api.Toast, msg)
  end
end

local function applyLockQueue(queue)
  if S.busy then return false, "Lock sync already running..." end
  if #queue == 0 then
    S.status = "All modules are already in the desired lock state!"
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
    return true, S.status
  end

  S.busy = true
  S.cancelRequested = false
  S.status = string.format("Syncing real bag locks for %d module(s)...", #queue)
  if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end

  api.RunCoro(function()
    local cs = Z and Z.CancelSource and Z.CancelSource.Rent and Z.CancelSource.Rent() or nil
    local tok = getFreshCancelToken(cs)
    local done, failed, needCapture = 0, 0, false
    local lastReplyStr = ""

    -- Partition into lock jobs vs unlock jobs so direction-specific batch RPCs stay cleanly separated
    local lockJobs, unlockJobs = {}, {}
    for _, job in ipairs(queue) do
      if job.wantLock then lockJobs[#lockJobs + 1] = job
      else unlockJobs[#unlockJobs + 1] = job end
    end

    local function runBatchChunked(rec, jobs, wantLock)
      local idx = 1
      local total = #jobs
      while idx <= total and (not S.cancelRequested) do
        local chunk = {}
        local lockUuids, unlockUuids = {}, {}
        local lastIdx = math.min(total, idx + BATCH_CHUNK_SIZE - 1)
        for j = idx, lastIdx do
          local jb = jobs[j]
          chunk[#chunk + 1] = jb
          if jb.wantLock then lockUuids[#lockUuids + 1] = jb.mod.uuid
          else unlockUuids[#unlockUuids + 1] = jb.mod.uuid end
        end

        local ok, res, sentArgs = invokeCapturedRecipe(rec, chunk[1].mod.uuid, wantLock, tok, chunk, lockUuids, unlockUuids)
        if idx == 1 then
          lastReplyStr = string.format("ok=%s res=%s", tostring(ok), serializeShort(res))
          writeDiagFile("CHUNK1 " .. rec.source .. "." .. rec.fnName .. " sent=" .. serializeShort(sentArgs) .. " -> " .. lastReplyStr)
        end

        -- Wait briefly for server dirty-delta container sync
        pcall(function() Z.Delay(0.22, tok) end)

        local chunkOk = 0
        for _, jb in ipairs(chunk) do
          if ok and isItemLockedSafe(jb.mod.uuid) == jb.wantLock then
            jb.mod.locked = jb.wantLock
            done = done + 1
            chunkOk = chunkOk + 1
          else
            failed = failed + 1
          end
        end

        S.status = string.format("Syncing bag locks... %d / %d (%d updated)", math.min(done + failed, #queue), #queue, done)
        if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end

        -- If the very first chunk updated 0 items, stop immediately rather than spamming!
        if idx == 1 and chunkOk == 0 then
          return false
        end

        idx = lastIdx + 1
        if idx <= total then
          pcall(function() Z.Delay(0.15, tok) end)
        end
      end
      return true
    end

    -- Check if we have a unified mixed-direction batch recipe (UUID_MAP, STRUCT_ARRAY, or DUAL_LISTS)
    local unifiedRec = S.capturedProxy or S.capturedVm
    local isMixedBatch = unifiedRec and (unifiedRec.meta.isBatchMap or unifiedRec.meta.isStructArray or unifiedRec.meta.hasDualBatchLists)

    if isMixedBatch then
      runBatchChunked(unifiedRec, queue, true)
    else
      -- Handle lockJobs and unlockJobs separately (works for single-list batch OR single-item OR direct fallback!)
      local groups = {
        { jobs = lockJobs, wantLock = true },
        { jobs = unlockJobs, wantLock = false },
      }
      for _, g in ipairs(groups) do
        if #g.jobs > 0 and (not S.cancelRequested) then
          local rec = selectCapturedRecipe(g.wantLock)
          if rec and (rec.meta.isBatchList or rec.meta.isBatchMap or rec.meta.isStructArray or rec.meta.hasDualBatchLists) then
            runBatchChunked(rec, g.jobs, g.wantLock)
          elseif rec then
            -- Single-item captured recipe
            for i, job in ipairs(g.jobs) do
              if S.cancelRequested then break end
              local ok, res, sentArgs = invokeCapturedRecipe(rec, job.mod.uuid, job.wantLock, tok, nil, nil, nil)
              if i == 1 then
                lastReplyStr = string.format("ok=%s res=%s", tostring(ok), serializeShort(res))
                writeDiagFile("SINGLE1 " .. rec.source .. "." .. rec.fnName .. " sent=" .. serializeShort(sentArgs) .. " -> " .. lastReplyStr)
              end
              pcall(function() Z.Delay(0.15, tok) end)
              if ok and isItemLockedSafe(job.mod.uuid) == job.wantLock then
                job.mod.locked = job.wantLock
                done = done + 1
              else
                failed = failed + 1
                if i == 1 and done == 0 then break end
              end
              if i % 4 == 0 then
                S.status = string.format("Syncing bag locks... %d / %d (%d updated)", done + failed, #queue, done)
                if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
              end
            end
          else
            -- No captured recipe for this direction yet: try direct verified fallback
            for i, job in ipairs(g.jobs) do
              if S.cancelRequested then break end
              local ok = invokeDirectFallback(job.mod.uuid, job.wantLock, tok)
              if not ok then
                pcall(function() Z.Delay(0.20, tok) end)
                ok = (isItemLockedSafe(job.mod.uuid) == job.wantLock)
              end
              if ok then
                job.mod.locked = job.wantLock
                done = done + 1
              else
                failed = failed + 1
                if i == 1 and done == 0 then
                  needCapture = true
                  break
                end
              end
              pcall(function() Z.Delay(0.12, tok) end)
            end
          end
        end
      end
    end

    if cs and cs.Recycle then pcall(function() cs:Recycle() end) end
    S.busy = false
    scanInventory()

    if S.cancelRequested then
      S.status = string.format("Stopped by user (%d updated so far).", done)
    elseif needCapture then
      S.status = "ACTION NEEDED: Open Bag -> Lock/Unlock 1 module once so hook captures your client's exact call, then click again!"
    elseif done == 0 and lastReplyStr ~= "" then
      S.status = string.format("0 updated (%s) — details saved to Lua/runtime/module_locker_diag.txt", lastReplyStr)
    else
      S.status = string.format(
        "Bag lock sync finished: %d updated%s. Open Dismantle to clear unlocked trash!",
        done, failed > 0 and (", " .. tostring(failed) .. " unchanged") or ""
      )
    end
    notifyIfClosed(S.status)
    if scanWin and scanWin.state and scanWin.state.open then pcall(scanWin.Render) end
  end)

  return true, S.status
end

local function applyLocks(doLockKeepers, doUnlockTrash)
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
  return applyLockQueue(queue)
end

local function toggleSingleModuleLock(mod)
  if not mod then return end
  local wantLock = not mod.locked
  if (not wantLock) and (mod.equipped or mod.hasLifeWave or mod.hasDmgStack) then
    S.status = "Protected module (" .. mod.reason .. ") — unlock manually in bag if you really want to unlock it."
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
  local C_RED    = draw.Color(0.560, 0.200, 0.220, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)

  local hasCapture = (S.capturedProxy ~= nil or S.capturedProxyLock ~= nil or S.capturedVm ~= nil or S.capturedVmLock ~= nil)

  -- Hook Status Strip
  draw.Box(root, x, y, w, 24, C_CARD2)
  draw.Text(root, x + 8, y + 3, w - 16, 18, S.hookStatus, 10, hasCapture and C_OK or C_GOLD, left)

  -- Action Bar
  local ay = y + 30
  if S.busy then
    draw.Button(root, x, ay, 140, 30, "Stop Sync", function() S.cancelRequested = true end,
      { size = 11, background = C_RED, textColor = C_TEXT })
    draw.Text(root, x + 150, ay + 6, w - 154, 20, "Running in 20-item server-safe batches...", 11, C_GOLD, left)
  else
    draw.Button(root, x, ay, 114, 30, "Scan Bag", function() scanInventory() end,
      { size = 11, background = C_BLUE, textColor = C_TEXT })
    draw.Button(root, x + 120, ay, 130, 30, "Lock Keepers", function() applyLocks(true, false) end,
      { size = 11, background = C_TEAL, textColor = C_TEXT, disabled = S.stats.needLock == 0 })
    draw.Button(root, x + 256, ay, 130, 30, "Unlock Trash", function() applyLocks(false, true) end,
      { size = 11, background = C_RED, textColor = C_TEXT, disabled = S.stats.needUnlock == 0 })
    draw.Button(root, x + 392, ay, w - 392, 30, "Auto-Sync All", function() applyLocks(true, true) end,
      { size = 11, background = C_CARD2, textColor = C_TEXT, disabled = (S.stats.needLock == 0 and S.stats.needUnlock == 0) })
  end

  -- Summary Status Line
  draw.Text(root, x + 2, ay + 34, w - 4, 22, S.status, 11, C_TEXT, left)

  -- Filter Tabs
  local ty = ay + 60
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
    scanWin.title = "Smart Module Auto-Locker & Bag Bulk Hook"
    scanWin.ResumeParentOnClose = false
    scanWin.Measure = function() return 680, 560 end
    scanWin.ResizeLimits = { min_width = 560, min_height = 440 }
  end
  scanInventory()
  scanWin.Open()
  return "Opened Module Scanner"
end

function Plugin.OnLoad(a)
  api = a
  installNativeBagLockHooks()

  api.OnCleanup(function()
    uninstallNativeBagLockHooks()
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
  api.RegisterAction("Lock All Keepers in Bag (Life Wave / DMG / Combos)", function()
    local _, msg = applyLocks(true, false)
    return msg
  end, "mod_locker.lock_keepers")
  api.RegisterAction("Unlock Pointless Trash in Bag (For Dismantle)", function()
    local _, msg = applyLocks(false, true)
    return msg
  end, "mod_locker.unlock_trash")
  api.RegisterAction("Auto-Sync All Bag Module Locks", function()
    local _, msg = applyLocks(true, true)
    return msg
  end, "mod_locker.sync_all")
  api.RegisterAction("Dump Discovered Lock API (Diagnostics)", function()
    local msg = dumpLockDiagnostics()
    notifyIfClosed(msg)
    return msg
  end, "mod_locker.diag")

  api.SetStatusProvider(function()
    local hookTag = (S.capturedProxy or S.capturedVm or S.capturedProxyLock or S.capturedVmLock) and "Hook OK" or "Listening"
    if S.stats.total == 0 then return hookTag .. " — click Open Module Scanner" end
    return string.format("%s | Bag: %d | Keep: %d (%d LW/DMG) | Trash: %d",
      hookTag, S.stats.total, S.stats.keep, S.stats.must, S.stats.trash)
  end)

  api.Log("Smart Module Auto-Locker v2.1.0 loaded — " .. S.hookStatus)
end

function Plugin.OnUnload()
  uninstallNativeBagLockHooks()
  if scanWin then
    pcall(scanWin.Destroy)
    scanWin = nil
  end
end

return Plugin
