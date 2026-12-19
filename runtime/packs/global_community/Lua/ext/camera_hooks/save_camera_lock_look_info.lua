local unload = require("ext.utils.unload")


local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")
local CamerasysTeamEditTplItem_setLockPos_orig = CamerasysTeamEditTplItem.setLockPos
local function CameraMemberVM_setLockPos(self, isOn, selectMemberData)
  CamerasysTeamEditTplItem_setLockPos_orig(self, isOn, selectMemberData)
  -- pretty much copied over :(
  if isOn then
    local model = selectMemberData.baseData.model
    local mainCamTrans = Z.CameraMgr.MainCamTrans
    local localPosition = Z.ModelHelper.LuaWorldPosToLocal(model, mainCamTrans.position)
    if self.cameraData_.HeadLock then
      local lookAtModel = selectMemberData.lookAtData.headMode
      if lookAtModel == E.CameraPlayerLookAtType.Camera then
        selectMemberData.lookAtData.headCurPos = localPosition
      end
    end
    if self.cameraData_.EyesLock then
      local lookAtModel = selectMemberData.lookAtData.eyesMode
      if lookAtModel == E.CameraPlayerLookAtType.Camera then
        selectMemberData.lookAtData.eyesCurPos = localPosition
      end
    end
  end
end
CamerasysTeamEditTplItem.setLockPos = CameraMemberVM_setLockPos


unload.AddUnloadHook(function()
  CamerasysTeamEditTplItem.setLockPos = CamerasysTeamEditTplItem_setLockPos_orig
end)
