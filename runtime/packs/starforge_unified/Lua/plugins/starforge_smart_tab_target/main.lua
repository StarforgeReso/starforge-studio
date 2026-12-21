-- StarForge Smart Tab Targeting v1.1.0 (`starforge_smart_tab_target`)
-- Pure-Lua + Managed Reflection combat targeting QoL plugin for Global BPSR.
--
-- Features:
--   * Elite / Boss / Highest-HP Priority Mode (`elite_highest_hp`, `highest_hp`, `cone_smart`, `left_to_right`, `nearest`)
--   * Tab          : Smart cycle (or always-snap #1 priority when `tab_always_top_priority` is enabled)
--   * Shift + Tab  : Reverse cycle (step back to the previous enemy)
--   * Ctrl + Tab   : Always snap straight to the #1 Boss / Elite / Highest-HP target in range
--   * Alt + F      : Assign your current locked target as your Focus Target
--   * Shift + F    : Instantly lock back onto your assigned Focus Target (auto re-acquires by mob type on new waves)
--   * Slots 1-3    : Assign & snap up to 3 custom lock-on targets via bindable F1 actions
--   * Priority Pins: Pin any mob's ConfigId/type so it always takes #1 Tab priority across waves & sessions
--   * Zero accidental unlock on Tab (2-frame LateUpdateBeat lock assertion) & zero idle frame allocations

local Plugin = {}
local api = nil

-- Cached reflection handles (bound lazily once per session)
local B = {
  bound = false,
  interop = nil,
  fnGetKey = nil,
  fnGetKeyDown = nil,
  kcTab = nil,
  kcF = nil,
  kcLShift = nil,
  kcRShift = nil,
  kcLCtrl = nil,
  kcRCtrl = nil,
  kcLAlt = nil,
  kcRAlt = nil,
  kcEsc = nil,
  tEventSystem = nil,
  fnEventCurrent = nil,
  fnCurrentSelected = nil,
  tInputField = nil,
  tTmpInputField = nil,
  fnGetTargetComp = nil,
  fnForceSetTarget = nil,
  fnForceSetTargetUseInvoke = false,
  fnCancelLock = nil,
  fnCancelTarget = nil,
  fnGetBossDict = nil,
  fnGetMonsterDict = nil,
  fnGetSceneObjDict = nil,
  fnGetCanHitCharDict = nil,
  fnGetAttrTargetId = nil,
  fnSetAttrTargetId = nil,
  fnGetAttrIsLock = nil,
  fnSetAttrIsLock = nil,
  fnGetCameraMain = nil,
  attrHp = nil,
  attrMaxHp = nil,
  attrName = nil,
  attrTargetId = nil,
  attrConfigId = nil,
  attrMonsterRank = nil,
  deadState = nil,
  entTypeMonster = nil,
  entTypeBoss = nil,
  monsterTypeElite = nil,
  monsterTypeBoss = nil,
}

-- O(1) cache of MonsterTableMgr rows by configId -> { isElite, isBoss, name }
local monsterMetaCache = {}

local state = {
  updateListener = nil,
  lateListener = nil,
  cycleUuids = {},
  cycleIndex = 0,
  cycleTime = 0,
  cycleCamX = 0,
  cycleCamY = 0,
  cycleCamZ = 0,
  pendingEnforce = nil, -- { uuid, key, keepLock, framesLeft }
  lastTargetUuid = nil,
  lastTargetLabel = "Ready (Tab / Ctrl+Tab / Alt+F / Shift+F)",
  lastCount = 0,
  lastMode = "elite_highest_hp",
  lastError = nil,
  -- Runtime assignable lock-on targets: { uuid, key, configId, name, tier }
  focusTarget = nil,
  slots = { [1] = nil, [2] = nil, [3] = nil },
}

-- ---------------------------------------------------------------------------
-- Lazy bind-once reflection setup
-- ---------------------------------------------------------------------------

local function safeType(name)
  local ok, t = pcall(typeof, name)
  if ok and t ~= nil then return t end
  if B.interop and type(B.interop.FindType) == "function" then
    return B.interop.FindType(name)
  end
  return nil
end

local function keyEnum(code)
  local t = safeType("UnityEngine.KeyCode")
  if not t then return nil end
  local ok, e = pcall(System.Enum.ToObject, t, code)
  return ok and e or nil
end

local function bindOnce()
  if B.bound then return true end
  local interop = api and api.Reflection and api.Reflection() or nil
  if not interop then
    local ok, m = pcall(require, "ext.reflection.interop")
    if ok then interop = m end
  end
  B.interop = interop

  local tInput = safeType("UnityEngine.Input")
  local tKeyCode = safeType("UnityEngine.KeyCode")
  if tInput and tKeyCode then
    pcall(function() B.fnGetKey = tolua.getmethod(tInput, "GetKey", tKeyCode) end)
    pcall(function() B.fnGetKeyDown = tolua.getmethod(tInput, "GetKeyDown", tKeyCode) end)
  end
  B.kcTab    = keyEnum(9)
  B.kcEsc    = keyEnum(27)
  B.kcF      = keyEnum(102)
  B.kcRShift = keyEnum(303)
  B.kcLShift = keyEnum(304)
  B.kcRCtrl  = keyEnum(305)
  B.kcLCtrl  = keyEnum(306)
  B.kcRAlt   = keyEnum(307)
  B.kcLAlt   = keyEnum(308)

  pcall(function()
    B.tEventSystem = safeType("UnityEngine.EventSystems.EventSystem")
    if B.tEventSystem then
      B.fnEventCurrent = tolua.getmethod(B.tEventSystem, "get_current")
      B.fnCurrentSelected = tolua.getmethod(B.tEventSystem, "get_currentSelectedGameObject")
    end
    B.tInputField = safeType("UnityEngine.UI.InputField")
    B.tTmpInputField = safeType("TMPro.TMP_InputField")
  end)

  pcall(function()
    local tCam = safeType("UnityEngine.Camera")
    if tCam then B.fnGetCameraMain = tolua.getmethod(tCam, "get_main") end
  end)

  if interop then
    B.fnGetTargetComp     = interop.FindMethod("Panda.ZGame.PlayerEnt", "get_TargetComp")
    B.fnForceSetTarget    = interop.FindMethod("Panda.ZGame.TargetComp", "ForceSetTarget", "System.Int64")
    if not B.fnForceSetTarget then
      local mw = interop.FindMethodByArity("Panda.ZGame.TargetComp", "ForceSetTarget", 1)
      if mw then
        B.fnForceSetTarget = mw
        B.fnForceSetTargetUseInvoke = true
      end
    end
    B.fnCancelLock        = interop.FindMethod("Panda.ZGame.TargetComp", "CancelLock")
    B.fnCancelTarget      = interop.FindMethod("Panda.ZGame.TargetComp", "CancelTarget")
    B.fnGetBossDict       = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_BossDict")
    B.fnGetMonsterDict    = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_MonsterDict")
    B.fnGetSceneObjDict   = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_CanHitSceneObjDict")
    B.fnGetCanHitCharDict = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_CanHitCharDict")

    local extType = "Panda.ZGame.PureEntityAttrPlayerTargetExtensions"
    B.fnGetAttrTargetId   = interop.FindMethodByArity(extType, "GetAttrTargetId", 1)
    B.fnSetAttrTargetId   = interop.FindMethodByArity(extType, "SetAttrTargetId", 3)
    B.fnGetAttrIsLock     = interop.FindMethodByArity(extType, "GetAttrIsLock", 1)
    B.fnSetAttrIsLock     = interop.FindMethodByArity(extType, "SetAttrIsLock", 3)
  end

  pcall(function()
    if Z and Z.PbAttrEnum then
      B.attrHp          = Z.PbAttrEnum("AttrHp")
      B.attrMaxHp       = Z.PbAttrEnum("AttrMaxHp")
      B.attrName        = Z.PbAttrEnum("AttrName")
      B.attrTargetId    = Z.PbAttrEnum("AttrTargetId")
      B.attrConfigId    = Z.PbAttrEnum("AttrId")
      B.attrMonsterRank = Z.PbAttrEnum("AttrMonsterRank")
    end
    if Z and Z.PbEnum then
      B.deadState        = Z.PbEnum("EActorState", "ActorStateDead")
      B.entTypeMonster   = Z.PbEnum("EEntityType", "EntMonster")
      B.entTypeBoss      = Z.PbEnum("EEntityType", "EntBoss")
      B.monsterTypeElite = Z.PbEnum("EMonsterType", "Elite")
      B.monsterTypeBoss  = Z.PbEnum("EMonsterType", "Boss")
    end
  end)

  B.bound = (B.fnGetKeyDown ~= nil and B.kcTab ~= nil)
  return B.bound
end

-- ---------------------------------------------------------------------------
-- Fast input & entity helpers
-- ---------------------------------------------------------------------------

local function isKeyDown(kc)
  if not (B.fnGetKeyDown and kc) then return false end
  local ok, v = pcall(B.fnGetKeyDown.Call, B.fnGetKeyDown, kc)
  return ok and v == true
end

local function isKeyHeld(kc)
  if not (B.fnGetKey and kc) then return false end
  local ok, v = pcall(B.fnGetKey.Call, B.fnGetKey, kc)
  return ok and v == true
end

local function isTypingInInputField()
  if not (B.fnEventCurrent and B.fnCurrentSelected) then return false end
  local ok, busy = pcall(function()
    local es = B.fnEventCurrent:Call()
    if not es then return false end
    local go = B.fnCurrentSelected:Call(es)
    if not go then return false end
    if B.tTmpInputField and go:GetComponent(B.tTmpInputField) ~= nil then return true end
    if B.tInputField and go:GetComponent(B.tInputField) ~= nil then return true end
    return false
  end)
  return ok and busy == true
end

local function isPhotoModeActive()
  local ok, active = pcall(function()
    if Z and Z.UIMgr and type(Z.UIMgr.IsActive) == "function" then
      if Z.UIMgr:IsActive("camerasys") or Z.UIMgr:IsActive("chat_main") then
        return true
      end
    end
    return false
  end)
  return ok and active == true
end

local function uuidKey(u)
  if u == nil then return nil end
  local s = tostring(u)
  if s == "" or s == "0" then return nil end
  return s
end

local function getTargetComp(playerEnt)
  if not playerEnt then return nil end
  local okDirect, tc = pcall(function() return playerEnt.TargetComp end)
  if okDirect and tc ~= nil then return tc end
  if B.fnGetTargetComp then
    local okM, val = pcall(B.fnGetTargetComp.Call, B.fnGetTargetComp, playerEnt)
    if okM and val ~= nil then return val end
  end
  if B.interop then
    local val = B.interop.GetMember(playerEnt, "targetComp_")
    if val ~= nil then return val end
  end
  return nil
end

local function getCurrentTargetRaw(playerEnt)
  if not playerEnt then return nil, nil end
  if B.attrTargetId then
    local ok, attr = pcall(function() return playerEnt:GetLuaAttr(B.attrTargetId) end)
    if ok and attr and attr.Value ~= nil then
      local k = uuidKey(attr.Value)
      if k then return attr.Value, k end
    end
  end
  if B.fnGetAttrTargetId then
    local ok, val = pcall(function()
      return B.fnGetAttrTargetId:Invoke(nil, tolua.toarray({ playerEnt }, typeof(System.Object)))
    end)
    if ok and val ~= nil then
      local k = uuidKey(val)
      if k then return val, k end
    end
  end
  return nil, nil
end

local function getCurrentTargetKey(playerEnt)
  local _, k = getCurrentTargetRaw(playerEnt)
  return k
end

local function readEntityPos(ent)
  local ok, pos = pcall(function() return ent:GetLuaAttrPos() end)
  if ok and pos and pos.x ~= nil then
    return tonumber(pos.x), tonumber(pos.y), tonumber(pos.z)
  end
  local okM, mpos = pcall(function()
    local m = ent.Model
    if not m then return nil end
    local tf = m.Transform or (m.Go and m.Go.transform)
    return tf and tf.position or nil
  end)
  if okM and mpos and mpos.x ~= nil then
    return tonumber(mpos.x), tonumber(mpos.y), tonumber(mpos.z)
  end
  return nil, nil, nil
end

local function lookupMonsterTableMeta(configId)
  if not configId or configId <= 0 then return nil end
  local cached = monsterMetaCache[configId]
  if cached ~= nil then
    return cached ~= false and cached or nil
  end
  local meta = nil
  pcall(function()
    if Z and Z.TableMgr and type(Z.TableMgr.GetTable) == "function" then
      local tbl = Z.TableMgr.GetTable("MonsterTableMgr")
      if tbl and type(tbl.GetRow) == "function" then
        local row = tbl.GetRow(configId, true)
        if row then
          local mtype = row.MonsterType
          local isBoss = (B.monsterTypeBoss ~= nil and mtype == B.monsterTypeBoss) or (tonumber(mtype) == 2)
          local isElite = (B.monsterTypeElite ~= nil and mtype == B.monsterTypeElite) or (tonumber(mtype) == 1)
          meta = {
            isBoss = isBoss,
            isElite = isElite,
            monsterType = tonumber(mtype) or 0,
            name = (type(row.Name) == "string" and row.Name ~= "") and row.Name or nil,
          }
        end
      end
    end
  end)
  monsterMetaCache[configId] = meta or false
  return meta
end

local function readEntityInfo(ent, dictIsBoss)
  local hp, maxHp, name, alive = 1, 1, nil, true
  local configId = 0
  local isBoss = dictIsBoss == true
  local isElite = false

  pcall(function()
    if B.deadState ~= nil and type(ent.GetLuaAttrState) == "function" then
      if ent:GetLuaAttrState() == B.deadState then
        alive = false
        return
      end
    end
    if B.attrHp then
      local a = ent:GetLuaAttr(B.attrHp)
      if a and a.Value ~= nil then
        hp = tonumber(a.Value) or 0
        if hp <= 0 then alive = false end
      end
    end
    if B.attrMaxHp then
      local a = ent:GetLuaAttr(B.attrMaxHp)
      if a and a.Value ~= nil then maxHp = tonumber(a.Value) or 1 end
    end
    if B.attrName then
      local a = ent:GetLuaAttr(B.attrName)
      if a and a.Value ~= nil and tostring(a.Value) ~= "" then
        name = tostring(a.Value)
      end
    end
    if B.attrConfigId then
      local a = ent:GetLuaAttr(B.attrConfigId)
      if a and a.Value ~= nil then
        configId = math.floor(tonumber(a.Value) or 0)
      end
    end
    if configId <= 0 and B.interop then
      local cid = B.interop.GetMember(ent, "ConfigId") or B.interop.GetMember(ent, "EntId")
      if cid then configId = math.floor(tonumber(cid) or 0) end
    end

    -- Check MonsterTableMgr cached tier (MonsterType == Elite / Boss)
    local meta = lookupMonsterTableMeta(configId)
    if meta then
      if meta.isBoss then isBoss = true end
      if meta.isElite then isElite = true end
      if (not name or name == "") and meta.name then name = meta.name end
    end

    -- Fallback checks on entity properties / AttrMonsterRank
    if not isElite and not isBoss and B.interop then
      local el = B.interop.GetMember(ent, "IsElite")
      if el == true then isElite = true end
    end
    if not isElite and not isBoss and B.attrMonsterRank then
      local a = ent:GetLuaAttr(B.attrMonsterRank)
      if a and a.Value ~= nil and (tonumber(a.Value) or 0) > 0 then
        isElite = true
      end
    end
  end)

  return alive, hp, maxHp, name, configId, isBoss, isElite
end

local function getMainCamera()
  if B.fnGetCameraMain then
    local ok, cam = pcall(B.fnGetCameraMain.Call, B.fnGetCameraMain)
    if ok and cam ~= nil then return cam end
  end
  local ok2, cam2 = pcall(function() return UnityEngine.Camera.main end)
  if ok2 and cam2 ~= nil then return cam2 end
  return nil
end

local function fetchDict(mgr, methodHandle, fieldName)
  if methodHandle then
    local ok, d = pcall(methodHandle.Call, methodHandle, mgr)
    if ok and d ~= nil then return d end
  end
  if B.interop and fieldName then
    local d = B.interop.GetMember(mgr, fieldName)
    if d ~= nil then return d end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Pinned priority mob templates (persisted in plugin config)
-- ---------------------------------------------------------------------------

local function getPinnedSet()
  local raw = api and api.GetConfig("priority_templates", nil) or nil
  local byCfg, byName = {}, {}
  if type(raw) == "table" then
    for _, item in ipairs(raw) do
      if type(item) == "table" then
        local cid = tonumber(item.configId) or 0
        if cid > 0 then byCfg[cid] = true end
        if type(item.name) == "string" and item.name ~= "" then
          byName[item.name:lower()] = true
        end
      elseif type(item) == "number" and item > 0 then
        byCfg[item] = true
      elseif type(item) == "string" and item ~= "" then
        byName[item:lower()] = true
      end
    end
  end
  return byCfg, byName
end

local function isCandidatePinned(c, byCfg, byName)
  if c.configId and c.configId > 0 and byCfg[c.configId] then return true end
  if c.name and byName[c.name:lower()] then return true end
  return false
end

local function isCandidateFocus(c)
  local f = state.focusTarget
  if not f then return false end
  if f.key and c.key == f.key then return true end
  return false
end

-- ---------------------------------------------------------------------------
-- Candidate gathering & tier/HP/cone scoring
-- ---------------------------------------------------------------------------

local function collectCandidates(playerEnt, cam, cfg, ignoreCone)
  local px, py, pz = readEntityPos(playerEnt)
  if not px then return {}, 0, 0, 1 end

  local mgr = Z and Z.EntityMgr or nil
  if not mgr then return {}, 0, 0, 1 end

  local camPos, camFwd = nil, nil
  if cam then
    pcall(function()
      local tf = cam.transform
      camPos = tf.position
      camFwd = tf.forward
    end)
  end
  local fx = camFwd and tonumber(camFwd.x) or 0
  local fy = camFwd and tonumber(camFwd.y) or 0
  local fz = camFwd and tonumber(camFwd.z) or 1
  local flen = math.sqrt(fx * fx + fy * fy + fz * fz)
  if flen > 1e-5 then fx, fy, fz = fx / flen, fy / flen, fz / flen end

  local cx = camPos and tonumber(camPos.x) or px
  local cy = camPos and tonumber(camPos.y) or (py + 1.5)
  local cz = camPos and tonumber(camPos.z) or pz

  local maxRange = math.max(5, tonumber(cfg.max_range) or 38)
  local maxRangeSq = maxRange * maxRange
  local coneDeg = math.max(10, math.min(175, tonumber(cfg.cone_angle_deg) or 65))
  local cosCone = math.cos(math.rad(coneDeg))
  local pinByCfg, pinByName = getPinnedSet()

  local seen = {}
  local rawList = {}
  local playerKey = uuidKey(Z.EntityMgr.PlayerUuid or (B.interop and B.interop.GetMember(playerEnt, "Uuid")))

  local function considerEntity(rawUuid, ent, dictIsBoss, isObj)
    if ent == nil or ent == playerEnt then return end
    local u = rawUuid
    if u == nil and B.interop then
      u = B.interop.GetMember(ent, "Uuid")
    end
    local key = uuidKey(u)
    if not key or key == playerKey or seen[key] then return end
    seen[key] = true

    local okAct, active = pcall(function()
      if type(mgr.IsEntityActive) == "function" then
        return mgr:IsEntityActive(u)
      end
      return true
    end)
    if okAct and active == false then return end

    local ex, ey, ez = readEntityPos(ent)
    if not ex then return end

    local dx, dy, dz = ex - px, ey - py, ez - pz
    local distSq = dx * dx + dy * dy + dz * dz
    if distSq > maxRangeSq then return end

    local alive, hp, maxHp, name, configId, isBoss, isElite = readEntityInfo(ent, dictIsBoss)
    if not alive then return end

    local dist = math.sqrt(distSq)
    local aimY = ey + (isBoss and 1.6 or (isElite and 1.25 or 1.0))

    local cdx, cdy, cdz = ex - cx, aimY - cy, ez - cz
    local clen = math.sqrt(cdx * cdx + cdy * cdy + cdz * cdz)
    local dot = (clen > 1e-4) and ((cdx * fx + cdy * fy + cdz * fz) / clen) or 1.0

    local vx, vy, vz = 0.5, 0.5, dist
    local onScreen = dot >= cosCone
    if cam then
      local okVp, vp = pcall(function()
        return cam:WorldToViewportPoint(Vector3.New(ex, aimY, ez))
      end)
      if okVp and vp and vp.z ~= nil then
        vx, vy, vz = tonumber(vp.x) or 0.5, tonumber(vp.y) or 0.5, tonumber(vp.z) or -1
        onScreen = (vz > 0.25) and (vx >= -0.05 and vx <= 1.05) and (vy >= -0.05 and vy <= 1.05) and (dot >= cosCone)
      end
    end

    local sdx = vx - 0.5
    local sdy = (vy - 0.5) * 0.75
    local centerDist = math.sqrt(sdx * sdx + sdy * sdy)

    local cand = {
      uuid = u,
      key = key,
      ent = ent,
      configId = configId,
      name = name or (isBoss and "Boss" or (isElite and "Elite" or (isObj and "Object" or ("Enemy #" .. key)))),
      hp = hp,
      maxHp = maxHp,
      dist = dist,
      dot = dot,
      vx = vx,
      vy = vy,
      vz = vz,
      centerDist = centerDist,
      inCone = onScreen,
      isBoss = isBoss == true,
      isElite = isElite == true,
      isObj = isObj == true,
      isPinned = false,
      isFocus = false,
    }
    cand.isPinned = isCandidatePinned(cand, pinByCfg, pinByName)
    cand.isFocus = isCandidateFocus(cand)
    rawList[#rawList + 1] = cand
  end

  local function scanDict(dic, isBoss, isObj)
    if not dic then return end
    pcall(function()
      if type(dic.GetEnumerator) == "function" then
        local iter = dic:GetEnumerator()
        while iter:MoveNext() do
          local cur = iter.Current
          if cur ~= nil then
            considerEntity(cur.Key, cur.Value, isBoss, isObj)
          end
        end
      end
    end)
  end

  scanDict(fetchDict(mgr, B.fnGetBossDict, "bossDict_"), true, false)
  scanDict(fetchDict(mgr, B.fnGetMonsterDict, "monsterDict_"), false, false)
  if cfg.include_hittable_objects ~= false then
    scanDict(fetchDict(mgr, B.fnGetSceneObjDict, "canHitSceneObjDict_"), false, true)
  end
  scanDict(fetchDict(mgr, B.fnGetCanHitCharDict, "canHitCharDict_"), false, false)

  if #rawList == 0 then
    pcall(function()
      local dic = mgr.EntDic
      if dic and type(dic.GetEnumerator) == "function" then
        local iter = dic:GetEnumerator()
        while iter:MoveNext() do
          local cur = iter.Current
          local ent = cur and cur.Value or nil
          if ent and ent ~= playerEnt then
            local et = B.interop and B.interop.GetMember(ent, "EntType") or nil
            if et ~= nil and (et == B.entTypeBoss or et == B.entTypeMonster) then
              considerEntity(cur.Key, ent, et == B.entTypeBoss, false)
            end
          end
        end
      end
    end)
  end

  -- Apply cone filtering unless caller asked for full-range scan (e.g. Boss/Elite snap or Focus lock)
  local filtered = {}
  if (not ignoreCone) and (cfg.cone_only ~= false) then
    for i = 1, #rawList do
      if rawList[i].inCone then
        filtered[#filtered + 1] = rawList[i]
      end
    end
  end
  if #filtered == 0 and (ignoreCone or cfg.cone_only == false or cfg.fallback_360 ~= false) then
    filtered = rawList
  end

  local mode = tostring(cfg.mode or "elite_highest_hp")
  local hpMetric = tostring(cfg.hp_metric or "current_hp")
  local useAssigned = cfg.assigned_priority ~= false
  local useBossPrio = cfg.boss_priority ~= false

  local function hpValue(c)
    return (hpMetric == "max_hp") and (c.maxHp or 0) or (c.hp or 0)
  end

  local function tierOf(c)
    -- Lower tier number = higher priority
    if useAssigned and (c.isFocus or c.isPinned) then return 0 end
    if useBossPrio and c.isBoss then return 1 end
    if useBossPrio and c.isElite then return 2 end
    if c.isObj then return 3 end
    return 4
  end

  if mode == "elite_highest_hp" then
    table.sort(filtered, function(a, b)
      local ta, tb = tierOf(a), tierOf(b)
      if ta ~= tb then return ta < tb end
      local ha, hb = hpValue(a), hpValue(b)
      if ha ~= hb then return ha > hb end
      if a.dist ~= b.dist then return a.dist < b.dist end
      return a.key < b.key
    end)
  elseif mode == "highest_hp" then
    table.sort(filtered, function(a, b)
      if useAssigned then
        local pa = (a.isFocus or a.isPinned) and 0 or 1
        local pb = (b.isFocus or b.isPinned) and 0 or 1
        if pa ~= pb then return pa < pb end
      end
      local ha, hb = hpValue(a), hpValue(b)
      if ha ~= hb then return ha > hb end
      if a.dist ~= b.dist then return a.dist < b.dist end
      return a.key < b.key
    end)
  else
    local bossBoost = useBossPrio and 0.50 or 0.0
    local eliteBoost = useBossPrio and 0.30 or 0.0
    local pinBoost = useAssigned and 0.90 or 0.0
    for i = 1, #filtered do
      local c = filtered[i]
      if mode == "left_to_right" then
        c.score = c.vx + (c.inCone and 0 or 10.0)
      elseif mode == "nearest" then
        c.score = c.dist
          - ((c.isFocus or c.isPinned) and (useAssigned and 12.0 or 0.0) or 0.0)
          - (c.isBoss and bossBoost * 4.0 or (c.isElite and eliteBoost * 3.0 or 0.0))
      else
        -- cone_smart
        c.score = (c.centerDist * 2.2)
          + ((c.dist / maxRange) * 1.15)
          + (c.inCone and 0.0 or 3.5)
          - ((c.isFocus or c.isPinned) and pinBoost or 0.0)
          - (c.isBoss and bossBoost or (c.isElite and eliteBoost or 0.0))
          - (c.isObj and 0.12 or 0.0)
      end
    end
    table.sort(filtered, function(a, b)
      if a.score ~= b.score then return a.score < b.score end
      if a.dist ~= b.dist then return a.dist < b.dist end
      return a.key < b.key
    end)
  end

  return filtered, fx, fy, fz
end

-- ---------------------------------------------------------------------------
-- Apply target lock cleanly via TargetComp.ForceSetTarget + AttrIsLock
-- ---------------------------------------------------------------------------

local function applyTargetNow(playerEnt, targetUuid, keepHardLock)
  if not (playerEnt and targetUuid) then return false, "Missing player or target" end
  local tc = getTargetComp(playerEnt)
  local applied = false

  if tc and B.fnForceSetTarget then
    local ok = pcall(function()
      if B.fnForceSetTargetUseInvoke then
        B.fnForceSetTarget:Invoke(tc, tolua.toarray({ targetUuid }, typeof(System.Object)))
      else
        B.fnForceSetTarget:Call(tc, targetUuid)
      end
    end)
    if ok then applied = true end
  end

  if not applied and tc and type(tc.ForceSetTarget) == "function" then
    local ok = pcall(tc.ForceSetTarget, tc, targetUuid)
    if ok then applied = true end
  end

  if not applied and B.fnSetAttrTargetId then
    local ok = pcall(function()
      B.fnSetAttrTargetId:Invoke(nil, tolua.toarray({ playerEnt, targetUuid, true }, typeof(System.Object)))
    end)
    if ok then applied = true end
  end

  if applied and keepHardLock then
    if B.fnSetAttrIsLock then
      pcall(function()
        B.fnSetAttrIsLock:Invoke(nil, tolua.toarray({ playerEnt, true, true }, typeof(System.Object)))
      end)
    end
    pcall(function()
      if Z and Z.LocalAttr and Z.LocalAttr.ELockTarget then
        playerEnt:SetLuaAttr(Z.LocalAttr.ELockTarget, true)
      end
    end)
  end

  return applied
end

local function lockAndTrack(playerEnt, chosen, idx, total, keepLock, toastFeedback, prefixLabel)
  local ok = applyTargetNow(playerEnt, chosen.uuid, keepLock)
  if not ok then
    state.lastError = "ForceSetTarget failed"
    return false, "Could not apply target lock"
  end

  state.pendingEnforce = {
    uuid = chosen.uuid,
    key = chosen.key,
    keepLock = keepLock,
    framesLeft = 2,
  }
  state.lastTargetUuid = chosen.key
  state.lastError = nil

  local pct = (chosen.maxHp > 0) and (chosen.hp * 100.0 / chosen.maxHp) or 0
  local tag = ""
  if prefixLabel and prefixLabel ~= "" then
    tag = "[" .. prefixLabel .. "] "
  elseif chosen.isFocus then
    tag = "[FOCUS] "
  elseif chosen.isPinned then
    tag = "[PIN] "
  elseif chosen.isBoss then
    tag = "[BOSS] "
  elseif chosen.isElite then
    tag = "[ELITE] "
  elseif chosen.isObj then
    tag = "[OBJ] "
  end
  local msg = string.format("%s%s · %.1fm · %.0f%% (%d/%d)", tag, chosen.name, chosen.dist, pct, idx or 1, total or 1)
  state.lastTargetLabel = msg
  if toastFeedback then
    api.Toast(msg)
  end
  return true, msg
end

local function clearTargetLock()
  state.pendingEnforce = nil
  state.cycleUuids = {}
  state.cycleIndex = 0
  local playerEnt = api and api.GetPlayer() or nil
  if not playerEnt then return false, "Player not ready" end
  local tc = getTargetComp(playerEnt)
  if tc then
    if B.fnCancelLock then pcall(B.fnCancelLock.Call, B.fnCancelLock, tc) end
    if B.fnCancelTarget then pcall(B.fnCancelTarget.Call, B.fnCancelTarget, tc) end
  end
  pcall(function()
    if Z and Z.LuaBridge and type(Z.LuaBridge.CancelLockTarget) == "function" then
      Z.LuaBridge.CancelLockTarget()
    end
  end)
  state.lastTargetUuid = nil
  state.lastTargetLabel = "Cleared target lock"
  return true, "Target lock cleared"
end

-- ---------------------------------------------------------------------------
-- Config reader
-- ---------------------------------------------------------------------------

local function readConfig()
  return {
    mode = api.GetConfig("mode", "elite_highest_hp"),
    hp_metric = api.GetConfig("hp_metric", "current_hp"),
    tab_always_top_priority = api.GetConfig("tab_always_top_priority", false),
    max_range = api.GetConfig("max_range", 38),
    cone_angle_deg = api.GetConfig("cone_angle_deg", 65),
    cone_only = api.GetConfig("cone_only", true),
    fallback_360 = api.GetConfig("fallback_360", true),
    boss_priority = api.GetConfig("boss_priority", true),
    assigned_priority = api.GetConfig("assigned_priority", true),
    reacquire_by_template = api.GetConfig("reacquire_by_template", true),
    enable_focus_hotkeys = api.GetConfig("enable_focus_hotkeys", true),
    include_hittable_objects = api.GetConfig("include_hittable_objects", true),
    keep_hard_lock = api.GetConfig("keep_hard_lock", true),
    cycle_reset_sec = api.GetConfig("cycle_reset_sec", 2.5),
    toast_feedback = api.GetConfig("toast_feedback", true),
  }
end

-- ---------------------------------------------------------------------------
-- Assignable Targets (Focus + Slots 1..3 + Persistent Mob Type Pins)
-- ---------------------------------------------------------------------------

local function captureCurrentTargetRecord()
  if not bindOnce() then return nil, "Reflection bindings unavailable" end
  if not api.IsWorldReady() then return nil, "Enter the world first" end
  local playerEnt = api.GetPlayer()
  if not playerEnt then return nil, "Player not ready" end

  local rawUuid, key = getCurrentTargetRaw(playerEnt)
  if not key then return nil, "Lock onto a target first" end

  local ent = nil
  pcall(function()
    if Z and Z.EntityMgr and type(Z.EntityMgr.GetEntity) == "function" then
      ent = Z.EntityMgr:GetEntity(rawUuid)
    end
  end)

  local name = "Target #" .. key
  local configId = 0
  local tier = "Mob"
  if ent then
    local _, _, _, n, cid, isBoss, isElite = readEntityInfo(ent, false)
    if n and n ~= "" then name = n end
    configId = cid or 0
    tier = isBoss and "Boss" or (isElite and "Elite" or "Mob")
  end

  return {
    uuid = rawUuid,
    key = key,
    configId = configId,
    name = name,
    tier = tier,
  }, nil
end

local function assignTargetSlot(slotNum)
  local rec, err = captureCurrentTargetRecord()
  if not rec then return false, err end
  if slotNum == 0 then
    state.focusTarget = rec
    local msg = string.format("Focus assigned: %s [%s]", rec.name, rec.tier)
    state.lastTargetLabel = msg
    if api.GetConfig("toast_feedback", true) then api.Toast(msg) end
    return true, msg
  else
    state.slots[slotNum] = rec
    local msg = string.format("Slot %d assigned: %s [%s]", slotNum, rec.name, rec.tier)
    state.lastTargetLabel = msg
    if api.GetConfig("toast_feedback", true) then api.Toast(msg) end
    return true, msg
  end
end

local function lockAssignedSlot(slotNum)
  if not bindOnce() then return false, "Reflection bindings unavailable" end
  if not api.IsWorldReady() then return false, "Enter the world first" end
  local playerEnt = api.GetPlayer()
  if not playerEnt then return false, "Player not ready" end

  local rec = (slotNum == 0) and state.focusTarget or state.slots[slotNum]
  local slotLabel = (slotNum == 0) and "FOCUS" or ("SLOT " .. tostring(slotNum))
  if not rec then
    return false, string.format("No target assigned to %s", slotLabel)
  end

  local cfg = readConfig()
  local cam = getMainCamera()
  -- Search full range (ignore cone) so Focus/Slot lock works even if boss jumped behind you
  local candidates = collectCandidates(playerEnt, cam, cfg, true)

  local exactMatch = nil
  local templateMatch = nil
  for i = 1, #candidates do
    local c = candidates[i]
    if c.key == rec.key then
      exactMatch = c
      break
    end
    if cfg.reacquire_by_template ~= false then
      local sameCfg = (rec.configId and rec.configId > 0 and c.configId == rec.configId)
      local sameName = (rec.name and rec.name ~= "" and c.name and c.name:lower() == rec.name:lower())
      if sameCfg or sameName then
        if not templateMatch or c.hp > templateMatch.hp then
          templateMatch = c
        end
      end
    end
  end

  local chosen = exactMatch or templateMatch
  if not chosen then
    local msg = string.format("%s (%s) not alive or out of range", slotLabel, rec.name)
    state.lastTargetLabel = msg
    if cfg.toast_feedback then api.Toast(msg) end
    return false, msg
  end

  -- Update tracked UUID if re-acquired on a new wave
  if chosen.key ~= rec.key then
    rec.uuid = chosen.uuid
    rec.key = chosen.key
  end

  return lockAndTrack(playerEnt, chosen, 1, #candidates, cfg.keep_hard_lock ~= false, cfg.toast_feedback, slotLabel)
end

local function pinCurrentMobType()
  local rec, err = captureCurrentTargetRecord()
  if not rec then return false, err end
  local list = api.GetConfig("priority_templates", nil)
  if type(list) ~= "table" then list = {} end
  -- Copy array so SetConfig writes cleanly
  local nextList = {}
  local exists = false
  for _, item in ipairs(list) do
    if type(item) == "table" then
      nextList[#nextList + 1] = item
      if (rec.configId > 0 and tonumber(item.configId) == rec.configId)
        or (item.name and item.name:lower() == rec.name:lower()) then
        exists = true
      end
    end
  end
  if not exists then
    nextList[#nextList + 1] = { configId = rec.configId, name = rec.name }
    api.SetConfig("priority_templates", nextList)
  end
  local msg = string.format("Pinned priority mob: %s (ID %d, %d total)", rec.name, rec.configId, #nextList)
  state.lastTargetLabel = msg
  if api.GetConfig("toast_feedback", true) then api.Toast(msg) end
  return true, msg
end

local function clearPinnedMobTypes()
  api.SetConfig("priority_templates", {})
  state.focusTarget = nil
  state.slots = { [1] = nil, [2] = nil, [3] = nil }
  local msg = "Cleared all Focus, Slots 1-3, and Priority Pins"
  state.lastTargetLabel = msg
  if api.GetConfig("toast_feedback", true) then api.Toast(msg) end
  return true, msg
end

-- ---------------------------------------------------------------------------
-- Core Smart Tab Cycle & One-Key Elite / Highest-HP Snap
-- ---------------------------------------------------------------------------

local function selectTarget(direction, snapEliteHighestHp)
  if not bindOnce() then return false, "Reflection bindings unavailable" end
  if not api.IsWorldReady() then return false, "Enter the world first" end
  local playerEnt = api.GetPlayer()
  if not playerEnt then return false, "Player not ready" end

  local cfg = readConfig()
  local effectiveCfg = cfg
  local ignoreCone = false

  if snapEliteHighestHp then
    -- Ctrl+Tab: ALWAYS snap straight to the #1 Boss / Elite / Highest-HP mob in range!
    effectiveCfg = {}
    for k, v in pairs(cfg) do effectiveCfg[k] = v end
    effectiveCfg.mode = "elite_highest_hp"
    effectiveCfg.boss_priority = true
    ignoreCone = true
  end

  state.lastMode = tostring(effectiveCfg.mode or "elite_highest_hp")
  local cam = getMainCamera()
  local candidates, fx, fy, fz = collectCandidates(playerEnt, cam, effectiveCfg, ignoreCone)
  state.lastCount = #candidates

  if #candidates == 0 then
    state.lastTargetLabel = "No valid enemies in range"
    return false, "No valid enemies in range"
  end

  local chosen = nil
  local chosenIdx = 1

  if snapEliteHighestHp or (cfg.tab_always_top_priority == true and direction >= 0) then
    -- Always lock #1 ranked priority target (Boss / Elite / Highest-HP) without cycling away!
    chosen = candidates[1]
    chosenIdx = 1
    state.cycleUuids = {}
    state.cycleIndex = 0
  else
    local now = tonumber(UnityEngine.Time.realtimeSinceStartup) or 0
    local resetSec = math.max(0.4, tonumber(cfg.cycle_reset_sec) or 2.5)
    local camDot = fx * state.cycleCamX + fy * state.cycleCamY + fz * state.cycleCamZ
    local cameraTurned = camDot < 0.819 -- > ~35 degrees
    local curKey = getCurrentTargetKey(playerEnt)
    if (not curKey) and state.lastTargetUuid and ((now - state.cycleTime) <= resetSec) then
      curKey = state.lastTargetUuid
    end

    local continuing = (#state.cycleUuids > 0) and ((now - state.cycleTime) <= resetSec) and (not cameraTurned)

    local byKey = {}
    for i = 1, #candidates do
      byKey[candidates[i].key] = candidates[i]
    end

    if continuing then
      local liveCycle = {}
      local inLive = {}
      for i = 1, #state.cycleUuids do
        local k = state.cycleUuids[i]
        if byKey[k] and not inLive[k] then
          liveCycle[#liveCycle + 1] = k
          inLive[k] = true
        end
      end
      for i = 1, #candidates do
        local k = candidates[i].key
        if not inLive[k] then
          liveCycle[#liveCycle + 1] = k
          inLive[k] = true
        end
      end
      state.cycleUuids = liveCycle
    else
      state.cycleUuids = {}
      for i = 1, #candidates do
        state.cycleUuids[i] = candidates[i].key
      end
      state.cycleIndex = 0
    end

    local n = #state.cycleUuids
    if n == 1 then
      chosenIdx = 1
      chosen = byKey[state.cycleUuids[1]]
    else
      local curIdx = state.cycleIndex
      if curKey then
        for i = 1, n do
          if state.cycleUuids[i] == curKey then
            curIdx = i
            break
          end
        end
      end

      if not continuing then
        if direction < 0 then
          chosenIdx = (curIdx > 1) and (curIdx - 1) or n
        else
          if curKey and state.cycleUuids[1] == curKey then
            chosenIdx = 2
          else
            chosenIdx = 1
          end
        end
      else
        if curIdx < 1 or curIdx > n then curIdx = 0 end
        if direction < 0 then
          chosenIdx = ((curIdx - 2) % n) + 1
        else
          chosenIdx = (curIdx % n) + 1
        end
      end

      chosen = byKey[state.cycleUuids[chosenIdx]] or candidates[1]
    end

    state.cycleIndex = chosenIdx
    state.cycleTime = now
    state.cycleCamX, state.cycleCamY, state.cycleCamZ = fx, fy, fz
  end

  local prefix = snapEliteHighestHp and (chosen.isBoss and "BOSS" or (chosen.isElite and "ELITE" or "MAX HP")) or nil
  return lockAndTrack(playerEnt, chosen, chosenIdx, #candidates, cfg.keep_hard_lock ~= false, cfg.toast_feedback, prefix)
end

-- ---------------------------------------------------------------------------
-- Zero-allocation per-frame UpdateBeat & LateUpdateBeat hooks
-- ---------------------------------------------------------------------------

local function onUpdate()
  if not B.bound then
    if not bindOnce() then return end
  end

  if state.pendingEnforce and isKeyDown(B.kcEsc) then
    state.pendingEnforce = nil
  end

  local tabDown = isKeyDown(B.kcTab)
  local fDown = (not tabDown) and isKeyDown(B.kcF)

  -- Fast idle path: 2 cached key checks, 0 table allocations (<0.003 ms/frame)
  if (not tabDown) and (not fDown) then return end

  if isTypingInInputField() or isPhotoModeActive() then return end
  if not api.IsWorldReady() then return end

  local alt   = isKeyHeld(B.kcLAlt) or isKeyHeld(B.kcRAlt)
  local ctrl  = isKeyHeld(B.kcLCtrl) or isKeyHeld(B.kcRCtrl)
  local shift = isKeyHeld(B.kcLShift) or isKeyHeld(B.kcRShift)

  if tabDown then
    -- Never hijack Alt+Tab
    if alt then return end
    if ctrl then
      pcall(selectTarget, 1, true)
    elseif shift then
      pcall(selectTarget, -1, false)
    else
      pcall(selectTarget, 1, false)
    end
  elseif fDown then
    if api.GetConfig("enable_focus_hotkeys", true) == false then return end
    if alt and (not ctrl) and (not shift) then
      pcall(assignTargetSlot, 0)
    elseif shift and (not ctrl) and (not alt) then
      pcall(lockAssignedSlot, 0)
    end
  end
end

local function onLateUpdate()
  local pe = state.pendingEnforce
  if not pe then return end
  local playerEnt = api and api.GetPlayer() or nil
  if playerEnt then
    local curKey = getCurrentTargetKey(playerEnt)
    if curKey ~= pe.key or pe.framesLeft == 2 then
      pcall(applyTargetNow, playerEnt, pe.uuid, pe.keepLock)
    end
  end
  pe.framesLeft = pe.framesLeft - 1
  if pe.framesLeft <= 0 then
    state.pendingEnforce = nil
  end
end

-- ---------------------------------------------------------------------------
-- Plugin Lifecycle & F1 Panel Bindable Actions
-- ---------------------------------------------------------------------------

local MODE_ORDER = { "elite_highest_hp", "highest_hp", "cone_smart", "left_to_right", "nearest" }
local MODE_LABELS = {
  elite_highest_hp = "Elite / Boss -> Highest HP",
  highest_hp       = "Highest HP First",
  cone_smart       = "Camera Cone (FFXIV)",
  left_to_right    = "Left-to-Right Sweep (WoW)",
  nearest          = "Nearest Enemy",
}

function Plugin.OnLoad(a)
  api = a
  bindOnce()

  if UpdateBeat then
    pcall(function()
      state.updateListener = UpdateBeat:CreateListener(onUpdate, nil)
      UpdateBeat:AddListener(state.updateListener)
    end)
  end
  if LateUpdateBeat then
    pcall(function()
      state.lateListener = LateUpdateBeat:CreateListener(onLateUpdate, nil)
      LateUpdateBeat:AddListener(state.lateListener)
    end)
  end

  api.OnCleanup(function()
    state.pendingEnforce = nil
    if state.updateListener and UpdateBeat then
      pcall(UpdateBeat.RemoveListener, UpdateBeat, state.updateListener)
      state.updateListener = nil
    end
    if state.lateListener and LateUpdateBeat then
      pcall(LateUpdateBeat.RemoveListener, LateUpdateBeat, state.lateListener)
      state.lateListener = nil
    end
  end)

  api.RegisterAction("Snap Elite / Highest HP (Ctrl+Tab)", function()
    local _, msg = selectTarget(1, true)
    return msg
  end, "smart_tab.elite_hp")

  api.RegisterAction("Cycle Next Target (Tab)", function()
    local _, msg = selectTarget(1, false)
    return msg
  end, "smart_tab.next")

  api.RegisterAction("Cycle Prev Target (Shift+Tab)", function()
    local _, msg = selectTarget(-1, false)
    return msg
  end, "smart_tab.prev")

  api.RegisterAction("Assign Focus Target (Alt+F)", function()
    local _, msg = assignTargetSlot(0)
    return msg
  end, "smart_tab.assign_focus")

  api.RegisterAction("Lock Focus Target (Shift+F)", function()
    local _, msg = lockAssignedSlot(0)
    return msg
  end, "smart_tab.lock_focus")

  api.RegisterAction("Assign Target Slot 1", function()
    local _, msg = assignTargetSlot(1)
    return msg
  end, "smart_tab.assign_slot1")

  api.RegisterAction("Lock Target Slot 1", function()
    local _, msg = lockAssignedSlot(1)
    return msg
  end, "smart_tab.lock_slot1")

  api.RegisterAction("Assign Target Slot 2", function()
    local _, msg = assignTargetSlot(2)
    return msg
  end, "smart_tab.assign_slot2")

  api.RegisterAction("Lock Target Slot 2", function()
    local _, msg = lockAssignedSlot(2)
    return msg
  end, "smart_tab.lock_slot2")

  api.RegisterAction("Assign Target Slot 3", function()
    local _, msg = assignTargetSlot(3)
    return msg
  end, "smart_tab.assign_slot3")

  api.RegisterAction("Lock Target Slot 3", function()
    local _, msg = lockAssignedSlot(3)
    return msg
  end, "smart_tab.lock_slot3")

  api.RegisterAction("Pin Current Mob Type (Priority)", function()
    local _, msg = pinCurrentMobType()
    return msg
  end, "smart_tab.pin_type")

  api.RegisterAction("Toggle Tab Always #1 (No Cycle)", function()
    local cur = api.GetConfig("tab_always_top_priority", false) == true
    api.SetConfig("tab_always_top_priority", not cur)
    local msg = "Tab Always #1 Priority: " .. ((not cur) and "ON" or "OFF (Cycle)")
    api.Toast(msg)
    return msg
  end, "smart_tab.toggle_always_top")

  api.RegisterAction("Switch Targeting Mode", function()
    local cur = tostring(api.GetConfig("mode", "elite_highest_hp"))
    local nxt = MODE_ORDER[1]
    for i = 1, #MODE_ORDER do
      if MODE_ORDER[i] == cur then
        nxt = MODE_ORDER[(i % #MODE_ORDER) + 1]
        break
      end
    end
    api.SetConfig("mode", nxt)
    state.cycleUuids = {}
    state.lastMode = nxt
    local label = MODE_LABELS[nxt] or nxt
    api.Toast("Tab Target Mode: " .. label)
    return "Mode: " .. label
  end, "smart_tab.mode")

  api.RegisterAction("Clear Assigned & Pins", function()
    local _, msg = clearPinnedMobTypes()
    return msg
  end, "smart_tab.clear_pins")

  api.RegisterAction("Clear Target Lock", function()
    local _, msg = clearTargetLock()
    return msg
  end, "smart_tab.clear")

  api.RegisterAction("Run Binding Diagnostics", function()
    bindOnce()
    local p = api.GetPlayer()
    local tc = p and getTargetComp(p) or nil
    local mgr = Z and Z.EntityMgr or nil
    local hasBoss = mgr and fetchDict(mgr, B.fnGetBossDict, "bossDict_") ~= nil or false
    local hasMob  = mgr and fetchDict(mgr, B.fnGetMonsterDict, "monsterDict_") ~= nil or false
    local hasTbl  = (Z and Z.TableMgr and Z.TableMgr.GetTable("MonsterTableMgr") ~= nil) or false
    return string.format(
      "TargetComp=%s | ForceSetTarget=%s | BossDict=%s | MobDict=%s | MonsterTable=%s",
      tostring(tc ~= nil),
      tostring(B.fnForceSetTarget ~= nil),
      tostring(hasBoss),
      tostring(hasMob),
      tostring(hasTbl)
    )
  end)

  api.SetStatusProvider(function()
    local mode = tostring(api.GetConfig("mode", "elite_highest_hp"))
    local focusStr = state.focusTarget and (" | Focus: " .. state.focusTarget.name) or ""
    return string.format("[%s] %s%s", mode, state.lastTargetLabel, focusStr)
  end)

  api.Log("Smart Tab Targeting v1.1.0 loaded (Elite/Highest-HP + Focus/Slots 1-3 + Priority Pins)")
end

function Plugin.OnUnload()
  state.pendingEnforce = nil
end

return Plugin
