local unload = require("ext.utils.unload")


local expressionData = Z.DataMgr.Get("expression_data")
local CameraMemberVM = require("ui.view_model.camera_member_vm")
local CameraMemberVM_SetActionIdForCurrentMember_orig = CameraMemberVM.SetActionIdForCurrentMember
local function CameraMemberVM_SetActionIdForCurrentMember(self, actionId)
  if expressionData:GetLogicExpressionType() == E.ExpressionType.Emote then
    return
  end
  return CameraMemberVM_SetActionIdForCurrentMember_orig(self, actionId)
end
CameraMemberVM.SetActionIdForCurrentMember = CameraMemberVM_SetActionIdForCurrentMember


unload.AddUnloadHook(function()
  CameraMemberVM.SetActionIdForCurrentMember = CameraMemberVM_SetActionIdForCurrentMember_orig
end)
