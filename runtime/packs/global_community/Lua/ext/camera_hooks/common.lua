local R = require("ext.utils.reflection")

local unload = require("ext.utils.unload")
local freeCam = require("ext.camera.free_camera")
local playerCustomMove = require("ext.camera.player_custom_move")
local attrStateObserverForExit = require("ext.camera.attr_state_observer_for_exit")
local autoDisableDash = require("ext.camera.auto_disable_dash")
local fixEmoteResetOnExit = require("ext.camera.fix_emote_reset_on_exit")
local playHelper = require("ext.camera.play_helper")
local customKeybinds = require("ext.camera.custom_keybinds")
local customInput = require("ext.camera.custom_input")
local ikHelper = require("ext.camera.ik_helper")
local boneTransformManager = require("ext.camera.bone_transform_manager")

local isUnloaded = false


local Camerasys_main_pcView = require("ui.view.camerasys_main_pc_view")

local function onCameraViewActive()
  freeCam:Start()
  attrStateObserverForExit:Start()
  autoDisableDash:OnEnterPhotoMode()
  customKeybinds:Start()
  ikHelper:Start()
  
  --playerCustomMove:Start(Z.EntityMgr.PlayerEnt.EntId, nil)
end

local function bindListenerToTplItem(tplItem)
  tplItem.uiBinder.binder_head.img_bg:ClearAll()
  tplItem.uiBinder.binder_head.img_bg:AddListener(function()
    if isUnloaded then return end
    if customInput:IsOpenFashion() and tplItem.data_.baseData.model then
      local fashionViewHook = require("ext.camera_hooks.fashion_view")
      fashionViewHook.SetCustomMode(tplItem.data_.charId, tplItem.data_.baseData.model, tplItem.data_.baseData.originalFashionData)
      
      Z.UIMgr:GetView("camerasys_main_pc"):showOrHideView(false)
      Z.UIMgr:OpenView("fashion_system")
      return
    end
    if customInput:IsOpenFace() and tplItem.data_.baseData.model then
      local faceViewHook = require("ext.camera_hooks.face_view")
      local origFaceData = tplItem.data_.baseData.originalFaceData
      local faceData = origFaceData
      if tplItem.data_.baseData.editedFaceData then
        faceData = tplItem.data_.baseData.editedFaceData
      end
      local function setProtoData(newProtoData)
        tplItem.data_.baseData.editedFaceData = newProtoData
      end
      faceViewHook.SetCustomMode(tplItem.data_.baseData.model, faceData, origFaceData, setProtoData)
      
      Z.UIMgr:GetView("camerasys_main_pc"):showOrHideView(false)
      Z.UIMgr:OpenView("face_edit")
      return
    end
    --logError(tostring(self.data_.charId))
    playerCustomMove:Start(tplItem.data_.charId, nil)
  end)
end

local Camerasys_main_pcView_OnActive_orig = Camerasys_main_pcView.OnActive
local function Camerasys_main_pcView_OnActive(self)
  Camerasys_main_pcView_OnActive_orig(self)
  --log("Camerasys_main_pcView_OnActive\n")
  onCameraViewActive()
end
Camerasys_main_pcView.OnActive = Camerasys_main_pcView_OnActive

local Camerasys_main_pcView_OnDeActive_orig = Camerasys_main_pcView.OnDeActive
local function Camerasys_main_pcView_OnDeActive(self)
  if not attrStateObserverForExit.isReset then
    fixEmoteResetOnExit.NopResetAction() -- do not reset the anim!
  end
  Camerasys_main_pcView_OnDeActive_orig(self)
  fixEmoteResetOnExit.UnnopResetAction()
  attrStateObserverForExit:DoReset()

  autoDisableDash:OnExitPhotoMode()

  --log("Camerasys_main_pcView_OnDeActive\n")
  freeCam:Stop()
  playerCustomMove:Stop()
  attrStateObserverForExit:Stop()
  customKeybinds:Stop()
  ikHelper:Stop()
  boneTransformManager:Clear()
end
Camerasys_main_pcView.OnDeActive = Camerasys_main_pcView_OnDeActive

-- hook CamerasysTeamEditTplItem
local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")

local CamerasysTeamEditTplItem_OnRefresh_orig = CamerasysTeamEditTplItem.OnRefresh
local function CamerasysTeamEditTplItem_OnRefresh(self, data)
  if self.data_ ~= nil and self.data_.tplItem == self then
    self.data_.tplItem = nil
  end

  CamerasysTeamEditTplItem_OnRefresh_orig(self, data)

  self.data_.tplItem = self
  bindListenerToTplItem(self)
end
CamerasysTeamEditTplItem.OnRefresh = CamerasysTeamEditTplItem_OnRefresh

local CamerasysTeamEditTplItem_setModelRotation_orig = CamerasysTeamEditTplItem.setModelRotation
local function CamerasysTeamEditTplItem_setModelRotation(self, isLeft)
  CamerasysTeamEditTplItem_setModelRotation_orig(self, isLeft)
  if self.data_.baseData.isSelf and playerCustomMove.savedBelongFlags ~= nil then
    local model = Z.EntityMgr.MainEnt.Model 
    local curRotation = self.cameraVM_.GetModelDefaultRotation(model)
    local rotationY = isLeft and curRotation + self.rotationStep_ or curRotation - self.rotationStep_
    local newRotation = Quaternion.Euler(Vector3.New(0, rotationY, 0))
    model:SetAttrGoRotation(newRotation)
  end
end
CamerasysTeamEditTplItem.setModelRotation = CamerasysTeamEditTplItem_setModelRotation


-- hook CameraActionItem
local CameraActionItem = require("ui.component.camerasys.camera_action_item_tpl")
local CameraActionItem_play_orig = CameraActionItem.play
local function CameraActionItem_play(self, emoteCfg)
  logError("CameraActionItem_play")
  local cameraMemberVM = Z.VMMgr.GetVM("camera_member")
  local selectedMemberData = cameraMemberVM:GetCurrentSelectedMemberData()
  if selectedMemberData == nil or selectedMemberData.baseData.isSelf then
    CameraActionItem_play_orig(self, emoteCfg)
    return
  end
  playHelper.PlayModelAction(selectedMemberData, emoteCfg)
  Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberActionIdUpdate)
end
CameraActionItem.play = CameraActionItem_play



local function OnCamRotation(x, y)
  freeCam:OnCameraRotation(x,y)
end
local function OnCamZoom(x)
  freeCam:OnCameraZoom(x)
end
DeclareGlobal('OnCamRotation', OnCamRotation)
DeclareGlobal('OnCamZoom', OnCamZoom)


if Z.UIMgr:GetView("camerasys_main_pc") ~= nil then
  onCameraViewActive()
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  for key, memberData in pairs(cameraMemberData.MemberListData) do
    if memberData.tplItem ~= nil then
      bindListenerToTplItem(memberData.tplItem)
    end
  end
end

unload.AddUnloadHook(function()
  isUnloaded = true
  Camerasys_main_pcView.OnActive = Camerasys_main_pcView_OnActive_orig
  Camerasys_main_pcView.OnDeActive = Camerasys_main_pcView_OnDeActive_orig
  CamerasysTeamEditTplItem.OnRefresh = CamerasysTeamEditTplItem_OnRefresh_orig
  CamerasysTeamEditTplItem.setModelRotation = CamerasysTeamEditTplItem_setModelRotation_orig
  CameraActionItem.play = CameraActionItem_play_orig
  freeCam:Stop()
  playerCustomMove:Stop()
  attrStateObserverForExit:Stop()
  autoDisableDash:Stop()
  customKeybinds:Stop()
  ikHelper:Stop()
  boneTransformManager:Clear()
  DeclareGlobal('OnCamRotation', function() end)
  DeclareGlobal('OnCamZoom', function() end)
  fixEmoteResetOnExit.UnnopResetAction()
end)
