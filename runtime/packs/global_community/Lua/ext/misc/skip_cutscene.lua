local unload = require("ext.utils.unload")

local function iter()
  local cutscene_main = Z.UIMgr:GetView("cutscene_main")
  if cutscene_main ~= nil then
    local btn = cutscene_main.quest_task_btn_com_
    if btn:getIsAllowSkip() and not btn:isShowDialog() then
        btn:onClickSkip()
    end
  end
end

local timerHandle = UpdateBeat:CreateListener(iter, {})
UpdateBeat:AddListener(timerHandle)
unload.AddUnloadHook(function()
  UpdateBeat:RemoveListener(timerHandle)
end)

