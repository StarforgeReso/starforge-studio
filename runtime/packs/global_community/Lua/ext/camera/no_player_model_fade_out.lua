local R = require 'ext.utils.reflection'
local unload = require("ext.utils.unload")

local CameraManager_disappearDistance_ = R.GetNonPublicFieldTolua(typeof('Panda.ZGame.CameraManager'), 'disappearDistance_')

local ZEntity_GetComponent = R.GetPublicMethod(typeof('Panda.ZGame.ZEntity'), 'GetComponent')
local ZEntity_GetComponent_CameraAlphaCheckComp = ZEntity_GetComponent:MakeGenericMethod(typeof('Panda.ZGame.CameraAlphaCheckComp'))

local ZComponent_set_Enabled = R.GetNonPublicMethod(typeof('Panda.ZGame.ZComponent'), 'set_Enabled')
local args_false = tolua.toarray({false}, typeof(System.Object))
local args_true = tolua.toarray({true}, typeof(System.Object))

local emptyArray = tolua.toarray({}, typeof(System.Object))

local function setEnableFadeout(ent, enabled)
  local comp = ZEntity_GetComponent_CameraAlphaCheckComp:Invoke(ent, emptyArray)
  ZComponent_set_Enabled:Invoke(comp, enabled and args_true or args_false)
  ent.Model:SetLuaAttr(Z.ModelAttr.ECameraAngleAlpha, 1)
end


local NoPlayerModelFadeout = {}
local NoPlayerModelFadeout_mt = {__index = NoPlayerModelFadeout}

function NoPlayerModelFadeout.New()
  return setmetatable({
    fadeoutEnabled = true
  }, NoPlayerModelFadeout_mt)
end

function NoPlayerModelFadeout:Start()
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
  self.savedDisappearDistance = CameraManager_disappearDistance_:Get(Z.CameraMgr)
end

function NoPlayerModelFadeout:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
  if not self.fadeoutEnabled then
    self:SetFadeoutEnabled(true)
  end
end

local EntChar = Z.PbEnum("EEntityType", "EntChar")
function NoPlayerModelFadeout:SetFadeoutEnabled(enabled)
  self.fadeoutEnabled = enabled
  CameraManager_disappearDistance_:Set(Z.CameraMgr, enabled and self.savedDisappearDistance or 0)

  local entityVM = Z.VMMgr.GetVM("entity")
  for i = 0, Z.EntityMgr.CharIdList.Count - 1 do
    local charId = Z.EntityMgr.CharIdList[i]
    local uuid = entityVM.EntIdToUuid(charId, EntChar)
    local entity = Z.EntityMgr:GetEntity(uuid)
    setEnableFadeout(entity, enabled)
  end
end

function NoPlayerModelFadeout:Update()
  if self.fadeoutEnabled == false then
    -- rescan for new players
    self:SetFadeoutEnabled(false)
  end
end

local NoPlayerModelFadeout = NoPlayerModelFadeout.New()

NoPlayerModelFadeout:Start()
NoPlayerModelFadeout:SetFadeoutEnabled(false)
unload.AddUnloadHook(function()
  NoPlayerModelFadeout:Stop()
end)

return NoPlayerModelFadeout