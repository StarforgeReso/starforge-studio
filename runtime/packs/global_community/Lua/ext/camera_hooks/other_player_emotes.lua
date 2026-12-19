local unload = require("ext.utils.unload")

local CameraMemberVM = require("ui.view_model.camera_member_vm")
local CameraMemberVM_CheckCanPlayAction_orig = CameraMemberVM.CheckCanPlayAction
local function CameraMemberVM_CheckCanPlayAction(self)
  return true
end
CameraMemberVM.CheckCanPlayAction = CameraMemberVM_CheckCanPlayAction


local Camerasys_main_pcView = require("ui.view.camerasys_main_pc_view")
local Camerasys_main_pcView_checkMemberFirstTabState_orig = Camerasys_main_pcView.checkMemberFirstTabState
local function Camerasys_main_pcView_checkMemberFirstTabState(self)
  local isNpc = self.cameraMemberVM_:IsNpcSelected()
  if isNpc then
    return Camerasys_main_pcView_checkMemberFirstTabState_orig(self)
  else
    -- copy paste
    self.uiBinder.Ref:SetVisible(self.uiBinder.tog_partnerAction, false)
    self.uiBinder.Ref:SetVisible(self.uiBinder.tog_action, true)
    if self.cameraSystemPcFunctionType_ == E.CameraSystemFunctionType.Action or self.cameraSystemPcFunctionType_ == E.CameraSystemFunctionType.PartnerAction then
      self.uiBinder.tog_partner:SetIsOnWithoutCallBack(false)
      self.uiBinder.tog_adventurer:SetIsOnWithoutCallBack(true)
    end
    self:onMemberListTypeChanged(E.CameraMemberListType.Adventurer)
  end
end
Camerasys_main_pcView.checkMemberFirstTabState = Camerasys_main_pcView_checkMemberFirstTabState


unload.AddUnloadHook(function()
  CameraMemberVM.CheckCanPlayAction = CameraMemberVM_CheckCanPlayAction_orig
  Camerasys_main_pcView.checkMemberFirstTabState = Camerasys_main_pcView_checkMemberFirstTabState_orig
end)