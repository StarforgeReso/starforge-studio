-- StarForge Smart Tab Targeting (`starforge_smart_tab_target`)
-- Pure-Lua + Managed Reflection combat targeting QoL plugin for Global BPSR.
--
-- Fixes BPSR's stock Tab-target behavior:
--   * Tab          : Smart non-repeating cycle through visible enemies in your camera cone
--   * Shift + Tab  : Reverse cycle (step back to the previous enemy)
--   * Ctrl + Tab   : Instant snap to nearest active Boss (or highest-HP enemy in range)
--   * Zero accidental unlock when pressing Tab to switch targets (overrides stock LockTargetOrCancel race on LateUpdate)
--   * Zero per-frame allocations on idle frames (<0.002 ms/frame overhead)

local Plugin = {}
local api = nil

-- Cached reflection handles (bound lazily once per session)
local B = {
  bound = false,
  interop = nil,
  fnGetKey = nil,
  fnGetKeyDown = nil,
  kcTab = nil,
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
  deadState = nil,
  entTypeMonster = nil,
  entTypeBoss = nil,
}

local state = {
  updateListener = nil,
  lateListener = nil,
  cycleUuids = {},      -- ordered list of raw UUIDs from current cycle
  cycleIndex = 0,
  cycleTime = 0,
  cycleCamX = 0,
  cycleCamY = 0,
  cycleCamZ = 0,
  pendingEnforce = nil, -- { uuid = rawUuid, keepLock = bool, framesLeft = int }
  lastTargetUuid = nil,
  lastTargetLabel = "Ready (Tab / Shift+Tab / Ctrl+Tab)",
  lastCount = 0,
  lastMode = "cone_smart",
  lastError = nil,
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

  -- Unity Input (cached direct tolua methods)
  local tInput = safeType("UnityEngine.Input")
  local tKeyCode = safeType("UnityEngine.KeyCode")
  if tInput and tKeyCode then
    pcall(function() B.fnGetKey = tolua.getmethod(tInput, "GetKey", tKeyCode) end)
    pcall(function() B.fnGetKeyDown = tolua.getmethod(tInput, "GetKeyDown", tKeyCode) end)
  end
  B.kcTab    = keyEnum(9)
  B.kcEsc    = keyEnum(27)
  B.kcRShift = keyEnum(303)
  B.kcLShift = keyEnum(304)
  B.kcRCtrl  = keyEnum(305)
  B.kcLCtrl  = keyEnum(306)
  B.kcRAlt   = keyEnum(307)
  B.kcLAlt   = keyEnum(308)

  -- Text-input focus guard (never hijack Tab while typing in chat/search boxes)
  pcall(function()
    B.tEventSystem = safeType("UnityEngine.EventSystems.EventSystem")
    if B.tEventSystem then
      B.fnEventCurrent = tolua.getmethod(B.tEventSystem, "get_current")
      B.fnCurrentSelected = tolua.getmethod(B.tEventSystem, "get_currentSelectedGameObject")
    end
    B.tInputField = safeType("UnityEngine.UI.InputField")
    B.tTmpInputField = safeType("TMPro.TMP_InputField")
  end)

  -- Camera.main
  pcall(function()
    local tCam = safeType("UnityEngine.Camera")
    if tCam then B.fnGetCameraMain = tolua.getmethod(tCam, "get_main") end
  end)

  -- BPSR TargetComp & EntityMgr reflection handles
  if interop then
    B.fnGetTargetComp   = interop.FindMethod("Panda.ZGame.PlayerEnt", "get_TargetComp")
    B.fnForceSetTarget  = interop.FindMethod("Panda.ZGame.TargetComp", "ForceSetTarget", "System.Int64")
    if not B.fnForceSetTarget then
      local mw = interop.FindMethodByArity("Panda.ZGame.TargetComp", "ForceSetTarget", 1)
      if mw then
        B.fnForceSetTarget = mw
        B.fnForceSetTargetUseInvoke = true
      end
    end
    B.fnCancelLock      = interop.FindMethod("Panda.ZGame.TargetComp", "CancelLock")
    B.fnCancelTarget    = interop.FindMethod("Panda.ZGame.TargetComp", "CancelTarget")
    B.fnGetBossDict     = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_BossDict")
    B.fnGetMonsterDict  = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_MonsterDict")
    B.fnGetSceneObjDict = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_CanHitSceneObjDict")
    B.fnGetCanHitCharDict = interop.FindMethod("Panda.ZGame.ZEntityMgr", "get_CanHitCharDict")

    local extType = "Panda.ZGame.PureEntityAttrPlayerTargetExtensions"
    B.fnGetAttrTargetId = interop.FindMethodByArity(extType, "GetAttrTargetId", 1)
    B.fnSetAttrTargetId = interop.FindMethodByArity(extType, "SetAttrTargetId", 3)
    B.fnGetAttrIsLock   = interop.FindMethodByArity(extType, "GetAttrIsLock", 1)
    B.fnSetAttrIsLock   = interop.FindMethodByArity(extType, "SetAttrIsLock", 3)
  end

  -- Protobuf enums (lazy-safe)
  pcall(function()
    if Z and Z.PbAttrEnum then
      B.attrHp       = Z.PbAttrEnum("AttrHp")
      B.attrMaxHp    = Z.PbAttrEnum("AttrMaxHp")
      B.attrName     = Z.PbAttrEnum("AttrName")
      B.attrTargetId = Z.PbAttrEnum("AttrTargetId")
    end
    if Z and Z.PbEnum then
      B.deadState      = Z.PbEnum("EActorState", "ActorStateDead")
      B.entTypeMonster = Z.PbEnum("EEntityType", "EntMonster")
      B.entTypeBoss    = Z.PbEnum("EEntityType", "EntBoss")
    end
  end)

  B.bound = (B.fnGetKeyDown ~= nil and B.kcTab ~= nil)
  return B.bound
end

-- ---------------------------------------------------------------------------
-- Small fast helpers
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

local function getCurrentTargetKey(playerEnt)
  if not playerEnt then return nil end
  if B.attrTargetId then
    local ok, attr = pcall(function() return playerEnt:GetLuaAttr(B.attrTargetId) end)
    if ok and attr and attr.Value ~= nil then
      local k = uuidKey(attr.Value)
      if k then return k end
    end
  end
  if B.fnGetAttrTargetId then
    local ok, val = pcall(function()
      return B.fnGetAttrTargetId:Invoke(nil, tolua.toarray({ playerEnt }, typeof(System.Object)))
    end)
    if ok and val ~= nil then
      return uuidKey(val)
    end
  end
  return nil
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

local function readEntityVitals(ent)
  local hp, maxHp, name, alive = 1, 1, nil, true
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
  end)
  return alive, hp, maxHp, name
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
-- Candidate gathering & FFXIV / WoW-style scoring
-- ---------------------------------------------------------------------------

local function collectCandidates(playerEnt, cam, cfg)
  local px, py, pz = readEntityPos(playerEnt)
  if not px then return {} end

  local mgr = Z and Z.EntityMgr or nil
  if not mgr then return {} end

  -- Camera basis vectors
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

  local seen = {}
  local rawList = {}
  local playerKey = uuidKey(Z.EntityMgr.PlayerUuid or (B.interop and B.interop.GetMember(playerEnt, "Uuid")))

  local function considerEntity(rawUuid, ent, isBoss, isObj)
    if ent == nil or ent == playerEnt then return end
    local u = rawUuid
    if u == nil and B.interop then
      u = B.interop.GetMember(ent, "Uuid")
    end
    local key = uuidKey(u)
    if not key or key == playerKey or seen[key] then return end
    seen[key] = true

    -- Skip inactive entities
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

    local alive, hp, maxHp, name = readEntityVitals(ent)
    if not alive then return end

    local dist = math.sqrt(distSq)
    local aimY = ey + (isBoss and 1.6 or 1.0)

    -- Camera alignment + viewport projection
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

    rawList[#rawList + 1] = {
      uuid = u,
      key = key,
      ent = ent,
      name = name or (isBoss and "Boss" or (isObj and "Object" or ("Enemy #" .. key))),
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
      isObj = isObj == true,
    }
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

  -- 1. Bosses (highest priority source)
  scanDict(fetchDict(mgr, B.fnGetBossDict, "bossDict_"), true, false)
  -- 2. Monsters / adds
  scanDict(fetchDict(mgr, B.fnGetMonsterDict, "monsterDict_"), false, false)
  -- 3. Hittable mechanic objects (crystals, orbs, shields)
  if cfg.include_hittable_objects ~= false then
    scanDict(fetchDict(mgr, B.fnGetSceneObjDict, "canHitSceneObjDict_"), false, true)
  end
  -- 4. Hittable hostile players (if in PvP / duel zone)
  scanDict(fetchDict(mgr, B.fnGetCanHitCharDict, "canHitCharDict_"), false, false)

  -- Fallback: if reflection on private dicts returned nothing, inspect EntDic by EntType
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

  -- Filter by camera cone if enabled (with optional 360 fallback if cone is empty)
  local filtered = {}
  if cfg.cone_only ~= false then
    for i = 1, #rawList do
      if rawList[i].inCone then
        filtered[#filtered + 1] = rawList[i]
      end
    end
  end
  if #filtered == 0 and (cfg.cone_only == false or cfg.fallback_360 ~= false) then
    filtered = rawList
  end

  -- Score & sort according to selected mode
  local mode = tostring(cfg.mode or "cone_smart")
  local bossBoost = (cfg.boss_priority ~= false) and 0.45 or 0.0
  for i = 1, #filtered do
    local c = filtered[i]
    if mode == "left_to_right" then
      c.score = c.vx + (c.inCone and 0 or 10.0)
    elseif mode == "nearest" then
      c.score = c.dist - (c.isBoss and bossBoost * 4.0 or 0.0)
    else
      -- cone_smart (FFXIV-inspired): center-of-screen alignment + range + boss boost
      c.score = (c.centerDist * 2.2)
        + ((c.dist / maxRange) * 1.15)
        + (c.inCone and 0.0 or 3.5)
        - (c.isBoss and bossBoost or 0.0)
        - (c.isObj and 0.12 or 0.0)
    end
  end

  table.sort(filtered, function(a, b)
    if a.score ~= b.score then return a.score < b.score end
    if a.dist ~= b.dist then return a.dist < b.dist end
    return a.key < b.key
  end)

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

  -- Fallback direct method call if tolua generated wrapper directly on TargetComp
  if not applied and tc and type(tc.ForceSetTarget) == "function" then
    local ok = pcall(tc.ForceSetTarget, tc, targetUuid)
    if ok then applied = true end
  end

  -- Fallback via PureEntityAttrPlayerTargetExtensions.SetAttrTargetId
  if not applied and B.fnSetAttrTargetId then
    local ok = pcall(function()
      B.fnSetAttrTargetId:Invoke(nil, tolua.toarray({ playerEnt, targetUuid, true }, typeof(System.Object)))
    end)
    if ok then applied = true end
  end

  -- Keep lock engaged cleanly so Tab doesn't toggle lock OFF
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
-- Core Smart Tab Cycle / Boss Snap logic
-- ---------------------------------------------------------------------------

local function readConfig()
  return {
    mode = api.GetConfig("mode", "cone_smart"),
    max_range = api.GetConfig("max_range", 38),
    cone_angle_deg = api.GetConfig("cone_angle_deg", 65),
    cone_only = api.GetConfig("cone_only", true),
    fallback_360 = api.GetConfig("fallback_360", true),
    boss_priority = api.GetConfig("boss_priority", true),
    include_hittable_objects = api.GetConfig("include_hittable_objects", true),
    keep_hard_lock = api.GetConfig("keep_hard_lock", true),
    cycle_reset_sec = api.GetConfig("cycle_reset_sec", 2.5),
    toast_feedback = api.GetConfig("toast_feedback", false),
  }
end

local function selectTarget(direction, bossOnly)
  if not bindOnce() then return false, "Reflection bindings unavailable" end
  if not api.IsWorldReady() then return false, "Enter the world first" end
  local playerEnt = api.GetPlayer()
  if not playerEnt then return false, "Player not ready" end

  local cfg = readConfig()
  state.lastMode = tostring(cfg.mode or "cone_smart")
  local cam = getMainCamera()
  local candidates, fx, fy, fz = collectCandidates(playerEnt, cam, cfg)
  state.lastCount = #candidates

  if #candidates == 0 then
    state.lastTargetLabel = "No valid enemies in range"
    return false, "No valid enemies in range"
  end

  local chosen = nil
  local chosenIdx = 1

  if bossOnly then
    -- Pick nearest Boss; if no Boss is present, pick highest MaxHP mob in range
    local bestBoss, bestHeavy = nil, nil
    for i = 1, #candidates do
      local c = candidates[i]
      if c.isBoss and (not bestBoss or c.dist < bestBoss.dist) then
        bestBoss = c
        chosenIdx = i
      end
      if not bestHeavy or c.maxHp > bestHeavy.maxHp then
        bestHeavy = c
      end
    end
    chosen = bestBoss or bestHeavy or candidates[1]
    state.cycleUuids = {}
    state.cycleIndex = 0
  else
    local now = tonumber(UnityEngine.Time.realtimeSinceStartup) or 0
    local resetSec = math.max(0.4, tonumber(cfg.cycle_reset_sec) or 2.5)
    local camDot = fx * state.cycleCamX + fy * state.cycleCamY + fz * state.cycleCamZ
    local cameraTurned = camDot < 0.819 -- > ~35 degrees
    local curKey = getCurrentTargetKey(playerEnt)
    -- If stock BPSR LockTargetOrCancel ran earlier this frame and dropped lock,
    -- preserve our last locked target key during an active cycle so Tab still advances cleanly.
    if (not curKey) and state.lastTargetUuid and ((now - state.cycleTime) <= resetSec) then
      curKey = state.lastTargetUuid
    end

    local continuing = (#state.cycleUuids > 0) and ((now - state.cycleTime) <= resetSec) and (not cameraTurned)

    -- Build lookup map of currently valid candidates
    local byKey = {}
    for i = 1, #candidates do
      byKey[candidates[i].key] = candidates[i]
    end

    if continuing then
      -- Prune dead / out-of-range entries from active cycle while preserving order
      local liveCycle = {}
      local inLive = {}
      for i = 1, #state.cycleUuids do
        local k = state.cycleUuids[i]
        if byKey[k] and not inLive[k] then
          liveCycle[#liveCycle + 1] = k
          inLive[k] = true
        end
      end
      -- Append any newly entered enemies
      for i = 1, #candidates do
        local k = candidates[i].key
        if not inLive[k] then
          liveCycle[#liveCycle + 1] = k
          inLive[k] = true
        end
      end
      state.cycleUuids = liveCycle
    else
      -- Fresh cycle ranked by current view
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
      -- Locate current locked target in cycle (if any) so we always advance cleanly past it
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
        -- Fresh press: pick #1 unless we're ALREADY targeting #1, in which case step to #2!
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

  local keepLock = cfg.keep_hard_lock ~= false
  local ok = applyTargetNow(playerEnt, chosen.uuid, keepLock)
  if not ok then
    state.lastError = "ForceSetTarget failed"
    return false, "Could not apply target lock"
  end

  -- Re-assert on LateUpdate for 2 frames so BPSR's stock Tab handler cannot toggle lock OFF
  state.pendingEnforce = {
    uuid = chosen.uuid,
    key = chosen.key,
    keepLock = keepLock,
    framesLeft = 2,
  }
  state.lastTargetUuid = chosen.key
  state.lastError = nil

  local pct = (chosen.maxHp > 0) and (chosen.hp * 100.0 / chosen.maxHp) or 0
  local tag = chosen.isBoss and "[BOSS] " or (chosen.isObj and "[OBJ] " or "")
  local msg = string.format("%s%s · %.1fm · %.0f%% (%d/%d)", tag, chosen.name, chosen.dist, pct, chosenIdx, #candidates)
  state.lastTargetLabel = msg
  if cfg.toast_feedback then
    api.Toast(msg)
  end
  return true, msg
end

-- ---------------------------------------------------------------------------
-- Zero-allocation per-frame UpdateBeat & LateUpdateBeat hooks
-- ---------------------------------------------------------------------------

local function onUpdate()
  if not B.bound then
    if not bindOnce() then return end
  end

  -- Cancel pending enforce immediately if user hits Escape
  if state.pendingEnforce and isKeyDown(B.kcEsc) then
    state.pendingEnforce = nil
  end

  -- Fast path: 1 cached call per frame when Tab is not pressed (0 allocations!)
  if not isKeyDown(B.kcTab) then return end

  -- Never hijack Alt+Tab or text input fields or Camera/Photo Mode
  if isKeyHeld(B.kcLAlt) or isKeyHeld(B.kcRAlt) then return end
  if isTypingInInputField() or isPhotoModeActive() then return end
  if not api.IsWorldReady() then return end

  local ctrl = isKeyHeld(B.kcLCtrl) or isKeyHeld(B.kcRCtrl)
  local shift = isKeyHeld(B.kcLShift) or isKeyHeld(B.kcRShift)

  if ctrl then
    pcall(selectTarget, 1, true)
  elseif shift then
    pcall(selectTarget, -1, false)
  else
    pcall(selectTarget, 1, false)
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
-- Plugin Lifecycle & F1 Panel Actions
-- ---------------------------------------------------------------------------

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

  api.RegisterAction("Cycle Next Target (Tab)", function()
    local ok, msg = selectTarget(1, false)
    return msg
  end, "smart_tab.next")

  api.RegisterAction("Cycle Prev Target (Shift+Tab)", function()
    local ok, msg = selectTarget(-1, false)
    return msg
  end, "smart_tab.prev")

  api.RegisterAction("Snap To Boss (Ctrl+Tab)", function()
    local ok, msg = selectTarget(1, true)
    return msg
  end, "smart_tab.boss")

  api.RegisterAction("Switch Mode (Cone/Sweep/Near)", function()
    local cur = tostring(api.GetConfig("mode", "cone_smart"))
    local nxt = (cur == "cone_smart") and "left_to_right" or ((cur == "left_to_right") and "nearest" or "cone_smart")
    api.SetConfig("mode", nxt)
    state.cycleUuids = {}
    state.lastMode = nxt
    local label = (nxt == "cone_smart") and "Camera Cone (FFXIV)" or ((nxt == "left_to_right") and "Left-to-Right Sweep (WoW)" or "Nearest Enemy")
    api.Toast("Tab Target Mode: " .. label)
    return "Mode: " .. label
  end, "smart_tab.mode")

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
    return string.format(
      "TargetComp=%s | ForceSetTarget=%s | BossDict=%s | MobDict=%s | LockAttr=%s",
      tostring(tc ~= nil),
      tostring(B.fnForceSetTarget ~= nil),
      tostring(hasBoss),
      tostring(hasMob),
      tostring(B.fnSetAttrIsLock ~= nil)
    )
  end)

  api.SetStatusProvider(function()
    local mode = tostring(api.GetConfig("mode", "cone_smart"))
    return string.format("[%s] %s", mode, state.lastTargetLabel)
  end)

  api.Log("Smart Tab Targeting loaded (Tab=Next, Shift+Tab=Prev, Ctrl+Tab=Boss)")
end

function Plugin.OnUnload()
  state.pendingEnforce = nil
end

return Plugin
