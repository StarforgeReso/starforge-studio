local R = require 'ext.utils.reflection'

local ZModelComp_set_Enabled = R.GetNonPublicMethod(typeof('Panda.ZGame.ZModelComp'), 'set_Enabled')
local args_true = tolua.toarray({true}, typeof(System.Object))


local IKHelper = {}
local IKHelper_mt = {__index = IKHelper}

function IKHelper.New()
  return setmetatable({
    isReset=false
  }, IKHelper_mt)
end

function IKHelper:Start()
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
end

function IKHelper:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
end

function IKHelper.SetIKEnabled(model, enabled)
  if enabled then
    local comp = tolua.getmethod(model:GetType(), 'get_AnimIKComp'):Call(model)
    ZModelComp_set_Enabled:Invoke(comp, args_true)
  end
  model:SetLuaAttr(Z.ModelAttr.EModelAnimIKClose, not enabled)
end

function IKHelper:Update()
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")

  for key, memberData in pairs(cameraMemberData.MemberListData) do
    local model = memberData.baseData.model
    if model ~= nil and model.Loaded and not memberData.baseData.enabledIK then
      memberData.baseData.enabledIK = true
      IKHelper.SetIKEnabled(model, true)
    end
  end
end

local ikHelper = IKHelper.New()
return ikHelper