local function setMovementInputBlocked(blocked)
  Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask.Move, blocked, Panda.ZGame.EIgnoreMaskSource.EPayWebView)
  Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask.Rush, blocked, Panda.ZGame.EIgnoreMaskSource.EPayWebView)
  Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask.ClimbRush, blocked, Panda.ZGame.EIgnoreMaskSource.EPayWebView)
  Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask.Jump, blocked, Panda.ZGame.EIgnoreMaskSource.EPayWebView)
end


local InputBlockHelper = {}
local InputBlockHelper_mt = {__index = InputBlockHelper}

function InputBlockHelper.New()
  return setmetatable({
    blocked = false
  }, InputBlockHelper_mt)
end

function InputBlockHelper:SetBlocked(blocked)
  if self.blocked ~= blocked then
    self.blocked = blocked
    setMovementInputBlocked(blocked)
  end
end

return {
  SetMovementInputBlocked = setMovementInputBlocked,
  InputBlockHelper = InputBlockHelper
}