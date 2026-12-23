local lifecycle = require("ext.utils.lifecycle")

local CUSTOM_EMOTE_MIN_ID = 99001
local CUSTOM_EMOTE_MAX_ID = 99999

local function isCustomEmoteId(id)
  local n = tonumber(id)
  return n ~= nil and n >= CUSTOM_EMOTE_MIN_ID and n <= CUSTOM_EMOTE_MAX_ID
end

-- Unlock all vanilla emotes in the Camera action picker while keeping standalone
-- additive custom emotes (99001..99999) cleanly routed to Local Dance -> Solo.
local function getExpressionShowDataByType(displayExpressionType, includeCustom)
  local tableRowDatas = Z.TableMgr.GetTable("EmoteTableMgr").GetDatas()
  local ret = {}
  for _, v in pairs(tableRowDatas) do
    if v.EmoteType == displayExpressionType and (includeCustom == true or not isCustomEmoteId(v.Id)) then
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

local function getCustomEmoteShowData()
  local mgr = Z and Z.TableMgr and Z.TableMgr.GetTable("EmoteTableMgr")
  local tableRowDatas = mgr and mgr.GetDatas and mgr.GetDatas() or nil
  local ret = {}
  if type(tableRowDatas) ~= "table" then return ret end
  for key, v in pairs(tableRowDatas) do
    local id = tonumber(v and v.Id or key)
    if isCustomEmoteId(id) then
      ret[#ret + 1] = {
        activeType = (E and E.ExpressionState and E.ExpressionState.Active) or 1,
        customEmoteId = id,
        tableData = v,
      }
    end
  end
  table.sort(ret, function(a, b)
    local sa = tonumber(a.tableData and a.tableData.SortId) or 999999
    local sb = tonumber(b.tableData and b.tableData.SortId) or 999999
    if sa ~= sb then return sa < sb end
    local na = tostring(a.tableData and a.tableData.Name or "")
    local nb = tostring(b.tableData and b.tableData.Name or "")
    if na ~= nb then return na < nb end
    return (a.customEmoteId or 0) < (b.customEmoteId or 0)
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
  return getExpressionShowDataByType(displayExpressionType, false)
end, "global all_emotes unlock (localDanceTab aware, excludes custom 99001+)")

return {
  CUSTOM_EMOTE_MIN_ID = CUSTOM_EMOTE_MIN_ID,
  CUSTOM_EMOTE_MAX_ID = CUSTOM_EMOTE_MAX_ID,
  IsCustomEmoteId = isCustomEmoteId,
  GetExpressionShowDataByType = getExpressionShowDataByType,
  GetCustomEmoteShowData = getCustomEmoteShowData,
}
