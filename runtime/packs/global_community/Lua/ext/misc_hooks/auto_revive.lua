local unload = require("ext.utils.unload")

local DeadView = require("ui.view.dead_view")
local DeadView_setBtnState_orig = DeadView.setBtnState
function DeadView:setBtnState(item, state, reviveId)
  DeadView_setBtnState_orig(self, item, state, reviveId)
  if item then
    local isCountEnough = self.vm.CheckReviveCount(reviveId)
    if isCountEnough then
      local revive = Z.TableMgr.GetTable("ReviveTableMgr").GetRow(reviveId)
      if revive.Type ~= E.ReviveType.BeRevived and #revive.Consume == 0 then
        item.btn_icon.OnClickEvent:Invoke()
      end
    end
  end
end

unload.AddUnloadHook(function()
  DeadView.setBtnState = DeadView_setBtnState_orig
end)
