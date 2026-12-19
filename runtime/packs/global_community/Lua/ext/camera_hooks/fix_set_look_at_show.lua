local unload = require("ext.utils.unload")


local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")
local CamerasysTeamEditTplItem_setLookAtShow_orig = CamerasysTeamEditTplItem.setLookAtShow
local function CameraMemberVM_setLookAtShow(self)
  local headMode = self.data_.lookAtData.headMode
  if headMode == E.CameraPlayerLookAtType.Lock then
    headMode = E.CameraPlayerLookAtType.Camera
  end
  self.uiBinder.lab_face_name.text = self.cameraData_.LookAtShowText[headMode]

  local eyesMode = self.data_.lookAtData.eyesMode
  if eyesMode == E.CameraPlayerLookAtType.Lock then
    eyesMode = E.CameraPlayerLookAtType.Camera
  end
  self.uiBinder.lab_eye_name.text = self.cameraData_.LookAtShowText[eyesMode]
end
CamerasysTeamEditTplItem.setLookAtShow = CameraMemberVM_setLookAtShow


unload.AddUnloadHook(function()
  CamerasysTeamEditTplItem.setLookAtShow = CamerasysTeamEditTplItem_setLookAtShow_orig
end)
