local cjson = require("cjson")

local function readVec(v)
  if v == nil then return nil end
  local okW, w = pcall(function() return v.w end)
  if okW and type(w) == "number" then
    return { v.x, v.y, v.z, w }
  end
  return { v.x, v.y, v.z }
end

local function convertFashionColorData(list)
  local retObj = {}
  for i = 0, list.count - 1 do
    local el = list[i]
    local baseArr = {}
    if el.BaseColor ~= nil then
      for j = 0, el.BaseColor.count - 1 do
        baseArr[j + 1] = readVec(el.BaseColor[j])
      end
    end
    local attArr = {}
    if el.AttachmentColor ~= nil then
      for j = 0, el.AttachmentColor.count - 1 do
        attArr[j + 1] = readVec(el.AttachmentColor[j])
      end
    end
    retObj[tostring(el.FashionID)] = {
      v = 2,
      base = baseArr,
      attach = attArr,
    }
  end
  return retObj
end

local function createSavePath(charId)
  local dir = UnityEngine.Application.persistentDataPath .. "/fashion_color_data/"
  Z.LuaBridge.MakeDirectoryExist(dir)
  return dir .. tostring(charId) .. ".json"
end

local function loadOutfitData(charId)
  local path = createSavePath(charId)
  local file = io.open(path, "r+b")
  if not file then
    return {}
  end
  local content = file:read("*a")
  file:close()
  local ok, data = pcall(cjson.decode, content)
  return (ok and type(data) == "table") and data or {}
end

local EntChar = Z.PbEnum("EEntityType", "EntChar")
local function saveOutfitData(charId)
  local entityVM = Z.VMMgr.GetVM("entity")
  local uuid = entityVM.EntIdToUuid(charId, EntChar)
  local entity = Z.EntityMgr:GetEntity(uuid)
  if entity == nil then
    return
  end

  local list = entity:GetLuaAttr(Z.LocalAttr.EWearFashion).Value
  if not list then
    return
  end

  local oldData = loadOutfitData(charId)
  local newData = convertFashionColorData(list)
  local hasChanges = false
  for k, v in pairs(newData) do
    if cjson.encode(oldData[k]) ~= cjson.encode(v) then
      hasChanges = true
    end
    oldData[k] = v
  end
  if hasChanges then
    local path = createSavePath(charId)
    local file = io.open(path, "w+b")
    if not file then
      logError("Failed to open file for writing: " .. path)
      return
    end
    file:write(cjson.encode(oldData))
    file:close()
  end
end

local function saveAllOutfitData()
  for i = 0, Z.EntityMgr.CharIdList.Count - 1 do
    local charId = Z.EntityMgr.CharIdList[i]
    saveOutfitData(charId)
  end
end

saveAllOutfitData()

return {
  SaveOutfitData = saveOutfitData,
  SaveAllOutfitData = saveAllOutfitData,
  LoadOutfitData = loadOutfitData,
}
