local wrap = require("ext.utils.wrap")
local unload = require("ext.utils.unload")
local keyboard = require("ext.utils.keyboard")

-- Remember the previously opened idcard's cardData
local prevCardData = nil
local IdcardView = require("ui.view.idcard_view")
wrap.hook(IdcardView, "setPlayerInfo", function(f, self, cardData)
  prevCardData = cardData
  f(self, cardData)
end)

-- When a hotkey is pressed while the idcard UI is open, copy the relevant info from prevCardData.
local hotkeyListener = UpdateBeat:CreateListener(function()
  if keyboard.GetKeyDown(keyboard.KeyCode.U) and Z.UIMgr:IsActive("idcard") and prevCardData ~= nil then
    if prevCardData.basicData ~= nil then
      Z.LuaBridge.SystemCopy(prevCardData.basicData.charID)
    end
  end
  if keyboard.GetKeyDown(keyboard.KeyCode.N) and Z.UIMgr:IsActive("idcard") and prevCardData ~= nil then
    if prevCardData.basicData ~= nil then
      Z.LuaBridge.SystemCopy(prevCardData.basicData.name)
    end
  end
  if keyboard.GetKeyDown(keyboard.KeyCode.C) and Z.UIMgr:IsActive("idcard") and prevCardData ~= nil then
    if prevCardData.basicData ~= nil then
      Z.LuaBridge.SystemCopy(("%s\t%s"):format(prevCardData.basicData.charID, prevCardData.basicData.name))
    end
  end
end)
UpdateBeat:AddListener(hotkeyListener)

unload.AddUnloadHook(function()
  UpdateBeat:RemoveListener(hotkeyListener)
end)
