local unload = require("ext.utils.unload")


local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")
local CamerasysTeamEditTplItem_refreshOtherNodeStates_orig = CamerasysTeamEditTplItem.refreshOtherNodeStates
local function CameraMemberVM_refreshOtherNodeStates(self)
  local isShow = self.data_.baseData.isActionState or self.data_.actionData.actionId > 0
  -- had to be copypasted because they used a variable that doesnt exist >.>
  local hasModel = self.data_.baseData.model ~= nil
  self:setNodeState(self.uiBinder.node_rotation, hasModel)
  self:setNodeState(self.uiBinder.node_lookAt, hasModel)
  if not isShow then
    self:refreshSliderPlay(false, true)
  end
end
CamerasysTeamEditTplItem.refreshOtherNodeStates = CameraMemberVM_refreshOtherNodeStates


unload.AddUnloadHook(function()
  CamerasysTeamEditTplItem.refreshOtherNodeStates = CamerasysTeamEditTplItem_refreshOtherNodeStates_orig
end)
