local lifecycle = require("ext.utils.lifecycle")

local CUSTOM_EMOTE_MIN_ID = 99001
local CUSTOM_EMOTE_MAX_ID = 99999

local function isCustomEmoteId(id)
  local n = tonumber(id)
  return n ~= nil and n >= CUSTOM_EMOTE_MIN_ID and n <= CUSTOM_EMOTE_MAX_ID
end

local function isNpcSelectedInCamera()
  local isNpc = false
  pcall(function()
    local vm = Z and Z.VMMgr and Z.VMMgr.GetVM("camera_member")
    if vm and type(vm.IsNpcSelected) == "function" then
      isNpc = vm:IsNpcSelected() == true
    end
  end)
  return isNpc
end

-- Strict filter matching BPSR's real EmoteTable schema:
--   * Excludes IsShow == "0" (74 hidden/discarded/empty-icon rows that corrupt ZLoopGridView sprites)
--   * Excludes empty Icon or empty Name
--   * Excludes Pet (<1000) & NPC Partner (2001..2xxx, 10001..10083) rows when a player is selected
--   * Verifies ActionTable row exists for Type == 1 actions
local function isValidEmoteRow(v, id, allowCustom, allowNpc)
  if type(v) ~= "table" and type(v) ~= "userdata" then return false end
  id = tonumber(id or v.Id)
  if not id or id <= 0 then return false end

  local isShow = v.IsShow
  if isShow == 0 or isShow == false or tostring(isShow or "") == "0" then return false end

  local icon = v.Icon
  if type(icon) ~= "string" or icon == "" then return false end
  local name = v.Name
  if type(name) ~= "string" or name == "" then return false end

  if isCustomEmoteId(id) then
    return allowCustom == true
  end

  if allowNpc then
    -- NPC Partner actions (10001..10083) & NPC faces (2001..2999)
    if (id >= 10001 and id <= 10999) or (id >= 2001 and id <= 2999) then
      return true
    end
  end

  -- Player face expressions (1001..1999)
  if id >= 1001 and id <= 1999 then
    return true
  end

  -- Player actions & duo (9001..9900; excludes 9901/9902 broken duplicates)
  if id >= 9001 and id <= 9900 then
    if tonumber(v.Type) == 1 then
      local hasAt = true
      pcall(function()
        local at = Z and Z.TableMgr and Z.TableMgr.GetTable("ActionTableMgr")
        if at and type(at.GetRow) == "function" then
          hasAt = (at.GetRow(id, true) ~= nil)
        end
      end)
      if not hasAt then return false end
    end
    return true
  end

  return false
end

-- Unlock all valid vanilla emotes in the Camera action picker while keeping
-- standalone additive custom emotes (99001..99999) routed to Local Dance -> Solo.
local function getExpressionShowDataByType(displayExpressionType, includeCustom)
  local tableRowDatas = Z.TableMgr.GetTable("EmoteTableMgr").GetDatas()
  local allowNpc = isNpcSelectedInCamera()
  local activeState = (E and E.ExpressionState and E.ExpressionState.Active) or 1
  local ret = {}
  for key, v in pairs(tableRowDatas) do
    local id = tonumber(v and v.Id or key)
    if v.EmoteType == displayExpressionType and isValidEmoteRow(v, id, includeCustom == true, allowNpc) then
      ret[#ret + 1] = {
        activeType = activeState,
        tableData = v,
      }
    end
  end
  table.sort(ret, function(left, right)
    local sa = tonumber(left.tableData and left.tableData.SortId) or 999999
    local sb = tonumber(right.tableData and right.tableData.SortId) or 999999
    if sa ~= sb then return sa < sb end
    return (tonumber(left.tableData.Id) or 0) < (tonumber(right.tableData.Id) or 0)
  end)
  return ret
end

local function getCustomEmoteShowData()
  local mgr = Z and Z.TableMgr and Z.TableMgr.GetTable("EmoteTableMgr")
  local tableRowDatas = mgr and mgr.GetDatas and mgr.GetDatas() or nil
  local ret = {}
  if type(tableRowDatas) ~= "table" then return ret end
  local activeState = (E and E.ExpressionState and E.ExpressionState.Active) or 1
  for key, v in pairs(tableRowDatas) do
    local id = tonumber(v and v.Id or key)
    if isCustomEmoteId(id) and isValidEmoteRow(v, id, true, false) then
      ret[#ret + 1] = {
        activeType = activeState,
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
end, "global all_emotes unlock (filtered valid player emotes, excludes custom 99001+)")

return {
  CUSTOM_EMOTE_MIN_ID = CUSTOM_EMOTE_MIN_ID,
  CUSTOM_EMOTE_MAX_ID = CUSTOM_EMOTE_MAX_ID,
  IsCustomEmoteId = isCustomEmoteId,
  IsValidEmoteRow = isValidEmoteRow,
  GetExpressionShowDataByType = getExpressionShowDataByType,
  GetCustomEmoteShowData = getCustomEmoteShowData,
}
