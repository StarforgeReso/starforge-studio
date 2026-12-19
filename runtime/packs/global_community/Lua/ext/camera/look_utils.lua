
local function updateHeadOrEyesCurPos(member, pos, worldPos, isHead)
  local model = member.baseData.model
  if isHead then
    member.lookAtData.headCurPos = pos
  else
    member.lookAtData.eyesCurPos = pos
  end

  Z.ModelHelper.SetLookAtPos(model, pos, isHead)
  -- some bokura hack
  if member.baseData and member.baseData.isSelf == false then
    local pauseTime = member.actionData and member.actionData.actionPauseTime
    if pauseTime and 0 < pauseTime then
      local epsilon = 1.0E-4
      Z.ZAnimActionPlayMgr:SetActionPersistTime(model, pauseTime + epsilon)
      Z.ZAnimActionPlayMgr:SetActionPersistTime(model, pauseTime)
    end
  end
  local view = Z.UIMgr:GetView("camerasys_main_pc")
  if view ~= nil then
    local trans_drag = isHead and view.uiBinder.head_trans_drag or view.uiBinder.eyes_trans_drag
    trans_drag:GetChild(0):GetComponent(typeof(Panda.ZUi.ZImage)):SetColor(Color.New(1, 1, 1, 0.1))  -- bg
    trans_drag:GetChild(0):GetChild(0):GetComponent(typeof(Panda.ZUi.ZImage)):SetColor(Color.New(1, 1, 1, 0)) -- drag icon
    --view:updateFaceFramePos()
    local screenPosition = Z.CameraMgr.MainCamera:WorldToScreenPoint(worldPos)
    local _, uiPos = ZTransformUtility.ScreenPointToLocalPointInRectangle(view.uiBinder.node_drag, screenPosition, nil)
    if isHead then
      member.lookAtData.headCurUIPos = uiPos
      view.uiBinder.head_trans_drag:SetAnchorPosition(member.lookAtData.headCurUIPos.x, member.lookAtData.headCurUIPos.y)
    else
      member.lookAtData.eyesCurUIPos = uiPos
      view.uiBinder.eyes_trans_drag:SetAnchorPosition(member.lookAtData.eyesCurUIPos.x, member.lookAtData.eyesCurUIPos.y)
    end
    --view.uiBinder.Ref:SetVisible(view.uiBinder.node_drag, false)
  end
end

local function getHeadOrEyesCurPos(member, isHead)
  local localPosition
  if isHead then
    localPosition = member.lookAtData.headCurPos
  else
    localPosition = member.lookAtData.eyesCurPos
  end

  if localPosition.magnitude < 1e-6 then
    local model = member.baseData.model
    local cam = Z.CameraMgr.MainCamera
    localPosition = Z.ModelHelper.LuaWorldPosToLocal(model, cam.transform.position)
    -- localPosition = localPosition.normalized * 0.2
    localPosition.z = 0.2
  end
  return localPosition
end

return {
  GetHeadOrEyesCurPos = getHeadOrEyesCurPos,
  UpdateHeadOrEyesCurPos = updateHeadOrEyesCurPos
}