local unload = require("ext.utils.unload")

-- rest of logic is in ext.camera.ik_helper (it needs to wait for the model to load)

local CameraMemberVM = require("ui.view_model.camera_member_vm")
local CameraMemberVM_CreateModel_orig = CameraMemberVM.CreateModel
local function CameraMemberVM_CreateModel(self, entity, charID)
  local model = CameraMemberVM_CreateModel_orig(self, entity, charID)
  if entity and model then
    local srcModel = entity.Model
    model:SetLuaIntAttr(Z.ModelAttr.EModelAnimIKType, srcModel:GetLuaAttr(Z.ModelAttr.EModelAnimIKType).Value)
  end
  return model
end
CameraMemberVM.CreateModel = CameraMemberVM_CreateModel


unload.AddUnloadHook(function()
  CameraMemberVM.CreateModel = CameraMemberVM_CreateModel_orig
end)