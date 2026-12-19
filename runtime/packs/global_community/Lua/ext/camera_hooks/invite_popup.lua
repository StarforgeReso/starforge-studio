local R = require "ext.utils.reflection"
local unload = require("ext.utils.unload")

local keyboard = require "ext.utils.keyboard"
local KeyCode = keyboard.KeyCode


local showAll = false

-- hook CameraMemberVM
local EntChar = Z.PbEnum("EEntityType", "EntChar")

local CameraMemberVM = require("ui.view_model.camera_member_vm")
local CameraMemberVM_GetPeopleNearby_orig = CameraMemberVM.GetPeopleNearby
local function CameraMemberVM_GetPeopleNearby(self, type)
  if not showAll then
    return CameraMemberVM_GetPeopleNearby_orig(self, type)
  end

  local entityVM = Z.VMMgr.GetVM("entity")
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  local nearbyData = Z.EntityMgr.CharIdList
  if not nearbyData then
    return {}
  end

  local playerList = {}
  for i = 0, nearbyData.Count - 1 do
    local entId = nearbyData[i]
    local uuid = entityVM.EntIdToUuid(entId, EntChar)
    local entity = Z.EntityMgr:GetEntity(uuid)
    if entity ~= nil and entity ~= Z.EntityMgr.PlayerEnt then
      table.insert(playerList, { basicData = {
        charID = entId,
        name = entity:GetLuaAttr(Z.PbAttrEnum("AttrName")).Value,
        level = entity:GetLuaAttr(Z.PbAttrEnum("AttrLevel")).Value,
        gender = entity:GetLuaAttr(Z.PbAttrEnum("AttrGender")).Value,
        bodySize = entity:GetLuaAttr(Z.PbAttrEnum("AttrBodySize")).Value
      } })
    end
  end

  if 0 >= table.zcount(playerList) then
    return playerList
  end

  for i = #playerList, 1, -1 do
    if table.zcontains(cameraMemberData.MemberCharIdList, playerList[i].basicData.charID) then
      table.remove(playerList, i)
    end
  end
  return playerList
end
CameraMemberVM.GetPeopleNearby = CameraMemberVM_GetPeopleNearby

local CameraMemberVM_AddMemberToList_orig = CameraMemberVM.AddMemberToList
local function CameraMemberVM_AddMemberToList(self, charId, socialData, isSelf)
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  if table.zcount(cameraMemberData.MemberListData) >= 30 then
    Z.Global.PhotographTeamMemberLimit[1] = table.zcount(cameraMemberData.MemberListData) + 1
  end
  CameraMemberVM_AddMemberToList_orig(self, charId, socialData, isSelf)
  Z.Global.PhotographTeamMemberLimit[1] = 30
end
CameraMemberVM.AddMemberToList = CameraMemberVM_AddMemberToList


-- hook Camera_invited_photo_popupView
local Camera_invited_photo_popupView = require("ui.view.camera_invited_photo_popup_view")
local Camera_invited_photo_popupView_initView_orig = Camera_invited_photo_popupView.initView
local function Camera_invited_photo_popupView_initView(self)
 local mGridFixedType = R.GetNonPublicField(self.uiBinder.looplist_right:GetType(), 'mGridFixedType')
 mGridFixedType:SetValue(self.uiBinder.looplist_right, Z.GridFixedType.ColumnCountFixed)
 Camera_invited_photo_popupView_initView_orig(self)
end
Camera_invited_photo_popupView.initView = Camera_invited_photo_popupView_initView


-- unbug the dumb list glitching
local Camera_invited_photo_popupView_OnActive_orig = Camera_invited_photo_popupView.OnActive
local function Camera_invited_photo_popupView_OnActive(self)
  showAll = keyboard.GetKey(KeyCode.LeftControl)
  Camera_invited_photo_popupView_OnActive_orig(self)
  local function doRefresh()
    self.rightGridScrollRect_.mOnDragingAction = doRefresh
    local grid = self.rightGridScrollRect_.LoopGridView
    R.GetNonPublicFieldTolua(grid:GetType(), "mListViewInited"):Set(grid, true)
    self.rightGridScrollRect_:RefreshListView(self.rightGridScrollRect_.DataList)
    R.GetNonPublicFieldTolua(grid:GetType(), "mListViewInited"):Set(grid, false)
  end
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(doRefresh, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
end
Camera_invited_photo_popupView.OnActive = Camera_invited_photo_popupView_OnActive

local Camera_invited_photo_popupView_OnDeActive_orig = Camera_invited_photo_popupView.OnDeActive
local function Camera_invited_photo_popupView_OnDeActive(self)
 Camera_invited_photo_popupView_OnDeActive_orig(self)
 UpdateBeat:RemoveListener(self.timerHandle)
 showAll = false
end
Camera_invited_photo_popupView.OnDeActive = Camera_invited_photo_popupView_OnDeActive




unload.AddUnloadHook(function()
  CameraMemberVM.GetPeopleNearby = CameraMemberVM_GetPeopleNearby_orig
  CameraMemberVM.AddMemberToList = CameraMemberVM_AddMemberToList_orig
  Camera_invited_photo_popupView.initView = Camera_invited_photo_popupView_initView_orig
  Camera_invited_photo_popupView.OnActive = Camera_invited_photo_popupView_OnActive_orig
  Camera_invited_photo_popupView.OnDeActive = Camera_invited_photo_popupView_OnDeActive_orig
end)