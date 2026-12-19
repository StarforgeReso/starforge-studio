local unload = require("ext.utils.unload")

local camerasys = Z.VMMgr.GetVM("camerasys")
local camerasys_InitSelfLookAtCamera = camerasys.InitSelfLookAtCamera
function camerasys.InitSelfLookAtCamera()
end

unload.AddUnloadHook(function()
  camerasys.InitSelfLookAtCamera = camerasys_InitSelfLookAtCamera
end)
