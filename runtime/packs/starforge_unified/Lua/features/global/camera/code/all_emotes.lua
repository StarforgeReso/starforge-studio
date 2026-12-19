local lifecycle = require("ext.utils.lifecycle")

-- Unlock all emotes in the Camera action picker without interfering with
-- StarResonanceTools local dance / VMD custom tabs.
local function getExpressionShowDataByType(displayExpressionType)
  local tableRowDatas = Z.TableMgr.GetTable("EmoteTableMgr").GetDatas()
  local ret = {}
  for _, v in pairs(tableRowDatas) do
    if v.EmoteType == displayExpressionType then
      local data = {}
      data.activeType = E.ExpressionState.Active
      data.tableData = v
      table.insert(ret, data)
    end
  end
  table.sort(ret, function(left, right)
    return left.tableData.Id < right.tableData.Id
  end)
  return ret
end

local View = require("ui.view.camera_menu_container_action_sub_pc_view")
local original_init
original_init = lifecycle.InstallHook(View, "initEmoteData", function(self, ...)
  if self and self.localDanceTab_ then
    return original_init(self, ...)
  end
  local displayExpressionType = self.expressionData_:GetDisplayExpressionType()
  return getExpressionShowDataByType(displayExpressionType)
end, "global all_emotes unlock (localDanceTab aware)")

return {
  GetExpressionShowDataByType = getExpressionShowDataByType,
}
