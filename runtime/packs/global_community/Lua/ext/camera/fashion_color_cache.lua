local cjson = require("cjson")

local function convertFashionColorData(list)
  local retObj = {}
  for i = 0, list.count - 1 do
    local el = list[i]

    local arr = {}
    for j = 0, el.BaseColor.count - 1 do
      local el2 = el.BaseColor[j]
      table.insert(arr, {el2.x, el2.y, el2.z})
    end
    -- pad to 6 elements
    for j = el.BaseColor.count, 5 do
      table.insert(arr, nil)
    end
    if el.AttachmentColor.count > 1 then
      local el2 = el.AttachmentColor[1]
      table.insert(arr, {el2.x, el2.y, el2.z})
    end
    retObj[tostring(el.FashionID)] = arr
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
  local data = cjson.decode(content)
  return data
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

  -- read old data
  local oldData = loadOutfitData(charId)

  -- merge and write back
  local newData = convertFashionColorData(list)
  local hasChanges = false
  for k,v in pairs(newData) do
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
    local content = cjson.encode(oldData)
    file:write(content)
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