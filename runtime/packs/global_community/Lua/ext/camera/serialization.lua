local R = require 'ext.utils.reflection'
local R_ZList = require 'ext.utils.reflection_zlist'
local cjson = require("cjson")
local tableUtils = require("ext.utils.table_utils")
local playHelper = require("ext.camera.play_helper")
local serializationModelAttr = require("ext.camera.serialization_model_attr")
local ikHelper = require("ext.camera.ik_helper")

local EntityAttrExtensions = typeof('Panda.ZGame.EntityAttrExtensions')
local F_GetAttrEmoteInfoEmoteId = tolua.getmethod(EntityAttrExtensions, 'GetAttrEmoteInfoEmoteId', typeof(Panda.ZGame.ZModel))
local F_GetAttrAnimBase = tolua.getmethod(EntityAttrExtensions, 'GetAttrAnimBase', typeof(Panda.ZGame.ZModel))
local F_SetAttrIgnoreAnimTemplate = tolua.getmethod(EntityAttrExtensions, 'SetAttrIgnoreAnimTemplate', typeof(Panda.ZGame.ZModel), typeof('System.Boolean'))

local function saveAnimBase(model)
  local animBase = F_GetAttrAnimBase:Call(model)
  local states = animBase.states

  local saveAnimStates = {}
  local saveSparams = {}
  local saveClipNames = {}
  local saveIsBlendables = {}
  local saveNormalizedTimes = {}
  for i = 0, R_ZList.Count(states) - 1 do
    table.insert(saveAnimStates, tostring(R_ZList.Get(states, i)))
  end
  for i = 0, R_ZList.Count(animBase.sparams) - 1 do
    local item = R_ZList.Get(animBase.sparams, i)
    table.insert(saveSparams, {x = item.x, y = item.y})
  end
  for i = 0, animBase.clipNames.count - 1 do
    table.insert(saveClipNames, animBase.clipNames[i])
  end
  for i = 0, R_ZList.Count(animBase.isBlendables) - 1 do
    table.insert(saveIsBlendables, R_ZList.Get(animBase.isBlendables, i))
  end
  for i = 0, animBase.normalizedTimes.count - 1 do
    table.insert(saveNormalizedTimes, animBase.normalizedTimes[i])
  end

  return {
    states = saveAnimStates,
    sparams = saveSparams,
    clipNames = saveClipNames,
    isBlendables = saveIsBlendables,
    normalizedTimes = saveNormalizedTimes,
    startTime = animBase.startTime - Panda.Util.ZTimeUtils.FrameTime,
    fadeDuration = animBase.fadeDuration,
    stayLastFrame = animBase.stayLastFrame,
    checkGender = animBase.checkGender
  }
end

local function loadAnimBase(model, savedData)
  local baseData = Z.AnimBaseData.Rent("asdf")

  baseData.startTime = math.max(savedData.startTime + Panda.Util.ZTimeUtils.FrameTime, 0)
  baseData.fadeDuration = savedData.fadeDuration
  baseData.stayLastFrame = savedData.stayLastFrame
  baseData.checkGender = savedData.checkGender

  R_ZList.Clear(baseData.states)
  R_ZList.Clear(baseData.sparams)
  R_ZList.Clear(baseData.clipNames)
  R_ZList.Clear(baseData.isBlendables)
  R_ZList.Clear(baseData.normalizedTimes)

  for _, stateStr in ipairs(savedData.states) do
    R_ZList.Add(baseData.states, Panda.ZAnim.EAnimBase[stateStr])
  end
  for _, sp in ipairs(savedData.sparams) do
    R_ZList.Add(baseData.sparams, Vector2.New(sp.x, sp.y))
  end
  for _, clipName in ipairs(savedData.clipNames) do
    baseData.clipNames:Add(clipName)
  end
  for _, isBlendable in ipairs(savedData.isBlendables) do
    R_ZList.Add(baseData.isBlendables, isBlendable)
  end
  for _, normalizedTime in ipairs(savedData.normalizedTimes) do
    baseData.normalizedTimes:Add(normalizedTime)
  end

  model:SetLuaAnimBase(baseData)
end

local function saveCameraMemberData()
  local ret = {}

  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  for key, row in pairs(cameraMemberData.MemberListData) do
    local model = row.baseData.model
    local modelData = nil
    if model ~= nil then
      local modelPosition = model:GetAttrGoPosition()
      local modelRotation = model:GetAttrGoRotation()

      local success, actionTime = pcall(model.GetLuaAttrActionInfoPassedTime, model)
      if not success then actionTime = 0 end

      modelData = {
        modelId = model:GetLuaAttr(Z.ModelAttr.EModelID).Value,
        actionId = math.floor(model:GetLuaAttrActionInfoActionId()),
        actionTime = actionTime,
        emoteFacialId = F_GetAttrEmoteInfoEmoteId:Call(model),
        position = {x=modelPosition.x, y=modelPosition.y, z=modelPosition.z},
        rotation = {x=modelRotation.x, y=modelRotation.y, z=modelRotation.z, w=modelRotation.w},
        animBase = saveAnimBase(model),
        attrs = serializationModelAttr.SaveModelAttrs(model),
        originalFashionData = serializationModelAttr.serialize_ZList_SingleWearData_impl(row.baseData.originalFashionData),
        originalFaceData = row.baseData.originalFaceData,
        editedFaceData = row.baseData.editedFaceData,
      }
    end
    
    local saveKey = key
    if row.baseData.isSelf then
      saveKey = 0
    end
    ret[saveKey] = {
      modelData = modelData,
      socialData = row.socialData,
      lookAtData = row.lookAtData,
      actionData = row.actionData
    }
  end
  return ret
end


local function getSavedMemberData(decoded, key, memberData)
  local saveKey = key
  if memberData.baseData.isSelf then
    saveKey = 0
  end
  return decoded[tostring(saveKey)]
end

local function makeVector3(tbl)
  return Vector3.New(tbl.x, tbl.y, tbl.z)
end

local function restoreLookAt(memberData, savedData)
  local model = memberData.baseData.model
  
  memberData.lookAtData.headMode = savedData.lookAtData.headMode
  memberData.lookAtData.headCurPos = makeVector3(savedData.lookAtData.headCurPos)
  memberData.lookAtData.eyesMode = savedData.lookAtData.eyesMode
  memberData.lookAtData.eyesCurPos = makeVector3(savedData.lookAtData.eyesCurPos)
  
  local tplItem = memberData.tplItem
  if memberData.lookAtData.headMode == E.CameraPlayerLookAtType.Lock or memberData.lookAtData.headMode == E.CameraPlayerLookAtType.Free then
    Z.ModelHelper.ResetLookAtIKParam(model)
    Z.ModelHelper.SetLookAtTransform(model, nil)
    model:SetLuaAttrLookAtHeadClose(false)
    Z.ModelHelper.SetLookAtPos(model, memberData.lookAtData.headCurPos, true)
    tplItem.cameraData_.IsHeadFollow = memberData.lookAtData.headMode == E.CameraPlayerLookAtType.Free
    -- Z.EventMgr:Dispatch(Z.ConstValue.Camera.SetFreeLookAt, false, true)
    tplItem:setLookAtShow()
    tplItem.uiBinder.tog_face_lock:SetIsOnWithoutCallBack(memberData.lookAtData.headMode == E.CameraPlayerLookAtType.Lock)
  elseif tplItem ~= nil then
    tplItem:setHeadLookAt(memberData.lookAtData.headMode, false, memberData)
  end

  if memberData.lookAtData.eyesMode == E.CameraPlayerLookAtType.Lock or memberData.lookAtData.eyesMode == E.CameraPlayerLookAtType.Free then
    model:SetLuaAttrLookAtEyeOpen(true)
    Z.ModelHelper.SetLookAtPos(model, memberData.lookAtData.eyesCurPos, false)
    tplItem.cameraData_.IsEyeFollow = memberData.lookAtData.eyesMode == E.CameraPlayerLookAtType.Free
    -- Z.EventMgr:Dispatch(Z.ConstValue.Camera.SetFreeLookAt, false, false)
    tplItem:setLookAtShow()
    tplItem.uiBinder.tog_eye_lock:SetIsOnWithoutCallBack(memberData.lookAtData.headMode == E.CameraPlayerLookAtType.Lock)
  elseif tplItem ~= nil then
    tplItem:setEyesLookAt(memberData.lookAtData.eyesMode, false, memberData)
  end
end

local function applyPhotoModePersistTime(decoded)
  local actionData = Z.DataMgr.Get("action_data")
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  for key, memberData in pairs(cameraMemberData.MemberListData) do
    local model = memberData.baseData.model
    local savedData = getSavedMemberData(decoded, key, memberData)
    if savedData ~= nil and savedData.modelData ~= nil and model ~= nil then
      local tplItem = memberData.tplItem

      local modelData = savedData.modelData
      if modelData.actionId ~= 0 then
        --logError("Replaying action timer "..tostring(modelData.actionId).." for member "..tostring(key))
        if tplItem ~= nil then
          --logError("tplItem exist ok")
          tplItem.isUpdateSlider_ = true
          local sumTime = actionData:GetDurationSumTime(modelData.actionId, E.ExpressionType.Action)
          tplItem.uiBinder.slider_action.value = modelData.actionTime / sumTime

          tplItem.isUpdateSlider_ = false
          tplItem:stopActionUpdateTimer()
        end

        if not memberData.baseData.isSelf then
          memberData.actionData.actionPauseTime = modelData.actionTime
        end
        model:SetLuaAttr(Z.ModelAttr.EModelAnimPersistTime, modelData.actionTime)
        Z.ZAnimActionPlayMgr:SetActionPersistTime(model, modelData.actionTime)
      end

      restoreLookAt(memberData, savedData)
    end
  end
end

local function applyPhotoModeDataDiff(decoded)
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  for key, memberData in pairs(cameraMemberData.MemberListData) do
    local model = memberData.baseData.model
    local savedData = getSavedMemberData(decoded, key, memberData)
    if savedData ~= nil and savedData.modelData ~= nil and model ~= nil then
      local modelData = savedData.modelData
      model:SetAttrGoPosition(Vector3.New(modelData.position.x, modelData.position.y, modelData.position.z))
      model:SetAttrGoRotation(Quaternion.New(modelData.rotation.x, modelData.rotation.y, modelData.rotation.z, modelData.rotation.w))

      if modelData.actionId ~= 0 then
        playHelper.PlayModelAction(memberData, {Type=E.ExpressionType.Action, Id=modelData.actionId})
      end

      local emoteId = tableUtils.ReverseFacialIdConversion(modelData.emoteFacialId)
      if emoteId ~= nil then
        playHelper.PlayModelAction(memberData, {Type=E.ExpressionType.Emote, Id=emoteId})
      end
    end
  end

  -- run the persist time update next update
  local timerHandle
  local counter = 2
  local function onNextFrame()
    counter = counter - 1
    if counter > 0 then
      return
    end
    applyPhotoModePersistTime(decoded)
    LateUpdateBeat:RemoveListener(timerHandle)
  end
  timerHandle = LateUpdateBeat:CreateListener(onNextFrame, nil)
  LateUpdateBeat:AddListener(timerHandle)
end

local F_ZModelManager_GenerateModel = tolua.getmethod(typeof(Panda.ZGame.ZModelManager), 'GenerateModel', typeof('System.Int32'), typeof('System.Boolean'), typeof('Panda.ZGame.EModelCreator'), typeof('System.Action`1[Panda.ZGame.ZModel]'), typeof('Panda.ZGame.EModelLod'), typeof('System.Boolean'))
local F_ZModelManager_GenerateModelUI = tolua.getmethod(typeof(Panda.ZGame.ZModelManager), 'GenerateModelUI', typeof('System.Int32'), typeof('System.Int32'), typeof('System.Boolean'), typeof('System.Action`1[Panda.ZGame.ZModel]'), typeof('System.Action`1[Panda.ZGame.ZModel]'), typeof('System.Action`1[System.Exception]'), typeof('System.Boolean'))

local function fixFaceData(faceData)
  if faceData == nil then 
    return nil
  end

  -- fix keys in colorInfo and faceInfo to be integers
  local fixedFaceInfo = {}
  for k, v in pairs(faceData.faceInfo) do
    fixedFaceInfo[tonumber(k)] = v
  end
  faceData.faceInfo = fixedFaceInfo

  local fixedColorInfo = {}
  for k, v in pairs(faceData.colorInfo) do
    fixedColorInfo[tonumber(k)] = v
  end
  faceData.colorInfo = fixedColorInfo
  return faceData
end
local function loadCameraMemberData(serialized)
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")

  local pendingLoads = 1
  local function onLoadComplete()
    pendingLoads = pendingLoads - 1
    if pendingLoads == 0 then
      applyPhotoModeDataDiff(serialized)
    end
  end

  local anyLoadedModels = false
  for key, savedData in pairs(serialized) do
    local key = tonumber(key)
    if key ~= 0 and cameraMemberData.MemberListData[key] == nil and savedData.modelData ~= nil and require("ext.utils.config")("camera").serialization.loadModels then
      local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
      cameraMemberData:SetMemberListData(key, savedData.socialData, false)

      cameraMemberData.MemberListData[key].baseData.originalFashionData = serializationModelAttr.deserialize_ZList_SingleWearData_impl(savedData.modelData.originalFashionData)
      cameraMemberData.MemberListData[key].baseData.originalFaceData = fixFaceData(savedData.modelData.originalFaceData)
      cameraMemberData.MemberListData[key].baseData.editedFaceData = fixFaceData(savedData.modelData.editedFaceData)

      local modelData = savedData.modelData
      
      pendingLoads = pendingLoads + 1
      F_ZModelManager_GenerateModelUI:Call(Z.ModelManager, modelData.modelId, 0, false, System.Action_Panda_ZGame_ZModel(function(model)
        F_SetAttrIgnoreAnimTemplate:Call(model, false)

        model:SetAttrGoPosition(Vector3.New(modelData.position.x, modelData.position.y, modelData.position.z))
        model:SetAttrGoRotation(Quaternion.New(modelData.rotation.x, modelData.rotation.y, modelData.rotation.z, modelData.rotation.w))
        model:SetAttrGoLayer(Panda.Utility.ZLayerUtils.LAYER_CHARACTER)

        loadAnimBase(model, savedData.modelData.animBase)
        serializationModelAttr.LoadModelAttrs(model, modelData.attrs)
      end), System.Action_Panda_ZGame_ZModel(function(model)
        cameraMemberData.MemberListData[key].baseData.model = model
        onLoadComplete()
      end), System.Action_System_Exception(function(err)
        logError("Failed to load model for camera member "..tostring(key)..": "..tostring(err))
        onLoadComplete()
      end), false)

      anyLoadedModels = true
    end
  end

  if anyLoadedModels then
    Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberListUpdate)
  end
  onLoadComplete()
end

local function saveAllCameraData()
  local ret = {}
  ret.cameraMemberData = saveCameraMemberData()
  return ret
end

local function loadAllCameraData(serialized)
  loadCameraMemberData(serialized.cameraMemberData)
end

local function saveAllCameraDataToFile(path)
  if path == nil then
    path = filedialog.showSaveDialog({
        title = "Save camera data",
        filter = "JSON file|*.json|All Files|*.*",
        defaultExt = "json"
    })
    if path == nil then return end
  end
  local data = saveAllCameraData()
  local serialized = cjson.encode(data)
  local file = io.open(path, "w+b")
  if file == nil then
    logError("Failed to open file for writing: " .. path)
    return
  end
  file:write(serialized)
  file:close()
end

local function loadAllCameraDataFromFile(path)
  if path == nil then
    path = filedialog.showLoadDialog({
        title = "Load camera data",
        filter = "JSON file|*.json|All Files|*.*",
        defaultExt = "json"
    })
    if path == nil then return end
  end
  local file = io.open(path, "r+b")
  if file == nil then
    logError("Failed to open file for reading: " .. path)
    return
  end
  local serialized = file:read("*all")
  file:close()
  local data = cjson.decode(serialized)
  loadAllCameraData(data)
end

return {
  SaveCameraMemberData = saveCameraMemberData,
  LoadCameraMemberData = loadCameraMemberData,
  SaveAllCameraData = saveAllCameraData,
  LoadAllCameraData = loadAllCameraData,
  SaveAllCameraDataToFile = saveAllCameraDataToFile,
  LoadAllCameraDataFromFile = loadAllCameraDataFromFile,
}
