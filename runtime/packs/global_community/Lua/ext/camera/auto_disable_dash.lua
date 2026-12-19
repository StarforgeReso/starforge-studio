local keyboard = require "ext.utils.keyboard"
local KeyCode = keyboard.KeyCode

local AutoDisableDash = {}
local AutoDisableDash_mt = {__index = AutoDisableDash}

function AutoDisableDash.New()
  return setmetatable({
    isBlockingDash=false,
    isBlockingForPhotoMode=false
  }, AutoDisableDash_mt)
end

function AutoDisableDash:Start()
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
  self.isReset = false
end

function AutoDisableDash:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
  self:SetBlockDash(false)
end

function AutoDisableDash:OnEnterPhotoMode()
  self.isBlockingForPhotoMode = true
end

function AutoDisableDash:OnExitPhotoMode()
  self.isBlockingForPhotoMode = false
end

function AutoDisableDash:SetBlockDash(shouldBlock)
if self.isBlockingDash ~= shouldBlock then
    self.isBlockingDash = shouldBlock
    Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask.Rush, shouldBlock, Panda.ZGame.EIgnoreMaskSource.EPayWebView)
    Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask.ClimbRush, shouldBlock, Panda.ZGame.EIgnoreMaskSource.EPayWebView)
  end
end

function AutoDisableDash:Update()
  if self.isBlockingForPhotoMode then
    local moveType = Z.EntityMgr.PlayerEnt:GetLuaAttrVirtualMoveType()
    if moveType ~= Z.PbEnum("EMoveType", "MoveIdle") then
      self.isBlockingForPhotoMode = false
    end
  end
  local isWinKeyPressed = keyboard.GetKey(KeyCode.LeftWindows)
  self:SetBlockDash(self.isBlockingForPhotoMode or isWinKeyPressed)


--[[

  local inCombat = Z.EntityMgr.PlayerEnt:GetLuaIsInCombat()
  if not inCombat and self.wasInCombat then
    Z.EntityMgr.PlayerEnt:SetLuaAttr(Z.LocalAttr.EAutoBattleSwitch, false)
    Z.EventMgr:Dispatch(Z.ConstValue.AutoBattleChange)
    if  Z.EntityMgr.PlayerEnt ~= nil then
    Panda.ZGame.ZBattleUtils.StopPlayerAIBattle()
    end
  end
  self.wasInCombat = inCombat]]--
  --Z.LuaBridge.SetEntityRotation(Z.EntityMgr.MainEnt, Vector2.New(-10,0))
end


local instance = AutoDisableDash.New()
return instance