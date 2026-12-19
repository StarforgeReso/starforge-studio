local wrap = require("ext.utils.wrap")
local keyboard = require("ext.utils.keyboard")

local IdcardView = require("ui.view.idcard_view")
wrap.hook(IdcardView, "setPlayerInfo", function(f, self, cardData)
  f(self, cardData)
  if keyboard.GetKey(keyboard.KeyCode.LeftControl) then return end

  if cardData.basicData then
    local age = math.floor((os.time() - cardData.basicData.createTime / 1000) / 86400)
    self.uiBinder.lab_uid.text = self.uiBinder.lab_uid.text .. (" [%sd]"):format(age)
  end
end)
