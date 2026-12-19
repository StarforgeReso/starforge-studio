local unload = require("ext.utils.unload")

local Main_line_windowView = require("ui.view.main_line_window_view")
local Main_line_windowView_initComponent_orig = Main_line_windowView.initComponent
local function Main_line_windowView_initComponent(self)
  Main_line_windowView_initComponent_orig(self)
  Z.UIRoot:SetSelectedGameObject(self.btnGoto_.gameObject)
  Z.UIRoot:SetSelectedGameObject(self.inputSearch_.gameObject)
end
Main_line_windowView.initComponent = Main_line_windowView_initComponent


unload.AddUnloadHook(function()
  Main_line_windowView.initComponent = Main_line_windowView_initComponent_orig
end)