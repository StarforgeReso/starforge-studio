local unload = require("ext.utils.unload")

local teamCurrentEnterAttemptId = 0
local teamCurrentDungeonId = 0
local teamCurrentMasterModeDiff = 0
local teamReady = {}
local teamJoinUiItem = nil
local teamJoinChoiceLockedIn = false

local updateTeamJoinTip

local function dungeonTipCall(callData, flag, cancelSource)
  if callData ~= teamCurrentEnterAttemptId then
    teamJoinUiItem = nil
    teamCurrentDungeonId = 0
    return true
  end

  local teamVM = Z.VMMgr.GetVM("team")
  if not teamVM.CheckIsInTeam() then
    teamJoinUiItem = nil
    teamCurrentDungeonId = 0
    return true
  end

  if teamJoinChoiceLockedIn then
    return false
  end

  local teamData = Z.DataMgr.Get("team_data")
  local teamInfo = teamData.TeamInfo.baseInfo
  local selfIsLeader = teamInfo.leaderId == Z.ContainerMgr.CharSerialize.charBase.charId
  local vm = Z.VMMgr.GetVM("team_enter")
  if flag then
    if not selfIsLeader then
      teamJoinChoiceLockedIn = true
      teamReady[Z.ContainerMgr.CharSerialize.charBase.charId] = true
      updateTeamJoinTip()
      vm.AsyncReplyJoinActivity(true, ZUtil.ZCancelSource.NeverCancelToken)
    end
  else
    teamJoinChoiceLockedIn = true
    if selfIsLeader then
      vm.AsyncTeamCancelActivity(ZUtil.ZCancelSource.NeverCancelToken)
    else
      vm.AsyncReplyJoinActivity(false, ZUtil.ZCancelSource.NeverCancelToken)
    end
  end
  return false
end

local function getTeamJoinInfo()
  local teamVM = Z.VMMgr.GetVM("team")
  local teamData = Z.DataMgr.Get("team_data")
  local teamInfo = teamData.TeamInfo.baseInfo
  local selfIsLeader = teamInfo.leaderId == Z.ContainerMgr.CharSerialize.charBase.charId
  --local maxPlayerNum = teamInfo.teamMemberType == E.ETeamMemberType.Five and 5 or 20

  local memberList = teamVM.GetTeamMemData()
  local playerNum = #memberList
  local readyPlayerNum = 0
  local notReadyPlayerList = {}
  teamReady[320139] = true  -- for test
  for i, memberInfo in ipairs(memberList) do
    if teamReady[memberInfo.charId] or memberInfo.charId == teamInfo.leaderId then
      readyPlayerNum = readyPlayerNum + 1
    else
      table.insert(notReadyPlayerList, memberInfo.socialData.basicData.name)
    end
  end

  return {
    dungeonId = teamCurrentDungeonId,
    masterModeDiff = teamCurrentMasterModeDiff,
    playerNum = playerNum,
    playerReadyNum = readyPlayerNum,
    playerNotReadyList = notReadyPlayerList,
    canAccept = not teamJoinChoiceLockedIn and not selfIsLeader,
    canRefuse = not teamJoinChoiceLockedIn
  }
end

local function showTeamJoinTip()
  local info = {
    charId = "",
    tipsType = 100,
    content = tostring(teamCurrentEnterAttemptId),
    cd = Z.Global.TeamApplyActivityLastTime,
    func = dungeonTipCall,
    funcParam = teamCurrentEnterAttemptId,
    funcNoClear = true
  }
  Z.EventMgr:Dispatch(Z.ConstValue.InvitationRefreshTips, info)

  if require("ext.utils.config")("team_join_notification").autoAccept then
    Z.CoroUtil.create_coro_xpcall(function()
      Z.Delay(0.05 + math.random() * 0.10, ZUtil.ZCancelSource.NeverCancelToken)
      dungeonTipCall(teamCurrentEnterAttemptId, true, nil)
    end)()
  end
end

local function closeTeamJoinTip()
  teamJoinUiItem = nil
  teamCurrentDungeonId = 0
  Z.EventMgr:Dispatch(Z.ConstValue.InvitationClearTipsUnit, "100__" .. tostring(teamCurrentEnterAttemptId))
end

local function updateTeamJoinTipImpl(item, info)
  item.Ref:SetVisible(item.img_apple, true)
  item.Ref:SetVisible(item.img_action, false)
  item.cont_player_portrait_item.Ref:SetVisible(item.cont_player_portrait_item.img_portrait, false)
  item.cont_player_portrait_item.Ref:SetVisible(item.cont_player_portrait_item.rimg_portrait, false)
  item.cont_player_portrait_item.Ref:SetVisible(item.cont_player_portrait_item.img_active_icon, true)
  item.cont_player_portrait_item.img_active_icon:SetImage("ui/atlas/dungeon/dungeon_icon_title")

  if not info.canAccept then
    item.cont_btn_accept.gameObject:SetActive(false)
    item.com_icon_key_accept.Ref.gameObject:SetActive(false) --.UIComp:SetVisible(false)
  end
  if not info.canRefuse then
    item.cont_btn_return.gameObject:SetActive(false)
    item.com_icon_key_refuse.Ref.gameObject:SetActive(false)
  end

  local dungeonCfg = Z.TableMgr.GetTable("DungeonsTableMgr").GetRow(info.dungeonId)
  local dungeonName = "Unknown Dungeon"
  if dungeonCfg then
    local dungeonTypeName = dungeonCfg.DungeonTypeName
    if dungeonCfg.PlayType == E.DungeonType.MasterChallengeDungeon and dungeonCfg.PlayType == E.DungeonType.MasterChallengeDungeon then
      local diff = info.masterModeDiff
      dungeonTypeName = Z.VMMgr.GetVM("hero_dungeon_main").GetHeroDungeonTypeName(info.dungeonId, diff)
    end

    dungeonName = dungeonCfg.Name .. " " .. dungeonTypeName
  end

  item.lab_name.text = "[" .. tostring(info.playerReadyNum) .. "/" .. tostring(info.playerNum) .. "] " .. dungeonName

  local desc = "Waiting: "
  for i, name in ipairs(info.playerNotReadyList) do
    if i > 1 then
    desc = desc .. ", "
    end
    desc = desc .. name
  end
  item.lab_apple_name.text = desc
end

updateTeamJoinTip = function()
  if teamJoinUiItem ~= nil then
    updateTeamJoinTipImpl(teamJoinUiItem, getTeamJoinInfo())
  end
end

local function teamRefreshActivityVoteResult(resultData)
  if resultData ~= nil and resultData.isAgree then
    teamReady[resultData.charId] = true
    updateTeamJoinTip()
  end
end

Z.EventMgr:Add(Z.ConstValue.Team.TeamRefreshActivityVoteResult, teamRefreshActivityVoteResult, nil)
unload.AddUnloadHook(function()
  Z.EventMgr:Remove(Z.ConstValue.Team.TeamRefreshActivityVoteResult, teamRefreshActivityVoteResult, nil)
end)


local savedInfo = nil

local Team_tipsView = require("ui.view.team_tips_view")

local Team_tipsView_OnActive_orig = Team_tipsView.OnActive
local function Team_tipsView_OnActive(self)
  Team_tipsView_OnActive_orig(self)
  if teamCurrentDungeonId ~= 0 then
    showTeamJoinTip()
  end
end
Team_tipsView.OnActive = Team_tipsView_OnActive

local Team_tipsView_initItemInfo_orig = Team_tipsView.initItemInfo
local function Team_tipsView_initItemInfo(self, item, info, socialData, unitName)
  savedInfo = info
  if info.tipsType == 100 then
    teamJoinUiItem = item
    self:resetItem(item)
    updateTeamJoinTipImpl(item, getTeamJoinInfo())
    return
  end
  Team_tipsView_initItemInfo_orig(self, item, info, socialData, unitName)
end
Team_tipsView.initItemInfo = Team_tipsView_initItemInfo

local Team_tipsView_tipsDuration_orig = Team_tipsView.tipsDuration
local function Team_tipsView_tipsDuration(self, item, unitName, cd)
  local info = savedInfo
  savedInfo = nil
  if info and info.funcNoClear then
    item.cont_btn_accept:ClearAll()
    item.cont_btn_return:ClearAll()
    local function callCallback(flag)
      local ret
      if info.funcParam then
        ret = info.func(info.funcParam, flag, self.cancelSource)
      else
        ret = info.func(flag, self.cancelSource)
      end
      if ret then
        self:clearTipsUnit(unitName)
      end
    end
    self:AddAsyncClick(item.cont_btn_accept, function()
      callCallback(true)
    end, nil, nil)
    self:AddAsyncClick(item.cont_btn_return, function()
      callCallback(false)
    end, nil, nil)
  end
  return Team_tipsView_tipsDuration_orig(self, item, unitName, cd)
end
Team_tipsView.tipsDuration = Team_tipsView_tipsDuration

local teamEnterVM = Z.VMMgr.GetVM("team_enter")
local teamEnterVM_HandleTeamActivity_orig = teamEnterVM.HandleTeamActivity
local function teamEnterVM_HandleTeamActivity(teamActivity)
  if teamActivity.assignSceneParams and teamActivity.assignSceneParams.initParam.weeklyTowerInfo and teamActivity.assignSceneParams.initParam.weeklyTowerInfo.continuous then
    teamEnterVM_HandleTeamActivity_orig(teamActivity)
    return
  end
  if Z.PbEnum("ETeamActivityState", "ETeamActivity_Voting") == teamActivity.state then
    teamCurrentEnterAttemptId = teamCurrentEnterAttemptId + 1
    teamCurrentDungeonId = teamActivity.assignSceneParams.sceneId
    teamCurrentMasterModeDiff = teamActivity.assignSceneParams.initParam.masterModeDiff
    teamJoinChoiceLockedIn = false
    teamReady = {}
    showTeamJoinTip()
    return
  end
  if Z.PbEnum("ETeamActivityState", "ETeamActivity_No") == teamActivity.state then
    closeTeamJoinTip()
  end
  teamEnterVM_HandleTeamActivity_orig(teamActivity)
end
teamEnterVM.HandleTeamActivity = teamEnterVM_HandleTeamActivity

local teamEnterVM_CloseEnterView_orig = teamEnterVM.CloseEnterView
local function teamEnterVM_CloseEnterView()
  closeTeamJoinTip()
  teamEnterVM_CloseEnterView_orig()
end
teamEnterVM.CloseEnterView = teamEnterVM_CloseEnterView

unload.AddUnloadHook(function()
  Team_tipsView.OnActive = Team_tipsView_OnActive_orig
  Team_tipsView.initItemInfo = Team_tipsView_initItemInfo_orig
  Team_tipsView.tipsDuration = Team_tipsView_tipsDuration_orig
  teamEnterVM.HandleTeamActivity = teamEnterVM_HandleTeamActivity_orig
  teamEnterVM.CloseEnterView = teamEnterVM_CloseEnterView_orig
end)
