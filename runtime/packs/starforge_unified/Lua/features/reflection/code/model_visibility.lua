-- StarForge Model Visibility & Clone/Ghost Show (`ext.reflection.model_visibility`)
-- Direct pure-reflection port of JP/SEA StellarPhotoStudioPlugin:
--   * MotionStudio/MotionStudio.ModelShow.cs
--   * MotionStudio/MotionStudio.HideMe.cs
--   * Stellar.Infrastructure/Game/Summons/SummonVisibility.cs
--
-- Why this exists:
--   GenModelByLuaSocialData and CloneModel(..., ECS) spawn models on Unity layer 30
--   ('Invisible', outside Camera.main's culling mask). Streaming & attr refreshes also
--   reset render layers periodically.
--
-- Pure-reflection 4-step pass (bound once, zero raw memory offsets):
--   1. ZModel.SetAttrGoLayer(playerLayer)
--   2. ZModelHelper.SetRenderLayerMaskByRenderType(model, DEFAULT, All & ~Weapon / All)
--   3. ECSModelResourceManager.SetLayer(uid, playerLayer)
--   4. ECSModelResourceManager.SetRenderLayerMask(uid, playerEcsMask)
--   + Optional weapon hide: SetRenderLayerMaskByRenderType(model, INVISIBLE, Weapon=0x6000)

local interop = require("ext.reflection.interop")
local unload = require("ext.utils.unload")

local M = {}

local ALL_RENDER_MASK = 0x3FFFFFFF
local WEAPON_RENDER_MASK = 24576 -- 0x6000 = WeaponR (8192) | WeaponL (16384)
local BODY_RENDER_MASK = ALL_RENDER_MASK - WEAPON_RENDER_MASK
local GHOST_REASSERT_SEC = 0.40
local HIDEME_REASSERT_SEC = 0.35

local bound = false
local bindTried = false
local bindError = nil

local fnSetGoLayer = nil
local fnSetMaskByType = nil
local fnSetMaskByTypeMode = nil -- "tolua" or "invoke"
local enumRenderMaskType = nil
local fnEcsSetLayer = nil
local fnEcsSetMask = nil
local maskDefault = 1
local maskInvisible = 0
local cachedPlayerLayer = -1
local cachedPlayerEcsMask = 0

local state = {
  hideMe = false,
  ghosts = {},       -- key -> { model = ZModel, uid = uint, hideWeapon = bool }
  lastGhostTick = 0,
  lastHideTick = 0,
  passCount = 0,
  lastError = nil,
  listener = nil,
}

local function nowSec()
  local ok, t = pcall(function() return UnityEngine.Time.realtimeSinceStartup end)
  return (ok and type(t) == "number") and t or os.clock()
end

local function bindOnce()
  if bound then return true end
  if bindTried then return false end
  bindTried = true

  local ok, err = pcall(function()
    local zmType = interop.FindType("Panda.ZGame.ZModel")
    local helperType = interop.FindType("Panda.ZGame.ZModelHelper")
    local ecsResType = interop.FindType("ECSModel.ECSModelResourceManager")
    assert(zmType ~= nil, "Panda.ZGame.ZModel not found")
    assert(helperType ~= nil, "Panda.ZGame.ZModelHelper not found")

    fnSetGoLayer = interop.FindMethod(zmType, "SetAttrGoLayer", "System.Int32")
    assert(fnSetGoLayer ~= nil, "ZModel.SetAttrGoLayer(int) not found")

    enumRenderMaskType = interop.FindType("Panda.ZGame.EModelRenderMask")
      or interop.FindType("ZGame.EModelRenderMask")
    if enumRenderMaskType ~= nil then
      fnSetMaskByType = interop.FindMethod(
        helperType,
        "SetRenderLayerMaskByRenderType",
        zmType,
        "System.UInt32",
        enumRenderMaskType
      )
      if fnSetMaskByType ~= nil then
        fnSetMaskByTypeMode = "tolua"
      end
    end
    if fnSetMaskByType == nil then
      fnSetMaskByType = interop.FindMethodByArity(helperType, "SetRenderLayerMaskByRenderType", 3)
      if fnSetMaskByType ~= nil then
        fnSetMaskByTypeMode = "invoke"
      end
    end
    assert(fnSetMaskByType ~= nil, "ZModelHelper.SetRenderLayerMaskByRenderType(3) not found")

    if ecsResType ~= nil then
      fnEcsSetLayer = interop.FindMethod(ecsResType, "SetLayer", "System.UInt32", "System.Int32")
      fnEcsSetMask = interop.FindMethod(ecsResType, "SetRenderLayerMask", "System.UInt32", "System.UInt32")
    end

    local dVal, dOk = interop.GetStaticValue("Panda.Utility.ZRenderingLayerUtils", "RENDERING_LAYER_MASK_DEFAULT")
    if dOk and type(dVal) == "number" then maskDefault = dVal end
    local iVal, iOk = interop.GetStaticValue("Panda.Utility.ZRenderingLayerUtils", "RENDERING_LAYER_MASK_INVISIBLE")
    if iOk and type(iVal) == "number" then maskInvisible = iVal end
  end)

  if not ok then
    bindError = tostring(err)
    return false
  end
  bound = true
  bindError = nil
  return true
end

local function callSetMask(model, layerMask, renderPartBits)
  if fnSetMaskByType == nil or model == nil then return false end
  local partArg = renderPartBits
  if enumRenderMaskType ~= nil then
    local ev = interop.EnumValue(enumRenderMaskType, renderPartBits)
    if ev ~= nil then partArg = ev end
  end
  if fnSetMaskByTypeMode == "tolua" then
    fnSetMaskByType:Call(model, layerMask, partArg)
  else
    fnSetMaskByType:Invoke(nil, tolua.toarray({ model, layerMask, partArg }, typeof(System.Object)))
  end
  return true
end

local function getPlayerModel()
  local ent = Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt or nil
  if ent == nil then return nil end
  local ok, m = pcall(function() return ent.Model end)
  return (ok and m ~= nil) and m or nil
end

-- Extract the ECS uint uid from a ZModel (works across classic + ECS models).
function M.GetModelEcsUid(model)
  if model == nil then return 0 end
  local uid = 0
  pcall(function()
    local goComp = interop.GetMember(model, "GoComp")
    if goComp ~= nil then
      local u = interop.GetMember(goComp, "EcsUid")
        or interop.GetMember(goComp, "ecsUid_")
        or interop.GetMember(goComp, "Uid")
      if type(u) == "number" and u > 0 then uid = math.floor(u) end
    end
  end)
  if uid == 0 then
    pcall(function()
      local ecs = interop.GetMember(model, "Ecs") or interop.GetMember(model, "ecsModel_")
      if ecs ~= nil then
        local u = interop.GetMember(ecs, "Uid") or interop.GetMember(ecs, "uid_")
        if type(u) == "number" and u > 0 then uid = math.floor(u) end
      end
    end)
  end
  return uid
end

-- Reads the local player's actual Unity layer (usually 10 'Player') & ECS render mask once.
function M.RefreshPlayerLook()
  if not bindOnce() then return false end
  local layer = -1
  local ecsMask = 0
  local me = getPlayerModel()
  if me ~= nil then
    pcall(function()
      local goComp = interop.GetMember(me, "GoComp")
      if goComp ~= nil then
        local l = interop.GetMember(goComp, "Layer")
        if type(l) == "number" and l >= 0 then layer = math.floor(l) end
      end
    end)
    pcall(function()
      local ecs = interop.GetMember(me, "Ecs") or interop.GetMember(me, "ecsModel_")
      if ecs ~= nil then
        local em = interop.GetMember(ecs, "renderingLayerMask_")
        if type(em) == "number" and em > 0 then ecsMask = math.floor(em) end
      end
    end)
  end
  if layer < 0 then
    local lv, lok = interop.GetStaticValue("Panda.Utility.ZLayerUtils", "LAYER_PLAYER")
    layer = (lok and type(lv) == "number") and math.floor(lv) or 10
  end
  cachedPlayerLayer = layer
  cachedPlayerEcsMask = (ecsMask > 0) and ecsMask or maskDefault
  return true
end

function M.EnsureReady()
  if not bindOnce() then return false end
  if cachedPlayerLayer < 0 then
    M.RefreshPlayerLook()
  end
  return true
end

-- Apply the StellarPhotoStudioPlugin 4-step visibility pass to any ZModel.
-- opts: { hideWeapon = false }
function M.ApplyVisible(model, uid, opts)
  if model == nil then return false, "nil model" end
  if not M.EnsureReady() then return false, bindError or "not bound" end
  opts = opts or {}
  local ecsUid = tonumber(uid) or M.GetModelEcsUid(model) or 0
  local bodyMask = opts.hideWeapon and BODY_RENDER_MASK or ALL_RENDER_MASK

  local ok, err = pcall(function()
    fnSetGoLayer:Call(model, cachedPlayerLayer)
    callSetMask(model, maskDefault, bodyMask)
    if ecsUid > 0 then
      if fnEcsSetLayer ~= nil then fnEcsSetLayer:Call(ecsUid, cachedPlayerLayer) end
      if fnEcsSetMask ~= nil then fnEcsSetMask:Call(ecsUid, cachedPlayerEcsMask) end
    end
    if opts.hideWeapon then
      callSetMask(model, maskInvisible, WEAPON_RENDER_MASK)
    end
  end)
  if not ok then
    state.lastError = tostring(err)
    return false, state.lastError
  end
  state.passCount = state.passCount + 1
  return true
end

-- Local Hide Me (MotionStudio.HideMe.cs): hides only your local player model on your screen.
local function applyHideMeNow(hidden)
  if not M.EnsureReady() then return false, bindError or "not bound" end
  local me = getPlayerModel()
  if me == nil then return false, "player model unavailable" end
  local ok, err = pcall(function()
    local targetMask = hidden and maskInvisible or maskDefault
    callSetMask(me, targetMask, ALL_RENDER_MASK)
  end)
  if not ok then
    state.lastError = tostring(err)
    return false, state.lastError
  end
  return true
end

local function ensureTicker()
  if state.listener ~= nil then return end
  if UpdateBeat == nil then return end
  state.listener = UpdateBeat:CreateListener(function()
    local t = nowSec()
    if state.hideMe and (t - state.lastHideTick) >= HIDEME_REASSERT_SEC then
      state.lastHideTick = t
      pcall(applyHideMeNow, true)
    end
    local hasGhosts = next(state.ghosts) ~= nil
    if hasGhosts and (t - state.lastGhostTick) >= GHOST_REASSERT_SEC then
      state.lastGhostTick = t
      for key, rec in pairs(state.ghosts) do
        if rec.model == nil then
          state.ghosts[key] = nil
        else
          local ok = pcall(M.ApplyVisible, rec.model, rec.uid, { hideWeapon = rec.hideWeapon })
          if not ok then
            state.ghosts[key] = nil
          end
        end
      end
    end
  end, nil)
  UpdateBeat:AddListener(state.listener)
end

function M.SetHideMe(enabled)
  local want = enabled == true
  state.hideMe = want
  if want then ensureTicker() end
  local ok, err = applyHideMeNow(want)
  state.lastHideTick = nowSec()
  return ok, err
end

function M.IsHideMe()
  return state.hideMe == true
end

-- Register a spawned/cloned/summoned model for 0.4s visibility re-assertion.
function M.TrackGhost(key, model, uid, opts)
  if key == nil or model == nil then return false end
  opts = opts or {}
  state.ghosts[tostring(key)] = {
    model = model,
    uid = tonumber(uid) or M.GetModelEcsUid(model) or 0,
    hideWeapon = opts.hideWeapon == true,
  }
  ensureTicker()
  return M.ApplyVisible(model, state.ghosts[tostring(key)].uid, opts)
end

function M.UntrackGhost(key)
  if key == nil then return end
  state.ghosts[tostring(key)] = nil
end

function M.ClearGhosts()
  state.ghosts = {}
end

-- Convenience sweep: make every non-self member currently in Camera Mode visible + tracked!
function M.FixCameraMembers(opts)
  opts = opts or {}
  local fixed = 0
  pcall(function()
    local camData = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data") or nil
    local list = camData and camData.MemberListData or nil
    if type(list) ~= "table" then return end
    for key, row in pairs(list) do
      local bd = row and row.baseData or nil
      if bd and bd.model ~= nil and not bd.isSelf then
        local uid = M.GetModelEcsUid(bd.model)
        if opts.track ~= false then
          M.TrackGhost("cam_" .. tostring(key), bd.model, uid, opts)
        else
          M.ApplyVisible(bd.model, uid, opts)
        end
        fixed = fixed + 1
      end
    end
  end)
  return fixed
end

function M.GetStatus()
  local tracked = 0
  for _ in pairs(state.ghosts) do tracked = tracked + 1 end
  return {
    bound = bound,
    bindError = bindError,
    hideMe = state.hideMe,
    trackedGhosts = tracked,
    playerLayer = cachedPlayerLayer,
    playerEcsMask = cachedPlayerEcsMask,
    maskDefault = maskDefault,
    maskInvisible = maskInvisible,
    passCount = state.passCount,
    lastError = state.lastError,
  }
end

unload.AddUnloadHook(function()
  if state.hideMe then
    pcall(applyHideMeNow, false)
    state.hideMe = false
  end
  state.ghosts = {}
  if state.listener ~= nil and UpdateBeat ~= nil then
    pcall(function() UpdateBeat:RemoveListener(state.listener) end)
    state.listener = nil
  end
end, "ext.reflection.model_visibility")

return M
