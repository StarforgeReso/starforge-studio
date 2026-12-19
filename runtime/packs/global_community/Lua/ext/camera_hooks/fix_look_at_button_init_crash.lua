local unload = require("ext.utils.unload")


local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")
local CamerasysTeamEditTplItem_initBtn_orig = CamerasysTeamEditTplItem.initBtn
local function CamerasysTeamEditTplItem_initBtn(self)
  -- .isOn = false -> :SetIsOnWithoutCallBack(false)
  self.uiBinder.tog_eye_lock:SetIsOnWithoutCallBack(false)
  self.uiBinder.tog_face_lock:SetIsOnWithoutCallBack(false)
  self:initBasicButtons()
  self:initRotationButtons()
  self:initLookAtButtons()
  self:initLookAtToggleButtons()
end
CamerasysTeamEditTplItem.initBtn = CamerasysTeamEditTplItem_initBtn


unload.AddUnloadHook(function()
  CamerasysTeamEditTplItem.initBtn = CamerasysTeamEditTplItem_initBtn_orig
end)
