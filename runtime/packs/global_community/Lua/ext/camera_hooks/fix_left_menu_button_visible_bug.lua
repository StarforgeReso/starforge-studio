local unload = require("ext.utils.unload")

local Camerasys_main_pcView = require("ui.view.camerasys_main_pc_view")
local Camerasys_main_pcView_showOrHideView_orig = Camerasys_main_pcView.showOrHideView
function Camerasys_main_pcView:showOrHideView(isShow)
  Camerasys_main_pcView_showOrHideView_orig(self, isShow)
  self.uiBinder.Ref:SetVisible(self.uiBinder.btn_sys_camera, isShow)
end

unload.AddUnloadHook(function()
  Camerasys_main_pcView.showOrHideView = Camerasys_main_pcView_showOrHideView_orig
end)
