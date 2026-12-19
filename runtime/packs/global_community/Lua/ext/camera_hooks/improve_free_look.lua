local unload = require("ext.utils.unload")
local lookUtils = require("ext.camera.look_utils")

-- Hook Camerasys_main_pcView
local Camerasys_main_pcView = require("ui.view.camerasys_main_pc_view")
local Camerasys_main_pcView_coordinateTransformation_orig = Camerasys_main_pcView.coordinateTransformation
local function Camerasys_main_pcView_coordinateTransformation(self, isHead)
  local selectMemberData = self.cameraMemberVM_:GetCurrentSelectedMemberData()
  if not selectMemberData then
    return
  end
  local model = selectMemberData.baseData.model
  if not model then
    return
  end

  local position = isHead and self.uiBinder.head_trans_drag.position or self.uiBinder.eyes_trans_drag.position
  local screenPosition = Z.UIRoot.UICam:WorldToScreenPoint(position)

  local cam = Z.CameraMgr.MainCamera
  local playerPos = model:GetAttrGoPosition()
  local rot = model:GetAttrGoRotation() -- Quaternion

  -- Keep the local position
  local localPosition = lookUtils.GetHeadOrEyesCurPos(selectMemberData, isHead)
  playerPos = playerPos + rot * Vector3.forward * localPosition.z
  local origZ = localPosition.z

  -- Character forward in world (Unity supports q * v).
  local forward = rot * Vector3.right
  -- Make the plane vertical by zeroing pitch.
  local forwardH = Vector3.New(forward.x, 0, forward.z)
  if forwardH.sqrMagnitude < 1e-6 then
    local toCam = cam.transform.position - playerPos
    forwardH = Vector3.New(toCam.x, 0, toCam.z)
  end
  -- Plane normal = horizontal right.
  local planeNormal = Vector3.Cross(forwardH, Vector3.up)
  planeNormal = planeNormal.normalized

  -- Camera ray through the screen point.
  local camPos = cam.transform.position
  local pNear = cam:ScreenToWorldPoint(Vector3.New(screenPosition.x, screenPosition.y, cam.nearClipPlane or 0.01))
  local rayOrigin = camPos
  local rayDir = (pNear - camPos).normalized

  -- Ray-plane intersection at playerPos.
  local denom = Vector3.Dot(planeNormal, rayDir)
  local worldPosition
  if math.abs(denom) < 1e-6 then
    local newScreenPos = Vector3.New(screenPosition.x, screenPosition.y, Z.NumTools.Distance(camPos, playerPos))
    worldPosition = cam:ScreenToWorldPoint(newScreenPos)
  else
    local t = Vector3.Dot(planeNormal, (playerPos - rayOrigin)) / denom
    if t < 0 then
      local newScreenPos = Vector3.New(screenPosition.x, screenPosition.y, Z.NumTools.Distance(camPos, playerPos))
      worldPosition = cam:ScreenToWorldPoint(newScreenPos)
    else
      worldPosition = rayOrigin + rayDir * t
    end
  end

  local localPosition = Z.ModelHelper.LuaWorldPosToLocal(model, worldPosition)
  localPosition.z = origZ -- keep original z
  if isHead then
    selectMemberData.lookAtData.headCurPos = localPosition
  else
    selectMemberData.lookAtData.eyesCurPos = localPosition
  end
  Z.ModelHelper.SetLookAtPos(model, localPosition, isHead)
  if selectMemberData.baseData and selectMemberData.baseData.isSelf == false then
    local pauseTime = selectMemberData.actionData and selectMemberData.actionData.actionPauseTime
    if pauseTime and 0 < pauseTime then
      local epsilon = 1.0E-4
      Z.ZAnimActionPlayMgr:SetActionPersistTime(model, pauseTime + epsilon)
      Z.ZAnimActionPlayMgr:SetActionPersistTime(model, pauseTime)
    end
  end
  self:updateFaceFramePos()
end
Camerasys_main_pcView.coordinateTransformation = Camerasys_main_pcView_coordinateTransformation


unload.AddUnloadHook(function()
  Camerasys_main_pcView.coordinateTransformation = Camerasys_main_pcView_coordinateTransformation_orig
end)
