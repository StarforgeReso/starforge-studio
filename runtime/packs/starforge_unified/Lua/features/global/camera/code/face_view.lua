local R = require 'ext.utils.reflection'
local unload = require("ext.utils.unload")

local uiConfig = require "ui.ui_config"

local function isUseGameBg()
  return not uiConfig.face_edit.IsUnrealScene
end

local faceVM = Z.VMMgr.GetVM("face")
local function getSaveProtoData()
  local StageMgr_bak = Z.StageMgr
  Z.StageMgr = { GetIsInLogin = function() return true end }
  local protoData = faceVM.ConvertOptionDictToProtoData()
  Z.StageMgr = StageMgr_bak
  return protoData
end

local model = nil
local protoData = nil
local originalProtoData = nil
local setProtoData = nil
local function setCustomMode(targetModel, targetProtoData, targetOriginalProtoData, targetSetProtoData)
  model = targetModel
  protoData = targetProtoData
  originalProtoData = targetOriginalProtoData
  setProtoData = targetSetProtoData
  uiConfig.face_edit.ViewType = Z.UI.EType.Standalone
  uiConfig.face_edit.IsUnrealScene = false
end
local function resetCustomMode()
  model = nil
  protoData = nil
  originalProtoData = nil
  setProtoData = nil
  uiConfig.face_edit.ViewType = Z.UI.EType.Exclusive
  uiConfig.face_edit.IsUnrealScene = true
end

local Face_editView = require("ui.view.face_edit_view")

local Face_editView_CustomClose_orig = Face_editView.CustomClose
local function Face_editView_CustomClose(self)
  Face_editView_CustomClose_orig(self)
  local cameraView = Z.UIMgr:GetView("camerasys_main_pc")
  if cameraView then
    cameraView:showOrHideView(true) -- show back ui
  end
  if setProtoData then
    setProtoData(getSaveProtoData())
  end
  resetCustomMode()
end
Face_editView.CustomClose = Face_editView_CustomClose

local Face_editView_OnDestory_orig = Face_editView.OnDestory
local function Face_editView_OnDestory(self)
  if isUseGameBg() then
    return
  end
  Face_editView_OnDestory_orig(self)
end
Face_editView.OnDestory = Face_editView_OnDestory

local Face_editView_OnActive_orig = Face_editView.OnActive
local function Face_editView_OnActive(self)
  Face_editView_OnActive_orig(self)

  if isUseGameBg() then
    self.uiBinder.btn_finish.gameObject:SetActive(false)
  end
end
Face_editView.OnActive = Face_editView_OnActive

local Face_editView_OnDeActive_orig = Face_editView.OnDeActive
local function Face_editView_OnDeActive(self)
  Face_editView_OnDeActive_orig(self)
  if isUseGameBg() then
    self.uiBinder.btn_finish.gameObject:SetActive(true)
  end
end
Face_editView.OnDeActive = Face_editView_OnDeActive

local Face_editView_asyncChangeModelShow_orig = Face_editView.asyncChangeModelShow
local function Face_editView_asyncChangeModelShow(self, delayChangeModel)
  Face_editView_asyncChangeModelShow_orig(self, delayChangeModel)

  if isUseGameBg() then
    if self.inputMask_ then
      Z.UIMgr:SetUIViewInputIgnore(self.viewConfigKey, self.inputMask_, false)
      self.inputMask_ = nil
    end
  end
end
Face_editView.asyncChangeModelShow = Face_editView_asyncChangeModelShow

local Face_editView_initModel_orig = Face_editView.initModel
local function Face_editView_initModel(self)
  if isUseGameBg() then
    return
  end
  Face_editView_initModel_orig(self)
end
Face_editView.initModel = Face_editView_initModel

local Face_editView_refreshModelEmote_orig = Face_editView.refreshModelEmote
local function Face_editView_refreshModelEmote(self, emoteId)
  if isUseGameBg() then
    return
  end
  Face_editView_refreshModelEmote_orig(self, emoteId)
end
Face_editView.refreshModelEmote = Face_editView_refreshModelEmote

local Face_editView_playerTimeline_orig = Face_editView.playerTimeline
local function Face_editView_playerTimeline(self, timelineId, model)
  if isUseGameBg() then
    return
  end
  Face_editView_playerTimeline_orig(self, timelineId, model)
end
Face_editView.playerTimeline = Face_editView_playerTimeline

local Face_editView_changeFocus_orig = Face_editView.changeFocus
local function Face_editView_changeFocus(self, isOnHead, isFirstOpen)
  if isUseGameBg() then
    return
  end
  Face_editView_changeFocus_orig(self, isOnHead, isFirstOpen)
end
Face_editView.changeFocus = Face_editView_changeFocus

local Face_editView_onModelDrag_orig = Face_editView.onModelDrag
local function Face_editView_onModelDrag(self, eventData)
  if isUseGameBg() then
    Z.PlayerInputController:Rotation(eventData.delta)
    return
  end
  Face_editView_onModelDrag_orig(self, eventData)
end
Face_editView.onModelDrag = Face_editView_onModelDrag

local Face_editView_onFaceAttrChange_orig = Face_editView.onFaceAttrChange
local function Face_editView_onFaceAttrChange(self, attrType, ...)
  if isUseGameBg() and model ~= nil then
    if attrType == Z.ModelAttr.EModelCHairGradient then
      model:SetLuaHairGradientAttr(...)
    elseif attrType == Z.ModelAttr.EModelHairWearId then
      model:SetLuaIntAttr(attrType, ...)
    elseif attrType == Z.ModelAttr.EModelPinchHeight then
      model:SetLuaAttr(attrType, ...)
    else
      model:SetLuaAttr(attrType, ...)
    end
    return
  end
  Face_editView_onFaceAttrChange_orig(self, attrType, ...)
end
Face_editView.onFaceAttrChange = Face_editView_onFaceAttrChange

local Face_editView_initSaveCost_orig = Face_editView.initSaveCost
local function Face_editView_initSaveCost(self)
  if isUseGameBg() and model ~= nil then
    for index, node in ipairs(self.costMoney_) do
      self.uiBinder.Ref:SetVisible(node.node, false)
    end
    self.uiBinder.Ref:SetVisible(self.uiBinder.cont_money, false)
    return
  end
  Face_editView_initSaveCost_orig(self)
end
Face_editView.initSaveCost = Face_editView_initSaveCost

local Face_editView_revertFace_orig = Face_editView.revertFace
local function Face_editView_revertFace(self)
  if isUseGameBg() and originalProtoData ~= nil then
    protoData = originalProtoData
  end
  Face_editView_revertFace_orig(self)
end
Face_editView.revertFace = Face_editView_revertFace

--
local ZModel_get_ModeBuild = tolua.getmethod(typeof('Panda.ZGame.ZModel'), 'get_ModeBuild')

local faceData = Z.DataMgr.Get("face_data")
local faceVM_UpdateFaceDataByContainerData_orig = faceVM.UpdateFaceDataByContainerData
local function faceVM_UpdateFaceDataByContainerData()
  if isUseGameBg() and model ~= nil and protoData ~= nil then
    faceData.Gender = model.ModelGender:ToInt()
    faceData.BodySize = ZModel_get_ModeBuild:Call(model):ToInt()
    faceData.ModelId = model:GetLuaAttr(Z.ModelAttr.EModelID).Value
    faceData.FaceState = E.FaceDataState.Edit
    
    local templateVM = Z.VMMgr.GetVM("face_template")
    templateVM.UpdateOptionDictByModelId(faceData.ModelId, false)

    local data = {}
    for optionEnum, value in pairs(protoData.faceInfo) do
      local option = faceData.FaceOptionDict[optionEnum]
      if option then
        data[optionEnum] = option:GetLocalValue(value)
      end
    end
    for optionEnum, value in pairs(protoData.colorInfo) do
      local option = faceData.FaceOptionDict[optionEnum]
      if option then
        data[optionEnum] = option:GetLocalValue(value)
      end
    end
    faceVM.UseFashionLuaDataWithDefaultValue(data, true, false)
    return
  end
  faceVM_UpdateFaceDataByContainerData_orig()
end
faceVM.UpdateFaceDataByContainerData = faceVM_UpdateFaceDataByContainerData

unload.AddUnloadHook(function()
  Face_editView.CustomClose = Face_editView_CustomClose_orig
  Face_editView.OnActive = Face_editView_OnActive_orig
  Face_editView.OnDeActive = Face_editView_OnDeActive_orig
  Face_editView.OnDestory = Face_editView_OnDestory_orig
  Face_editView.asyncChangeModelShow = Face_editView_asyncChangeModelShow_orig
  Face_editView.initModel = Face_editView_initModel_orig
  Face_editView.refreshModelEmote = Face_editView_refreshModelEmote_orig
  Face_editView.playerTimeline = Face_editView_playerTimeline_orig
  Face_editView.changeFocus = Face_editView_changeFocus_orig
  Face_editView.onModelDrag = Face_editView_onModelDrag_orig
  Face_editView.onFaceAttrChange = Face_editView_onFaceAttrChange_orig
  Face_editView.initSaveCost = Face_editView_initSaveCost_orig
  Face_editView.revertFace = Face_editView_revertFace_orig
  faceVM.UpdateFaceDataByContainerData = faceVM_UpdateFaceDataByContainerData_orig
end)

return {
  SetCustomMode = setCustomMode,
  GetEditingModel = function() return isUseGameBg() and model or nil end,
}