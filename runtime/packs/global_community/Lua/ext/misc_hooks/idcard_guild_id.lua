local wrap = require("ext.utils.wrap")
local keyboard = require("ext.utils.keyboard")

local IdcardView = require("ui.view.idcard_view")
wrap.hook(IdcardView, "setPlayerInfo", function(f, self, cardData)
  f(self, cardData)
  if keyboard.GetKey(keyboard.KeyCode.LeftControl) then return end

  if cardData.unionData ~= nil then
    self.uiBinder.lab_union.text = ("%s #%d"):format(self.uiBinder.lab_union.text,
      cardData.unionData.unionid)
  end
end)
