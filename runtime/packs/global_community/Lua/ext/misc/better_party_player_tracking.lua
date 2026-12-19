local unload = require("ext.utils.unload")

local entityVM = Z.VMMgr.GetVM("entity")
local EntChar = Z.PbEnum("EEntityType", "EntChar")
local function getPlayer(uid)
  local uuid = entityVM.EntIdToUuid(uid, EntChar)
  local entity = Z.EntityMgr:GetEntity(uuid)
  return entity
end

local function updateComp(comp)
  if comp.teamDataList_== nil then
    return
  end

  local mapData = Z.DataMgr.Get("map_data")
  for _, flagData in ipairs(comp.teamDataList_) do
    local player = getPlayer(flagData.Uid)
    if player ~= nil then
      local pos = player:GetLuaAttrPos()
      flagData.Pos = pos
      comp.miniMapNode_:UpdateMapFlagWorldPos(flagData.FlagType, flagData.Id, flagData.Pos)
      if mapData.TracingFlagData and mapData.TracingFlagData.IsTeam then
        local guideVM = Z.VMMgr.GetVM("goal_guide")
        guideVM.ChangeGuideDataBySrcId(E.GoalGuideSource.MapFlag, flagData)
      end
    end
  end
end

local function iter()
  local mainui = Z.UIMgr:GetView("mainui")
  if mainui and mainui.minimapView and mainui.minimapView.mapFlagsComp_ then
    local comp = mainui.minimapView.mapFlagsComp_
    updateComp(comp)
  end
  
  local map = Z.UIMgr:GetView("map_main")
  if map then
    local subview = map.AreaMapSubViewDict[map.curAreaSubViewType_]
    --logError(tostring(subview))
    if subview and subview.mapFlagsComp_ then
      local comp = subview.mapFlagsComp_
      updateComp(comp)
    end
  end
end

local timerHandle = UpdateBeat:CreateListener(iter, {})
UpdateBeat:AddListener(timerHandle)
unload.AddUnloadHook(function()
  UpdateBeat:RemoveListener(timerHandle)
end)

