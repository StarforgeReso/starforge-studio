require 'ext.utils.reflection'
local tableUtils = require("ext.utils.table_utils")

local EntityAttrExtensions = typeof('Panda.ZGame.EntityAttrExtensions')
local F_GetAttrEmoteInfoEmoteId = tolua.getmethod(EntityAttrExtensions, 'GetAttrEmoteInfoEmoteId', typeof(Panda.ZGame.ZModel))

local AttrStateObserverForExit = {}
local AttrStateObserverForExit_mt = {__index = AttrStateObserverForExit}

function AttrStateObserverForExit.New()
  return setmetatable({
    isReset=false
  }, AttrStateObserverForExit_mt)
end

function AttrStateObserverForExit:Start()
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
  self.isReset = false
  self.startActionId = math.floor(Z.EntityMgr.PlayerEnt.Model:GetLuaAttrActionInfoActionId())
  self.startEmoteId = F_GetAttrEmoteInfoEmoteId:Call(Z.EntityMgr.PlayerEnt.Model)
end

function AttrStateObserverForExit:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
end
  
function AttrStateObserverForExit:Update()
  local stateId = Z.EntityMgr.PlayerEnt:GetLuaLocalAttrState()
  if stateId ~= Z.PbEnum("EActorState", "ActorStateAction") and stateId ~= Z.PbEnum("EActorState", "ActorStateInteraction") then
    self.isReset = true
  end
end

function AttrStateObserverForExit:DoReset()
  if self.isReset then
    return
  end

  local expressionData = Z.DataMgr.Get("expression_data")
  local expressionVM = Z.VMMgr.GetVM("expression")

  local curActionId = math.floor(Z.EntityMgr.PlayerEnt.Model:GetLuaAttrActionInfoActionId())
  local curEmoteId = F_GetAttrEmoteInfoEmoteId:Call(Z.EntityMgr.PlayerEnt.Model)
  if curActionId ~= self.startActionId then
    expressionData:SetLogicExpressionType(E.ExpressionType.Action)
    expressionData:SetCurPlayingId(self.startActionId)
    expressionVM.PlayAction(self.startActionId, false, true)  -- no sync server; server should have this action set
  end
  if curEmoteId ~= self.startEmoteId then
    local cfgId = tableUtils.ReverseFacialIdConversion(self.startEmoteId)
    -- logError(tostring(self.startEmoteId).."\n")
    if not cfgId then
      return
    end
    -- logError(tostring(cfgId).." "..tostring(self.startEmoteId).."\n")

    expressionData:SetLogicExpressionType(E.ExpressionType.Emote)
    expressionData:SetCurPlayingId(cfgId)

    expressionVM.PlayEmote(cfgId, self.startEmoteId, false, true)  -- no sync server; server should have this emote set
  end
end


local instance = AttrStateObserverForExit.New()
return instance