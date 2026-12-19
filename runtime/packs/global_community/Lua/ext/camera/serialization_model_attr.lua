local ModelHairMatData = typeof('Panda.ZGame.ModelHairMatData')
local ModelHairMatData_ctor = tolua.getconstructor(ModelHairMatData, typeof('System.UInt32'))
local ModelHairMatData_RenderType = tolua.getfield(ModelHairMatData, 'RenderType')
local ModelHairMatData_AddColor = tolua.getfield(ModelHairMatData, 'AddColor')
local ModelHairMatData_AddColorExp = tolua.getfield(ModelHairMatData, 'AddColorExp')
local ModelHairMatData_OpenHairColorGradient = tolua.getfield(ModelHairMatData, 'OpenHairColorGradient')

local function serialize_int(x)
  return x.Value
end
local function serialize_float(x)
  return x.Value
end
local function serialize_string(x)
  return x.Value
end
local function serialize_bool(x)
  return x.Value
end
local function serialize_Vector3(attr)
  return {x=attr.Value.x, y=attr.Value.y, z=attr.Value.z}
end
local function serialize_ZList_int(attr)
  local list = attr.Value
  if list == nil then
    return {}
  end

  local ret = {}
  for i = 0, list.count - 1 do
    table.insert(ret, list[i])
  end
  return ret
end
local function serialize_ZList_Vector3(attr)
  local list = attr.Value
  if list == nil then
    return {}
  end

  local ret = {}
  for i = 0, list.count - 1 do
    local el = list[i]
    table.insert(ret, {x=el.x, y=el.y, z=el.z})
  end
  return ret
end
local function serialize_ZList_SingleWearData_impl(list)
  if list == nil then
    return {}
  end

  local ret = {}
  for i = 0, list.count - 1 do
    local el = list[i]
    local baseColorList = {}
    for j = 0, el.BaseColor.count - 1 do
      local el2 = el.BaseColor[j]
      table.insert(baseColorList, {x=el2.x, y=el2.y, z=el2.z})
    end
    local attachmentColorList = {}
    for j = 0, el.AttachmentColor.count - 1 do
      local el2 = el.AttachmentColor[j]
      table.insert(attachmentColorList, {x=el2.x, y=el2.y, z=el2.z})
    end
    table.insert(ret, {
      FashionID = el.FashionID,
      BaseColor = baseColorList,
      AttachmentColor = attachmentColorList
    })
  end
  return ret
end
local function serialize_ZList_SingleWearData(attr)
  return serialize_ZList_SingleWearData_impl(attr.Value)
end
local function serialize_ModelFaceHandleData(attr)
  local get_Value = tolua.getmethod(attr:GetType(), 'get_Value')
  local v = get_Value:Call(attr)
  return {
    OpenFlip = v.OpenFlip,
    Param = {x=v.Param.x, y=v.Param.y, z=v.Param.z, w=v.Param.w}
  }
end
local function serialize_PinchHeadData(attr)
  local get_Value = tolua.getmethod(attr:GetType(), 'get_Value')
  local v = get_Value:Call(attr)
  return {
    AdjName = v.AdjName,
    Weight = {x=v.Weight.x, y=v.Weight.y}
  }
end
local function serialize_ModelHairMatData(attr)
  local get_Value = tolua.getmethod(attr:GetType(), 'get_Value')
  local v = get_Value:Call(attr)
  local addColor = ModelHairMatData_AddColor:Get(v)
  return {
    RenderType = ModelHairMatData_RenderType:Get(v),
    AddColor = {x=addColor.x, y=addColor.y, z=addColor.z},
    AddColorExp = ModelHairMatData_AddColorExp:Get(v),
    OpenHairColorGradient = ModelHairMatData_OpenHairColorGradient:Get(v),
  }
end

local function deserialize_ZList_Vector3_impl(arr)
  local ret = ZUtil.Pool.Collections.ZList_UnityEngine_Vector3.Rent()
  for i, entry in ipairs(arr) do
    ret:Add(Vector3.New(entry.x, entry.y, entry.z))
  end
  return ret
end

local function deserialize_int(obj, attrId, val)
  obj:SetLuaIntAttr(attrId, val)
end
local function deserialize_float(obj, attrId, val)
  obj:SetLuaAttr(attrId, val)
end
local function deserialize_string(obj, attrId, val)
  obj:SetLuaAttr(attrId, val)
end
local function deserialize_bool(obj, attrId, val)
  obj:SetLuaAttr(attrId, val)
end
local function deserialize_Vector3(obj, attrId, val)
  obj:SetLuaAttr(attrId, Vector3.New(val.x, val.y, val.z))
end
local function deserialize_ZList_int(obj, attrId, val)
  local zlist = ZUtil.Pool.Collections.ZList_int.Rent()
  for i, entry in ipairs(val) do
    zlist:Add(entry)
  end
  local existingAttr = obj:GetLuaAttr(attrId)
  existingAttr:SetValue(zlist)
  zlist:Recycle()
end
local function deserialize_ZList_Vector3(obj, attrId, val)
  local zlist = deserialize_ZList_Vector3_impl(val)
  obj:SetLuaAttr(attrId, zlist)
  zlist:Recycle()
end
local function deserialize_ZList_SingleWearData_impl(val)
  local zlist = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
  for i, entry in ipairs(val) do
    local wearData = Panda.ZGame.SingleWearData.Rent()
    wearData.FashionID = entry.FashionID
    wearData.BaseColor = deserialize_ZList_Vector3_impl(entry.BaseColor)
    wearData.AttachmentColor = deserialize_ZList_Vector3_impl(entry.AttachmentColor)
    zlist:Add(wearData)
  end
  return zlist
end
local function deserialize_ZList_SingleWearData(obj, attrId, val)
  local zlist = deserialize_ZList_SingleWearData_impl(val)
  obj:SetLuaAttr(attrId, zlist)
  zlist:Recycle()
end
local function deserialize_ModelFaceHandleData(obj, attrId, val)
  local entry = Panda.ZGame.ModelFaceHandleData.New(val.OpenFlip, Vector4.New(val.Param.x, val.Param.y, val.Param.z, val.Param.w))
  obj:SetLuaAttr(attrId, entry)
end
local function deserialize_PinchHeadData(obj, attrId, val)
  local entry = Panda.ZGame.PinchHeadData.New(val.AdjName, Vector2.New(val.Weight.x, val.Weight.y))
  obj:SetLuaAttr(attrId, entry)
end
local function deserialize_ModelHairMatData(obj, attrId, val)
  if val == nil then
    return
  end
  local entry = ModelHairMatData_ctor:Call(val.RenderType)
  ModelHairMatData_AddColor:Set(entry, Vector3.New(val.AddColor.x, val.AddColor.y, val.AddColor.z))
  ModelHairMatData_AddColorExp:Set(entry, val.AddColorExp)
  ModelHairMatData_OpenHairColorGradient:Set(entry, val.OpenHairColorGradient)
  
  local existingAttr = obj:GetLuaAttr(attrId)
  tolua.getmethod(existingAttr:GetType(), 'SetValue', ModelHairMatData):Call(existingAttr, entry)
end




local saveModelAttr = {
  {Z.ModelAttr.EModelCombineType, serialize_int, deserialize_int},
  {Z.ModelAttr.EModelClothes, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelGloves, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelGloves, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelShoes, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelPants, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelNeck, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelRing, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelSocks, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelUnderWear, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHalfSuit, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelSuit, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadEars, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHead, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHair, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelFrontHair, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelBackHair, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelDullHair, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelCMountBack, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelCMountTail, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelCMountWeaponL, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelCMountWeaponR, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelCMountFishingRod, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelCMountFishingFish, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadBeard, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadBrow, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadEye, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadFace, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadMouth, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadNose, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadTexEye_d, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadTexEye_id, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadTexLash, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadTexFeature, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadTexEye_Shadow, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadTexLip, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHeadTexDecal, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelHairWearId, serialize_int, deserialize_int},
  {Z.ModelAttr.EModelFaceFeatureData, serialize_ModelFaceHandleData, deserialize_ModelFaceHandleData},
  {Z.ModelAttr.EModelFaceDecalData, serialize_ModelFaceHandleData, deserialize_ModelFaceHandleData},
  {Z.ModelAttr.EModelPinchHeight, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchShoulderWidth, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchFemaleChest, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchChestUpDown, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchArmThickness, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchArmLength, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchThighThickness, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchCalfThickness, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchAnkleThickness, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchFootThickness, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchLegLength, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchNeckLength, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchNeckThickness, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchHeadSize, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchCrotchWidth, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchCrotchFatThin, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchChestWidth, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchWaistFatThin, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchAbdomenFatThin, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchAbdomenLongLegs, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelPinchWristSize, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelAnimHeadPinchBrowAngle, serialize_PinchHeadData, deserialize_PinchHeadData},
  {Z.ModelAttr.EModelAnimHeadPinchEyeUD, serialize_PinchHeadData, deserialize_PinchHeadData},
  {Z.ModelAttr.EModelAnimHeadPinchEyeAngle, serialize_PinchHeadData, deserialize_PinchHeadData},
  {Z.ModelAttr.EModelAnimHeadPinchNoseUD, serialize_PinchHeadData, deserialize_PinchHeadData},
  {Z.ModelAttr.EModelAnimHeadPinchChinLength, serialize_PinchHeadData, deserialize_PinchHeadData},
  {Z.ModelAttr.EModelAnimHeadPinchEyeSize, serialize_PinchHeadData, deserialize_PinchHeadData},
  {Z.ModelAttr.EModelSkinColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelLEyeColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelREyeColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelLashColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelBeardColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelBrowColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelFeatureColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelEyeShadowColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelLipColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelDecalColor, serialize_Vector3, deserialize_Vector3},
  {Z.ModelAttr.EModelEarsColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelFaceWearColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelMouthWearColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelLEyeArrColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelREyeArrColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelCHairGradient, serialize_ModelHairMatData, deserialize_ModelHairMatData},
  {Z.ModelAttr.EModelClothesColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelGlovesColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelPantsColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelShoesColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelNeckColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelRingColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelSocksColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelSuitColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelHalfSuitColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelCMountHairColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelCMountHeadWearColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelCMountWeaponRColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelCMountWeaponLColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  {Z.ModelAttr.EModelCMountTailColor, serialize_ZList_Vector3, deserialize_ZList_Vector3},
  -- {Z.ModelAttr.EModelMatRaiseHeight, serialize_float, deserialize_float},
  {Z.ModelAttr.EModelBuffFashionID, serialize_ZList_int, deserialize_ZList_int},
  {Z.LocalAttr.EWearEquip, serialize_ZList_SingleWearData, deserialize_ZList_SingleWearData},
  {Z.LocalAttr.EWearFashion, serialize_ZList_SingleWearData, deserialize_ZList_SingleWearData},
  {Z.LocalAttr.EWearSetting, serialize_string, deserialize_string},
  {Z.ModelAttr.EModelAnimIKClose, serialize_bool, deserialize_bool},
  {Z.ModelAttr.EModelAnimIKType, serialize_int, deserialize_int},
}

local function saveModelAttrs(model)
  local ret = {}
  for i, saveInfo in ipairs(saveModelAttr) do
    local attr = model:GetLuaAttr(saveInfo[1])
    local status, res_or_err = xpcall(saveInfo[2], debug.traceback, attr)
    if status then
      ret[tostring(saveInfo[1])] = res_or_err
    else
      logError("Error saving model attr "..tostring(saveInfo[1])..": "..tostring(res_or_err))
    end
  end
  return ret
end

local function loadModelAttrs(model, attrs)
  for i, saveInfo in ipairs(saveModelAttr) do
    local status, err = xpcall(saveInfo[3], debug.traceback, model, saveInfo[1], attrs[tostring(saveInfo[1])])
    if not status then
      logError("Error loading model attr "..tostring(saveInfo[1])..": "..tostring(err))
    end
  end
end

return {
  SaveModelAttrs = saveModelAttrs,
  LoadModelAttrs = loadModelAttrs,

  serialize_ZList_SingleWearData_impl = serialize_ZList_SingleWearData_impl,
  deserialize_ZList_SingleWearData_impl = deserialize_ZList_SingleWearData_impl
}