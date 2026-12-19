local unload = require("ext.utils.unload")

local Camerasys_main_pcView = require("ui.view.camerasys_main_pc_view")

local permitOneCallback = false

local Camerasys_main_pcView_OnActive_orig = Camerasys_main_pcView.OnActive
local function Camerasys_main_pcView_OnActive(self)
  permitOneCallback = true  -- they call onMemberListTypeChanged there, and we need it to run
  Camerasys_main_pcView_OnActive_orig(self)
end
Camerasys_main_pcView.OnActive = Camerasys_main_pcView_OnActive

local Camerasys_main_pcView_onMemberListTypeChanged_orig = Camerasys_main_pcView.onMemberListTypeChanged
local function Camerasys_main_pcView_onMemberListTypeChanged(self, listType)
  -- they call this without a check when switching active character to player, causing a list refresh!!!
  if self.cameraMemberVM_:GetCurrentMemberListType() == listType and not permitOneCallback then
    return
  end
  Camerasys_main_pcView_onMemberListTypeChanged_orig(self, listType)
  permitOneCallback = false
end
Camerasys_main_pcView.onMemberListTypeChanged = Camerasys_main_pcView_onMemberListTypeChanged


unload.AddUnloadHook(function()
  Camerasys_main_pcView.OnActive = Camerasys_main_pcView_OnActive_orig
  Camerasys_main_pcView.onMemberListTypeChanged = Camerasys_main_pcView_onMemberListTypeChanged_orig
end)