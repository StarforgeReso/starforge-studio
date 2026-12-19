local unload = require("ext.utils.unload")
local keyboard = require("ext.utils.keyboard")

local IdcardView = require("ui.view.idcard_view")
local IdcardView_setPlayerInfo_orig = IdcardView.setPlayerInfo
local function IdcardView_setPlayerInfo(self, cardData)
  IdcardView_setPlayerInfo_orig(self, cardData)
  if keyboard.GetKey(keyboard.KeyCode.LeftControl) then return end

  local info = Lang("None")
  if cardData.teamData then
    local teamId = cardData.teamData.teamId
    if teamId ~= 0 then
      local teamTargetData = Z.TableMgr.GetTable("TeamTargetTableMgr").GetRow(cardData.teamData.teamTargetId)
      if teamTargetData then
        local targetName = teamTargetData.Name
        local teamMaxNum = cardData.teamData.teamMemberType == E.ETeamMemberType.Five and 5 or 20

        local sums = {[1]=0, [2]=0, [3]=0}
        for i, v in pairs(cardData.teamData.teamMemberData) do
          local talent = v.talentId
          sums[talent] = (sums[talent] or 0) + 1
        end

        info = cardData.teamData.teamNum .. "/" .. teamMaxNum
        .. " <color=#ff0065>" .. tostring(sums[1]) .. "</color>" 
        .. "|<color=#00cf72>" .. tostring(sums[2]) .. "</color>" 
        .. "|<color=#005eff>" .. tostring(sums[3]) .. "</color>" 
        .. " " .. targetName
      end
    end
  end
  self.uiBinder.lab_team.text = Lang("IdCardInfo", {
    val1 = Lang("Team"),
    val2 = info
  })
end
IdcardView.setPlayerInfo = IdcardView_setPlayerInfo


unload.AddUnloadHook(function()
  IdcardView.setPlayerInfo = IdcardView_setPlayerInfo_orig
end)
