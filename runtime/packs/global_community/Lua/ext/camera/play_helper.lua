
local R = require 'ext.utils.reflection'
local R_ZList = require 'ext.utils.reflection_zlist'

local EntityAttrExtensions = typeof('Panda.ZGame.EntityAttrExtensions')
local F_GetAttrAnimBase = tolua.getmethod(EntityAttrExtensions, 'GetAttrAnimBase', typeof(Panda.ZGame.ZModel))

local f_ZEntity_model_ = R.GetNonPublicField(typeof(Panda.ZGame.ZEntity), 'model_')
local InteractionActionSittingControl_ctor = tolua.getconstructor(typeof('Panda.ZGame.Interaction.Action.InteractionActionSittingControl'), typeof('Panda.ZGame.IPlayerEntityService'))
local InteractionActionSittingControl = InteractionActionSittingControl_ctor:Call(nil)
local M_setModelActionInfo = R.GetNonPublicMethod(InteractionActionSittingControl:GetType(), 'setModelActionInfo')

local function setSitting(model)
  local savedModel = Z.EntityMgr.PlayerEnt.Model
  f_ZEntity_model_:SetValue(Z.EntityMgr.PlayerEnt, model)

  local array = tolua.toarray({true, false, 0}, typeof(System.Object))
  R.SetArrayLong(array, 2, Z.EntityMgr.PlayerUuid)
  M_setModelActionInfo:Invoke(InteractionActionSittingControl, array)

  f_ZEntity_model_:SetValue(Z.EntityMgr.PlayerEnt, savedModel)
end


local function playModelAction(memberData, emoteCfg)
  if memberData.baseData.isSelf then
    local expressionData = Z.DataMgr.Get("expression_data")
    local expressionVM = Z.VMMgr.GetVM("expression")
    expressionData:SetLogicExpressionType(emoteCfg.Type)
    expressionData:SetCurPlayingId(emoteCfg.Id)
    local model = memberData.baseData.model
    if emoteCfg.Type == E.ExpressionType.Action then
      expressionVM.ExpressionSinglePlay({ZModel = model})
      Z.EventMgr:Dispatch(Z.ConstValue.Expression.ClickAction, emoteCfg.Id)
    elseif emoteCfg.Type == E.ExpressionType.Emote then
      expressionVM.ExpressionSinglePlay({ZModel = model})
      Z.EventMgr:Dispatch(Z.ConstValue.Expression.ClickEmotion, emoteCfg.Id)
    end
    return
  end

  local model = memberData.baseData.model
  if emoteCfg.Type == E.ExpressionType.Action then
    local animBase = F_GetAttrAnimBase:Call(model)
    if animBase then
      local states = animBase.states
      local item = R_ZList.Get(states, 0)

      if item == Panda.ZAnim.EAnimBase.ESitLoop then
        setSitting(model)

        local actionTableMgr = Z.TableMgr.GetTable("ActionTableMgr")
        local tableRow = actionTableMgr.GetRow(emoteCfg.Id)
        if tableRow and not tableRow.AllowUpperBodyOnly then
          return
        end
      end
    end

    local emoteTableMgr = Z.TableMgr.GetTable("EmoteTableMgr")
    local tableRow = emoteTableMgr.GetRow(emoteCfg.Id)
    if not tableRow then
      return
    end
    local fishingData = Z.DataMgr.Get("fishing_data")
    local accessoryId = 0
    local fishSize = 0
    if tableRow.Accessory[1] == E.ActionAccessory.Fish then
      fishSize = fishingData:GetCurActionSize()
      accessoryId = fishingData:GetActionFishId()
    elseif tableRow.Accessory[1] == E.ActionAccessory.Pendant then
      accessoryId = tableRow.Accessory[2]
    end
    Z.ZAnimActionPlayMgr:PlayAction(model, emoteCfg.Id, false, 0, -1, true, 0, false, true, accessoryId, fishSize)

    memberData.baseData.isActionState = true
    memberData.actionData.actionId = emoteCfg.Id
  elseif emoteCfg.Type == E.ExpressionType.Emote then
    local expressionVm = Z.VMMgr.GetVM("expression")
    local id = expressionVm.FacialIdConversion(emoteCfg.Id)
    if not id then
      return
    end
    Z.ZAnimActionPlayMgr:PlayEmote(model, id, false)
  end
end

return {
  PlayModelAction = playModelAction
}