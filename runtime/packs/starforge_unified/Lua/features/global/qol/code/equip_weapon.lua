local unload = require("ext.utils.unload")

local matchVM = Z.VMMgr.GetVM("match")
local matchTeamVM = Z.VMMgr.GetVM("match_team")
local teamEnterVM = Z.VMMgr.GetVM("team_enter")
local itemsVM = Z.VMMgr.GetVM("items")
local equipVM = Z.VMMgr.GetVM("equip_system")

local function equipWeapon()
  local equipList = Z.ContainerMgr.CharSerialize.equip.equipList
  if equipList[E.EquipPart.Weapon] ~= nil and equipList[E.EquipPart.Weapon].itemUuid ~= 0 then
    return
  end

  local data = {}
  local equipTabMgr = Z.TableMgr.GetTable("EquipTableMgr")
  local allEquipInfos = itemsVM.GetItemIds(E.BackPackItemPackageType.Equip, nil, nil)
  for _, value in pairs(allEquipInfos) do
    local equipTableData = equipTabMgr.GetRow(value.configId)
    if equipTableData and equipTableData.EquipPart == E.EquipPart.Weapon then
      table.insert(data, {
        configId = value.configId,
        itemUuid = value.itemUuid,
        isShowRed = true
      })
    end
  end
  data = equipVM.SortWeapon(data, false)
  equipVM.CheckPutOnEquip(E.EquipPart.Weapon, data[1].itemUuid, ZUtil.ZCancelSource.NeverCancelToken)
end

local matchVM_AsyncMatchReady_orig = matchVM.AsyncMatchReady
local function matchVM_AsyncMatchReady(playerIsReady)
  local matchData = Z.DataMgr.Get("match_data")
  if playerIsReady and matchData:GetMatchType() ~= E.MatchType.Activity then
    equipWeapon()
  end
  return matchVM_AsyncMatchReady_orig(playerIsReady)
end
matchVM.AsyncMatchReady = matchVM_AsyncMatchReady

local teamEnterVM_AsyncReplyJoinActivity_orig = teamEnterVM.AsyncReplyJoinActivity
local function teamEnterVM_AsyncReplyJoinActivity(agree, cancelToken)
  if agree then
    equipWeapon()
  end
  return teamEnterVM_AsyncReplyJoinActivity_orig(agree, cancelToken)
end
teamEnterVM.AsyncReplyJoinActivity = teamEnterVM_AsyncReplyJoinActivity

local matchTeamVM_TryBeginMatch_orig = matchTeamVM.TryBeginMatch
local function matchTeamVM_TryBeginMatch(param)
  Z.CoroUtil.create_coro_xpcall(function()
    equipWeapon()
  end)()
  return matchTeamVM_TryBeginMatch_orig(param)
end
matchTeamVM.TryBeginMatch = matchTeamVM_TryBeginMatch

local uiEnterDungeonSceneVM = Z.VMMgr.GetVM("ui_enterdungeonscene")
local uiEnterDungeonSceneVM_AsyncCreateLevel_orig = uiEnterDungeonSceneVM.AsyncCreateLevel
local function uiEnterDungeonSceneVM_AsyncCreateLevel(...)
  equipWeapon()
  return uiEnterDungeonSceneVM_AsyncCreateLevel_orig(...)
end
uiEnterDungeonSceneVM.AsyncCreateLevel = uiEnterDungeonSceneVM_AsyncCreateLevel


unload.AddUnloadHook(function()
  matchVM.AsyncMatchReady = matchVM_AsyncMatchReady_orig
  teamEnterVM.AsyncReplyJoinActivity = teamEnterVM_AsyncReplyJoinActivity_orig
  matchTeamVM.TryBeginMatch = matchTeamVM_TryBeginMatch_orig
  uiEnterDungeonSceneVM.AsyncCreateLevel = uiEnterDungeonSceneVM_AsyncCreateLevel_orig
end)