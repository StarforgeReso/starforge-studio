local wrap = require("ext.utils.wrap")
local keyboard = require("ext.utils.keyboard")

local IdcardView = require("ui.view.idcard_view")
wrap.hook(IdcardView, "setPlayerInfo", function(f, self, cardData)
  f(self, cardData)
  if keyboard.GetKey(keyboard.KeyCode.LeftControl) then return end

  if cardData.basicData and cardData.userAttrData then
    local lv = cardData.basicData.level or 1
    local lv_clause = (lv ~= 60) and ("Lv.%d "):format(lv) or ""
    self.uiBinder.lab_name.text =
        self.uiBinder.lab_name.text
        .. (" <size=20>%s(+%d)</size>"):format(lv_clause, cardData.basicData.seasonLevel)
    self.uiBinder.lab_lv.text = ("Ability Score: %d (+%d)"):format(
      cardData.userAttrData.fightPoint,
      cardData.userAttrData.seasonStrength
    )
  end
end)
