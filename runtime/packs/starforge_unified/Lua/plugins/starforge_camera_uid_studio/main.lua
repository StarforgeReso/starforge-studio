-- StarForge Camera UID Pull & Place Studio v2.1.0 (`starforge_camera_uid_studio`)
-- Spawning engine ported from StellarProtocol / StellarResonanceModSystem (`SummonLua.cs`,
-- `SummonBuild.cs`, `SummonModelCalls.cs`, `SummonVisibility.cs`) + full native Camera Mode integration:
--   1. Direct UID lookup via `social.AsyncGetSocialData(0, uid, token, true)` (skips friend-search cooldown!)
--      with automatic fallback to `friends_main.SearchFriend(query, token)` for name searches.
--   2. Builds the exact character look (face, hair, eyes, outfit, accessories, 10-slot dyes) via
--      `Z.ModelManager:GenModelByLuaSocialData(socialData)` -> waits for `Loaded` ->
--      `Z.ModelManager:CloneModel(helper, nil, nil, EModelLod(1), false, EModelCreator.ECS(2))` ->
--      waits for ECSUid + mesh vertices + `Hip_J` -> recycles helper cleanly.
--   3. Applies Stellar's 5-step `SummonVisibility` pass (layer 10 'Player' + DEFAULT body render mask +
--      ECS SetLayer/SetRenderLayerMask + optional weapon hide) and re-asserts every 0.4s.
--   4. Registers every spawned character cleanly into `camerasys_member_data` (`SetMemberListData`,
--      `originalFashionData`, `originalFaceData`, `SetSelectMemberCharId`, `CameraMemberListUpdate`)
--      so native Camera Mode remove, Ctrl+Click Wardrobe, Alt+Click Face, Emotes, and Poser all work.
--   5. Automatically unloads & recycles all spawned characters the instant you exit Camera Mode
--      (preserving them while temporarily in Wardrobe/Face Editor sub-views!) and on zone changes.

local Plugin = {}
local api = nil

local okWin, uiWindow = pcall(require, "ext.ui.window")
if not okWin then uiWindow = nil end

local atan2Fn = math.atan2 or math.atan

-- ---------------------------------------------------------------------------
-- Cached Reflection Bindings (Stellar SummonModelCalls + SummonVisibility)
-- ---------------------------------------------------------------------------

local B = {
  bound = false,
  interop = nil,
  fnGetKey = nil,
  fnGetKeyDown = nil,
  fnGetMouseDown = nil,
  fnGetMousePos = nil,
  fnGetScroll = nil,
  kcU = nil, kcLAlt = nil, kcRAlt = nil, kcEsc = nil,
  kcQ = nil, kcE = nil, kcZ = nil, kcX = nil, kcF = nil,
  physxDefaultScene = nil,
  physxRaycast = nil,
  physxHitPoint = nil,
  physxHit = nil,
  tZModel = nil,
  tEcsGo = nil,
  fnCloneModel = nil,
  cloneLod1 = nil,
  cloneCreatorEcs = nil,
  fnRecycleModel = nil,
  fnRecycleModelByLua = nil,
  fnSetAttrGoLayer = nil,
  fnSetAttrPos = nil,
  fnSetAttrRot = nil,
  fnSetAttrIgnoreAnim = nil,
  fnSetRenderMaskByType = nil,
  fnEcsSetLayer = nil,
  fnEcsSetMask = nil,
  fnEcsHasTransform = nil,
  fnEcsGetMesh = nil,
  maskDefault = 1,
  maskInvisible = 0,
  allRenderMask = 0x3FFFFFFF,
  weaponRenderMask = 24576, -- WeaponR (8192) | WeaponL (16384)
  bodyRenderMask = 0x3FFFFFFF - 24576,
  playerLayer = 10,
  playerEcsMask = 1,
}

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

  pcall(function()
    local tIn = safeType("UnityEngine.Input")
    local tKc = safeType("UnityEngine.KeyCode")
    local tInt = safeType("System.Int32")
    if tIn and tKc then
      B.fnGetKey = tolua.getmethod(tIn, "GetKey", tKc)
      B.fnGetKeyDown = tolua.getmethod(tIn, "GetKeyDown", tKc)
    end
    if tIn and tInt then
      B.fnGetMouseDown = tolua.getmethod(tIn, "GetMouseButtonDown", tInt)
    end
    if tIn then
      B.fnGetMousePos = tolua.getmethod(tIn, "get_mousePosition")
      B.fnGetScroll = tolua.getmethod(tIn, "get_mouseScrollDelta")
    end
  end)
  B.kcU = keyEnum(117); B.kcLAlt = keyEnum(308); B.kcRAlt = keyEnum(307)
  B.kcEsc = keyEnum(27); B.kcQ = keyEnum(113); B.kcE = keyEnum(101)
  B.kcZ = keyEnum(122); B.kcX = keyEnum(120); B.kcF = keyEnum(102)

  pcall(function()
    B.physxDefaultScene = tolua.getmethod(safeType("ZPhysx.Unity.PhysxContext"), "get_DefaultScene")
    B.physxRaycast = tolua.getmethod(
      safeType("ZPhysx.PhysxExt"),
      "Raycast",
      safeType("ZPhysx.Easy.PhysxScene"),
      safeType("UnityEngine.Vector3"):MakeByRefType(),
      safeType("UnityEngine.Vector3"):MakeByRefType(),
      safeType("System.Int32"),
      safeType("System.Single"),
      safeType("ZPhysx.RaycastHit"):MakeByRefType()
    )
    B.physxHitPoint = tolua.getfield(safeType("ZPhysx.RaycastHit"), "Point")
    B.physxHit = tolua.createinstance(safeType("ZPhysx.RaycastHit"))
  end)

  if interop then
    interop.LoadAssembly("ECSModel")
    interop.LoadAssembly("Panda.Script")
    interop.LoadAssembly("Assembly-CSharp")

    B.tZModel = interop.FindType("Panda.ZGame.ZModel")
    B.tEcsGo = interop.FindType("Panda.ZGame.ECSZModelGameObject")

    B.fnCloneModel = interop.FindMethodByArity("Panda.ZGame.ZModelManager", "CloneModel", 6)
    pcall(function()
      if B.fnCloneModel and B.fnCloneModel.obj then
        local getParams = tolua.getmethod(safeType("System.Reflection.MethodBase"), "GetParameters")
        local ps = getParams:Call(B.fnCloneModel.obj)
        if ps and ps.Length >= 6 then
          B.cloneLod1 = System.Enum.ToObject(ps[3].ParameterType, 1)
          B.cloneCreatorEcs = System.Enum.ToObject(ps[5].ParameterType, 2)
        end
      end
    end)

    B.fnRecycleModel = interop.FindMethodByArity("Panda.ZGame.ZModelManager", "RecycleModel", 1)
    B.fnRecycleModelByLua = interop.FindMethodByArity("Panda.ZGame.ZModelManager", "RecycleModelByLua", 1)
    B.fnSetAttrGoLayer = interop.FindMethodByArity("Panda.ZGame.ZModel", "SetAttrGoLayer", 1)
    B.fnSetAttrPos = interop.FindMethodByArity("Panda.ZGame.ZModel", "SetAttrGoPosition", 1)
    B.fnSetAttrRot = interop.FindMethodByArity("Panda.ZGame.ZModel", "SetAttrGoRotation", 1)
    B.fnSetAttrIgnoreAnim = tolua.getmethod(safeType("Panda.ZGame.EntityAttrExtensions"), "SetAttrIgnoreAnimTemplate", safeType("Panda.ZGame.ZModel"), safeType("System.Boolean"))
      or interop.FindMethod("Panda.ZGame.EntityAttrExtensions", "SetAttrIgnoreAnimTemplate", "Panda.ZGame.ZModel", "System.Boolean")
    B.fnSetRenderMaskByType = interop.FindMethodByArity("Panda.ZGame.ZModelHelper", "SetRenderLayerMaskByRenderType", 3)
    local tRes = safeType("ECSModel.ECSModelResourceManager")
    local tUInt = safeType("System.UInt32")
    local tInt = safeType("System.Int32")
    local tStr = safeType("System.String")
    B.fnEcsSetLayerDirect = (tRes and tUInt and tInt) and tolua.getmethod(tRes, "SetLayer", tUInt, tInt) or nil
    B.fnEcsSetMaskDirect = (tRes and tUInt) and (tolua.getmethod(tRes, "SetRenderLayerMask", tUInt, tUInt) or tolua.getmethod(tRes, "SetRenderLayerMask", tUInt, tInt)) or nil
    B.fnEcsHasTransformDirect = (tRes and tUInt and tStr) and tolua.getmethod(tRes, "HasTransform", tUInt, tStr) or nil
    B.fnEcsSetLayer = interop.FindMethodByArity("ECSModel.ECSModelResourceManager", "SetLayer", 2)
    B.fnEcsSetMask = interop.FindMethodByArity("ECSModel.ECSModelResourceManager", "SetRenderLayerMask", 2)
    B.fnEcsHasTransform = interop.FindMethodByArity("ECSModel.ECSModelResourceManager", "HasTransform", 2)
    B.fnEcsGetMesh = interop.FindMethodByArity("Panda.ZGame.ECSZModelGameObject", "GetMesh", 0)

    local mDef, okDef = interop.GetStaticValue("Panda.Utility.ZRenderingLayerUtils", "RENDERING_LAYER_MASK_DEFAULT")
    if okDef and tonumber(mDef) then B.maskDefault = tonumber(mDef) end
    local mInv, okInv = interop.GetStaticValue("Panda.Utility.ZRenderingLayerUtils", "RENDERING_LAYER_MASK_INVISIBLE")
    if okInv and tonumber(mInv) then B.maskInvisible = tonumber(mInv) end
  end

  B.bound = true
  return true
end

-- ---------------------------------------------------------------------------
-- Session State (survives hot-reload)
-- ---------------------------------------------------------------------------

local SESSION_KEY = "__STARFORGE_UID_SUMMON_V2"
local S = rawget(_G, SESSION_KEY)
if type(S) ~= "table" then
  S = {
    query = "",
    tab = "spawned",
    page = 1,
    status = "Ready — Enter any UID (no cooldown!) or Name in Camera Mode.",
    statusKind = "info",
    searchMatches = {},
    searchBusy = false,
    searchNextAt = 0,
    builds = {},
    nextBuildId = 1,
    placing = nil,
    wasInCamera = false,
  }
  rawset(_G, SESSION_KEY, S)
end

local studioWin = nil
local tickListener = nil
local lastReassertAt = 0
local sceneEventBound = false
local pendingWinRender = false

local function isInCameraMode()
  local ok, active = pcall(function()
    return Z and Z.UIMgr and (Z.UIMgr:IsActive("camerasys_main_pc") == true or Z.UIMgr:IsActive("camerasys") == true)
  end)
  return ok and active == true
end

-- Keeps spawns alive while temporarily inside Wardrobe or Face Editor opened from Camera Mode
local function isCameraSessionActive()
  if isInCameraMode() then return true end
  local ok, sub = pcall(function()
    if not (Z and Z.UIMgr) then return false end
    return Z.UIMgr:IsActive("fashion_system") == true or Z.UIMgr:IsActive("face_edit") == true
  end)
  return ok and sub == true
end

local function isEventSystemSelecting()
  local ok, sel = pcall(function()
    local t = safeType("UnityEngine.EventSystems.EventSystem")
    if not t then return false end
    local es = tolua.getmethod(t, "get_current"):Call()
    if not es then return false end
    return tolua.getmethod(t, "get_alreadySelecting"):Call(es) == true
  end)
  return ok and sel == true
end

local function clearEventSystemFocus()
  pcall(function()
    local t = safeType("UnityEngine.EventSystems.EventSystem")
    if not t then return end
    local es = tolua.getmethod(t, "get_current"):Call()
    if not es then return end
    if tolua.getmethod(t, "get_alreadySelecting"):Call(es) == true then return end
    tolua.getmethod(t, "SetSelectedGameObject", safeType("UnityEngine.GameObject")):Call(es, nil)
  end)
end

-- Unsticks gameplay keys (Q Glide, F Interact, movement, skills) across ALL IgnoreMgr
-- sources (EUIView, EPhoto, EPayWebView, EGm, EUIMask, etc.), ZInputMapModeMgr, and PlayerInputController.
local function restoreGameplayInput(forcePlayerMode)
  clearEventSystemFocus()
  local clearedCount = 0
  pcall(function()
    local pcm = package.loaded["ext.camera.player_custom_move"]
    if type(pcm) == "table" and pcm.running and type(pcm.Stop) == "function" then
      pcm:Stop()
    end
  end)
  if forcePlayerMode or (not isCameraSessionActive()) then
    -- 1. Clear ALL stuck InputMask layers on Z.IgnoreMgr (fixes EUIView / EPhoto / EPayWebView / EGm locks on Q & F!)
    pcall(function()
      if not (Z and Z.IgnoreMgr and Panda and Panda.ZGame) then return end
      local EInputMask = Panda.ZGame.EInputMask
      local ESource = Panda.ZGame.EIgnoreMaskSource
      local EIgnoreType = Panda.ZGame.EIgnoreType
      if EInputMask and ESource then
        local masks = { "Move", "Rush", "ClimbRush", "Jump", "Glide", "Interact", "NormalAttack", "Skill", "Flow", "Zoom", "Rotation", "LockTarget", "UseQuestItem", "Resonance1", "Resonance2", "Action", "Emote" }
        local sources = { "EUIView", "EUIMask", "EPhoto", "EPayWebView", "EGm", "EInteraction", "EGlide", "EFlow", "EDefault", "EUITalk", "ECutScene", "EBigSkill" }
        for _, mname in ipairs(masks) do
          local m = EInputMask[mname]
          if m ~= nil then
            for _, sname in ipairs(sources) do
              local s = ESource[sname]
              if s ~= nil then
                for _ = 1, 8 do
                  local okChk, blocked = pcall(Z.IgnoreMgr.IsInputIgnoreBySource, Z.IgnoreMgr, m, s)
                  if (not okChk) or (blocked ~= true) then break end
                  pcall(Z.IgnoreMgr.SetInputIgnore, Z.IgnoreMgr, m, false, s)
                  clearedCount = clearedCount + 1
                end
              end
            end
          end
        end
      end
      -- Nuclear clear of InputMask ignore stack when explicitly forcing Player mode outside menus/camera
      if forcePlayerMode and EIgnoreType and EIgnoreType.InputMask ~= nil and type(Z.IgnoreMgr.ClearIgnore) == "function" then
        pcall(Z.IgnoreMgr.ClearIgnore, Z.IgnoreMgr, EIgnoreType.InputMask, 0)
      end
    end)

    -- 2. Reset ZInputMapModeMgr back to EInputMode.Player (clears stuck UI / TakePhotoCommon mode!)
    pcall(function()
      if not B.interop then return end
      local mgr = B.interop.GetSingleton("Panda.ZInput.ZInputMapModeMgr")
      if not mgr then return end
      local eUi = B.interop.EnumValue("Panda.ZInput.EInputMode", "UI")
      local ePhoto = B.interop.EnumValue("Panda.ZInput.EInputMode", "TakePhotoCommon")
      local eExpr = B.interop.EnumValue("Panda.ZInput.EInputMode", "Expression")
      local ePlayer = B.interop.EnumValue("Panda.ZInput.EInputMode", "Player")
      local curMode = B.interop.GetMember(mgr, "InputMode")
      local mClear = B.interop.FindMethodByArity("Panda.ZInput.ZInputMapModeMgr", "ClearInputMode", 1)
      local mChange = B.interop.FindMethodByArity("Panda.ZInput.ZInputMapModeMgr", "ChangeInputMode", 2)
      if forcePlayerMode or curMode == eUi or curMode == ePhoto or curMode == eExpr then
        if mClear and eUi then pcall(function() mClear:Invoke(mgr, tolua.toarray({ eUi }, typeof(System.Object))) end) end
        if mClear and ePhoto then pcall(function() mClear:Invoke(mgr, tolua.toarray({ ePhoto }, typeof(System.Object))) end) end
        if mClear and eExpr then pcall(function() mClear:Invoke(mgr, tolua.toarray({ eExpr }, typeof(System.Object))) end) end
        if mChange and ePlayer then pcall(function() mChange:Invoke(mgr, tolua.toarray({ ePlayer, true }, typeof(System.Object))) end) end
      end
    end)

    -- 3. Ensure PlayerInputController.IgnoreKeyboard is false and ZInputManager input is enabled
    pcall(function()
      if not B.interop then return end
      local pic = B.interop.GetSingleton("Panda.ZInput.PlayerInputController")
      if pic then
        B.interop.SetMember(pic, "IgnoreKeyboard", false)
      end
      local im = B.interop.GetSingleton("Panda.ZInput.ZInputManager")
      if im then
        local mEn = B.interop.FindMethodByArity("Panda.ZInput.ZInputManager", "EnableInput", 2)
        if mEn then
          for _, srcName in ipairs({ "ProcessTransfer", "FadeWindow", "Loading", "StoryMessageWindow" }) do
            local s = B.interop.EnumValue("Panda.ZGame.EInputMgrEableSource", srcName)
            if s then pcall(function() mEn:Invoke(im, tolua.toarray({ true, s }, typeof(System.Object))) end) end
          end
        end
      end
    end)
  end
  return clearedCount
end

local function setStatus(msg, kind)
  S.status = tostring(msg or "")
  S.statusKind = kind or "info"
  if studioWin and studioWin.state and studioWin.state.open then
    -- Defer redraw by 1 frame if a ZInputField is currently dispatching OnDeselect/OnEndEdit
    -- so Unity EventSystem cleanly releases UI input mode before the control is destroyed!
    if isEventSystemSelecting() then
      pendingWinRender = true
    else
      clearEventSystemFocus()
      pcall(studioWin.Render)
    end
  end
end

local function trimStr(s)
  return tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function cleanUidText(s)
  local t = trimStr(s)
  local hashNum = t:match("#(%d+)")
  if hashNum then return hashNum end
  return t
end

local function nowSec()
  return tonumber(UnityEngine.Time.realtimeSinceStartup) or 0
end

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

-- ---------------------------------------------------------------------------
-- Model Placement, ECS Readiness, Visibility Pass & Camera Member Integration
-- ---------------------------------------------------------------------------

local function placeModel(model, pos, yawDeg)
  if not model or not pos then return end
  local v3 = Vector3.New(pos.x, pos.y, pos.z)
  local q = Quaternion.Euler(0, tonumber(yawDeg) or 0, 0)
  pcall(function()
    if type(model.SetAttrGoPosition) == "function" then
      model:SetAttrGoPosition(v3)
    elseif B.fnSetAttrPos then
      B.fnSetAttrPos:Invoke(model, tolua.toarray({ v3 }, typeof(System.Object)))
    end
  end)
  pcall(function()
    if type(model.SetAttrGoRotation) == "function" then
      model:SetAttrGoRotation(q)
    elseif B.fnSetAttrRot then
      B.fnSetAttrRot:Invoke(model, tolua.toarray({ q }, typeof(System.Object)))
    end
  end)
end

local function readPlayerLayerAndMask()
  local layer, ecsMask = 10, B.maskDefault or 1
  pcall(function()
    local ent = Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt
    local mdl = ent and ent.Model
    if not (mdl and B.interop) then return end
    local comp = B.interop.GetMember(mdl, "ModelGoComp")
    if comp then
      local l = B.interop.GetMember(comp, "Layer")
      if tonumber(l) and tonumber(l) >= 0 then layer = math.floor(tonumber(l)) end
      local go = B.interop.GetMember(comp, "ModelGameObject")
      if go then
        local m = B.interop.GetMember(go, "renderingLayerMask_")
        if tonumber(m) and tonumber(m) > 0 then ecsMask = math.floor(tonumber(m)) end
      end
    end
  end)
  B.playerLayer = layer
  B.playerEcsMask = ecsMask
end

local function getModelEcsUidAndGo(model)
  if not (model and B.interop) then return 0, nil end
  local uid, ecsGo = 0, nil
  pcall(function()
    local comp = B.interop.GetMember(model, "ModelGoComp")
    if not comp then return end
    local go = B.interop.GetMember(comp, "ModelGameObject")
    if not go then return end
    local u = B.interop.GetMember(go, "ECSUid")
    if tonumber(u) and tonumber(u) > 0 then
      uid = math.floor(tonumber(u))
      ecsGo = go
    end
  end)
  return uid, ecsGo
end

local function isCloneReady(model)
  local uid, ecsGo = getModelEcsUidAndGo(model)
  if uid == 0 or not ecsGo then return 0 end
  local hasVerts = false
  pcall(function()
    local mesh = nil
    if type(ecsGo.GetMesh) == "function" then
      mesh = ecsGo:GetMesh()
    elseif B.fnEcsGetMesh then
      mesh = B.fnEcsGetMesh:Invoke(ecsGo, nil)
    end
    if mesh and tonumber(mesh.vertexCount) and tonumber(mesh.vertexCount) > 0 then
      hasVerts = true
    end
  end)
  if not hasVerts then return 0 end
  local hasHip = true
  if B.fnEcsHasTransformDirect then
    local okH, res = pcall(B.fnEcsHasTransformDirect.Call, B.fnEcsHasTransformDirect, uid, "Hip_J")
    if okH then hasHip = (res == true) end
  elseif B.fnEcsHasTransform then
    local okH, res = pcall(function()
      return B.fnEcsHasTransform:Invoke(nil, tolua.toarray({ uid, "Hip_J" }, typeof(System.Object)))
    end)
    if okH then hasHip = (res == true) end
  end
  return hasHip and uid or 0
end

local function applySummonVisibility(model, uid)
  if not model then return end
  local layer = B.playerLayer or 10
  local maskDef = B.maskDefault or 1
  local maskInv = B.maskInvisible or 0
  local ecsMask = B.playerEcsMask or maskDef
  local hideWeapon = api and api.GetConfig("hide_weapon", true) ~= false

  pcall(function()
    if type(model.SetAttrGoLayer) == "function" then
      model:SetAttrGoLayer(layer)
    elseif B.fnSetAttrGoLayer then
      B.fnSetAttrGoLayer:Invoke(model, tolua.toarray({ layer }, typeof(System.Object)))
    end
  end)

  if B.fnSetRenderMaskByType then
    pcall(function()
      local targetParts = hideWeapon and B.bodyRenderMask or B.allRenderMask
      B.fnSetRenderMaskByType:Invoke(nil, tolua.toarray({ model, maskDef, targetParts }, typeof(System.Object)))
    end)
  end

  if uid and uid > 0 then
    if B.fnEcsSetLayerDirect then
      pcall(B.fnEcsSetLayerDirect.Call, B.fnEcsSetLayerDirect, uid, layer)
    elseif B.fnEcsSetLayer then
      pcall(function()
        B.fnEcsSetLayer:Invoke(nil, tolua.toarray({ uid, layer }, typeof(System.Object)))
      end)
    end
    if B.fnEcsSetMaskDirect then
      pcall(B.fnEcsSetMaskDirect.Call, B.fnEcsSetMaskDirect, uid, ecsMask)
    elseif B.fnEcsSetMask then
      pcall(function()
        B.fnEcsSetMask:Invoke(nil, tolua.toarray({ uid, ecsMask }, typeof(System.Object)))
      end)
    end
  end

  if hideWeapon and B.fnSetRenderMaskByType then
    pcall(function()
      B.fnSetRenderMaskByType:Invoke(nil, tolua.toarray({ model, maskInv, B.weaponRenderMask }, typeof(System.Object)))
    end)
  end
end

local function recycleModelSafe(model, byLua)
  if not model then return end
  pcall(function()
    if not (Z and Z.ModelManager) then return end
    if byLua and type(Z.ModelManager.RecycleModelByLua) == "function" then
      Z.ModelManager:RecycleModelByLua(model)
    elseif (not byLua) and type(Z.ModelManager.RecycleModel) == "function" then
      Z.ModelManager:RecycleModel(model)
    elseif byLua and B.fnRecycleModelByLua then
      B.fnRecycleModelByLua:Invoke(Z.ModelManager, tolua.toarray({ model }, typeof(System.Object)))
    elseif B.fnRecycleModel then
      B.fnRecycleModel:Invoke(Z.ModelManager, tolua.toarray({ model }, typeof(System.Object)))
    elseif type(Z.ModelManager.RecycleModelByLua) == "function" then
      Z.ModelManager:RecycleModelByLua(model)
    end
  end)
end

local function cloneHelperToEcs(helper)
  if not (helper and Z and Z.ModelManager) then return nil end
  if B.fnCloneModel and B.cloneLod1 ~= nil and B.cloneCreatorEcs ~= nil then
    local ok, m = pcall(function()
      return B.fnCloneModel:Invoke(
        Z.ModelManager,
        tolua.toarray({ helper, nil, nil, B.cloneLod1, false, B.cloneCreatorEcs }, typeof(System.Object))
      )
    end)
    if ok and m ~= nil then return m end
  end
  local ok2, m2 = pcall(function()
    if type(Z.ModelManager.CloneModel) == "function" and B.cloneLod1 and B.cloneCreatorEcs then
      return Z.ModelManager:CloneModel(helper, nil, nil, B.cloneLod1, false, B.cloneCreatorEcs)
    end
    return nil
  end)
  if ok2 and m2 ~= nil then return m2 end
  return nil
end

local function cloneWearListFromModel(model)
  local cloned = nil
  pcall(function()
    if not (model and Z and Z.LocalAttr and Z.LocalAttr.EWearFashion) then return end
    local attr = model:GetLuaAttr(Z.LocalAttr.EWearFashion)
    local src = attr and attr.Value
    if not src then return end
    local dst = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
    for i = 0, src.Count - 1 do
      local item = src[i]
      if item ~= nil and type(item.Clone) == "function" then
        dst:Add(item:Clone())
      else
        dst:Add(item)
      end
    end
    cloned = dst
  end)
  return cloned
end

local function fixFaceDataKeys(faceData)
  if type(faceData) ~= "table" then return nil end
  local out = {}
  for k, v in pairs(faceData) do
    if type(v) == "table" then
      local sub = {}
      for sk, sv in pairs(v) do
        local nk = tonumber(sk)
        sub[nk or sk] = sv
      end
      out[k] = sub
    else
      out[k] = v
    end
  end
  return out
end

local function dispatchCameraMemberUpdate()
  pcall(function()
    if Z and Z.EventMgr and Z.ConstValue and Z.ConstValue.CameraMember then
      Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberListUpdate)
      Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberDataUpdate)
      if Z.ConstValue.CameraMember.CameraMemberSelectChange then
        Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberSelectChange)
      end
    end
  end)
end

local function selectCameraMemberCharId(cid, member)
  pcall(function()
    local cmd = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
    if cmd then
      if type(cmd.SetSelectMemberCharId) == "function" then
        pcall(cmd.SetSelectMemberCharId, cmd, cid)
      end
      if cmd.SelectMemberCharId ~= nil then cmd.SelectMemberCharId = cid end
      if cmd.SelectMemberCharId_ ~= nil then cmd.SelectMemberCharId_ = cid end
      if cmd.selectMemberCharId_ ~= nil then cmd.selectMemberCharId_ = cid end
    end
    local vm = Z and Z.VMMgr and Z.VMMgr.GetVM("camera_member")
    if vm then
      if type(vm.SetSelectMemberCharId) == "function" then
        pcall(vm.SetSelectMemberCharId, vm, cid)
      elseif type(vm.SelectMemberData) == "function" and member then
        pcall(vm.SelectMemberData, vm, member)
      end
    end
    local appearance = package.loaded["ext.camera_hooks.player_appearance"]
    if type(appearance) == "table" and type(appearance.SetCurrentMember) == "function" and member then
      pcall(appearance.SetCurrentMember, member)
    end
  end)
  dispatchCameraMemberUpdate()
end

local function getSelectedCameraCharId()
  local selCid = 0
  pcall(function()
    local ph = package.loaded["ext.camera.play_helper"]
    local sel = ph and type(ph.ResolveSelectedCameraMember) == "function" and ph.ResolveSelectedCameraMember() or nil
    if sel then
      selCid = tonumber(sel.charId or (sel.baseData and sel.baseData.charId)) or 0
    end
    if selCid == 0 then
      local cmd = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
      if cmd and type(cmd.GetSelectMemberCharId) == "function" then
        selCid = tonumber(cmd:GetSelectMemberCharId()) or 0
      end
    end
  end)
  return selCid
end

-- Register a spawned model cleanly into Camera Mode's native `camerasys_member_data`
-- so it ALWAYS appears in the Camera Mode member bar and supports Ctrl+Click Wardrobe,
-- Alt+Click Face, Emotes (including custom emotes!), Poser, and native Camera Mode removal!
local function attachToCameraMember(rec)
  if not (rec and rec.model) then return false end
  local attached = false
  local memberRef = nil
  pcall(function()
    local cmd = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
    if not cmd then return end
    local cid = rec.charId
    local sd = rec.socialData or {
      basicData = {
        charID = cid,
        showId = rec.showId or cid,
        name = rec.name,
        level = rec.level or 1,
      },
    }

    -- Ensure SetAttrIgnoreAnimTemplate(false) so Camera Mode emotes/poses animate cleanly
    if B.fnSetAttrIgnoreAnim then
      pcall(B.fnSetAttrIgnoreAnim.Call, B.fnSetAttrIgnoreAnim, rec.model, false)
    end

    if type(cmd.MemberListData) == "table" and cmd.MemberListData[cid] == nil then
      if type(cmd.SetMemberListData) == "function" then
        cmd:SetMemberListData(cid, sd, false)
      end
    end
    if type(cmd.MemberCharIdList) == "table" then
      local foundId = false
      for _, existing in ipairs(cmd.MemberCharIdList) do
        if existing == cid then foundId = true; break end
      end
      if not foundId then
        cmd.MemberCharIdList[#cmd.MemberCharIdList + 1] = cid
      end
    end

    local member = type(cmd.MemberListData) == "table" and cmd.MemberListData[cid] or nil
    if member and member.baseData then
      member.charId = cid
      member.socialData = sd
      member.baseData.model = rec.model
      member.baseData.isSelf = false
      member.baseData.isNearby = true
      member.baseData.charId = cid
      member.baseData.socialData = sd
      member.baseData.ecsUid = rec.ecsUid
      member.baseData.isStarForgeUidSpawn = true
      if member.actionData == nil then
        member.actionData = { actionId = 0, actionPauseTime = 0 }
      end
      local clonedWear = cloneWearListFromModel(rec.model)
      if clonedWear ~= nil then
        member.baseData.originalFashionData = clonedWear
      end
      local origFace = fixFaceDataKeys(sd.faceData)
      if origFace ~= nil then
        member.baseData.originalFaceData = origFace
      end
      memberRef = member
      attached = true
    end
  end)

  if attached then
    rec.inCameraMember = true
    selectCameraMemberCharId(rec.charId, memberRef)
  end
  return attached
end

local function detachFromCameraMember(rec)
  if not rec then return end
  local cid = rec.charId
  pcall(function()
    local pcm = package.loaded["ext.camera.player_custom_move"]
    if type(pcm) == "table" and pcm.running and type(pcm.Stop) == "function" then
      pcm:Stop()
    end
  end)
  pcall(function()
    local cmd = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
    if cmd and type(cmd.MemberListData) == "table" and cmd.MemberListData[cid] ~= nil then
      -- Clear baseData.model first so RemoveMemberListData won't double-recycle our ECS clone
      if cmd.MemberListData[cid].baseData and cmd.MemberListData[cid].baseData.model == rec.model then
        cmd.MemberListData[cid].baseData.model = nil
      end
      if type(cmd.RemoveMemberListData) == "function" then
        cmd:RemoveMemberListData(cid)
      else
        cmd.MemberListData[cid] = nil
      end
      if type(cmd.MemberCharIdList) == "table" then
        for i = #cmd.MemberCharIdList, 1, -1 do
          if cmd.MemberCharIdList[i] == cid then
            table.remove(cmd.MemberCharIdList, i)
          end
        end
      end
    end
  end)
  rec.inCameraMember = false
  dispatchCameraMemberUpdate()
end

local function openOutfitForBuild(rec)
  if not (rec and rec.step == "ready" and rec.model) then
    setStatus("Wait for character to finish loading first.", "warn")
    return
  end
  if not rec.inCameraMember then attachToCameraMember(rec) end
  local cmd = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
  local member = cmd and cmd.MemberListData and cmd.MemberListData[rec.charId]
  local fashionHook = package.loaded["ext.camera_hooks.fashion_view"]
  if type(fashionHook) ~= "table" or type(fashionHook.SetCustomMode) ~= "function" then
    setStatus("Enable 'Camera Wardrobe & Try-On' in F1 -> Gameplay to edit outfits.", "warn")
    return
  end
  if studioWin and studioWin.state and studioWin.state.open then studioWin.Close() end
  local origWear = (member and member.baseData and member.baseData.originalFashionData) or cloneWearListFromModel(rec.model)
  fashionHook.SetCustomMode(rec.charId, rec.model, origWear)
  local camView = Z.UIMgr:GetView("camerasys_main_pc")
  if camView then pcall(camView.showOrHideView, camView, false) end
  Z.UIMgr:OpenView("fashion_system")
end

local function openFaceForBuild(rec)
  if not (rec and rec.step == "ready" and rec.model) then
    setStatus("Wait for character to finish loading first.", "warn")
    return
  end
  if not rec.inCameraMember then attachToCameraMember(rec) end
  local cmd = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
  local member = cmd and cmd.MemberListData and cmd.MemberListData[rec.charId]
  local faceHook = package.loaded["ext.camera_hooks.face_view"]
  if type(faceHook) ~= "table" or type(faceHook.SetCustomMode) ~= "function" then
    setStatus("Enable 'Camera Face Editor' in F1 -> Gameplay to edit faces.", "warn")
    return
  end
  if studioWin and studioWin.state and studioWin.state.open then studioWin.Close() end
  local origFace = (member and member.baseData and member.baseData.originalFaceData) or fixFaceDataKeys(rec.socialData and rec.socialData.faceData)
  local faceData = (member and member.baseData and member.baseData.editedFaceData) or origFace
  faceHook.SetCustomMode(rec.model, faceData, origFace, function(newProto)
    if member and member.baseData then member.baseData.editedFaceData = newProto end
  end)
  local camView = Z.UIMgr:GetView("camerasys_main_pc")
  if camView then pcall(camView.showOrHideView, camView, false) end
  Z.UIMgr:OpenView("face_edit")
end

local function getDefaultSpawnPos(slotIdx)
  local px, py, pz, yaw = 0, 0, 0, 0
  pcall(function()
    local ent = Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt
    if not ent then return end
    local p = ent:GetLuaAttrPos()
    if p then px, py, pz = tonumber(p.x) or 0, tonumber(p.y) or 0, tonumber(p.z) or 0 end
    if ent.Model and ent.Model.Transform then
      yaw = tonumber(ent.Model.Transform.eulerAngles.y) or 0
    end
  end)
  local idx = math.max(0, (slotIdx or 1) - 1)
  local side = (idx % 2 == 0) and 1 or -1
  local dist = 1.2 * (math.floor(idx / 2) + 1) * side
  local rad = math.rad(yaw)
  return {
    x = px + math.cos(rad) * dist,
    y = py,
    z = pz - math.sin(rad) * dist,
  }, yaw
end

-- ---------------------------------------------------------------------------
-- Remove / Clear / Click-to-Place
-- ---------------------------------------------------------------------------

local function removeBuild(rec, skipCameraDetach)
  if not rec then return end
  if S.placing and S.placing.build == rec then S.placing = nil end
  rec.step = "gone"
  if rec.model then
    pcall(function()
      local ph = package.loaded["ext.camera.play_helper"]
      if type(ph) == "table" and type(ph.StopCustomClipOnModel) == "function" then
        ph.StopCustomClipOnModel(rec.model, false, nil)
      end
    end)
  end
  if (not skipCameraDetach) and rec.inCameraMember then
    detachFromCameraMember(rec)
  else
    rec.inCameraMember = false
  end
  if rec.model then
    recycleModelSafe(rec.model, rec.isDirectHelper == true)
    rec.model = nil
  end
  if rec.helper then
    recycleModelSafe(rec.helper, true)
    rec.helper = nil
  end
  for i = #S.builds, 1, -1 do
    if S.builds[i] == rec then
      table.remove(S.builds, i)
      break
    end
  end
  if studioWin and studioWin.state and studioWin.state.open then
    pcall(studioWin.Render)
  end
end

local function clearAllBuilds(reason)
  S.placing = nil
  for i = #S.builds, 1, -1 do
    removeBuild(S.builds[i], false)
  end
  if reason then
    setStatus(reason, "info")
  end
end

-- ---------------------------------------------------------------------------
-- Stellar Search (Direct UID -> Zero Cooldown, Fallback to SearchFriend)
-- ---------------------------------------------------------------------------

local function extractMatch(cid, sd)
  local b = sd and sd.basicData or {}
  local name = tostring(b.name or ("Player #" .. tostring(cid)))
  local showId = tonumber(b.showId) or tonumber(cid) or 0
  local level = tonumber(b.level) or 0
  local className = ""
  pcall(function()
    local pid = sd and sd.professionData and sd.professionData.professionId
    if pid then
      local tbl = Z.TableMgr.GetTable("ProfessionSystemTableMgr")
      local row = tbl and tbl.GetRow(pid, true)
      if row and row.Name then className = tostring(row.Name) end
    end
  end)
  return {
    charId = tonumber(cid) or 0,
    showId = showId,
    name = name,
    level = level,
    className = className,
    socialData = sd,
  }
end

local function startSpawn(charId, displayName, startPlacing, cachedSd)
  bindOnce()
  if not api.IsWorldReady() then
    setStatus("Enter the world first.", "warn")
    return false
  end
  local cid = tonumber(charId)
  if not cid or cid <= 0 then
    setStatus("Invalid character ID.", "err")
    return false
  end
  if #S.builds >= 20 then
    setStatus("Spawn limit reached (20). Remove one first.", "warn")
    return false
  end

  -- Replace any existing spawn for the same charId cleanly so Camera Mode member list stays 1:1
  for i = #S.builds, 1, -1 do
    if S.builds[i].charId == cid then
      removeBuild(S.builds[i], false)
    end
  end

  readPlayerLayerAndMask()
  local pos, yaw = getDefaultSpawnPos(#S.builds + 1)
  local inCam = isCameraSessionActive()
  if inCam then S.wasInCamera = true end

  local rec = {
    id = S.nextBuildId,
    charId = cid,
    showId = cid,
    name = tostring(displayName or ("UID " .. string.format("%.0f", cid))),
    level = 1,
    step = "fetch",
    pos = pos,
    yaw = yaw,
    startPlacing = startPlacing == true,
    spawnedInCamera = inCam,
    inCameraMember = false,
    isDirectHelper = false,
    startedAt = nowSec(),
    deadline = nowSec() + 15.0,
    helper = nil,
    model = nil,
    ecsUid = 0,
    socialData = nil,
    fetchDone = false,
    fetchErr = nil,
  }
  S.nextBuildId = S.nextBuildId + 1
  S.builds[#S.builds + 1] = rec
  S.tab = "spawned"
  setStatus("Fetching full appearance for " .. rec.name .. "...", "info")

  api.RunCoro(function()
    local cs = Z.CancelSource.Rent()
    local sd = Z.VMMgr.GetVM("social").AsyncGetSocialData(0, cid, cs:CreateToken())
    cs:Recycle()
    if rec.step == "gone" then return end
    if not sd then
      if cachedSd then
        sd = cachedSd
      else
        rec.fetchErr = "Server returned no social data for " .. string.format("%.0f", cid)
        rec.fetchDone = true
        return
      end
    end
    rec.socialData = sd
    if sd.basicData then
      if sd.basicData.name and tostring(sd.basicData.name) ~= "" then
        rec.name = tostring(sd.basicData.name)
      end
      if tonumber(sd.basicData.showId) and tonumber(sd.basicData.showId) > 0 then
        rec.showId = tonumber(sd.basicData.showId)
      end
      if tonumber(sd.basicData.level) then
        rec.level = tonumber(sd.basicData.level)
      end
    end
    local helper = Z.ModelManager:GenModelByLuaSocialData(sd)
    if not helper then
      rec.fetchErr = "GenModelByLuaSocialData returned nil"
      rec.fetchDone = true
      return
    end
    if rec.step == "gone" then
      recycleModelSafe(helper, true)
      return
    end
    rec.helper = helper
    rec.fetchDone = true
  end)

  return true
end

local function searchByName(query, autoSpawnFirst, startPlacing)
  local now = nowSec()
  local data = Z.DataMgr and Z.DataMgr.Get("friend_main_data")
  local nextAt = S.searchNextAt or 0
  pcall(function()
    if data and type(data.GetLastSearchTime) == "function" then
      local g = tonumber(data:GetLastSearchTime()) or 0
      if g > nextAt then nextAt = g end
    end
  end)
  if nextAt > now then
    S.searchBusy = false
    setStatus(string.format("Name search cooldown: wait %.0fs (numeric UIDs have no cooldown).", math.ceil(nextAt - now)), "warn")
    return
  end

  local cd = tonumber(Z.Global and Z.Global.Chat_RECFriendsListRefreshCD) or 10
  S.searchNextAt = now + cd
  pcall(function() if data and type(data.SetLastSearchTime) == "function" then data:SetLastSearchTime(now + cd) end end)

  api.RunCoro(function()
    local cs = Z.CancelSource.Rent()
    local ret = Z.VMMgr.GetVM("friends_main").SearchFriend(query, cs:CreateToken())
    cs:Recycle()
    S.searchBusy = false
    if not ret then
      setStatus("Search failed: no reply from server.", "err")
      return
    end
    if ret.errCode ~= 0 then
      setStatus("Search error code: " .. tostring(ret.errCode), "err")
      return
    end
    local matches = {}
    for _, v in ipairs(ret.data or {}) do
      if v.charId and v.charId ~= 0 then
        matches[#matches + 1] = extractMatch(v.charId, v.socialData or {})
      end
    end
    S.searchMatches = matches
    S.tab = "search"
    S.page = 1
    if #matches == 0 then
      setStatus("No players found matching '" .. query .. "'.", "warn")
      return
    end
    setStatus(string.format("Found %d match(es) for '%s'.", #matches, query), "ok")
    if autoSpawnFirst then
      local m = matches[1]
      startSpawn(m.charId, m.name, startPlacing, m.socialData)
    end
  end)
end

local function searchOrSpawnQuery(rawQuery, autoSpawn, startPlacing)
  bindOnce()
  if not api.IsWorldReady() then
    setStatus("Enter the world first.", "warn")
    return
  end
  local q = cleanUidText(rawQuery)
  if q == "" then
    setStatus("Enter a UID (Show ID) or player name first.", "warn")
    return
  end
  S.query = q
  S.searchBusy = true
  setStatus("Looking up '" .. q .. "'...", "info")

  local digits = q:match("^(%d+)$")
  local uid = digits and (#digits <= 15) and tonumber(digits) or nil
  if uid and uid > 0 and uid < 9007199254740992 then
    api.RunCoro(function()
      local cs = Z.CancelSource.Rent()
      local sd = Z.VMMgr.GetVM("social").AsyncGetSocialData(0, uid, cs:CreateToken(), true)
      cs:Recycle()
      local b = sd and sd.basicData
      if b and (tonumber(b.showId) == uid or tonumber(sd.charId) == uid) then
        local cid = (sd.charId and sd.charId ~= 0) and sd.charId or uid
        local m = extractMatch(cid, sd)
        S.searchBusy = false
        S.searchMatches = { m }
        S.tab = "search"
        S.page = 1
        setStatus(string.format("Found %s (UID %.0f · Lv %d).", m.name, m.showId, m.level), "ok")
        if autoSpawn then
          startSpawn(m.charId, m.name, startPlacing, sd)
        end
        return
      end
      searchByName(q, autoSpawn, startPlacing)
    end)
  else
    searchByName(q, autoSpawn, startPlacing)
  end
end

local function beginPlacement(rec)
  if not (rec and rec.step == "ready" and rec.model) then
    setStatus("Wait for character to finish loading before placing.", "warn")
    return
  end
  S.placing = {
    build = rec,
    yaw = rec.yaw or 0,
    yOffset = 0,
  }
  setStatus("Placing " .. rec.name .. " — Move mouse, Scroll/Z/X rotate, Q/E height, F face cam, LMB drop, RMB/Esc cancel.", "info")
end

local function raycastGround()
  local cam = UnityEngine.Camera.main
  if not (cam and B.fnGetMousePos) then return nil end
  local okM, mp = pcall(B.fnGetMousePos.Call, B.fnGetMousePos)
  if not (okM and mp) then return nil end
  local okR, ray = pcall(function() return cam:ScreenPointToRay(mp) end)
  if not (okR and ray) then return nil end

  if B.physxDefaultScene and B.physxRaycast and B.physxHit and B.physxHitPoint then
    local okP, pt = pcall(function()
      local scene = B.physxDefaultScene:Call()
      if not scene then return nil end
      local hit = B.physxRaycast:Call(scene, ray.origin, ray.direction, -1, 150.0, B.physxHit)
      if hit then return B.physxHitPoint:Get(B.physxHit) end
      return nil
    end)
    if okP and pt and pt.x ~= nil then
      return { x = tonumber(pt.x), y = tonumber(pt.y), z = tonumber(pt.z) }
    end
  end

  local py = 0
  pcall(function()
    local p = Z.EntityMgr.PlayerEnt:GetLuaAttrPos()
    if p then py = tonumber(p.y) or 0 end
  end)
  local dy = tonumber(ray.direction.y) or 0
  if math.abs(dy) > 1e-4 then
    local t = (py - (tonumber(ray.origin.y) or 0)) / dy
    if t > 0.2 and t < 150 then
      return {
        x = (tonumber(ray.origin.x) or 0) + (tonumber(ray.direction.x) or 0) * t,
        y = py,
        z = (tonumber(ray.origin.z) or 0) + (tonumber(ray.direction.z) or 0) * t,
      }
    end
  end
  return nil
end

-- ---------------------------------------------------------------------------
-- Per-Frame Poller: Build State Machine + Camera Exit Unload + Sync Member List
-- ---------------------------------------------------------------------------

local lastCamPollAt = 0

local function pollBuilds(now)
  -- Fast idle exit: when 0 characters are spawned and not in Camera Mode, check only every 0.5s (0 bridge calls/frame!)
  if #S.builds == 0 and (not S.wasInCamera) then
    if (now - lastCamPollAt) < 0.5 then return end
    lastCamPollAt = now
  end

  -- 1. Detect Camera Mode exit -> automatically unload ALL spawned players & restore gameplay inputs!
  local camActive = isCameraSessionActive()
  if camActive then
    S.wasInCamera = true
  elseif S.wasInCamera then
    S.wasInCamera = false
    if studioWin and studioWin.state and studioWin.state.open then
      clearEventSystemFocus()
      pcall(studioWin.Close)
    end
    if #S.builds > 0 then
      clearAllBuilds("Exited Camera Mode — unloaded all spawned players.")
    end
    restoreGameplayInput(true)
    return
  end

  -- 2. Advance pending builds
  for i = #S.builds, 1, -1 do
    local rec = S.builds[i]
    if rec.step == "fetch" then
      if rec.fetchDone then
        if rec.fetchErr or not rec.helper then
          local err = rec.fetchErr or "Failed to generate model"
          removeBuild(rec, false)
          setStatus("Spawn failed (" .. rec.name .. "): " .. tostring(err), "err")
        else
          placeModel(rec.helper, rec.pos, rec.yaw)
          rec.step = "helper"
          rec.deadline = now + 15.0
          setStatus("Loading look model for " .. rec.name .. "...", "info")
        end
      elseif now > rec.deadline then
        removeBuild(rec, false)
        setStatus("Timed out fetching social data for " .. rec.name .. ".", "err")
      end
    elseif rec.step == "helper" then
      local loadErr = B.interop and B.interop.GetMember(rec.helper, "LoadErr") == true
      local loaded = B.interop and B.interop.GetMember(rec.helper, "Loaded") == true
      if loadErr then
        removeBuild(rec, false)
        setStatus("Look model LoadErr for " .. rec.name .. ".", "err")
      elseif loaded then
        local clone = cloneHelperToEcs(rec.helper)
        if not clone then
          rec.model = rec.helper
          rec.helper = nil
          rec.isDirectHelper = true
          rec.ecsUid = getModelEcsUidAndGo(rec.model)
          placeModel(rec.model, rec.pos, rec.yaw)
          applySummonVisibility(rec.model, rec.ecsUid)
          rec.step = "ready"
          if isInCameraMode() then attachToCameraMember(rec) end
          setStatus("Spawned " .. rec.name .. " (added to Camera Mode).", "ok")
          if rec.startPlacing then beginPlacement(rec) end
        else
          rec.model = clone
          placeModel(rec.model, rec.pos, rec.yaw)
          rec.step = "clone"
          rec.deadline = now + 15.0
          setStatus("Building ECS twin for " .. rec.name .. "...", "info")
        end
      elseif now > rec.deadline then
        removeBuild(rec, false)
        setStatus("Timed out loading look model for " .. rec.name .. ".", "err")
      end
    elseif rec.step == "clone" then
      local uid = isCloneReady(rec.model)
      if uid > 0 then
        rec.ecsUid = uid
        if rec.helper then
          recycleModelSafe(rec.helper, true)
          rec.helper = nil
        end
        placeModel(rec.model, rec.pos, rec.yaw)
        applySummonVisibility(rec.model, rec.ecsUid)
        rec.step = "ready"
        local camAdded = false
        if isInCameraMode() then
          camAdded = attachToCameraMember(rec)
        end
        local ms = math.floor((now - rec.startedAt) * 1000)
        setStatus(string.format("Spawned %s (%d ms)%s — Ctrl+Click Outfit / Alt+Click Face.",
          rec.name, ms, camAdded and " · Added to Camera" or ""), "ok")
        if rec.startPlacing then beginPlacement(rec) end
      elseif now > rec.deadline then
        removeBuild(rec, false)
        setStatus("Timed out waiting for ECS rig (Hip_J) on " .. rec.name .. ".", "err")
      end
    end
  end

  -- 3. Every 0.4s: Re-assert visibility + sync Camera Mode member additions/native removals
  if #S.builds > 0 and (now - lastReassertAt) >= 0.4 then
    lastReassertAt = now
    local inCam = isInCameraMode()
    local cmd = inCam and Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data") or nil
    local reassertVis = api.GetConfig("reassert_visibility", true) ~= false

    for i = #S.builds, 1, -1 do
      local rec = S.builds[i]
      if rec.step == "ready" and rec.model then
        if reassertVis then
          applySummonVisibility(rec.model, rec.ecsUid)
        end
        if inCam and cmd and type(cmd.MemberListData) == "table" then
          if rec.inCameraMember then
            local member = cmd.MemberListData[rec.charId]
            -- If user clicked Camera Mode's native Remove button, unload our model cleanly too!
            if member == nil then
              removeBuild(rec, true)
              setStatus("Removed " .. rec.name .. " via Camera Mode.", "info")
            elseif member.baseData then
              -- Keep cross-map UID clone marked nearby & bound to our live ECS model/uid
              member.charId = rec.charId
              member.baseData.model = rec.model
              member.baseData.isSelf = false
              member.baseData.isNearby = true
              member.baseData.ecsUid = rec.ecsUid
              member.baseData.isStarForgeUidSpawn = true
              if member.actionData == nil then
                member.actionData = { actionId = 0, actionPauseTime = 0 }
              end
            end
          else
            -- If spawned right before entering Camera Mode (or MemberListData initialized late), attach now!
            attachToCameraMember(rec)
          end
        end
      end
    end
  end
end

local function tickPlacement()
  local pl = S.placing
  if not pl then return end
  local rec = pl.build
  if not (rec and rec.step == "ready" and rec.model) then
    S.placing = nil
    return
  end

  pcall(function()
    if B.fnGetScroll then
      local sc = B.fnGetScroll:Call()
      if sc and tonumber(sc.y) and math.abs(tonumber(sc.y)) > 0.01 then
        pl.yaw = (pl.yaw + tonumber(sc.y) * 12) % 360
      end
    end
  end)
  if isKeyHeld(B.kcZ) then pl.yaw = (pl.yaw - 2.5) % 360 end
  if isKeyHeld(B.kcX) then pl.yaw = (pl.yaw + 2.5) % 360 end
  if isKeyHeld(B.kcQ) then pl.yOffset = pl.yOffset - 0.03 end
  if isKeyHeld(B.kcE) then pl.yOffset = pl.yOffset + 0.03 end

  local pt = raycastGround()
  if pt then
    rec.pos = { x = pt.x, y = pt.y + pl.yOffset, z = pt.z }
  end
  if isKeyDown(B.kcF) and UnityEngine.Camera.main then
    pcall(function()
      local cp = UnityEngine.Camera.main.transform.position
      pl.yaw = math.deg(atan2Fn(tonumber(cp.x) - rec.pos.x, tonumber(cp.z) - rec.pos.z))
    end)
  end
  rec.yaw = pl.yaw
  placeModel(rec.model, rec.pos, rec.yaw)

  local lmb = B.fnGetMouseDown and select(2, pcall(B.fnGetMouseDown.Call, B.fnGetMouseDown, 0)) == true
  local rmb = B.fnGetMouseDown and select(2, pcall(B.fnGetMouseDown.Call, B.fnGetMouseDown, 1)) == true
  if lmb then
    S.placing = nil
    setStatus("Placed " .. rec.name .. ".", "ok")
  elseif rmb or isKeyDown(B.kcEsc) then
    S.placing = nil
    setStatus("Placement finished for " .. rec.name .. ".", "info")
  end
end

-- ---------------------------------------------------------------------------
-- Roster Readers (Guild / Friends & Nearby Players)
-- ---------------------------------------------------------------------------

local function getGuildAndFriends()
  local list, seen = {}, {}
  local function add(cid, showId, name, tag)
    local id = tonumber(cid)
    if not id or id <= 0 or seen[id] then return end
    seen[id] = true
    list[#list + 1] = {
      charId = id,
      showId = tonumber(showId) or id,
      name = tostring(name or ("Player #" .. string.format("%.0f", id))),
      tag = tag,
    }
  end
  pcall(function()
    local fdata = Z.DataMgr and Z.DataMgr.Get("friend_main_data")
    if fdata then
      for _, f in pairs(fdata.AllList or fdata.FriendList or {}) do
        if type(f) == "table" then
          local cid = f.CharId or f.charId or (f.SocialData and f.SocialData.charId)
          local bd = f.SocialData and f.SocialData.basicData
          add(cid, bd and bd.showId, f.Name or (bd and bd.name), "Friend")
        end
      end
    end
  end)
  pcall(function()
    local udata = Z.DataMgr and Z.DataMgr.Get("union_data")
    if udata and type(udata.MemberDict) == "table" then
      for k, m in pairs(udata.MemberDict) do
        if type(m) == "table" then
          local bd = m.socialData and m.socialData.basicData
          add(m.charId or k, bd and bd.showId, bd and bd.name or m.name, "Guild")
        end
      end
    end
  end)
  table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
  return list
end

local function getNearbyPlayers()
  local list, seen = {}, {}
  pcall(function()
    local mgr = Z and Z.EntityMgr
    if not (mgr and mgr.CharIdList) then return end
    local myCid = api.GetPlayerCharId()
    local attrName = Z.PbAttrEnum and Z.PbAttrEnum("AttrName")
    for i = 0, mgr.CharIdList.Count - 1 do
      local cid = tonumber(mgr.CharIdList[i])
      if cid and cid > 0 and cid ~= myCid and not seen[cid] then
        seen[cid] = true
        local ent = mgr:GetCharEntity(cid)
        local name = nil
        if ent and attrName then
          pcall(function()
            local a = ent:GetLuaAttr(attrName)
            if a and a.Value and tostring(a.Value) ~= "" then name = tostring(a.Value) end
          end)
        end
        list[#list + 1] = {
          charId = cid,
          showId = cid,
          name = name or ("Player #" .. string.format("%.0f", cid)),
          tag = "Nearby",
        }
      end
    end
  end)
  return list
end

-- ---------------------------------------------------------------------------
-- Floating UI Window (Alt+U)
-- ---------------------------------------------------------------------------

local function paintStudioWindow(W, root, x, y, w, h)
  local draw = W.draw
  local left = draw.Api().left
  local C_CARD   = draw.Color(0.094, 0.106, 0.135, 0.98)
  local C_CARD2  = draw.Color(0.130, 0.148, 0.190, 0.98)
  local C_BORDER = draw.Color(0.195, 0.220, 0.280, 1.00)
  local C_BLUE   = draw.Color(0.180, 0.455, 0.880, 1.00)
  local C_TEAL   = draw.Color(0.110, 0.560, 0.440, 1.00)
  local C_PURP   = draw.Color(0.420, 0.280, 0.720, 1.00)
  local C_RED    = draw.Color(0.540, 0.190, 0.210, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)
  local C_WARN   = draw.Color(0.980, 0.740, 0.340, 1.00)
  local C_ERR    = draw.Color(1.000, 0.450, 0.450, 1.00)

  local inCam = isInCameraMode()

  draw.Box(root, x, y, w, 108, C_BORDER)
  draw.Box(root, x + 1, y + 1, w - 2, 106, C_CARD)
  draw.Box(root, x + 1, y + 1, 3, 106, inCam and C_TEAL or C_WARN)

  draw.Text(root, x + 12, y + 8, w - 24, 18, "SPAWN PLAYER BY UID OR NAME (AUTO-UNLOADS ON CAMERA EXIT)", 11, C_MUTED, left)

  local inputW = w - 12 - 12 - 74
  local uidBox = draw.Input(root, x + 12, y + 30, inputW, 30, S.query or "", "Enter UID (no cooldown) or player name...", function(val)
    S.query = tostring(val or "")
  end)

  local function readQuery()
    local live = nil
    pcall(function() if uidBox and uidBox.text then live = tostring(uidBox.text) end end)
    if live and live ~= "" then S.query = live; return live end
    return S.query or ""
  end

  draw.Button(root, x + 12 + inputW + 6, y + 30, 68, 30, "Paste", function()
    pcall(function()
      local clip = UnityEngine.GUIUtility.systemCopyBuffer
      if clip and clip ~= "" then
        S.query = cleanUidText(clip)
        setStatus("Pasted: " .. S.query, "info")
      else
        setStatus("Clipboard is empty.", "warn")
      end
    end)
  end, { size = 11, background = C_CARD2, textColor = C_TEXT })

  local bw = math.floor((w - 24 - 12) / 3)
  draw.Button(root, x + 12, y + 68, bw, 30, "Search", function()
    searchOrSpawnQuery(readQuery(), false, false)
  end, { size = 11, background = C_CARD2, textColor = C_TEXT, disabled = S.searchBusy })

  draw.Button(root, x + 12 + bw + 6, y + 68, bw, 30, "Spawn Beside Me", function()
    searchOrSpawnQuery(readQuery(), true, false)
  end, { size = 11, background = C_BLUE, textColor = C_TEXT, disabled = S.searchBusy })

  draw.Button(root, x + 12 + (bw + 6) * 2, y + 68, w - 24 - (bw + 6) * 2, 30, "Spawn & Place", function()
    searchOrSpawnQuery(readQuery(), true, true)
  end, { size = 11, background = C_TEAL, textColor = C_TEXT, disabled = S.searchBusy })

  local sy = y + 114
  local sCol = (S.statusKind == "ok" and C_OK) or (S.statusKind == "warn" and C_WARN) or (S.statusKind == "err" and C_ERR) or C_MUTED
  draw.Text(root, x + 4, sy, w - 8, 24, S.status, 11, sCol, left)

  local ty = sy + 28
  local tabs = {
    { id = "spawned", label = string.format("In Scene (%d)", #S.builds) },
    { id = "search",  label = string.format("Matches (%d)", #S.searchMatches) },
    { id = "guild",   label = "Guild / Friends" },
    { id = "nearby",  label = "Nearby" },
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

  local ly = ty + 34
  local listH = math.max(140, h - (ly - y) - 40)
  draw.Box(root, x, ly, w, listH, C_BORDER)
  draw.Box(root, x + 1, ly + 1, w - 2, listH - 2, C_CARD)

  local rowH = 42
  local maxRows = math.max(1, math.floor((listH - 16) / (rowH + 4)))

  local function slice(items)
    local pages = math.max(1, math.ceil(#items / maxRows))
    S.page = math.max(1, math.min(S.page, pages))
    local first = (S.page - 1) * maxRows + 1
    local last = math.min(#items, first + maxRows - 1)
    return first, last, pages
  end

  local totalPages = 1
  if S.tab == "spawned" then
    local first, last, pages = slice(S.builds)
    totalPages = pages
    local selCid = getSelectedCameraCharId()
    if #S.builds == 0 then
      draw.Text(root, x + 14, ly + 16, w - 28, 24, "No players spawned yet. Enter a UID above or pick from Guild/Friends.", 11, C_MUTED, left)
    end
    for i = first, last do
      local rec = S.builds[i]
      local ry = ly + 8 + (i - first) * (rowH + 4)
      local isSel = (selCid ~= 0 and selCid == rec.charId)
      draw.Box(root, x + 8, ry, w - 16, rowH, C_CARD2)
      if isSel then
        draw.Box(root, x + 8, ry, 3, rowH, C_OK)
      end
      local stTxt = rec.step == "ready"
        and string.format("UID %.0f · %s", rec.showId or rec.charId, isSel and "Selected" or (rec.inCameraMember and "In Camera" or "Ready"))
        or ("Loading: " .. rec.step .. "...")
      draw.Text(root, x + 16, ry + 4, w - 332, 18, rec.name, 12, isSel and C_OK or C_TEXT, left)
      draw.Text(root, x + 16, ry + 22, w - 332, 16, stTxt, 10, rec.step == "ready" and C_OK or C_WARN, left)

      draw.Button(root, x + w - 318, ry + 7, 50, 28, isSel and "Target" or "Select", function()
        if rec.step == "ready" and rec.model then
          if not rec.inCameraMember then attachToCameraMember(rec) end
          local cmd = Z and Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
          local member = cmd and cmd.MemberListData and cmd.MemberListData[rec.charId] or nil
          selectCameraMemberCharId(rec.charId, member)
          setStatus("Selected " .. rec.name .. " for Camera emotes & poses.", "ok")
        end
      end, { size = 10, background = isSel and C_TEAL or C_CARD, textColor = C_TEXT, disabled = rec.step ~= "ready" })

      draw.Button(root, x + w - 264, ry + 7, 48, 28, "Place", function()
        beginPlacement(rec)
      end, { size = 10, background = C_TEAL, textColor = C_TEXT, disabled = rec.step ~= "ready" })

      draw.Button(root, x + w - 212, ry + 7, 50, 28, "Outfit", function()
        openOutfitForBuild(rec)
      end, { size = 10, background = C_BLUE, textColor = C_TEXT, disabled = rec.step ~= "ready" })

      draw.Button(root, x + w - 158, ry + 7, 44, 28, "Face", function()
        openFaceForBuild(rec)
      end, { size = 10, background = C_PURP, textColor = C_TEXT, disabled = rec.step ~= "ready" })

      draw.Button(root, x + w - 110, ry + 7, 44, 28, "Here", function()
        if rec.step == "ready" and rec.model then
          rec.pos, rec.yaw = getDefaultSpawnPos(1)
          placeModel(rec.model, rec.pos, rec.yaw)
          setStatus("Moved " .. rec.name .. " beside you.", "ok")
        end
      end, { size = 10, background = C_CARD, textColor = C_TEXT, disabled = rec.step ~= "ready" })

      draw.Button(root, x + w - 62, ry + 7, 48, 28, "Del", function()
        removeBuild(rec, false)
        setStatus("Removed " .. rec.name .. ".", "info")
      end, { size = 10, background = C_RED, textColor = C_TEXT })
    end
  elseif S.tab == "search" then
    local first, last, pages = slice(S.searchMatches)
    totalPages = pages
    if #S.searchMatches == 0 then
      draw.Text(root, x + 14, ly + 16, w - 28, 24, "No search results yet. Type a UID or Name above and click Search.", 11, C_MUTED, left)
    end
    for i = first, last do
      local m = S.searchMatches[i]
      local ry = ly + 8 + (i - first) * (rowH + 4)
      draw.Box(root, x + 8, ry, w - 16, rowH, C_CARD2)
      local sub = string.format("UID %.0f%s%s", m.showId, m.className ~= "" and (" · " .. m.className) or "", m.level > 0 and (" · Lv " .. m.level) or "")
      draw.Text(root, x + 16, ry + 4, w - 160, 18, m.name, 12, C_TEXT, left)
      draw.Text(root, x + 16, ry + 22, w - 160, 16, sub, 10, C_MUTED, left)

      draw.Button(root, x + w - 144, ry + 7, 64, 28, "Spawn", function()
        startSpawn(m.charId, m.name, false, m.socialData)
      end, { size = 10, background = C_BLUE, textColor = C_TEXT })
      draw.Button(root, x + w - 76, ry + 7, 62, 28, "Place", function()
        startSpawn(m.charId, m.name, true, m.socialData)
      end, { size = 10, background = C_TEAL, textColor = C_TEXT })
    end
  else
    local roster = (S.tab == "guild") and getGuildAndFriends() or getNearbyPlayers()
    local first, last, pages = slice(roster)
    totalPages = pages
    if #roster == 0 then
      draw.Text(root, x + 14, ly + 16, w - 28, 24, S.tab == "guild" and "No Guild/Friends loaded yet." or "No nearby players found.", 11, C_MUTED, left)
    end
    for i = first, last do
      local r = roster[i]
      local ry = ly + 8 + (i - first) * (rowH + 4)
      draw.Box(root, x + 8, ry, w - 16, rowH, C_CARD2)
      draw.Text(root, x + 16, ry + 4, w - 160, 18, r.name, 12, C_TEXT, left)
      draw.Text(root, x + 16, ry + 22, w - 160, 16, string.format("%s · UID %.0f", r.tag, r.showId), 10, C_MUTED, left)

      draw.Button(root, x + w - 144, ry + 7, 64, 28, "Spawn", function()
        startSpawn(r.charId, r.name, false, nil)
      end, { size = 10, background = C_BLUE, textColor = C_TEXT })
      draw.Button(root, x + w - 76, ry + 7, 62, 28, "Place", function()
        startSpawn(r.charId, r.name, true, nil)
      end, { size = 10, background = C_TEAL, textColor = C_TEXT })
    end
  end

  local fy = y + h - 32
  draw.Button(root, x, fy, 88, 28, "Clear All", function()
    clearAllBuilds("Cleared all spawned characters.")
  end, { size = 11, background = C_RED, textColor = C_TEXT, disabled = #S.builds == 0 })

  local hw = api.GetConfig("hide_weapon", true) ~= false
  draw.Button(root, x + 94, fy, 118, 28, hw and "Weapon: Hidden" or "Weapon: Shown", function()
    api.SetConfig("hide_weapon", not hw)
    for _, rec in ipairs(S.builds) do
      if rec.step == "ready" and rec.model then applySummonVisibility(rec.model, rec.ecsUid) end
    end
    W.Render()
  end, { size = 10, background = C_CARD2, textColor = C_TEXT })

  if totalPages > 1 then
    draw.Button(root, x + w - 134, fy, 62, 28, "Prev", function() S.page = S.page - 1; W.Render() end, { size = 11, disabled = S.page <= 1 })
    draw.Button(root, x + w - 66, fy, 66, 28, "Next", function() S.page = S.page + 1; W.Render() end, { size = 11, disabled = S.page >= totalPages })
  end
end

local function toggleStudioWindow()
  if not uiWindow then return "UI window library unavailable" end
  if not studioWin or (studioWin.IsDisposed and studioWin.IsDisposed()) then
    studioWin = uiWindow.New("StarForgeCameraUIDStudio", "__STARFORGE_UID_WIN_SESSION", paintStudioWindow)
    studioWin.title = "Photo UID Spawner (Camera Integrated)"
    studioWin.ResumeParentOnClose = false
    studioWin.Measure = function() return 540, 520 end
    studioWin.ResizeLimits = { min_width = 480, min_height = 420 }
  end
  if studioWin.state and studioWin.state.open then
    clearEventSystemFocus()
    studioWin.Close()
    if not isCameraSessionActive() then restoreGameplayInput(false) end
    return "Closed UID Spawner"
  else
    studioWin.Open()
    return "Opened UID Spawner"
  end
end

-- ---------------------------------------------------------------------------
-- Plugin Lifecycle
-- ---------------------------------------------------------------------------

local function onTick()
  if not B.bound then bindOnce() end
  if pendingWinRender and (not isEventSystemSelecting()) then
    pendingWinRender = false
    if studioWin and studioWin.state and studioWin.state.open then
      clearEventSystemFocus()
      pcall(studioWin.Render)
    end
  end
  local now = nowSec()
  pollBuilds(now)
  if S.placing then tickPlacement() end

  if isKeyDown(B.kcU) and (isKeyHeld(B.kcLAlt) or isKeyHeld(B.kcRAlt)) then
    pcall(toggleStudioWindow)
  end
end

local function onSceneChange()
  S.wasInCamera = false
  clearAllBuilds("Zone changed — unloaded spawned players.")
  restoreGameplayInput(false)
end

function Plugin.OnLoad(a)
  api = a
  bindOnce()
  S.wasInCamera = isCameraSessionActive()
  -- Automatically unstick gameplay inputs (Q/F) on reload if outside Camera Mode
  if not S.wasInCamera then
    restoreGameplayInput(true)
  end

  if UpdateBeat then
    pcall(function()
      tickListener = UpdateBeat:CreateListener(onTick, nil)
      UpdateBeat:AddListener(tickListener)
    end)
  end

  pcall(function()
    if Z and Z.EventMgr and Z.ConstValue and Z.ConstValue.SceneActionEvent and Z.ConstValue.SceneActionEvent.EnterScene then
      Z.EventMgr:Add(Z.ConstValue.SceneActionEvent.EnterScene, onSceneChange, nil)
      sceneEventBound = true
    end
  end)

  api.OnCleanup(function()
    clearAllBuilds(nil)
    if tickListener and UpdateBeat then
      pcall(UpdateBeat.RemoveListener, UpdateBeat, tickListener)
      tickListener = nil
    end
    if sceneEventBound and Z and Z.EventMgr and Z.ConstValue and Z.ConstValue.SceneActionEvent and Z.ConstValue.SceneActionEvent.EnterScene then
      pcall(function() Z.EventMgr:Remove(Z.ConstValue.SceneActionEvent.EnterScene, onSceneChange, nil) end)
      sceneEventBound = false
    end
    if studioWin then
      pcall(studioWin.Destroy)
      studioWin = nil
    end
  end)

  api.RegisterAction("Open UID Spawner (Alt+U)", toggleStudioWindow, "uid_studio.toggle")
  api.RegisterAction("Spawn From Clipboard UID", function()
    local clip = ""
    pcall(function() clip = tostring(UnityEngine.GUIUtility.systemCopyBuffer or "") end)
    if trimStr(clip) == "" then return "Clipboard is empty" end
    searchOrSpawnQuery(clip, true, false)
    return "Spawning UID: " .. cleanUidText(clip)
  end, "uid_studio.spawn_clip")
  api.RegisterAction("Clear All Spawned", function()
    clearAllBuilds("Cleared all spawned characters.")
    return "Cleared all spawned players"
  end, "uid_studio.clear")
  api.RegisterAction("Fix Stuck Keys (Q / F)", function()
    local n = restoreGameplayInput(true)
    return string.format("Restored Player InputMode & cleared %d stuck IgnoreMgr layer(s) (Q / F / Move)", tonumber(n) or 0)
  end, "uid_studio.fix_keys")

  api.SetStatusProvider(function()
    return string.format("In Scene: %d | %s", #S.builds, S.status)
  end)

  api.Log("Camera UID Spawner v2.1.0 loaded (Camera Mode member sync + auto-unload on exit)")
end

function Plugin.OnUnload()
  clearAllBuilds(nil)
end

return Plugin
