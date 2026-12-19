local wrapTable = require "ext.utils.wrap_table"

local ZAnimActionPlayMgr = Z.ZAnimActionPlayMgr
local function nopResetAction()
  local ZAnimActionPlayMgr_r = wrapTable.CreateWrapperTable(ZAnimActionPlayMgr)
  ZAnimActionPlayMgr_r.ResetAction = function(self)
    -- writeLog("ResetAction STUB")
  end
  Z.ZAnimActionPlayMgr = ZAnimActionPlayMgr_r
end
local function unnopResetAction()
  Z.ZAnimActionPlayMgr = ZAnimActionPlayMgr
end

return {
  NopResetAction = nopResetAction,
  UnnopResetAction = unnopResetAction,
}