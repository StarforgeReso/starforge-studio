local unload = require("ext.utils.unload")


local CamerasysTeamEditTplItem = require("ui.component.camerasys.camerasys_team_edit_tpl")
local CamerasysTeamEditTplItem_ensureSelectedAndExecute_orig = CamerasysTeamEditTplItem.ensureSelectedAndExecute
local function CameraMemberVM_ensureSelectedAndExecute(self, callback, forceExecute)
  CamerasysTeamEditTplItem_ensureSelectedAndExecute_orig(self, callback, true)
end
CamerasysTeamEditTplItem.ensureSelectedAndExecute = CameraMemberVM_ensureSelectedAndExecute


unload.AddUnloadHook(function()
  CamerasysTeamEditTplItem.ensureSelectedAndExecute = CamerasysTeamEditTplItem_ensureSelectedAndExecute_orig
end)
