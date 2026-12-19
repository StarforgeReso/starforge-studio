local unload = require("ext.utils.unload")


local function returnTrue()
  return true
end
local CheckCondition_orig = Z.ConditionHelper.CheckCondition

local Fashion_customized_subView = require("ui.view.fashion_customized_sub_view")
local Fashion_customized_subView_OnActive_orig = Fashion_customized_subView.OnActive
local function Fashion_customized_subView_OnActive(self)
  Z.ConditionHelper.CheckCondition = returnTrue
  Fashion_customized_subView_OnActive_orig(self)
  Z.ConditionHelper.CheckCondition = CheckCondition_orig
end
Fashion_customized_subView.OnActive = Fashion_customized_subView_OnActive


unload.AddUnloadHook(function()
  Fashion_customized_subView.OnActive = Fashion_customized_subView_OnActive_orig
end)
