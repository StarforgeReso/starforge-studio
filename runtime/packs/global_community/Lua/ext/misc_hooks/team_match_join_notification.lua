local unload = require("ext.utils.unload")

local matchJoinUiItem = nil
local matchJoinChoiceLockedIn = false


local function matchTipCall(callData, flag, cancelSource)
  local matchData = Z.DataMgr.Get("match_data"):GetMatchData()
  if matchData == nil or callData ~= matchData.matchToken then
    matchJoinUiItem = nil
    return true
  end

  if matchJoinChoiceLockedIn then
    return false
  end
  matchJoinChoiceLockedIn = true

  local matchVM = Z.VMMgr.GetVM("match")
  if flag then
    matchVM.AsyncMatchReady(true)
  else
    local confirmFunc = function()
      Z.CoroUtil.create_coro_xpcall(function()
        matchVM.AsyncMatchReady(false)
      end)()
    end
    local data = {
      dlgType = E.DlgType.YesNo,
      onConfirm = confirmFunc,
      labDesc = Lang("ConfirmUnreadyMatchTips")
    }
    Z.DialogViewDataMgr:OpenDialogView(data)
  end
  return false
end

local function getMatchJoinInfo()
  local matchData = Z.DataMgr.Get("match_data")
  local memberList = matchData:GetMatchData() and matchData:GetMatchPlayerInfo() or {}

  local matchType = matchData:GetMatchType()
  local targetName = ""
  if matchType == E.MatchType.Team then
    local matchTeamData = Z.DataMgr.Get("match_team_data")
    local dungeonId = matchTeamData:GetCurMatchingDungeonId()
    local difficulty = self.matchTeamData_:GetCurMatchingMasterDifficulty()
    local dungeonCfg = Z.TableMgr.GetTable("DungeonsTableMgr").GetRow(dungeonId)
    if dungeonCfg then
      local dungeonTypeName = dungeonCfg.DungeonTypeName
      if difficulty and 0 < difficulty then
        dungeonTypeName = Z.VMMgr.GetVM("hero_dungeon_main").GetHeroDungeonTypeName(dungeonId, difficulty)
      end
      
      targetName = dungeonCfg.Name .. "  " .. dungeonTypeName
    end
  elseif matchType == E.MatchType.Activity then
    local matchActivityData = Z.DataMgr.Get("match_activity_data")
    local seasonActId = matchActivityData:GetActivityId()
    local seasonActTableRow = Z.TableMgr.GetTable("SeasonActTableMgr").GetRow(seasonActId)
    if seasonActTableRow then
      targetName = seasonActTableRow.Name
    end
  end

  local notReadyPlayerList = {}
  local readyPlayerNum = 0
  local playerNum = 0
  for k, memberInfo in pairs(memberList) do
    playerNum = playerNum + 1
    if memberInfo.readyStatus == E.RedayType.Ready then
      readyPlayerNum = readyPlayerNum + 1
      table.insert(notReadyPlayerList, memberInfo.matchShowInfo.name)
    end
  end

  return {
    targetName = targetName,
    playerNum = playerNum,
    playerReadyNum = readyPlayerNum,
    playerNotReadyList = notReadyPlayerList,
    canAccept = not matchJoinChoiceLockedIn,
    canRefuse = not matchJoinChoiceLockedIn
  }
end

local function showMatchJoinTip()
  local matchData = Z.DataMgr.Get("match_data"):GetMatchData()
  if matchData == nil then
    return
  end
  local info = {
    charId = "",
    tipsType = 101,
    content = tostring(matchData.matchToken),
    cd = Z.Global.TeamApplyActivityLastTime,
    func = matchTipCall,
    funcParam = matchData.matchToken,
    funcNoClear = true
  }
  Z.EventMgr:Dispatch(Z.ConstValue.InvitationRefreshTips, info)
end

local function closeMatchJoinTip()
  matchJoinUiItem = nil
  local matchData = Z.DataMgr.Get("match_data"):GetMatchData()
  if matchData == nil then
    return
  end
  Z.EventMgr:Dispatch(Z.ConstValue.InvitationClearTipsUnit, "101__" .. tostring(matchData.matchToken))
end

local function updateMatchJoinTipImpl(item, info)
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

  item.lab_name.text = "[" .. tostring(info.playerReadyNum) .. "/" .. tostring(info.playerNum) .. "] " .. info.targetName

  local desc = "Waiting: "
  for i, name in ipairs(info.playerNotReadyList) do
    if i > 1 then
    desc = desc .. ", "
    end
    desc = desc .. name
  end
  item.lab_apple_name.text = desc
end

local function updateMatchJoinTip()
  if matchJoinUiItem ~= nil then
    updateMatchJoinTipImpl(matchJoinUiItem, getMatchJoinInfo())
  end
end

Z.EventMgr:Add(Z.ConstValue.Match.MatchPlayerInfoChange, updateMatchJoinTip, nil)
unload.AddUnloadHook(function()
  Z.EventMgr:Remove(Z.ConstValue.Match.MatchPlayerInfoChange, updateMatchJoinTip, nil)
end)


local Team_tipsView = require("ui.view.team_tips_view")
local Team_tipsView_initItemInfo_orig = Team_tipsView.initItemInfo
local function Team_tipsView_initItemInfo(self, item, info, socialData, unitName)
  if info.tipsType == 101 then
    matchJoinUiItem = item
    self:resetItem(item)
    updateMatchJoinTipImpl(item, getMatchJoinInfo())
    return
  end
  Team_tipsView_initItemInfo_orig(self, item, info, socialData, unitName)
end
Team_tipsView.initItemInfo = Team_tipsView_initItemInfo

local matchVM = Z.VMMgr.GetVM("match")
local matchVM_OpenMatchView_orig = matchVM.OpenMatchView
local function matchVM_OpenMatchView(matchType)
  matchVM_OpenMatchView_orig(matchType)

  matchJoinChoiceLockedIn = false
  showMatchJoinTip()
end
matchVM.OpenMatchView = matchVM_OpenMatchView

local matchVM_CloseMatchView_orig = matchVM.CloseMatchView
local function matchVM_CloseMatchView()
  matchVM_CloseMatchView_orig()
  closeMatchJoinTip()
end
matchVM.CloseMatchView = matchVM_CloseMatchView


unload.AddUnloadHook(function()
  Team_tipsView.initItemInfo = Team_tipsView_initItemInfo_orig
  matchVM.OpenMatchView = matchVM_OpenMatchView_orig
  matchVM.CloseMatchView = matchVM_CloseMatchView_orig
end)

