local unload = require("ext.utils.unload")

local minimapVM = Z.VMMgr.GetVM("minimap")

local minimapVM_CheckIsSameGroup = minimapVM.CheckIsSameGroup

local minimapVM_CheckSceneID_orig = minimapVM.CheckSceneID
local function minimapVM_CheckSceneID(sceneId, isIgnoreTips)
  return true
end
minimapVM.CheckSceneID = minimapVM_CheckSceneID

local minimapVM_OpenEnlargedminimap_orig = minimapVM.OpenEnlargedminimap
local function minimapVM_OpenEnlargedminimap(sceneId, layer, callback)
  if sceneId ~= nil then
    sceneId = tonumber(sceneId)
    if sceneId == nil or sceneId == 0 then
      logError("[OpenEnlargedminimap] error, sceneId is nil or 0")
      return
    end
  end
  local viewData = {}
  viewData.sceneId = sceneId
  viewData.layer = layer
  viewData.callback = callback
  Z.UIMgr:OpenView("map_main", viewData)
end
minimapVM.OpenEnlargedminimap = minimapVM_OpenEnlargedminimap

local mapVM = Z.VMMgr.GetVM("map")
local mapVM_GetCurSceneGroupList_orig = mapVM.GetCurSceneGroupList
local function mapVM_GetCurSceneGroupList(curSceneId)
  local ret = mapVM_GetCurSceneGroupList_orig(curSceneId)
  if not minimapVM_CheckIsSameGroup(7) then
    local ret2 = mapVM_GetCurSceneGroupList_orig(7)
    for i = 1, #ret2 do
      table.insert(ret, ret2[i])
    end
  end
  return ret
end
mapVM.GetCurSceneGroupList = mapVM_GetCurSceneGroupList

unload.AddUnloadHook(function()
  minimapVM.CheckSceneID = minimapVM_CheckSceneID_orig
  minimapVM.OpenEnlargedminimap = minimapVM_OpenEnlargedminimap_orig
  mapVM.GetCurSceneGroupList = mapVM_GetCurSceneGroupList_orig
end)