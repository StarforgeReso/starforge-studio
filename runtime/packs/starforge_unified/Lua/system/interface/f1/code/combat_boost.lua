-- StarForge Combat & Raid Optimizer + Release-IL2CPP 10s Live Combat Profiler
-- Shared pure-Lua / Unity reflection core for both `starforge_unified` (`ext.ui.combat_boost`)
-- and `starforge_fps_lite` (`fps_lite.combat_boost`).
--
-- Design contract:
--   * 100% opt-in and 100% reversible (captures stock originals once in _G across reloads).
--   * Layer A (Combat Safe, telegraph-safe):
--       - HudMgr floating damage-number filter (`IsHudNumberOnlyPlayer` / `IsHudNumberClose`).
--       - Remote-player-only DOTS/ECS cloth throttling/culling (`ECSModel.DynamicbonejobComponent`),
--         strictly excluding self, bosses, monsters, NPCs, and mechanic entities.
--   * Layer B (Combat VFX Budget, opt-in verify-first):
--       - Stepped `QualityGradeSetting.EffectDetailGrade` (`EHigh` / `EMiddle` / `ELow`) + `applyEffectDetailGrade()`.
--       - Optional `Outline` + `SobelOutlineFinal` pass strip + `applyEnableOutline()`.
--   * Release-IL2CPP 6-Tier 10-Second Live Combat Profiler:
--       - Preallocated 4,096-frame ring buffer (0 per-frame table allocs during capture).
--       - Frame distribution (mean, P50, P95, P99, 1% low, max, >8.33/11.11/16.67ms spikes).
--       - 5 Hz combat counters (`ZEffectManager.EffectDict.Count`, `DOTween.TotalPlayingTweens`, GC/Lua heap).
--       - Auto-probed `Unity.Profiling.ProfilerRecorder` counters (Draw/SetPass/Batches/Triangles/Main/Render/Memory).
--       - `UnityEngine.FrameTimingManager` CPU/Render/GPU split with 4-frame latency deduplication & drain.
--       - One-shot `ZEffectManager` / `QualityGradeSetting` / `HudMgr` / `E.SettingID` combat introspection dump.

local M = {}

local ORIG_KEY = "__STARFORGE_COMBAT_BOOST_ORIG"
local orig = rawget(_G, ORIG_KEY)
if type(orig) ~= "table" then
  orig = {
    hudCaptured = false,
    hudOnlyPlayer = nil,
    hudClose = nil,
    settings = {}, -- [settingId] = original value from settingVM.Get(id)
    effectGradeCaptured = false,
    effectGrade = nil,
    outlineCaptured = false,
    enableOutline = nil,
    outlinePasses = {},
    ecsCloth = {}, -- [jobKey] = { entity=e, rigKey=rk, origEnabled=bool, origRate=num }
  }
  rawset(_G, ORIG_KEY, orig)
end
if type(orig.settings) ~= "table" then orig.settings = {} end

local STATE = {
  numbersMode = "stock",       -- "stock" | "simple" | "mine" | "off"
  raidClutterOff = false,      -- Native E.SettingID raid clutter strip (EffOther, Aoyi, OtherNames, OtherPets, Shake)
  remoteClothMode = "stock",   -- "stock" | "throttle" | "cull"
  effectGradeMode = "stock",   -- "stock" | "EMiddle" | "ELow"
  stripOutlinePasses = false,
  ecsLastScanAt = 0,
  ecsAffected = 0,
  ecsRemotePlayers = 0,
  ecsError = nil,
  lastActionNote = "Stock combat settings active",
}

-- Cached reflection handles (bound lazily once)
local R = {
  bound = false,
  hudBound = false,
  fxBound = false,
  tweenBound = false,
  passBound = false,
  ecsBound = false,
  ecsFailed = false,
  ecsCtx = nil,
}

local function safeType(name)
  local ok, t = pcall(typeof, name)
  return (ok and t ~= nil) and t or nil
end

local function optionalMethod(t, name, ...)
  if not t then return nil end
  local ok, m = pcall(tolua.getmethod, t, name, ...)
  return (ok and m ~= nil) and m or nil
end

local function optionalProp(t, name)
  if not t then return nil end
  local ok, p = pcall(tolua.getproperty, t, name)
  return (ok and p ~= nil) and p or nil
end

local function ensureBase()
  if R.bound then return end
  R.bound = true
  pcall(require, "tolua.reflection")
  pcall(tolua.loadassembly, "mscorlib")
  pcall(tolua.loadassembly, "UnityEngine")
  pcall(tolua.loadassembly, "UnityEngine.CoreModule")
  pcall(tolua.loadassembly, "ZRenderPipeline")
  pcall(tolua.loadassembly, "DOTween")
  pcall(tolua.loadassembly, "DOTween.Modules")
end

-- Proven BPSR dependency-injection singleton resolver (`Panda.ZGame.DI.DIScopeManager.Resolve<T>()`)
-- Used by ZEffectManager, HudMgr, and other Panda services that are NOT static .Instance fields.
local diCache = {}
local function resolveDI(typeName)
  if diCache[typeName] ~= nil then return diCache[typeName] or nil end
  ensureBase()
  local targetT = safeType(typeName)
  if not targetT then return nil end
  local found = nil
  pcall(function()
    local diT = safeType("Panda.ZGame.DI.DIScopeManager")
    if not diT then return end
    local tType = typeof(System.Type)
    local tBF = safeType("System.Reflection.BindingFlags")
    local bfPub = System.Enum.ToObject(tBF, 28) -- Public | Instance | Static
    local ms = optionalMethod(tType, "GetMethods", tBF):Call(diT, bfPub)
    local mName = optionalMethod(safeType("System.Reflection.MemberInfo"), "get_Name")
    local mIsGen = optionalMethod(safeType("System.Reflection.MethodBase"), "get_IsGenericMethodDefinition")
    local mGetP = optionalMethod(safeType("System.Reflection.MethodBase"), "GetParameters")
    local mMakeGen = optionalMethod(safeType("System.Reflection.MethodInfo"), "MakeGenericMethod", tType:MakeArrayType())
    local mInvoke = optionalMethod(safeType("System.Reflection.MethodBase"), "Invoke", safeType("System.Object"), safeType("System.Object"):MakeArrayType())
    local empty = tolua.toarray({}, safeType("System.Object"))
    local typeArr = tolua.toarray({ targetT }, tType)
    local diInst = nil
    pcall(function() diInst = Panda.ZGame.DI.DIScopeManager.Instance end)
    if not diInst then
      local mGi = optionalMethod(diT, "get_Instance")
      if mGi then pcall(function() diInst = mGi:Call() end) end
    end
    for i = 0, (ms and ms.Length or 0) - 1 do
      local mi = ms[i]
      if tostring(mName:Call(mi)) == "Resolve" and mIsGen:Call(mi) == true and mGetP:Call(mi).Length == 0 then
        local closed = mMakeGen:Call(mi, typeArr)
        local ok1, v1 = pcall(mInvoke.Call, mInvoke, closed, nil, empty)
        if ok1 and v1 ~= nil then found = v1; break end
        if diInst then
          local ok2, v2 = pcall(mInvoke.Call, mInvoke, closed, diInst, empty)
          if ok2 and v2 ~= nil then found = v2; break end
        end
      end
    end
  end)
  if found ~= nil then diCache[typeName] = found end
  return found
end

local function pandaQuality()
  return Panda and Panda.Utility and Panda.Utility.Quality and Panda.Utility.Quality.QualityGradeSetting or nil
end

local function parseEffectGradeEnum(name)
  if type(name) == "userdata" then return name end
  local nm = tostring(name)
  local pq = Panda and Panda.Utility and Panda.Utility.Quality
  if pq and pq.EEffectDetailGrade then
    local ok, v = pcall(function() return pq.EEffectDetailGrade[nm] end)
    if ok and v ~= nil then return v end
  end
  local t = safeType("Panda.Utility.Quality.EEffectDetailGrade")
  if t then
    local ok, v = pcall(System.Enum.Parse, t, nm, false)
    if ok and v ~= nil then return v end
  end
  return nil
end

-- ============================================================================
-- 1. Native E.SettingID + HudMgr Combat Controls (100% Reversible, Telegraph-Safe)
-- ============================================================================

local function getSettingVM()
  local vm = nil
  pcall(function()
    if Z and Z.VMMgr and type(Z.VMMgr.GetVM) == "function" then
      vm = Z.VMMgr.GetVM("setting")
    end
  end)
  if vm == nil then
    pcall(function()
      if Z and Z.SettingVM then vm = Z.SettingVM end
    end)
  end
  return vm
end

local function settingIdByName(name, fallbackId)
  local id = nil
  pcall(function()
    if E and type(E.SettingID) == "table" then id = E.SettingID[name] end
  end)
  return id or fallbackId
end

local function readNativeSetting(id)
  local vm = getSettingVM()
  if not (vm and type(vm.Get) == "function" and id ~= nil) then return nil end
  local ok, v = pcall(vm.Get, id)
  if ok then return v end
  -- Some VMs use colon self-call
  ok, v = pcall(vm.Get, vm, id)
  return ok and v or nil
end

local function writeNativeSetting(id, wantBool)
  local vm = getSettingVM()
  if not (vm and type(vm.Set) == "function" and id ~= nil) then return false, "setting VM unavailable" end
  local cur = readNativeSetting(id)
  if orig.settings[id] == nil and cur ~= nil then
    orig.settings[id] = cur
  end
  local target = wantBool
  if type(cur) == "number" then
    target = wantBool and 1 or 0
  elseif type(cur) == "string" then
    target = wantBool and "1" or "0"
  elseif type(cur) == "boolean" then
    target = (wantBool == true)
  end
  local ok, res = pcall(vm.Set, id, target)
  if not ok then ok, res = pcall(vm.Set, vm, id, target) end
  local after = readNativeSetting(id)
  return ok and (res ~= false), after
end

local function restoreNativeSetting(id)
  local saved = orig.settings[id]
  if saved == nil then return true end
  local vm = getSettingVM()
  if not (vm and type(vm.Set) == "function") then return false end
  local ok = pcall(vm.Set, id, saved)
  if not ok then ok = pcall(vm.Set, vm, id, saved) end
  return ok
end

local RAID_CLUTTER_SPECS = {
  { name = "EffOther",           fallback = 3004, raidVal = -1    }, -- -1 = OFF for other players' skill VFX
  { name = "HideOtherAoyiSkill", fallback = 1030, raidVal = true  }, -- Hide other players' ultimates
  { name = "OtherPetHud",        fallback = 4008, raidVal = 0     }, -- Hide other players' pet HUDs
  { name = "CameraSeismicScreen",fallback = 1014, raidVal = false }, -- Disable crit camera shake
}

local function writeNativeSettingExact(id, wantVal)
  local vm = getSettingVM()
  if not (vm and type(vm.Set) == "function" and id ~= nil) then return false, "setting VM unavailable" end
  local cur = readNativeSetting(id)
  if orig.settings[id] == nil and cur ~= nil then
    orig.settings[id] = cur
  end
  local target = wantVal
  if type(wantVal) == "boolean" then
    if type(cur) == "number" then target = wantVal and 1 or 0
    elseif type(cur) == "string" then target = wantVal and "1" or "0" end
  end
  local ok, res = pcall(vm.Set, id, target)
  if not ok then ok, res = pcall(vm.Set, vm, id, target) end
  local after = readNativeSetting(id)
  return ok and (res ~= false), after
end

function M.SetRaidClutterOff(enable)
  enable = (enable == true)
  local applied = 0
  for _, sp in ipairs(RAID_CLUTTER_SPECS) do
    local id = settingIdByName(sp.name, sp.fallback)
    if id then
      if enable then
        if writeNativeSettingExact(id, sp.raidVal) then applied = applied + 1 end
      else
        if restoreNativeSetting(id) then applied = applied + 1 end
      end
    end
  end
  STATE.raidClutterOff = enable
  STATE.lastActionNote = enable
    and string.format("Raid Clutter Strip -> ON (%d native settings)", applied)
    or string.format("Raid Clutter Strip -> Stock (%d restored)", applied)
  return applied > 0, STATE.lastActionNote
end

local function bindHud()
  if R.hudBound then return R.hudType ~= nil end
  R.hudBound = true
  ensureBase()
  local t = safeType("Panda.Hud.HudMgr")
  if not t then return false end
  R.hudType = t
  local tBool = safeType("System.Boolean")
  R.hudGetOnly = optionalMethod(t, "get_IsHudNumberOnlyPlayer")
  R.hudSetOnly = optionalMethod(t, "set_IsHudNumberOnlyPlayer", tBool)
  R.hudFnOnly = optionalMethod(t, "SetNumberOnlyPlayer", tBool)
  R.hudGetClose = optionalMethod(t, "get_IsHudNumberClose")
  R.hudSetClose = optionalMethod(t, "set_IsHudNumberClose", tBool)
  R.hudFnClose = optionalMethod(t, "SetNumberIsClose", tBool)
  pcall(function()
    local bt = optionalMethod(safeType("System.Type"), "get_BaseType")
    local base = bt and bt:Call(t) or nil
    R.hudGetInst = optionalMethod(t, "get_Instance") or (base and optionalMethod(base, "get_Instance")) or nil
  end)
  return true
end

local function getHudInstance()
  if not bindHud() then return nil end
  local inst = nil
  pcall(function()
    if Z and Z.HudMgr ~= nil then inst = Z.HudMgr end
  end)
  if inst ~= nil then return inst end
  pcall(function()
    if Panda and Panda.Hud and Panda.Hud.HudMgr then
      inst = Panda.Hud.HudMgr.Instance
    end
  end)
  if inst ~= nil then return inst end
  if R.hudGetInst then
    local ok, v = pcall(R.hudGetInst.Call, R.hudGetInst)
    if ok and v ~= nil then return v end
  end
  inst = resolveDI("Panda.Hud.HudMgr")
  if inst ~= nil then return inst end
  -- Walk BaseType chain up to 5 levels for Singleton<T>.get_Instance or static instance field
  pcall(function()
    local tType = typeof(System.Type)
    local mBase = optionalMethod(tType, "get_BaseType")
    local tBF = safeType("System.Reflection.BindingFlags")
    local bfStat = tBF and System.Enum.ToObject(tBF, 56) or nil -- Public | NonPublic | Static
    local mGetF = bfStat and optionalMethod(tType, "GetField", safeType("System.String"), tBF) or nil
    local mFVal = optionalMethod(safeType("System.Reflection.FieldInfo"), "GetValue", safeType("System.Object"))
    local cur = R.hudType
    for _ = 1, 5 do
      if not cur then break end
      local mg = optionalMethod(cur, "get_Instance")
      if mg then
        local okV, v = pcall(mg.Call, mg)
        if okV and v ~= nil then inst = v; R.hudGetInst = mg; break end
      end
      if mGetF and mFVal then
        for _, fn in ipairs({ "Instance", "instance_", "_instance", "s_Instance", "m_Instance" }) do
          local fi = mGetF:Call(cur, fn, bfStat)
          if fi then
            local okV, v = pcall(mFVal.Call, mFVal, fi, nil)
            if okV and v ~= nil then inst = v; break end
          end
        end
        if inst ~= nil then break end
      end
      cur = mBase and mBase:Call(cur) or nil
    end
  end)
  return inst
end

local function readHudNumbers()
  local inst = getHudInstance()
  if not inst then return nil, nil end
  local onlyP, isClose = nil, nil
  if R.hudGetOnly then
    local ok, v = pcall(R.hudGetOnly.Call, R.hudGetOnly, inst)
    if ok then onlyP = (v == true) end
  else
    pcall(function() onlyP = (inst.IsHudNumberOnlyPlayer == true) end)
  end
  if R.hudGetClose then
    local ok, v = pcall(R.hudGetClose.Call, R.hudGetClose, inst)
    if ok then isClose = (v == true) end
  else
    pcall(function() isClose = (inst.IsHudNumberClose == true) end)
  end
  return onlyP, isClose
end

local function writeHudNumbers(onlyP, isClose)
  local inst = getHudInstance()
  if not inst then return false, "HudMgr instance unavailable" end
  if onlyP ~= nil then
    local ok = false
    if R.hudFnOnly then ok = pcall(R.hudFnOnly.Call, R.hudFnOnly, inst, onlyP) end
    if R.hudSetOnly then
      local ok2 = pcall(R.hudSetOnly.Call, R.hudSetOnly, inst, onlyP)
      ok = ok or ok2
    end
    if not ok then pcall(function() inst.IsHudNumberOnlyPlayer = onlyP end) end
  end
  if isClose ~= nil then
    local ok = false
    if R.hudFnClose then ok = pcall(R.hudFnClose.Call, R.hudFnClose, inst, isClose) end
    if R.hudSetClose then
      local ok2 = pcall(R.hudSetClose.Call, R.hudSetClose, inst, isClose)
      ok = ok or ok2
    end
    if not ok then pcall(function() inst.IsHudNumberClose = isClose end) end
  end
  local rOnly, rClose = readHudNumbers()
  return true, rOnly, rClose
end

function M.SetDamageNumbersMode(mode)
  mode = tostring(mode or "stock"):lower()
  if mode ~= "stock" and mode ~= "simple" and mode ~= "mine" and mode ~= "off" then
    return false, "Invalid damage numbers mode: " .. mode
  end

  local idClose = settingIdByName("HudNumberClose", 3010)
  local idSimple = settingIdByName("HudNumberSimple", 3011)
  local nativeOk = false
  local rbClose, rbSimple = nil, nil

  if mode == "stock" then
    local c1 = restoreNativeSetting(idClose)
    local c2 = restoreNativeSetting(idSimple)
    nativeOk = c1 or c2
    rbClose = readNativeSetting(idClose)
    rbSimple = readNativeSetting(idSimple)
  elseif mode == "simple" or mode == "mine" then
    -- Respect users who already have floating damage numbers OFF (3010=true): never turn numbers back ON!
    local curCloseVal = readNativeSetting(idClose)
    local alreadyOff = (curCloseVal == true or curCloseVal == 1 or curCloseVal == "1")
    if not alreadyOff then
      local c1, r1 = writeNativeSetting(idClose, false)
      nativeOk = nativeOk or c1
      rbClose = r1
    else
      rbClose = curCloseVal
      nativeOk = true
    end
    local c2, r2 = writeNativeSetting(idSimple, true)
    nativeOk = nativeOk or c2
    rbSimple = r2
  else -- "off"
    local c1, r1 = writeNativeSetting(idClose, true)
    nativeOk = c1
    rbClose = r1
    rbSimple = readNativeSetting(idSimple)
  end

  -- Also mirror to HudMgr if resolved (provides player-only filter in addition to SettingVM!)
  local curOnly, curClose = readHudNumbers()
  local hudOk = false
  if curOnly ~= nil or curClose ~= nil then
    if not orig.hudCaptured then
      orig.hudOnlyPlayer = curOnly
      orig.hudClose = curClose
      orig.hudCaptured = true
    end
    local wantOnly, wantClose
    if mode == "stock" then wantOnly, wantClose = orig.hudOnlyPlayer, orig.hudClose
    elseif mode == "mine" then wantOnly, wantClose = true, false
    elseif mode == "simple" then wantOnly, wantClose = orig.hudOnlyPlayer, false
    else wantOnly, wantClose = orig.hudOnlyPlayer, true end
    hudOk = writeHudNumbers(wantOnly, wantClose)
  end

  if not nativeOk and not hudOk then
    STATE.numbersMode = mode
    return false, "SettingVM & HudMgr not ready yet (enter world first)"
  end
  STATE.numbersMode = mode
  local label = (mode == "off" and "Damage Numbers -> OFF (Max Lance FPS)")
    or (mode == "simple" and "Damage Numbers -> Simple")
    or (mode == "mine" and "Damage Numbers -> Simple / Mine")
    or "Damage Numbers -> Stock"
  STATE.lastActionNote = string.format("%s [close=%s simple=%s]", label, tostring(rbClose), tostring(rbSimple))
  return true, STATE.lastActionNote
end

-- ============================================================================
-- 2. Remote-Player-Only DOTS/ECS Cloth Physics (`ECSModel.DynamicbonejobComponent`)
--    Strictly protects self, bosses, monsters, NPCs, and mechanic entities!
-- ============================================================================

local function bindEcsCloth()
  if R.ecsBound then return R.ecsCtx ~= nil end
  R.ecsBound = true
  if R.ecsFailed then return false end
  ensureBase()

  local ok, ctxOrErr = pcall(function()
    local O = safeType("System.Object")
    local T = safeType("System.Type")
    local S = safeType("System.String")
    local B = safeType("System.Boolean")
    local I = safeType("System.Int32")
    local D = safeType("System.Double")
    local FT = safeType("System.Reflection.BindingFlags")
    if not (O and T and S and B and I and FT) then error("core CLR types missing") end

    local parseEnumM = assert(optionalMethod(safeType("System.Enum"), "Parse", T, S))
    local flags = parseEnumM:Call(FT, "Instance, Static, Public, NonPublic, DeclaredOnly")
    local mGetType = assert(optionalMethod(O, "GetType"))
    local mToString = assert(optionalMethod(O, "ToString"))
    local mRefEq = assert(optionalMethod(O, "ReferenceEquals", O, O))
    local mGetField = assert(optionalMethod(T, "GetField", S, FT))
    local mGetMethods = assert(optionalMethod(T, "GetMethods", FT))
    local mBaseType = assert(optionalMethod(T, "get_BaseType"))
    local mFieldGet = assert(optionalMethod(safeType("System.Reflection.FieldInfo"), "GetValue", O))
    local mFieldType = assert(optionalMethod(safeType("System.Reflection.FieldInfo"), "get_FieldType"))
    local mMemberName = assert(optionalMethod(safeType("System.Reflection.MemberInfo"), "get_Name"))
    local mGetParams = assert(optionalMethod(safeType("System.Reflection.MethodBase"), "GetParameters"))
    local mIsGenDef = assert(optionalMethod(safeType("System.Reflection.MethodBase"), "get_IsGenericMethodDefinition"))
    local mParamType = assert(optionalMethod(safeType("System.Reflection.ParameterInfo"), "get_ParameterType"))
    local mRetType = assert(optionalMethod(safeType("System.Reflection.MethodInfo"), "get_ReturnType"))
    local mMakeGeneric = assert(optionalMethod(safeType("System.Reflection.MethodInfo"), "MakeGenericMethod", T:MakeArrayType()))
    local mTypeAsm = assert(optionalMethod(T, "get_Assembly"))
    local mAsmGetType = assert(optionalMethod(safeType("System.Reflection.Assembly"), "GetType", S, B))
    local mGenArgs = assert(optionalMethod(T, "GetGenericArguments"))
    local mMakeGenType = assert(optionalMethod(T, "MakeGenericType", T:MakeArrayType()))

    local function ty(v) return mGetType:Call(v) end
    local function tn(t) return tostring(mToString:Call(t)) end
    local function same(a, b) return mRefEq:Call(a, b) == true end

    local fieldCache = {}
    local function findField(t, n)
      local g = fieldCache[t]
      if not g then g = {}; fieldCache[t] = g end
      if g[n] ~= nil then return g[n] or nil end
      local cur = t
      for _ = 1, 12 do
        if not cur then break end
        local f = mGetField:Call(cur, n, flags)
        if f then g[n] = f; return f end
        cur = mBaseType:Call(cur)
      end
      g[n] = false
      return nil
    end

    local function getFieldVal(obj, n)
      if obj == nil then return nil end
      local f = findField(ty(obj), n)
      return f and mFieldGet:Call(f, obj) or nil
    end

    local function findMethodInfo(owner, n, sig, isGen)
      local ms = mGetMethods:Call(owner, flags)
      if not ms then return nil end
      for i = 0, ms.Length - 1 do
        local m = ms[i]
        if tostring(mMemberName:Call(m)) == n then
          local ps = mGetParams:Call(m)
          if ps.Length == #sig and (mIsGenDef:Call(m) == isGen) then
            local match = true
            for j = 0, ps.Length - 1 do
              if tn(mParamType:Call(ps[j])) ~= sig[j + 1] then match = false; break end
            end
            if match then return m end
          end
        end
      end
      return nil
    end

    local luaMethodType = ty(mToString)
    local lmCtor = assert(tolua.getconstructor(luaMethodType, safeType("System.Reflection.MethodInfo"), T, T:MakeArrayType()))
    local lfCtor = assert(tolua.getconstructor(safeType("LuaInterface.LuaField"), safeType("System.Reflection.FieldInfo"), T))

    local function wrapMethod(owner, mi)
      assert(mi, "missing MethodInfo")
      local ps = mGetParams:Call(mi)
      local pts = {}
      for i = 0, ps.Length - 1 do pts[#pts + 1] = mParamType:Call(ps[i]) end
      return assert(lmCtor:Call(mi, owner, tolua.toarray(pts, T))), mRetType:Call(mi)
    end

    local function closedMethod(owner, mi, typeArg)
      local closed = mMakeGeneric:Call(mi, tolua.toarray({ typeArg }, T))
      return wrapMethod(owner, closed)
    end

    local function fieldSetter(ownerT, name)
      local f = assert(findField(ownerT, name), "missing field " .. name)
      local lf = assert(lfCtor:Call(f, ownerT))
      return function(inst, val) lf:Set(inst, val) end
    end

    local function fieldGetter(ownerT, name)
      local f = assert(findField(ownerT, name), "missing field " .. name)
      return function(inst) return mFieldGet:Call(f, inst) end
    end

    local managerT = assert(safeType("ECSModel.ECSModelResourceManager"), "ECSModelResourceManager missing")
    local ecsAsm = mTypeAsm:Call(managerT)
    local function ecsType(n) return assert(mAsmGetType:Call(ecsAsm, n, false), n) end

    local syncT = ecsType("ECSModel.ECSModelSyncSystem")
    local resQueryF = assert(findField(managerT, "resourceDataQuery_"))
    local entAsm = mTypeAsm:Call(mFieldType:Call(resQueryF))
    local function entType(n) return assert(mAsmGetType:Call(entAsm, n, false), n) end

    local worldT = entType("Unity.Entities.World")
    local mGetWorld = assert(optionalMethod(worldT, "get_DefaultGameObjectInjectionWorld"))
    local world = assert(mGetWorld:Call(), "ECS World not ready")
    local mWorldCreated = assert(optionalMethod(worldT, "get_IsCreated"))
    local mGetSys = assert(optionalMethod(ty(world), "GetExistingSystemManaged", T))
    local system = assert(mGetSys:Call(world, syncT), "ECSModelSyncSystem not ready")
    local em = assert(optionalMethod(syncT, "get_EntityManager"):Call(system))
    local emT = ty(em)

    local mBuildMap, mapT = wrapMethod(syncT, assert(findMethodInfo(syncT, "BuildModelEntityMap", {}, false)))
    local mDisposeMap = wrapMethod(mapT, assert(findMethodInfo(mapT, "Dispose", {}, false)))
    local mapArgs = mGenArgs:Call(mapT)
    local U, E = mapArgs[0], mapArgs[1]
    local mMapContains = assert(optionalMethod(mapT, "ContainsKey", U))
    local mMapItem = assert(optionalMethod(mapT, "get_Item", U))
    local mExists = assert(optionalMethod(emT, "Exists", E))

    local jt = ecsType("ECSModel.DynamicbonejobComponent")
    local mt = ecsType("ECSModel.ECSModelComponent")
    local miHas = assert(findMethodInfo(emT, "HasComponent", { "Unity.Entities.Entity" }, true))
    local miGet = assert(findMethodInfo(emT, "GetComponentData", { "Unity.Entities.Entity" }, true))
    local miSet = assert(findMethodInfo(emT, "SetComponentData", { "Unity.Entities.Entity", "T" }, true))
    local miIsEn = assert(findMethodInfo(emT, "IsComponentEnabled", { "Unity.Entities.Entity" }, true))
    local miSetEn = findMethodInfo(emT, "SetComponentEnabled", { "Unity.Entities.Entity", "System.Boolean" }, true)

    local mHasJob = closedMethod(emT, miHas, jt)
    local mGetJob = closedMethod(emT, miGet, jt)
    local mSetJob = closedMethod(emT, miSet, jt)
    local mIsJobEnabled = closedMethod(emT, miIsEn, jt)
    local mSetJobEnabled = miSetEn and closedMethod(emT, miSetEn, jt) or nil
    local mHasModel = closedMethod(emT, miHas, mt)
    local mGetModel = closedMethod(emT, miGet, mt)

    local helpersT = assert(mAsmGetType:Call(mTypeAsm:Call(O), "System.Runtime.CompilerServices.RuntimeHelpers", false))
    local mClone = assert(optionalMethod(helpersT, "GetObjectValue", O))
    local mToUInt32 = assert(optionalMethod(safeType("System.Convert"), "ToUInt32", D))

    local headT = mFieldType:Call(assert(findField(jt, "headInfo")))
    local gRig = fieldGetter(jt, "rigEntity")
    local gHead = fieldGetter(jt, "headInfo")
    local gRate = fieldGetter(headT, "m_UpdateRate")
    local sHead = fieldSetter(jt, "headInfo")
    local sRate = fieldSetter(headT, "m_UpdateRate")
    local gIdx = fieldGetter(E, "Index")
    local gVer = fieldGetter(E, "Version")
    local gUid = fieldGetter(mt, "uid")

    -- Create reusable EntityQuery for DynamicbonejobComponent
    local compT = entType("Unity.Entities.ComponentType")
    local typeMgrT = entType("Unity.Entities.TypeManager")
    local typeIdxT = entType("Unity.Entities.TypeIndex")
    local typeIdx = assert(optionalMethod(typeMgrT, "GetTypeIndex", T)):Call(jt)
    local roComp = assert(optionalMethod(compT, "ReadOnly", typeIdxT)):Call(typeIdx)
    local miCreateQ = assert(findMethodInfo(emT, "CreateEntityQuery", { "Unity.Entities.ComponentType[]" }, false))
    local mCreateQ, qT = wrapMethod(emT, miCreateQ)
    local mDisposeQ = wrapMethod(qT, assert(findMethodInfo(qT, "Dispose", {}, false)))
    local listGenT = mMakeGenType:Call(safeType("System.Collections.Generic.List`1"), tolua.toarray({ compT }, T))
    local listObj = assert(tolua.getconstructor(listGenT, I)):Call(1)
    assert(optionalMethod(listGenT, "Add", compT)):Call(listObj, roComp)
    local mListToArr = wrapMethod(listGenT, assert(findMethodInfo(listGenT, "ToArray", {}, false)))
    local query = assert(mCreateQ:Call(em, mListToArr:Call(listObj)))

    local miToArr = findMethodInfo(qT, "ToEntityArray", { "Unity.Collections.Allocator" }, false)
      or assert(findMethodInfo(qT, "ToEntityArray", { "Unity.Collections.AllocatorManager+AllocatorHandle" }, false))
    local allocParamT = mParamType:Call(mGetParams:Call(miToArr)[0])
    local allocEnumT = (tn(allocParamT) == "Unity.Collections.Allocator") and allocParamT or safeType("Unity.Collections.Allocator")
    if not allocEnumT then
      local curDom = optionalMethod(safeType("System.AppDomain"), "get_CurrentDomain"):Call()
      local asms = optionalMethod(safeType("System.AppDomain"), "GetAssemblies"):Call(curDom)
      for i = 0, asms.Length - 1 do
        allocEnumT = mAsmGetType:Call(asms[i], "Unity.Collections.Allocator", false)
        if allocEnumT then break end
      end
    end
    assert(allocEnumT, "Unity.Collections.Allocator missing")
    local allocVal = parseEnumM:Call(allocEnumT, "Temp")
    if tn(allocParamT) ~= "Unity.Collections.Allocator" then
      local opImp = optionalMethod(allocParamT, "op_Implicit", allocEnumT)
      if opImp then allocVal = opImp:Call(allocVal) end
    end
    local mToArr, arrT = wrapMethod(qT, miToArr)
    local mDisposeArr = wrapMethod(arrT, assert(findMethodInfo(arrT, "Dispose", {}, false)))
    local mArrLen = assert(optionalMethod(arrT, "get_Length"))
    local mArrItem = assert(optionalMethod(arrT, "get_Item", I))

    -- EntityMgr character dict reflection (probe get_CharDict / get_CanHitCharDict / charDic_ / entCharDict_)
    local tEntMgr = safeType("Panda.ZGame.ZEntityMgr")
    local mCharDict = tEntMgr and (optionalMethod(tEntMgr, "get_CharDict") or optionalMethod(tEntMgr, "get_CanHitCharDict")) or nil

    return {
      world = world,
      mGetWorld = mGetWorld,
      mWorldCreated = mWorldCreated,
      same = same,
      system = system,
      em = em,
      query = query,
      mDisposeQ = mDisposeQ,
      mBuildMap = mBuildMap,
      mDisposeMap = mDisposeMap,
      mMapContains = mMapContains,
      mMapItem = mMapItem,
      mExists = mExists,
      mHasJob = mHasJob,
      mGetJob = mGetJob,
      mSetJob = mSetJob,
      mIsJobEnabled = mIsJobEnabled,
      mSetJobEnabled = mSetJobEnabled,
      mHasModel = mHasModel,
      mGetModel = mGetModel,
      mClone = mClone,
      mToUInt32 = mToUInt32,
      mToArr = mToArr,
      mDisposeArr = mDisposeArr,
      mArrLen = mArrLen,
      mArrItem = mArrItem,
      allocVal = allocVal,
      gRig = gRig,
      gHead = gHead,
      gRate = gRate,
      sHead = sHead,
      sRate = sRate,
      gIdx = gIdx,
      gVer = gVer,
      gUid = gUid,
      getFieldVal = getFieldVal,
      mCharDict = mCharDict,
      ty = ty,
      entKey = function(e) return tostring(tonumber(gIdx(e))) .. ":" .. tostring(tonumber(gVer(e))) end,
    }
  end)

  if not ok or type(ctxOrErr) ~= "table" then
    R.ecsFailed = true
    STATE.ecsError = tostring(ctxOrErr)
    return false
  end
  R.ecsCtx = ctxOrErr
  STATE.ecsError = nil
  return true
end

local function ecsAlive(ctx)
  if not ctx then return false end
  local ok, alive = pcall(function()
    if ctx.mWorldCreated:Call(ctx.world) ~= true then return false end
    local cur = ctx.mGetWorld:Call()
    return cur ~= nil and ctx.same(cur, ctx.world)
  end)
  return ok and alive == true
end

local function collectModelEcsUids(ctx, model, outSet)
  if not model then return end
  pcall(function()
    local rc = model.RenderComp
    if not rc then return end
    local renderers = ctx.getFieldVal(rc, "renderers_")
    if not renderers then return end
    local count = nil
    local getter = nil
    local okLen, l = pcall(function() return tonumber(renderers.Length) end)
    if okLen and l then
      count = l
      getter = function(i) return renderers[i] end
    else
      local rt = ctx.ty(renderers)
      local mCnt = optionalMethod(rt, "get_Count")
      local mIt = optionalMethod(rt, "get_Item", safeType("System.Int32"))
      if mCnt and mIt then
        count = tonumber(mCnt:Call(renderers)) or 0
        getter = function(i) return mIt:Call(renderers, i) end
      end
    end
    if not count or count <= 0 or count > 256 then return end
    for i = 0, count - 1 do
      local wrap = getter(i)
      if wrap then
        local native = ctx.getFieldVal(wrap, "zModelGameObjectBase_")
        if native then
          local uid = tonumber(ctx.getFieldVal(native, "ecsUid_"))
          if uid and uid > 0 then outSet[uid] = true end
        end
      end
    end
  end)
end

local function collectRemotePlayerEntities()
  local list = {}
  local seen = {}
  local selfEnt = Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt or nil
  local selfUuid = selfEnt and tostring(selfEnt.Uuid) or ""
  local selfCharId = ""
  pcall(function()
    selfCharId = tostring(Z.ContainerMgr.CharSerialize.charBase.charId)
  end)

  local function addChar(ent)
    if not ent then return end
    local uk = tostring(ent.Uuid or "")
    if uk == "" or uk == selfUuid or seen[uk] then return end
    seen[uk] = true
    list[#list + 1] = ent
  end

  -- 1. Party / Raid roster (fast, guaranteed remote players!)
  pcall(function()
    local team = Z and Z.DataMgr and Z.DataMgr.Get("team_data")
    local members = team and team.TeamInfo and team.TeamInfo.members
    if type(members) == "table" and Z.EntityMgr then
      for k, m in pairs(members) do
        local cid = (type(m) == "table" and m.charId) or k
        if cid ~= nil and tostring(cid) ~= selfCharId then
          local okE, ent = pcall(Z.EntityMgr.GetCharEntity, Z.EntityMgr, cid)
          if okE and ent then addChar(ent) end
        end
      end
    end
  end)

  -- 2. Nearby visible remote players in ZEntityMgr (CharDict / CanHitCharDict / EntDic filtered by EntChar)
  pcall(function()
    local ctx = R.ecsCtx
    if not (ctx and Z and Z.EntityMgr) then return end
    local dict = ctx.mCharDict and ctx.mCharDict:Call(Z.EntityMgr) or nil
    if not dict then
      dict = ctx.getFieldVal(Z.EntityMgr, "charDict_") or ctx.getFieldVal(Z.EntityMgr, "canHitCharDict_")
        or ctx.getFieldVal(Z.EntityMgr, "playerDic_") or ctx.getFieldVal(Z.EntityMgr, "charDic_")
    end
    if not dict then return end
    local dt = ctx.ty(dict)
    local mVals = optionalMethod(dt, "get_Values")
    local vals = mVals and mVals:Call(dict) or nil
    if not vals then return end
    local vt = ctx.ty(vals)
    local mEnum = optionalMethod(vt, "GetEnumerator")
    local en = mEnum and mEnum:Call(vals) or nil
    if not en then return end
    local et = ctx.ty(en)
    local mMove = optionalMethod(et, "MoveNext")
    local mCur = optionalMethod(et, "get_Current")
    local mDisp = optionalMethod(et, "Dispose")
    local guard = 0
    if mMove and mCur then
      pcall(function()
        while mMove:Call(en) and guard < 128 do
          guard = guard + 1
          addChar(mCur:Call(en))
        end
      end)
    end
    if mDisp then pcall(mDisp.Call, mDisp, en) end
  end)

  return list, selfEnt
end

local function restoreEcsCloth()
  local ctx = R.ecsCtx
  if not ecsAlive(ctx) then
    orig.ecsCloth = {}
    STATE.ecsAffected = 0
    return true
  end
  local restored = 0
  for jk, rec in pairs(orig.ecsCloth) do
    pcall(function()
      local e = rec.entity
      if e and ctx.mExists:Call(ctx.em, e) == true and ctx.mHasJob:Call(ctx.em, e) == true then
        if ctx.mSetJobEnabled and rec.origEnabled ~= nil then
          ctx.mSetJobEnabled:Call(ctx.em, e, rec.origEnabled)
        end
        if rec.origRate ~= nil then
          local comp = ctx.mClone:Call(ctx.mGetJob:Call(ctx.em, e))
          local head = ctx.mClone:Call(ctx.gHead(comp))
          ctx.sRate(head, rec.origRate)
          ctx.sHead(comp, head)
          ctx.mSetJob:Call(ctx.em, e, comp)
        end
        restored = restored + 1
      end
    end)
    orig.ecsCloth[jk] = nil
  end
  STATE.ecsAffected = 0
  return true, restored
end

local function reconcileRemoteEcsCloth()
  if STATE.remoteClothMode == "stock" then return end
  if not bindEcsCloth() then return end
  local ctx = R.ecsCtx
  if not ecsAlive(ctx) then
    R.ecsBound = false
    R.ecsCtx = nil
    orig.ecsCloth = {}
    return
  end

  local ok, err = pcall(function()
    local remoteChars, selfEnt = collectRemotePlayerEntities()
    STATE.ecsRemotePlayers = #remoteChars
    if #remoteChars == 0 then return end

    local selfUids = {}
    if selfEnt and selfEnt.Model then
      collectModelEcsUids(ctx, selfEnt.Model, selfUids)
    end

    local remoteUids = {}
    for _, ent in ipairs(remoteChars) do
      if ent.Model then collectModelEcsUids(ctx, ent.Model, remoteUids) end
    end
    for uid in pairs(selfUids) do remoteUids[uid] = nil end
    if not next(remoteUids) then return end

    -- Map confirmed remote player UIDs -> ECS rig entity keys
    local remoteRigKeys = {}
    local map = ctx.mBuildMap:Call(ctx.system)
    local okM, errM = pcall(function()
      for uid in pairs(remoteUids) do
        local k = ctx.mToUInt32:Call(uid)
        if ctx.mMapContains:Call(map, k) == true then
          local e = ctx.mClone:Call(ctx.mMapItem:Call(map, k))
          if ctx.mExists:Call(ctx.em, e) == true and ctx.mHasModel:Call(ctx.em, e) == true then
            remoteRigKeys[ctx.entKey(e)] = true
          end
        end
      end
    end)
    pcall(ctx.mDisposeMap.Call, ctx.mDisposeMap, map)
    if not okM then error(errM) end
    if not next(remoteRigKeys) then return end

    -- Apply strictly to DynamicbonejobComponent chains attached to confirmed remote-player rigs!
    local arr = ctx.mToArr:Call(ctx.query, ctx.allocVal)
    local affected = 0
    local okJ, errJ = pcall(function()
      local n = tonumber(ctx.mArrLen:Call(arr)) or 0
      if n > 32768 then return end
      for i = 0, n - 1 do
        local job = ctx.mArrItem:Call(arr, i)
        if ctx.mExists:Call(ctx.em, job) == true and ctx.mHasJob:Call(ctx.em, job) == true then
          local data = ctx.mGetJob:Call(ctx.em, job)
          local rk = ctx.entKey(ctx.gRig(data))
          if remoteRigKeys[rk] then
            local jk = ctx.entKey(job)
            local rec = orig.ecsCloth[jk]
            if not rec then
              local clonedJob = ctx.mClone:Call(job)
              local curEn = ctx.mIsJobEnabled:Call(ctx.em, clonedJob) == true
              local curRate = tonumber(ctx.gRate(ctx.gHead(data))) or 60
              rec = { entity = clonedJob, rigKey = rk, origEnabled = curEn, origRate = curRate }
              orig.ecsCloth[jk] = rec
            end

            if STATE.remoteClothMode == "cull" and ctx.mSetJobEnabled then
              if ctx.mIsJobEnabled:Call(ctx.em, job) == true then
                ctx.mSetJobEnabled:Call(ctx.em, job, false)
              end
              affected = affected + 1
            else
              -- Throttle mode (or fallback if SetComponentEnabled unavailable): drop remote cloth to 15 Hz
              if ctx.mSetJobEnabled and rec.origEnabled == true and ctx.mIsJobEnabled:Call(ctx.em, job) ~= true then
                ctx.mSetJobEnabled:Call(ctx.em, job, true)
              end
              local targetRate = math.min(rec.origRate, 15)
              local curRate = tonumber(ctx.gRate(ctx.gHead(data))) or targetRate
              if math.abs(curRate - targetRate) > 0.5 then
                local comp = ctx.mClone:Call(data)
                local head = ctx.mClone:Call(ctx.gHead(comp))
                ctx.sRate(head, targetRate)
                ctx.sHead(comp, head)
                ctx.mSetJob:Call(ctx.em, job, comp)
              end
              affected = affected + 1
            end
          end
        end
      end
    end)
    pcall(ctx.mDisposeArr.Call, ctx.mDisposeArr, arr)
    if not okJ then error(errJ) end

    -- Prune stale destroyed entities from orig.ecsCloth
    for jk, rec in pairs(orig.ecsCloth) do
      local stillAlive = false
      pcall(function() stillAlive = (ctx.mExists:Call(ctx.em, rec.entity) == true) end)
      if not stillAlive then orig.ecsCloth[jk] = nil end
    end
    STATE.ecsAffected = affected
  end)

  if not ok then
    STATE.ecsError = tostring(err)
  else
    STATE.ecsError = nil
  end
end

function M.SetRemoteClothMode(mode)
  mode = tostring(mode or "stock"):lower()
  if mode ~= "stock" and mode ~= "throttle" and mode ~= "cull" then
    return false, "Invalid remote cloth mode: " .. mode
  end
  STATE.remoteClothMode = mode
  if mode == "stock" then
    local ok, n = restoreEcsCloth()
    STATE.lastActionNote = string.format("Remote ECS Cloth -> Stock (restored %d chains)", tonumber(n) or 0)
    return ok, STATE.lastActionNote
  end
  reconcileRemoteEcsCloth()
  if STATE.ecsError then
    return false, "ECS Cloth error: " .. tostring(STATE.ecsError)
  end
  local lbl = (mode == "cull") and "Remote ECS Cloth -> Culled (Self/Boss Untouched)" or "Remote ECS Cloth -> Throttled 15Hz"
  STATE.lastActionNote = string.format("%s [%d players · %d chains]", lbl, STATE.ecsRemotePlayers, STATE.ecsAffected)
  return true, STATE.lastActionNote
end

-- ============================================================================
-- 3. Layer B — Combat VFX Budget & Outline Pass Strip (Opt-In, Reversible)
-- ============================================================================

function M.SetEffectGradeMode(mode)
  mode = tostring(mode or "stock")
  if mode ~= "stock" and mode ~= "EMiddle" and mode ~= "ELow" then
    return false, "Invalid EffectDetailGrade mode: " .. mode
  end
  local q = pandaQuality()
  if not q then return false, "QualityGradeSetting unavailable" end
  if not orig.effectGradeCaptured then
    local okG, v = pcall(function() return q.EffectDetailGrade end)
    if okG and v ~= nil then
      orig.effectGrade = v
      orig.effectGradeCaptured = true
    end
  end

  local target = (mode == "stock") and orig.effectGrade or parseEffectGradeEnum(mode)
  if target == nil then return false, "EffectDetailGrade enum unavailable" end
  local okW, errW = pcall(function()
    q.EffectDetailGrade = target
    if type(q.applyEffectDetailGrade) == "function" then q.applyEffectDetailGrade() end
  end)
  if not okW then return false, tostring(errW) end
  STATE.effectGradeMode = mode

  local rb, bullets, maxP = "?", -1, -1
  pcall(function()
    rb = tostring(q.EffectDetailGrade):gsub("^.*%.", "")
    bullets = tonumber(q.BulletLimit) or -1
    maxP = tonumber(q.MaxParticleCount) or -1
  end)
  STATE.lastActionNote = string.format("Combat VFX Grade -> %s (bullets=%d maxP=%d)", rb, bullets, maxP)
  return true, STATE.lastActionNote
end

local function bindOutlinePasses()
  if R.passBound then return R.tPass ~= nil end
  R.passBound = true
  ensureBase()
  pcall(function()
    local tPass = nil
    pcall(function()
      if Bokura and Bokura.Rendering and Bokura.Rendering.ZScriptableRendererPass then
        tPass = typeof(Bokura.Rendering.ZScriptableRendererPass)
      end
    end)
    tPass = tPass or safeType("Bokura.Rendering.ZScriptableRendererPass")
    if not tPass then return end
    local tType = typeof(System.Type)
    local tBF = safeType("System.Reflection.BindingFlags")
    local bfAll = System.Enum.ToObject(tBF, 62)
    local mGetF = optionalMethod(tType, "GetField", safeType("System.String"), tBF)
    local tLuaField = nil
    pcall(function()
      if LuaInterface and LuaInterface.LuaField then tLuaField = typeof(LuaInterface.LuaField) end
    end)
    tLuaField = tLuaField or safeType("LuaInterface.LuaField")
    local lfCtor = tLuaField and tolua.getconstructor(tLuaField, safeType("System.Reflection.FieldInfo"), tType) or nil
    local function wrapF(nm)
      local fi = mGetF and mGetF:Call(tPass, nm, bfAll)
      return (fi and lfCtor) and lfCtor:Call(fi, tPass) or nil
    end
    R.tPass = tPass
    R.lfPassActive = wrapF("m_RuntimeActive") or wrapF("m_Active")
    R.mPassSetActive = optionalMethod(tPass, "SetActive", safeType("System.Boolean"))
    R.mFindAll = optionalMethod(safeType("UnityEngine.Resources"), "FindObjectsOfTypeAll", tType)
  end)
  return R.tPass ~= nil
end

function M.SetStripOutlinePasses(enable)
  enable = (enable == true)
  local q = pandaQuality()
  if q then
    if not orig.outlineCaptured then
      local okG, v = pcall(function() return q.EnableOutline end)
      if okG and v ~= nil then orig.enableOutline = (v == true); orig.outlineCaptured = true end
    end
    pcall(function()
      if enable then
        q.EnableOutline = false
      else
        q.EnableOutline = orig.enableOutline
      end
      if type(q.applyEnableOutline) == "function" then q.applyEnableOutline() end
    end)
  end
  local toggled = 0
  if bindOutlinePasses() and R.mFindAll then
    pcall(function()
      local objs = R.mFindAll:Call(R.tPass)
      if not objs then return end
      for i = 0, objs.Length - 1 do
        local p = objs[i]
        local nm = p and tostring(p.name or "") or ""
        if nm == "Outline" or nm == "SobelOutlineFinal" then
          if orig.outlinePasses[nm] == nil and R.lfPassActive then
            local okG, v = pcall(R.lfPassActive.Get, R.lfPassActive, p)
            if okG and v ~= nil then orig.outlinePasses[nm] = (v == true) end
          end
          local want
          if enable then
            want = false
          else
            want = (orig.outlinePasses[nm] ~= false)
          end
          local okS = R.lfPassActive and pcall(R.lfPassActive.Set, R.lfPassActive, p, want) or false
          if not okS and R.mPassSetActive then okS = pcall(R.mPassSetActive.Call, R.mPassSetActive, p, want) end
          if okS then toggled = toggled + 1 end
        end
      end
    end)
  end
  STATE.stripOutlinePasses = enable
  STATE.lastActionNote = enable
    and string.format("Outline + SobelOutlineFinal -> Stripped (%d passes)", toggled)
    or string.format("Outline + SobelOutlineFinal -> Restored (%d passes)", toggled)
  return true, STATE.lastActionNote
end

-- Convenience compound Combat Mode presets (used by FPS Lite F6 & Unified 1-click buttons)
M.COMBAT_PRESETS = {
  stock = { id = "stock", label = "Stock Combat", numbers = "stock", clutter = false, cloth = "stock", effect = "stock", outline = false },
  raid_safe = { id = "raid_safe", label = "Raid Safe (Simple Numbers + Raid Clutter Off + Remote Cloth)", numbers = "simple", clutter = true, cloth = "cull", effect = "stock", outline = false },
  combat_med = { id = "combat_med", label = "Combat Med (Simple Numbers + Raid Strip + VFX Med)", numbers = "simple", clutter = true, cloth = "cull", effect = "EMiddle", outline = true },
  solo_max = { id = "solo_max", label = "Max Lance FPS (Numbers OFF + Raid Strip + VFX Low)", numbers = "off", clutter = true, cloth = "cull", effect = "ELow", outline = true },
}
M.COMBAT_PRESET_ORDER = { "stock", "raid_safe", "combat_med", "solo_max" }

function M.ApplyCombatPreset(presetId)
  local p = M.COMBAT_PRESETS[tostring(presetId or "stock")]
  if not p then return false, "Unknown combat preset" end
  M.SetDamageNumbersMode(p.numbers)
  M.SetRaidClutterOff(p.clutter == true)
  M.SetRemoteClothMode(p.cloth)
  M.SetEffectGradeMode(p.effect)
  M.SetStripOutlinePasses(p.outline)
  STATE.lastActionNote = p.label
  return true, p
end

function M.RestoreAll()
  pcall(M.SetDamageNumbersMode, "stock")
  pcall(M.SetRaidClutterOff, false)
  pcall(M.SetRemoteClothMode, "stock")
  pcall(M.SetEffectGradeMode, "stock")
  pcall(M.SetStripOutlinePasses, false)
  STATE.lastActionNote = "All combat settings restored to stock"
  return true, STATE.lastActionNote
end

-- ============================================================================
-- 4. Release-IL2CPP 6-Tier Live 10-Second Combat Profiler
--    Zero idle overhead! Preallocated 4,096-frame ring buffer.
-- ============================================================================

local MAX_PROF_FRAMES = 4096
local profDt = {}
for i = 1, MAX_PROF_FRAMES do profDt[i] = 0 end

local PROF = {
  active = false,
  draining = false,
  drainLeft = 0,
  duration = 10.0,
  elapsed = 0,
  frames = 0,
  nextSampleAt = 0,
  outPath = nil,
  onDone = nil,
  -- Workload aggregates
  fxSum = 0, fxPeak = 0, fxSamples = 0,
  twActiveSum = 0, twPlaySum = 0, twPeak = 0, twSamples = 0,
  luaStartKb = 0, luaEndKb = 0,
  gc0Start = -1, gc0End = -1,
  csMemStartMb = -1, csMemEndMb = -1,
  -- Release ProfilerRecorder slots
  recorders = {},
  unavailableRecorders = {},
  -- FrameTimingManager state (handles 4-frame latency ring!)
  ftm = nil,
  ftmSeenTs = {},
  ftmSamples = 0,
  ftmMainSum = 0, ftmRenderSum = 0, ftmWaitSum = 0, ftmGpuSum = 0,
  ftmMainPeak = 0, ftmGpuPeak = 0,
  -- Exact Skill / Lance hit-count snapshot at start of capture (0 per-frame cost!)
  skillStart = nil,
  -- Native UpdateBeat / LateUpdateBeat combat listener profiler (active ONLY during F11!)
  beatWrapped = nil,
  beatStats = nil,
  beatSumUb = 0,
  beatSumLub = 0,
  beatCurUb = 0,
  beatCurLub = 0,
  -- Auto-restoring 10s Diagnostic X-Ray arm (F12: isolates native C++ bottleneck!)
  xrayArm = nil,
  xrayRestoreFn = nil,
  -- Final report
  lastReport = nil,
  lastSummary = "Idle (click Run 10s Profile or press F11 in combat)",
}

M.XRAY_ORDER = { "no_lights_copy", "no_zeffect", "no_ui_hud", "no_wwise_audio" }
M.XRAY_LABELS = {
  no_lights_copy = "XRAY 1/4: No MultiLight + CopyColor (10s auto-restore)",
  no_zeffect     = "XRAY 2/4: No Own VFX / ZEffectManager OFF (10s auto-restore)",
  no_ui_hud      = "XRAY 3/4: No DrawUI + HudRenderPass (10s auto-restore)",
  no_wwise_audio = "XRAY 4/4: Wwise Audio Suspended (10s auto-restore)",
}

local function restoreXray()
  local fn = PROF.xrayRestoreFn
  PROF.xrayRestoreFn = nil
  if type(fn) == "function" then pcall(fn) end
end

local function applyXrayArm(armId)
  restoreXray()
  if not armId then return nil end

  local function togglePassesTemp(nameSet)
    local saved = {}
    if bindOutlinePasses() and R.mFindAll then
      pcall(function()
        local objs = R.mFindAll:Call(R.tPass)
        if not objs then return end
        for i = 0, objs.Length - 1 do
          local p = objs[i]
          local nm = p and tostring(p.name or "") or ""
          if nameSet[nm] then
            local origV = true
            if R.lfPassActive then
              local okG, v = pcall(R.lfPassActive.Get, R.lfPassActive, p)
              if okG and v ~= nil then origV = (v == true) end
              pcall(R.lfPassActive.Set, R.lfPassActive, p, false)
            elseif R.mPassSetActive then
              pcall(R.mPassSetActive.Call, R.mPassSetActive, p, false)
            end
            saved[#saved + 1] = { pass = p, orig = origV }
          end
        end
      end)
    end
    return function()
      for _, rec in ipairs(saved) do
        if R.lfPassActive then pcall(R.lfPassActive.Set, R.lfPassActive, rec.pass, rec.orig)
        elseif R.mPassSetActive then pcall(R.mPassSetActive.Call, R.mPassSetActive, rec.pass, rec.orig) end
      end
    end
  end

  if armId == "no_lights_copy" then
    return togglePassesTemp({
      MultiLight = true,
      CopyColorAfterTransparentPass = true,
      CopyColorAfterTransparentPassScene = true,
    })
  elseif armId == "no_ui_hud" then
    return togglePassesTemp({
      DrawUI = true,
      HudRenderPass = true,
      DrawUISceneView = true,
      GenUIMask = true,
    })
  elseif armId == "no_zeffect" then
    local mgr = resolveDI("Panda.ZEffect.ZEffectManager")
    local t = safeType("Panda.ZEffect.ZEffectManager")
    local mSet = t and optionalMethod(t, "set_IsEnabled", safeType("System.Boolean")) or nil
    local mGet = t and optionalMethod(t, "get_IsEnabled") or nil
    local origEn = true
    if mgr and mGet then
      local okG, v = pcall(mGet.Call, mGet, mgr)
      if okG and v ~= nil then origEn = (v == true) end
    end
    if mgr and mSet then pcall(mSet.Call, mSet, mgr, false) end
    return function()
      if mgr and mSet then pcall(mSet.Call, mSet, mgr, origEn) end
    end
  elseif armId == "no_wwise_audio" then
    local tAk = safeType("AkSoundEngine")
    local mSusp = tAk and optionalMethod(tAk, "Suspend", safeType("System.Boolean")) or nil
    local mWake = tAk and optionalMethod(tAk, "WakeupFromSuspend") or nil
    if mSusp then pcall(mSusp.Call, mSusp, false) end
    return function()
      if mWake then pcall(mWake.Call, mWake) end
    end
  end
  return nil
end

local function unwrapBeats()
  if type(PROF.beatWrapped) ~= "table" then return end
  for _, w in ipairs(PROF.beatWrapped) do
    if w.target and w.target[w.field] == w.proxy then
      w.target[w.field] = w.orig
    end
  end
  PROF.beatWrapped = nil
end

local function wrapBeatsForCombat()
  unwrapBeats()
  local wrapped, stats = {}, {}
  PROF.beatWrapped = wrapped
  PROF.beatStats = stats
  PROF.beatSumUb, PROF.beatSumLub = 0, 0
  PROF.beatCurUb, PROF.beatCurLub = 0, 0

  local function wrapOne(beatObj, beatName)
    if not (beatObj and type(beatObj.list) == "table") then return 0 end
    local head = beatObj.list
    local node = head._next
    local cnt = 0
    while node and node ~= head and cnt < 500 do
      local val = node.value
      local isTbl = (type(val) == "table" and type(val.func) == "function")
      local origFn = isTbl and val.func or (type(val) == "function" and val or nil)
      if origFn then
        local info = debug and debug.getinfo and debug.getinfo(origFn, "Sl")
        local src = (info and tostring(info.short_src or info.source or "?")) or "?"
        local line = (info and tonumber(info.linedefined)) or 0
        local st = { beat = beatName, src = src, line = line, total_ms = 0, max_ms = 0, calls = 0 }
        stats[#stats + 1] = st
        local function rec(t0, ...)
          local dtMs = (os.clock() - t0) * 1000.0
          st.total_ms = st.total_ms + dtMs
          if dtMs > st.max_ms then st.max_ms = dtMs end
          st.calls = st.calls + 1
          if beatName == "UB" then PROF.beatCurUb = PROF.beatCurUb + dtMs
          else PROF.beatCurLub = PROF.beatCurLub + dtMs end
          return ...
        end
        local function proxy(...)
          return rec(os.clock(), origFn(...))
        end
        if isTbl then
          val.func = proxy
          wrapped[#wrapped + 1] = { target = val, field = "func", orig = origFn, proxy = proxy }
        else
          node.value = proxy
          wrapped[#wrapped + 1] = { target = node, field = "value", orig = origFn, proxy = proxy }
        end
        cnt = cnt + 1
      end
      node = node._next
    end
    return cnt
  end
  pcall(wrapOne, UpdateBeat, "UB")
  pcall(wrapOne, LateUpdateBeat, "LUB")
end

-- Snapshot player's per-skill damage & hit counts from Z.DamageData.damageValue_ (runs ONCE at start & ONCE at end!)
local function snapshotSelfSkills()
  local out = {}
  pcall(function()
    if not (Z and Z.DamageData and Z.EntityMgr and Z.EntityMgr.PlayerEnt) then return end
    local uuid = Z.EntityMgr.PlayerEnt.Uuid
    if uuid == nil then return end
    local tObj = safeType("System.Object")
    local tType = typeof(System.Type)
    local tBF = safeType("System.Reflection.BindingFlags")
    local bfInst = System.Enum.ToObject(tBF, 52) -- Public | NonPublic | Instance
    local mGetT = optionalMethod(tObj, "GetType")
    local mGetF = optionalMethod(tType, "GetField", safeType("System.String"), tBF)
    local mGetFs = optionalMethod(tType, "GetFields", tBF)
    local mFVal = optionalMethod(safeType("System.Reflection.FieldInfo"), "GetValue", tObj)
    local mFName = optionalMethod(safeType("System.Reflection.MemberInfo"), "get_Name")
    if not (mGetT and mGetF and mFVal) then return end

    local ddT = mGetT:Call(Z.DamageData)
    local fDmg = mGetF:Call(ddT, "damageValue_", bfInst)
    local dmgDict = fDmg and mFVal:Call(fDmg, Z.DamageData) or nil
    if not dmgDict then return end

    -- Find player's inner dictionary matching tostring(uuid)
    local dT = mGetT:Call(dmgDict)
    local mKeys = optionalMethod(dT, "get_Keys")
    local keys = mKeys and mKeys:Call(dmgDict) or nil
    if not keys then return end
    local kT = mGetT:Call(keys)
    local mEnum = optionalMethod(kT, "GetEnumerator")
    local en = mEnum and mEnum:Call(keys) or nil
    if not en then return end
    local eT = mGetT:Call(en)
    local mMove = optionalMethod(eT, "MoveNext")
    local mCur = optionalMethod(eT, "get_Current")
    local mDisp = optionalMethod(eT, "Dispose")
    local genArgs = optionalMethod(tType, "GetGenericArguments"):Call(dT)
    local mItem = genArgs and optionalMethod(dT, "get_Item", genArgs[0]) or nil
    local targetKey = tostring(uuid)
    local inner = nil
    if mMove and mCur and mItem then
      pcall(function()
        local guard = 0
        while mMove:Call(en) and guard < 256 do
          guard = guard + 1
          local k = mCur:Call(en)
          if tostring(k) == targetKey then
            inner = mItem:Call(dmgDict, k)
            break
          end
        end
      end)
    end
    if mDisp then pcall(mDisp.Call, mDisp, en) end
    if not inner then return end

    -- Walk player's skill damage entries
    local inT = mGetT:Call(inner)
    local inArgs = optionalMethod(tType, "GetGenericArguments"):Call(inT)
    local mInItem = inArgs and optionalMethod(inT, "get_Item", inArgs[0]) or nil
    local inKeys = optionalMethod(inT, "get_Keys"):Call(inner)
    local inEn = optionalMethod(mGetT:Call(inKeys), "GetEnumerator"):Call(inKeys)
    local inET = mGetT:Call(inEn)
    local mInMove = optionalMethod(inET, "MoveNext")
    local mInCur = optionalMethod(inET, "get_Current")
    local mInDisp = optionalMethod(inET, "Dispose")

    local entryFields = nil
    pcall(function()
      local guard = 0
      while mInMove:Call(inEn) and guard < 512 do
        guard = guard + 1
        local dk = mInCur:Call(inEn)
        local data = mInItem:Call(inner, dk)
        if data then
          if not entryFields and mGetFs and mFName then
            entryFields = {}
            local fs = mGetFs:Call(mGetT:Call(data), bfInst)
            for i = 0, (fs and fs.Length or 0) - 1 do
              entryFields[#entryFields + 1] = { name = tostring(mFName:Call(fs[i])), fi = fs[i] }
            end
          end
          local rec = { damage_id = tostring(dk) }
          if entryFields then
            for _, ef in ipairs(entryFields) do
              local okV, v = pcall(mFVal.Call, mFVal, ef.fi, data)
              if okV and v ~= nil then
                local nv = tonumber(v)
                if nv ~= nil then rec[ef.name] = nv end
              end
            end
          end
          local sid = rec.skillId or tonumber(dk)
          pcall(function()
            local row = Z.TableMgr.GetTable("RecountTableMgr").GetRow(tonumber(dk), true)
            if row and type(row.RecountName) == "string" and row.RecountName ~= "" then
              rec.name = row.RecountName
            else
              local cfg = sid and Z.TableMgr.GetTable("SkillTableMgr").GetRow(sid, true)
              local nm = cfg and cfg.Name
              if type(nm) == "table" then nm = nm[2] or nm[1] end
              if type(nm) == "string" and nm ~= "" then rec.name = nm end
            end
          end)
          out[tostring(dk)] = rec
        end
      end
    end)
    if mInDisp then pcall(mInDisp.Call, mInDisp, inEn) end
  end)
  return out
end

local function diffSelfSkills(beforeMap, afterMap, elapsedSec)
  local list = {}
  local totalHits, totalDmg = 0, 0
  local hitFieldName = nil
  for dk, cur in pairs(afterMap or {}) do
    local prev = (beforeMap and beforeMap[dk]) or {}
    local dmgDelta = (tonumber(cur.actualValue) or 0) - (tonumber(prev.actualValue) or 0)
    -- Detect whichever hit-count field BPSR's DamageData entry exposes (count, hitCount, times, etc.)
    local hitsDelta = 0
    for _, fn in ipairs({ "count", "hitCount", "hitTimes", "times", "triggerCount", "attackCount", "num", "hitNum" }) do
      if cur[fn] ~= nil then
        hitFieldName = hitFieldName or fn
        hitsDelta = math.max(0, (tonumber(cur[fn]) or 0) - (tonumber(prev[fn]) or 0))
        break
      end
    end
    if dmgDelta > 0 or hitsDelta > 0 then
      totalHits = totalHits + hitsDelta
      totalDmg = totalDmg + dmgDelta
      local row = {
        damage_id = dk,
        skill_id = cur.skillId,
        name = cur.name or ("Skill " .. tostring(cur.skillId or dk)),
        hits = hitsDelta,
        hits_per_sec = tonumber(string.format("%.2f", hitsDelta / math.max(0.1, elapsedSec))),
        damage = dmgDelta,
      }
      -- Include raw numeric fields on first row if hitFieldName wasn't matched so we see exact field names!
      if not hitFieldName and #list == 0 then row.raw_fields = cur end
      list[#list + 1] = row
    end
  end
  table.sort(list, function(a, b)
    if a.hits ~= b.hits then return a.hits > b.hits end
    return a.damage > b.damage
  end)
  return {
    total_hits = totalHits,
    total_hits_per_sec = tonumber(string.format("%.2f", totalHits / math.max(0.1, elapsedSec))),
    total_damage = totalDmg,
    dps = math.floor(totalDmg / math.max(0.1, elapsedSec)),
    hit_field = hitFieldName or "unmatched_check_raw_fields",
    skills = list,
  }
end

local function dumpCombatSettingIds()
  local out = {}
  pcall(function()
    if not (E and type(E.SettingID) == "table") then return end
    for k, id in pairs(E.SettingID) do
      local kl = string.lower(tostring(k))
      if string.find(kl, "effect", 1, true) or string.find(kl, "damage", 1, true)
        or string.find(kl, "num", 1, true) or string.find(kl, "hud", 1, true)
        or string.find(kl, "hit", 1, true) or string.find(kl, "float", 1, true)
        or string.find(kl, "other", 1, true) or string.find(kl, "aoyi", 1, true)
        or string.find(kl, "seismic", 1, true) then
        local v = readNativeSetting(id)
        out[tostring(k)] = tostring(id) .. "=" .. tostring(v == nil and "?" or v)
      end
    end
  end)
  return out
end

local function readEffectCountAndInfo(includeIntrospection)
  local count = -1
  local info = includeIntrospection and {} or nil
  pcall(function()
    local mgr = nil
    pcall(function() mgr = Panda.ZEffect.ZEffectManager.Instance end)
    if not mgr then mgr = resolveDI("Panda.ZEffect.ZEffectManager") end
    if not mgr then
      local t = safeType("Panda.ZEffect.ZEffectManager")
      local bt = t and optionalMethod(safeType("System.Type"), "get_BaseType"):Call(t)
      local gi = (t and optionalMethod(t, "get_Instance")) or (bt and optionalMethod(bt, "get_Instance"))
      if gi then pcall(function() mgr = gi:Call() end) end
    end
    if info then info.resolved = (mgr ~= nil) end
    if not mgr then return end
    local dict = nil
    local t = safeType("Panda.ZEffect.ZEffectManager")
    if t then
      local mgd = optionalMethod(t, "get_EffectDict")
      if mgd then pcall(function() dict = mgd:Call(mgr) end) end
    end
    if dict == nil then pcall(function() dict = mgr.EffectDict end) end
    if dict == nil and t then
      pcall(function()
        local tBF = safeType("System.Reflection.BindingFlags")
        local bfInst = System.Enum.ToObject(tBF, 52) -- Public | NonPublic | Instance
        local mGF = optionalMethod(typeof(System.Type), "GetField", safeType("System.String"), tBF)
        local mFV = optionalMethod(safeType("System.Reflection.FieldInfo"), "GetValue", safeType("System.Object"))
        for _, fn in ipairs({ "effectDict_", "m_EffectDict", "EffectDict", "_effectDict" }) do
          local fi = mGF and mGF:Call(t, fn, bfInst)
          if fi then
            local v = mFV:Call(fi, mgr)
            if v ~= nil then dict = v; break end
          end
        end
      end)
    end
    if dict ~= nil then
      pcall(function() count = tonumber(dict.Count) or -1 end)
      if count < 0 then
        pcall(function()
          local dt = optionalMethod(safeType("System.Object"), "GetType"):Call(dict)
          local mc = dt and optionalMethod(dt, "get_Count")
          if mc then count = tonumber(mc:Call(dict)) or -1 end
        end)
      end
    end
    if includeIntrospection and t then
      pcall(function()
        local mLod = optionalMethod(t, "get_lodEnabled_")
        if mLod then info.lodEnabled = mLod:Call(mgr) end
        local mEn = optionalMethod(t, "get_IsEnabled")
        if mEn then info.isEnabled = mEn:Call(mgr) end
        local mDe = optionalMethod(t, "get_IsDeActiveOnCloseGrade")
        if mDe then info.deActiveOnClose = mDe:Call(mgr) end
        local mCm = optionalMethod(t, "get_EffectCountMonitor")
        if mCm then info.countMonitor = mCm:Call(mgr) end
      end)
      pcall(function()
        local tBF = safeType("System.Reflection.BindingFlags")
        local flags = System.Enum.ToObject(tBF, 60)
        local ms = optionalMethod(typeof(System.Type), "GetMethods", tBF):Call(t, flags)
        local mName = optionalMethod(safeType("System.Reflection.MemberInfo"), "get_Name")
        local mParams = optionalMethod(safeType("System.Reflection.MethodBase"), "GetParameters")
        local mPType = optionalMethod(safeType("System.Reflection.ParameterInfo"), "get_ParameterType")
        local mToStr = optionalMethod(safeType("System.Object"), "ToString")
        local sigs = {}
        for i = 0, (ms and ms.Length or 0) - 1 do
          local mi = ms[i]
          local nm = tostring(mName:Call(mi))
          if nm == "SetEffectGradeLimit" or nm == "GetEffectGradeLimit" or nm == "GetEffectLimitGradeGroup" or nm == "GetEffectLimitGrade" then
            local ps = mParams:Call(mi)
            local pList = {}
            for j = 0, ps.Length - 1 do pList[#pList + 1] = tostring(mToStr:Call(mPType:Call(ps[j]))) end
            sigs[#sigs + 1] = nm .. "(" .. table.concat(pList, ", ") .. ")"
          end
        end
        info.limitSignatures = sigs
      end)
    end
  end)
  return count, info
end

local function readTweenCounts()
  ensureBase()
  local act, play = -1, -1
  pcall(function()
    if DG and DG.Tweening and DG.Tweening.DOTween then
      act = tonumber(DG.Tweening.DOTween.TotalActiveTweens()) or -1
      play = tonumber(DG.Tweening.DOTween.TotalPlayingTweens()) or -1
    end
  end)
  if act < 0 then
    pcall(function()
      local t = safeType("DG.Tweening.DOTween")
      if not t then
        -- Fallback: locate DOTween assembly dynamically via AppDomain
        local curDom = optionalMethod(safeType("System.AppDomain"), "get_CurrentDomain"):Call()
        local asms = optionalMethod(safeType("System.AppDomain"), "GetAssemblies"):Call(curDom)
        local mAsmGetT = optionalMethod(safeType("System.Reflection.Assembly"), "GetType", safeType("System.String"), safeType("System.Boolean"))
        for i = 0, (asms and asms.Length or 0) - 1 do
          local cand = mAsmGetT:Call(asms[i], "DG.Tweening.DOTween", false)
          if cand then t = cand; break end
        end
      end
      if not t then return end
      local ma = optionalMethod(t, "TotalActiveTweens")
      local mp = optionalMethod(t, "TotalPlayingTweens")
      if ma then act = tonumber(ma:Call()) or -1 end
      if mp then play = tonumber(mp:Call()) or -1 end
    end)
  end
  return act, play
end

local function readGcSnapshot()
  local g0, memMb = -1, -1
  pcall(function()
    local tGc = safeType("System.GC")
    if not tGc then return end
    local mC = optionalMethod(tGc, "CollectionCount", safeType("System.Int32"))
    local mM = optionalMethod(tGc, "GetTotalMemory", safeType("System.Boolean"))
    if mC then g0 = tonumber(mC:Call(0)) or -1 end
    if mM then memMb = (tonumber(mM:Call(false)) or 0) / (1024.0 * 1024.0) end
  end)
  return g0, memMb
end

local function startReleaseRecorders()
  local activeList, unavail = {}, {}
  ensureBase()
  local tRec = safeType("Unity.Profiling.ProfilerRecorder")
  local tCat = safeType("Unity.Profiling.ProfilerCategory")
  if not (tRec and tCat) then
    unavail.ProfilerRecorder = "CLR type unavailable in Release IL2CPP"
    return activeList, unavail
  end
  local tStr = safeType("System.String")
  local tInt = safeType("System.Int32")
  local tOpt = safeType("Unity.Profiling.ProfilerRecorderOptions")
  local mStart4 = tOpt and optionalMethod(tRec, "StartNew", tCat, tStr, tInt, tOpt) or nil
  local mStart3 = optionalMethod(tRec, "StartNew", tCat, tStr, tInt)
  local mStart2 = optionalMethod(tRec, "StartNew", tCat, tStr)
  local pValid = optionalProp(tRec, "Valid") or optionalMethod(tRec, "get_Valid")
  local pLast = optionalProp(tRec, "LastValue") or optionalMethod(tRec, "get_LastValue")
  local pCount = optionalProp(tRec, "Count") or optionalMethod(tRec, "get_Count")
  local mDispose = optionalMethod(tRec, "Dispose")
  local optDefault = nil
  if tOpt and System and System.Enum then
    local okO, v = pcall(System.Enum.ToObject, tOpt, 24)
    if okO then optDefault = v end
  end

  local cats = {}
  local mStartStr3 = optionalMethod(tRec, "StartNew", tStr, tStr, tInt)
  local mStartStr2 = optionalMethod(tRec, "StartNew", tStr, tStr)
  local tBF = safeType("System.Reflection.BindingFlags")
  local bfStat = (tBF and System and System.Enum) and System.Enum.ToObject(tBF, 24) or nil -- Public | Static
  local mGetField = bfStat and optionalMethod(safeType("System.Type"), "GetField", tStr, tBF) or nil
  local mFieldVal = optionalMethod(safeType("System.Reflection.FieldInfo"), "GetValue", safeType("System.Object"))
  local mGetProp = bfStat and optionalMethod(safeType("System.Type"), "GetProperty", tStr, tBF) or nil
  local mPropVal = optionalMethod(safeType("System.Reflection.PropertyInfo"), "GetValue", safeType("System.Object"), safeType("System.Object"):MakeArrayType())
  for _, cn in ipairs({ "Render", "Internal", "Memory", "Scripts" }) do
    pcall(function()
      -- Unity 2022.3 ProfilerCategory.Render / Internal / Memory are static readonly properties or fields on the struct
      local m = optionalMethod(tCat, "get_" .. cn)
      if m then cats[cn] = m:Call() end
      if cats[cn] == nil then
        local p = optionalProp(tCat, cn)
        if p then cats[cn] = p:Get(nil, nil) end
      end
      if cats[cn] == nil and mGetProp and mPropVal then
        local pi = mGetProp:Call(tCat, cn, bfStat)
        if pi then cats[cn] = mPropVal:Call(pi, nil, nil) end
      end
      if cats[cn] == nil and mGetField and mFieldVal then
        local fi = mGetField:Call(tCat, cn, bfStat)
        if fi then cats[cn] = mFieldVal:Call(fi, nil) end
      end
      if cats[cn] == nil then
        local okF, f = pcall(tolua.getfield, tCat, cn)
        if okF and f then cats[cn] = f:Get(nil) end
      end
    end)
  end
  -- If categories still nil, try Unity.Profiling.ProfilerCategory(string) constructor
  if not next(cats) then
    local catCtor = nil
    pcall(function() catCtor = tolua.getconstructor(tCat, tStr) end)
    if catCtor then
      for _, cn in ipairs({ "Render", "Internal", "Memory", "Scripts" }) do
        pcall(function() cats[cn] = catCtor:Call(cn) end)
      end
    end
  end

  local specs = {
    { cat = "Render",   name = "Draw Calls Count",       scale = 1 },
    { cat = "Render",   name = "SetPass Calls Count",    scale = 1 },
    { cat = "Render",   name = "Batches Count",          scale = 1 },
    { cat = "Render",   name = "Triangles Count",        scale = 1 },
    { cat = "Render",   name = "Vertices Count",         scale = 1 },
    { cat = "Internal", name = "Main Thread",            scale = 1e-6 }, -- ns -> ms
    { cat = "Internal", name = "Render Thread",          scale = 1e-6 }, -- ns -> ms
    { cat = "Memory",   name = "GC Allocated In Frame",  scale = 1 / 1024.0 }, -- bytes -> KiB
    { cat = "Memory",   name = "GC Used Memory",         scale = 1 / (1024.0 * 1024.0) }, -- MiB
    { cat = "Memory",   name = "Total Used Memory",      scale = 1 / (1024.0 * 1024.0) }, -- MiB
  }

  local function readProp(obj, getter)
    if not getter then return nil end
    local ok, v = pcall(function()
      if type(getter.Call) == "function" then return getter:Call(obj) end
      return getter:Get(obj, nil)
    end)
    return ok and v or nil
  end

  for _, sp in ipairs(specs) do
    local catObj = cats[sp.cat]
    if not catObj and not mStartStr3 and not mStartStr2 then
      unavail[sp.name] = "category unavailable"
    else
      local okR, rec = pcall(function()
        if catObj then
          if mStart4 and optDefault then return mStart4:Call(catObj, sp.name, 1, optDefault) end
          if mStart3 then return mStart3:Call(catObj, sp.name, 1) end
          if mStart2 then return mStart2:Call(catObj, sp.name) end
        end
        if mStartStr3 then return mStartStr3:Call(sp.cat, sp.name, 1) end
        if mStartStr2 then return mStartStr2:Call(sp.cat, sp.name) end
        return nil
      end)
      local valid = okR and rec ~= nil and (readProp(rec, pValid) == true)
      if valid then
        activeList[#activeList + 1] = {
          name = sp.name, scale = sp.scale, rec = rec,
          pLast = pLast, pCount = pCount, mDispose = mDispose,
          sum = 0, peak = 0, samples = 0,
        }
      else
        if okR and rec ~= nil and mDispose then pcall(mDispose.Call, mDispose, rec) end
        unavail[sp.name] = "not valid in Release build"
      end
    end
  end
  return activeList, unavail
end

local function initFrameTimingManager()
  local ctx = nil
  pcall(function()
    local tFtm = safeType("UnityEngine.FrameTimingManager")
    local tFt = safeType("UnityEngine.FrameTiming")
    if not (tFtm and tFt) then return end
    local mEn = optionalMethod(tFtm, "IsFeatureEnabled")
    if mEn and mEn:Call() ~= true then return end
    local mCap = optionalMethod(tFtm, "CaptureFrameTimings")
    local mGet = optionalMethod(tFtm, "GetLatestTimings", safeType("System.UInt32"), tFt:MakeArrayType())
    if not (mCap and mGet) then return end
    local arr = System.Array.CreateInstance(tFt, 8)
    local tBF = safeType("System.Reflection.BindingFlags")
    local bf = System.Enum.ToObject(tBF, 20) -- Instance | Public
    local mGetF = optionalMethod(safeType("System.Type"), "GetField", safeType("System.String"), tBF)
    local mVal = optionalMethod(safeType("System.Reflection.FieldInfo"), "GetValue", safeType("System.Object"))
    local function f(nm) return mGetF and mGetF:Call(tFt, nm, bf) or nil end
    ctx = {
      mCap = mCap, mGet = mGet, arr = arr, mVal = mVal,
      fTs = f("frameStartTimestamp"),
      fMain = f("cpuMainThreadFrameTime") or f("cpuFrameTime"),
      fRender = f("cpuRenderThreadFrameTime"),
      fWait = f("cpuMainThreadPresentWaitTime"),
      fGpu = f("gpuFrameTime"),
    }
  end)
  return ctx
end

local function pollFrameTimingManager()
  local ftm = PROF.ftm
  if not ftm then return end
  pcall(function()
    ftm.mCap:Call()
    local n = tonumber(ftm.mGet:Call(4, ftm.arr)) or 0
    for i = 0, math.min(n, 8) - 1 do
      local item = ftm.arr[i]
      if item then
        local ts = ftm.fTs and tostring(ftm.mVal:Call(ftm.fTs, item)) or tostring(PROF.frames .. ":" .. i)
        if not PROF.ftmSeenTs[ts] then
          PROF.ftmSeenTs[ts] = true
          local mainMs = ftm.fMain and tonumber(ftm.mVal:Call(ftm.fMain, item)) or 0
          local rendMs = ftm.fRender and tonumber(ftm.mVal:Call(ftm.fRender, item)) or 0
          local waitMs = ftm.fWait and tonumber(ftm.mVal:Call(ftm.fWait, item)) or 0
          local gpuMs = ftm.fGpu and tonumber(ftm.mVal:Call(ftm.fGpu, item)) or 0
          if mainMs > 0 or gpuMs > 0 then
            PROF.ftmSamples = PROF.ftmSamples + 1
            PROF.ftmMainSum = PROF.ftmMainSum + mainMs
            PROF.ftmRenderSum = PROF.ftmRenderSum + rendMs
            PROF.ftmWaitSum = PROF.ftmWaitSum + waitMs
            PROF.ftmGpuSum = PROF.ftmGpuSum + gpuMs
            if mainMs > PROF.ftmMainPeak then PROF.ftmMainPeak = mainMs end
            if gpuMs > PROF.ftmGpuPeak then PROF.ftmGpuPeak = gpuMs end
          end
        end
      end
    end
  end)
end

local function encodeSimpleJson(val, depth)
  local okC, cjson = pcall(require, "cjson")
  if okC and cjson and type(cjson.encode) == "function" then
    local okE, s = pcall(cjson.encode, val)
    if okE then return s end
  end
  depth = depth or 0
  if depth > 6 then return "null" end
  local tv = type(val)
  if tv == "nil" then return "null"
  elseif tv == "boolean" then return val and "true" or "false"
  elseif tv == "number" then
    if val ~= val or val == math.huge or val == -math.huge then return "0" end
    return string.format("%.4g", val)
  elseif tv == "string" then
    return string.format("%q", val)
  elseif tv == "table" then
    local isArr = (#val > 0)
    local parts = {}
    if isArr then
      for i = 1, #val do parts[#parts + 1] = encodeSimpleJson(val[i], depth + 1) end
      return "[" .. table.concat(parts, ",") .. "]"
    else
      for k, v in pairs(val) do
        parts[#parts + 1] = string.format("%q:%s", tostring(k), encodeSimpleJson(v, depth + 1))
      end
      return "{" .. table.concat(parts, ",") .. "}"
    end
  end
  return string.format("%q", tostring(val))
end

local function finishProfile()
  PROF.active = false
  PROF.draining = false
  unwrapBeats()
  restoreXray()

  for _, r in ipairs(PROF.recorders) do
    if r.mDispose then pcall(r.mDispose.Call, r.mDispose, r.rec) end
  end

  local n = PROF.frames
  if n <= 0 then
    PROF.lastSummary = "No frames captured"
    return nil
  end

  local sorted = {}
  local sumMs, sp8, sp11, sp16 = 0, 0, 0, 0
  for i = 1, n do
    local ms = profDt[i] * 1000.0
    sorted[i] = ms
    sumMs = sumMs + ms
    if ms >= 8.33 then sp8 = sp8 + 1 end
    if ms >= 11.11 then sp11 = sp11 + 1 end
    if ms >= 16.67 then sp16 = sp16 + 1 end
  end
  table.sort(sorted)
  local meanMs = sumMs / n
  local p50 = sorted[math.max(1, math.ceil(n * 0.50))]
  local p95 = sorted[math.max(1, math.ceil(n * 0.95))]
  local p99 = sorted[math.max(1, math.ceil(n * 0.99))]
  local maxMs = sorted[n]

  PROF.luaEndKb = math.floor(collectgarbage("count"))
  PROF.gc0End, PROF.csMemEndMb = readGcSnapshot()
  local _, fxIntrospect = readEffectCountAndInfo(true)
  local skillAfter = snapshotSelfSkills()
  local skillDiff = diffSelfSkills(PROF.skillStart, skillAfter, PROF.elapsed)
  local combatSettingIds = dumpCombatSettingIds()

  local recOut = {}
  for _, r in ipairs(PROF.recorders) do
    if r.samples > 0 then
      recOut[r.name] = {
        avg = tonumber(string.format("%.2f", (r.sum / r.samples) * r.scale)),
        peak = tonumber(string.format("%.2f", r.peak * r.scale)),
        samples = r.samples,
      }
    else
      recOut[r.name] = "0 samples"
    end
  end

  local qSnap = {}
  local q = pandaQuality()
  if q then
    pcall(function()
      qSnap.QualityGrade = tostring(q.QualityGrade):gsub("^.*%.", "")
      qSnap.ShadowGrade = tostring(q.ShadowGrade):gsub("^.*%.", "")
      qSnap.CSMShadowDistance = tonumber(q.CSMShadowDistance) or -1
      qSnap.PostEffectGrade = tostring(q.PostEffectGrade):gsub("^.*%.", "")
      qSnap.SceneDetailGrade = tostring(q.SceneDetailGrade):gsub("^.*%.", "")
      qSnap.CharDetailGrade = tostring(q.CharDetailGrade):gsub("^.*%.", "")
      qSnap.EffectDetailGrade = tostring(q.EffectDetailGrade):gsub("^.*%.", "")
      qSnap.TextureQuality = tostring(q.TextureQuality):gsub("^.*%.", "")
      qSnap.LodBias = tonumber(q.LodBias) or -1
      qSnap.EnableOutline = (q.EnableOutline == true)
      qSnap.EnableAA = (q.EnableAA == true)
      qSnap.EnableBloom = (q.EnableBloom == true)
      qSnap.EnableSsr = (q.EnableSsr == true)
      qSnap.EnableVolumeFog = (q.EnableVolumeFog == true)
      qSnap.EnableLightScattering = (q.EnableLightScattering == true)
      qSnap.CharLimit = tonumber(q.CharLimit) or -1
      qSnap.BulletLimit = tonumber(q.BulletLimit) or -1
      qSnap.MaxParticleCount = tonumber(q.MaxParticleCount) or -1
      qSnap.NpcLimit = tonumber(q.NpcLimit) or -1
      qSnap.UpScaleGrade = tostring(q.UpScaleGrade):gsub("^.*%.", "")
      qSnap.RenderScale = tostring(q.RenderScale):gsub("^.*%.", "")
      qSnap.SrpBatchSwitch = (q.SrpBatchSwitch == true)
    end)
  end
  pcall(function()
    local tQs = safeType("UnityEngine.QualitySettings")
    if tQs then
      local function qs(nm) local p = optionalProp(tQs, nm); return p and p:Get(nil, nil) or nil end
      qSnap.unityShadows = tostring(qs("shadows") or "?")
      qSnap.unityShadowDist = tonumber(qs("shadowDistance")) or -1
      qSnap.skinWeights = tostring(qs("skinWeights") or "?")
      qSnap.pixelLightCount = tonumber(qs("pixelLightCount")) or -1
      qSnap.maxQueuedFrames = tonumber(qs("maxQueuedFrames")) or -1
    end
  end)
  local hOnly, hClose = readHudNumbers()
  local diag = { hud_resolved = (getHudInstance() ~= nil), job_workers = -1, passes_active = -1, passes_disabled = -1, active_pass_names = {}, ps_playing = -1, particles = -1, canvases = -1, lights = -1 }
  pcall(function()
    local tJobs = safeType("Unity.Jobs.LowLevel.Unsafe.JobsUtility")
    local mj = tJobs and optionalMethod(tJobs, "get_JobWorkerCount")
    if mj then diag.job_workers = tonumber(mj:Call()) or -1 end
  end)
  pcall(function()
    if bindOutlinePasses() and R.mFindAll and R.lfPassActive then
      local objs = R.mFindAll:Call(R.tPass)
      if objs then
        local onC, offC = 0, 0
        local onList = {}
        for i = 0, objs.Length - 1 do
          local p = objs[i]
          if p then
            local okV, v = pcall(R.lfPassActive.Get, R.lfPassActive, p)
            if okV then
              if v == true then
                onC = onC + 1
                onList[#onList + 1] = tostring(p.name or "?")
              else
                offC = offC + 1
              end
            end
          end
        end
        diag.passes_active = onC
        diag.passes_disabled = offC
        diag.active_pass_names = onList
      end
    end
  end)
  pcall(function()
    pcall(tolua.loadassembly, "UnityEngine.ParticleSystemModule")
    pcall(tolua.loadassembly, "UnityEngine.UIModule")
    local tObj = safeType("UnityEngine.Object")
    local mFind = tObj and optionalMethod(tObj, "FindObjectsOfType", safeType("System.Type"))
    if not mFind then return end
    local tPs = safeType("UnityEngine.ParticleSystem")
    if tPs then
      local arr = mFind:Call(tPs)
      local pPlay = optionalProp(tPs, "isPlaying")
      local pCnt = optionalProp(tPs, "particleCount")
      local playC, partC = 0, 0
      for i = 0, (arr and arr.Length or 0) - 1 do
        local ps = arr[i]
        if ps then
          if pPlay and pPlay:Get(ps, nil) == true then playC = playC + 1 end
          partC = partC + ((pCnt and tonumber(pCnt:Get(ps, nil))) or 0)
        end
      end
      diag.ps_total = arr and arr.Length or 0
      diag.ps_playing = playC
      diag.particles = partC
    end
    local tCv = safeType("UnityEngine.Canvas")
    if tCv then local arr = mFind:Call(tCv); diag.canvases = arr and arr.Length or 0 end
    local tLt = safeType("UnityEngine.Light")
    if tLt then local arr = mFind:Call(tLt); diag.lights = arr and arr.Length or 0 end
  end)

  local report = {
    captured_at = os.date("%Y-%m-%d %H:%M:%S"),
    xray_arm = PROF.xrayArm or "none",
    elapsed_s = tonumber(string.format("%.2f", PROF.elapsed)),
    frames = n,
    avg_fps = tonumber(string.format("%.1f", 1000.0 / math.max(0.01, meanMs))),
    mean_ms = tonumber(string.format("%.2f", meanMs)),
    p50_ms = tonumber(string.format("%.2f", p50)),
    p95_ms = tonumber(string.format("%.2f", p95)),
    p99_ms = tonumber(string.format("%.2f", p99)),
    low_1pct_fps = tonumber(string.format("%.1f", 1000.0 / math.max(0.01, p99))),
    max_ms = tonumber(string.format("%.2f", maxMs)),
    spikes_over_8_33ms = sp8,
    spikes_over_11_11ms = sp11,
    spikes_over_16_67ms = sp16,
    engine_diag = diag,
    combat_modes = {
      numbers = STATE.numbersMode,
      raid_clutter_off = STATE.raidClutterOff,
      remote_cloth = STATE.remoteClothMode,
      effect_grade = STATE.effectGradeMode,
      strip_outline = STATE.stripOutlinePasses,
      native_hud_close = readNativeSetting(settingIdByName("HudNumberClose", 3010)),
      native_hud_simple = readNativeSetting(settingIdByName("HudNumberSimple", 3011)),
      native_eff_other = readNativeSetting(settingIdByName("EffOther", 3004)),
      hud_only_player = hOnly,
      hud_number_close = hClose,
      ecs_remote_players = STATE.ecsRemotePlayers,
      ecs_affected_chains = STATE.ecsAffected,
    },
    workload = {
      effects_avg = PROF.fxSamples > 0 and tonumber(string.format("%.1f", PROF.fxSum / PROF.fxSamples)) or -1,
      effects_peak = PROF.fxPeak,
      tweens_active_avg = PROF.twSamples > 0 and tonumber(string.format("%.1f", PROF.twActiveSum / PROF.twSamples)) or -1,
      tweens_playing_avg = PROF.twSamples > 0 and tonumber(string.format("%.1f", PROF.twPlaySum / PROF.twSamples)) or -1,
      tweens_peak = PROF.twPeak,
      lua_kb_start = PROF.luaStartKb,
      lua_kb_end = PROF.luaEndKb,
      lua_kb_delta = PROF.luaEndKb - PROF.luaStartKb,
      cs_gc_gen0_delta = (PROF.gc0Start >= 0 and PROF.gc0End >= 0) and (PROF.gc0End - PROF.gc0Start) or -1,
      cs_mem_start_mb = tonumber(string.format("%.1f", PROF.csMemStartMb)),
      cs_mem_end_mb = tonumber(string.format("%.1f", PROF.csMemEndMb)),
    },
    frame_timing = PROF.ftmSamples > 0 and {
      samples = PROF.ftmSamples,
      cpu_main_avg_ms = tonumber(string.format("%.2f", PROF.ftmMainSum / PROF.ftmSamples)),
      cpu_render_avg_ms = tonumber(string.format("%.2f", PROF.ftmRenderSum / PROF.ftmSamples)),
      cpu_wait_avg_ms = tonumber(string.format("%.2f", PROF.ftmWaitSum / PROF.ftmSamples)),
      gpu_avg_ms = tonumber(string.format("%.2f", PROF.ftmGpuSum / PROF.ftmSamples)),
      cpu_main_peak_ms = tonumber(string.format("%.2f", PROF.ftmMainPeak)),
      gpu_peak_ms = tonumber(string.format("%.2f", PROF.ftmGpuPeak)),
    } or "unavailable_in_release_build",
    profiler_recorders = recOut,
    unavailable_recorders = PROF.unavailableRecorders,
    quality = qSnap,
    effect_manager_introspect = fxIntrospect,
    skills_delta = skillDiff,
    combat_setting_ids = combatSettingIds,
    lua_beats = (function()
      local top = {}
      local st = PROF.beatStats or {}
      table.sort(st, function(a, b) return a.total_ms > b.total_ms end)
      for i = 1, math.min(15, #st) do
        local s = st[i]
        if s.total_ms > 0 then
          top[#top + 1] = {
            beat = s.beat, src = s.src, line = s.line,
            avg_ms = tonumber(string.format("%.3f", s.total_ms / math.max(1, n))),
            max_ms = tonumber(string.format("%.2f", s.max_ms)),
            tot_ms = tonumber(string.format("%.1f", s.total_ms)),
            calls = s.calls,
          }
        end
      end
      return {
        listeners_wrapped = #st,
        avg_ub_ms = tonumber(string.format("%.3f", PROF.beatSumUb / math.max(1, n))),
        avg_lub_ms = tonumber(string.format("%.3f", PROF.beatSumLub / math.max(1, n))),
        top_listeners = top,
      }
    end)(),
  }

  PROF.lastReport = report
  local topSkillStr = ""
  if skillDiff and skillDiff.skills and skillDiff.skills[1] then
    local top = skillDiff.skills[1]
    topSkillStr = string.format(" | Top: %s %d hits (%.1f/s) · Total %d hits",
      tostring(top.name), top.hits or 0, top.hits_per_sec or 0, skillDiff.total_hits or 0)
  elseif skillDiff and (skillDiff.total_damage or 0) > 0 then
    topSkillStr = string.format(" | DPS %d", skillDiff.dps or 0)
  end
  local armPrefix = PROF.xrayArm and ("[" .. PROF.xrayArm .. "] ") or ""
  PROF.lastSummary = string.format(
    "%s%.0f FPS (%.1f ms · 1%% %.0f)%s",
    armPrefix, report.avg_fps, report.mean_ms, report.low_1pct_fps, topSkillStr
  )
  PROF.xrayArm = nil

  if PROF.outPath and PROF.outPath ~= "" then
    pcall(function()
      local encoded = encodeSimpleJson(report)
      local f = io.open(PROF.outPath, "wb")
      if f then f:write(encoded .. "\n"); f:close() end
      -- Also append to multi-run history JSONL so A/B comparisons never overwrite previous runs!
      local histPath = PROF.outPath:gsub("%.json$", "_history.jsonl")
      if histPath == PROF.outPath then histPath = PROF.outPath .. ".jsonl" end
      local hf = io.open(histPath, "ab")
      if hf then hf:write(encoded .. "\n"); hf:close() end
    end)
  end

  local cb = PROF.onDone
  PROF.onDone = nil
  if type(cb) == "function" then pcall(cb, report, PROF.lastSummary) end
  return report
end

function M.StartCombatProfile(durationSec, outPath, onDone, xrayArm)
  if PROF.active or PROF.draining then
    return false, "Combat profiler already running (" .. string.format("%.1fs", math.max(0, PROF.duration - PROF.elapsed)) .. " left)"
  end
  PROF.duration = math.max(3.0, math.min(30.0, tonumber(durationSec) or 10.0))
  PROF.elapsed = 0
  PROF.frames = 0
  PROF.nextSampleAt = 0
  PROF.outPath = outPath
  PROF.onDone = onDone
  PROF.xrayArm = xrayArm or nil
  PROF.xrayRestoreFn = xrayArm and applyXrayArm(xrayArm) or nil
  PROF.fxSum, PROF.fxPeak, PROF.fxSamples = 0, 0, 0
  PROF.twActiveSum, PROF.twPlaySum, PROF.twPeak, PROF.twSamples = 0, 0, 0, 0
  PROF.luaStartKb = math.floor(collectgarbage("count"))
  PROF.gc0Start, PROF.csMemStartMb = readGcSnapshot()
  PROF.recorders, PROF.unavailableRecorders = startReleaseRecorders()
  PROF.ftm = initFrameTimingManager()
  PROF.ftmSeenTs = {}
  PROF.ftmSamples = 0
  PROF.ftmMainSum, PROF.ftmRenderSum, PROF.ftmWaitSum, PROF.ftmGpuSum = 0, 0, 0, 0
  PROF.ftmMainPeak, PROF.ftmGpuPeak = 0, 0
  PROF.skillStart = snapshotSelfSkills()
  wrapBeatsForCombat()
  PROF.active = true
  PROF.draining = false
  PROF.drainLeft = 0
  PROF.lastSummary = xrayArm and (M.XRAY_LABELS[xrayArm] or ("X-Ray " .. tostring(xrayArm)))
    or string.format("Capturing %.0fs combat sample... Fight normally!", PROF.duration)
  return true, PROF.lastSummary
end

function M.StopCombatProfile()
  if not (PROF.active or PROF.draining) then return false, "Not running" end
  local rep = finishProfile()
  return true, PROF.lastSummary, rep
end

-- Called from existing UpdateBeat loop (zero extra listeners!). Zero cost when idle!
function M.Tick(dt, now)
  -- 1. Periodic remote-player ECS cloth reconciliation (only every 2.0s when active!)
  if STATE.remoteClothMode ~= "stock" and now >= (STATE.ecsLastScanAt + 2.0) then
    STATE.ecsLastScanAt = now
    reconcileRemoteEcsCloth()
  end

  -- 2. Live 10-second Combat Profiler (0 cost when inactive!)
  if not (PROF.active or PROF.draining) then return end

  if PROF.draining then
    pollFrameTimingManager()
    PROF.drainLeft = PROF.drainLeft - 1
    if PROF.drainLeft <= 0 then finishProfile() end
    return
  end

  if dt and dt > 0 and dt < 5.0 then
    PROF.elapsed = PROF.elapsed + dt
    if PROF.frames < MAX_PROF_FRAMES then
      PROF.frames = PROF.frames + 1
      profDt[PROF.frames] = dt
    end
    PROF.beatSumUb = PROF.beatSumUb + PROF.beatCurUb
    PROF.beatSumLub = PROF.beatSumLub + PROF.beatCurLub
    PROF.beatCurUb, PROF.beatCurLub = 0, 0
  end

  pollFrameTimingManager()

  -- Sample Release ProfilerRecorders per frame (only valid ones!)
  for _, r in ipairs(PROF.recorders) do
    pcall(function()
      local cnt = r.pCount and (type(r.pCount.Call) == "function" and r.pCount:Call(r.rec) or r.pCount:Get(r.rec, nil)) or 1
      if tonumber(cnt) and tonumber(cnt) > 0 then
        local v = type(r.pLast.Call) == "function" and r.pLast:Call(r.rec) or r.pLast:Get(r.rec, nil)
        local nv = tonumber(v)
        if nv and nv >= 0 then
          r.sum = r.sum + nv
          if nv > r.peak then r.peak = nv end
          r.samples = r.samples + 1
        end
      end
    end)
  end

  -- Sample heavier workload counters at 5 Hz (every 0.2s)
  if PROF.elapsed >= PROF.nextSampleAt then
    PROF.nextSampleAt = PROF.elapsed + 0.2
    local fx = readEffectCountAndInfo(false)
    if fx >= 0 then
      PROF.fxSum = PROF.fxSum + fx
      if fx > PROF.fxPeak then PROF.fxPeak = fx end
      PROF.fxSamples = PROF.fxSamples + 1
    end
    local ta, tp = readTweenCounts()
    if ta >= 0 then
      PROF.twActiveSum = PROF.twActiveSum + ta
      PROF.twPlaySum = PROF.twPlaySum + math.max(0, tp)
      if tp > PROF.twPeak then PROF.twPeak = tp end
      PROF.twSamples = PROF.twSamples + 1
    end
  end

  if PROF.elapsed >= PROF.duration or PROF.frames >= MAX_PROF_FRAMES then
    PROF.active = false
    if PROF.ftm then
      -- Drain 6 trailing frames for FrameTimingManager's 4-frame latency ring!
      PROF.draining = true
      PROF.drainLeft = 6
    else
      finishProfile()
    end
  end
end

function M.GetStatus()
  return {
    numbersMode = STATE.numbersMode,
    raidClutterOff = STATE.raidClutterOff,
    remoteClothMode = STATE.remoteClothMode,
    effectGradeMode = STATE.effectGradeMode,
    stripOutlinePasses = STATE.stripOutlinePasses,
    ecsRemotePlayers = STATE.ecsRemotePlayers,
    ecsAffected = STATE.ecsAffected,
    ecsError = STATE.ecsError,
    lastActionNote = STATE.lastActionNote,
    profActive = PROF.active or PROF.draining,
    profRemaining = (PROF.active and math.max(0, PROF.duration - PROF.elapsed)) or 0,
    profSummary = PROF.lastSummary,
    profReport = PROF.lastReport,
  }
end

function M.Destroy()
  if PROF.active or PROF.draining then
    pcall(finishProfile)
  end
  restoreXray()
  pcall(M.RestoreAll)
  if R.ecsCtx and ecsAlive(R.ecsCtx) then
    pcall(R.ecsCtx.mDisposeQ.Call, R.ecsCtx.mDisposeQ, R.ecsCtx.query)
  end
  R.ecsCtx = nil
  R.ecsBound = false
  return true
end

return M
