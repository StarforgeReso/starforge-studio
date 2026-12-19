local unload = require("ext.utils.unload")


local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")

----

-- Bokura code only sets the lock button to off if we were in the lock state.
-- We add more fake lock states so we need to reset it in more cases.

local CamerasysTeamEditTplItem_setHeadLookAt_orig = CamerasysTeamEditTplItem.setHeadLookAt
local function CamerasysTeamEditTplItem_setHeadLookAt(self, type, isOn, selectMemberData)
  if type ~= E.CameraPlayerLookAtType.Lock then
    self.uiBinder.tog_face_lock:SetIsOnWithoutCallBack(false)
    self.cameraData_.HeadLock = false  -- another bugfix, not set normally
  end
  return CamerasysTeamEditTplItem_setHeadLookAt_orig(self, type, isOn, selectMemberData)
end
CamerasysTeamEditTplItem.setHeadLookAt = CamerasysTeamEditTplItem_setHeadLookAt

local CamerasysTeamEditTplItem_setEyesLookAt_orig = CamerasysTeamEditTplItem.setEyesLookAt
local function CamerasysTeamEditTplItem_setEyesLookAt(self, type, isOn, selectMemberData)
  if type ~= E.CameraPlayerLookAtType.Lock then
    self.uiBinder.tog_face_lock:SetIsOnWithoutCallBack(false)
    self.cameraData_.EyesLock = false  -- another bugfix, not set normally
  end
  return CamerasysTeamEditTplItem_setEyesLookAt_orig(self, type, isOn, selectMemberData)
end
CamerasysTeamEditTplItem.setEyesLookAt = CamerasysTeamEditTplItem_setEyesLookAt

----

local CamerasysTeamEditTplItem_onToggleFaceLock_orig = CamerasysTeamEditTplItem.onToggleFaceLock
local function CamerasysTeamEditTplItem_onToggleFaceLock(self, isOn)
  local selectMemberData = self:getCurrentMemberData()
  if not selectMemberData then
    return
  end
  local type = selectMemberData.lookAtData.headMode
  if isOn and type == E.CameraPlayerLookAtType.Default then
    self.uiBinder.tog_face_lock:SetIsOnWithoutCallBack(false) -- revert
    return -- do nothing
  end
  if type == E.CameraPlayerLookAtType.Free then
    self.cameraData_.HeadLock = isOn
    self.cameraData_.IsHeadFollow = not isOn
    self:setLookAtFreeIsOn(not isOn, true)
    return
  end
  if not isOn and type == E.CameraPlayerLookAtType.Lock then
    self.cameraData_.HeadLock = false
    self:setHeadLookAt(E.CameraPlayerLookAtType.Camera, false, selectMemberData)
    return
  end
  return CamerasysTeamEditTplItem_onToggleFaceLock_orig(self, isOn)
end
CamerasysTeamEditTplItem.onToggleFaceLock = CamerasysTeamEditTplItem_onToggleFaceLock

local CamerasysTeamEditTplItem_onToggleEyeLock_orig = CamerasysTeamEditTplItem.onToggleEyeLock
local function CamerasysTeamEditTplItem_onToggleEyeLock(self, isOn)
  local selectMemberData = self:getCurrentMemberData()
  if not selectMemberData then
    return
  end
  local type = selectMemberData.lookAtData.eyesMode
  if isOn and type == E.CameraPlayerLookAtType.Default then
    self.uiBinder.tog_eye_lock:SetIsOnWithoutCallBack(false) -- revert
    return -- do nothing
  end
  if type == E.CameraPlayerLookAtType.Free then
    self.cameraData_.EyesLock = isOn
    self.cameraData_.IsEyeFollow = not isOn
    self:setLookAtFreeIsOn(not isOn, false)
    return
  end
  if not isOn and type == E.CameraPlayerLookAtType.Lock then
    self.cameraData_.EyesLock = false
    self:setEyesLookAt(E.CameraPlayerLookAtType.Camera, false, selectMemberData)
    return
  end
  return CamerasysTeamEditTplItem_onToggleEyeLock_orig(self, isOn)
end
CamerasysTeamEditTplItem.onToggleEyeLock = CamerasysTeamEditTplItem_onToggleEyeLock


unload.AddUnloadHook(function()
  CamerasysTeamEditTplItem.setHeadLookAt = CamerasysTeamEditTplItem_setHeadLookAt_orig
  CamerasysTeamEditTplItem.setEyesLookAt = CamerasysTeamEditTplItem_setEyesLookAt_orig
  CamerasysTeamEditTplItem.onToggleFaceLock = CamerasysTeamEditTplItem_onToggleFaceLock_orig
  CamerasysTeamEditTplItem.onToggleEyeLock = CamerasysTeamEditTplItem_onToggleEyeLock_orig
end)
