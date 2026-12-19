local unload = require("ext.utils.unload")
local playerCustomMove = require("ext.camera.player_custom_move")

local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")

local CamerasysTeamEditTplItem_setLookAtFreeIsOn_orig = CamerasysTeamEditTplItem.setLookAtFreeIsOn
local function CamerasysTeamEditTplItem_setLookAtFreeIsOn(self, isOn, isFace)
  CamerasysTeamEditTplItem_setLookAtFreeIsOn_orig(self, isOn, isFace)
  if isOn then
    playerCustomMove:Start(self.data_.charId, isFace and "head" or "eyes")
  else
    if playerCustomMove.targetUid == self.data_.charId then
      playerCustomMove:Start(self.data_.charId, nil)
    end
  end
end
CamerasysTeamEditTplItem.setLookAtFreeIsOn = CamerasysTeamEditTplItem_setLookAtFreeIsOn


unload.AddUnloadHook(function()
  CamerasysTeamEditTplItem.setLookAtFreeIsOn = CamerasysTeamEditTplItem_setLookAtFreeIsOn_orig
end)
