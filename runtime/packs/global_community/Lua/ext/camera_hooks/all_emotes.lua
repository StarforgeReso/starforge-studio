local unload = require("ext.utils.unload")

-- hook Camera_menu_container_action_sub_pcView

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

local Camera_menu_container_action_sub_pcView = require("ui.view.camera_menu_container_action_sub_pc_view")
local Camera_menu_container_action_sub_pcView_initEmoteData_orig = Camera_menu_container_action_sub_pcView.initEmoteData
local function Camera_menu_container_action_sub_pcView_initEmoteData(self)
  local displayExpressionType = self.expressionData_:GetDisplayExpressionType()
  return getExpressionShowDataByType(displayExpressionType)
end
Camera_menu_container_action_sub_pcView.initEmoteData = Camera_menu_container_action_sub_pcView_initEmoteData


unload.AddUnloadHook(function()
  Camera_menu_container_action_sub_pcView.initEmoteData = Camera_menu_container_action_sub_pcView_initEmoteData_orig
end)

return {
  GetExpressionShowDataByType = getExpressionShowDataByType
}