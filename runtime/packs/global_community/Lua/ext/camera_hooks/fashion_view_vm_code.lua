local fashionTbl = Z.TableMgr.GetTable("FashionTableMgr")
local itemTbl = Z.TableMgr.GetTable("ItemTableMgr")
local fashionData = Z.DataMgr.Get("fashion_data")
local fashionVM = Z.VMMgr.GetVM("fashion")

local function checkStyleVisible(model, fashionRow)
  local gender = model.ModelGender:ToInt()
  local itemRow = itemTbl.GetRow(fashionRow.Id)
  if itemRow and itemRow.SexLimit ~= gender and itemRow.SexLimit ~= 0 then
    return false
  end
  return true
end
-- bunch of copy pasted code
local getClientUsingFashionId = function(originalFashionId)
  local fashionId = fashionData:GetAdvanceSelectData(originalFashionId)
  if fashionId then
    return fashionId
  end
end
local sortStyleData = function(left, right)
  local leftFashionRow = fashionTbl.GetRow(left.fashionId)
  local rightFashionRow = fashionTbl.GetRow(right.fashionId)
  if leftFashionRow and rightFashionRow and leftFashionRow.SortID ~= rightFashionRow.SortID then
    return leftFashionRow.SortID < rightFashionRow.SortID
  end
  return leftFashionRow.Id > rightFashionRow.Id
end
local createStyleDataList = function(region, fashionIdList)
  local dataList = {}
  local selectFashion = fashionData:GetWear(region)
  for _, fashionId in ipairs(fashionIdList) do
    local wearFashionId = fashionId
    if selectFashion and selectFashion.wearFashionId and selectFashion.fashionId == fashionId then
      wearFashionId = selectFashion.wearFashionId
    else
      local clientUsingFashionId = getClientUsingFashionId(fashionId)
      if clientUsingFashionId then
        wearFashionId = clientUsingFashionId
      else
        wearFashionId = fashionVM.GetServerUsingFashionId(fashionId)
      end
    end
    local styleData = {}
    styleData.fashionId = fashionId
    styleData.wearFashionId = wearFashionId
    styleData.isUnlock = true
    table.insert(dataList, styleData)
  end
  return dataList
end

local addFashionWearData = function(dataList, region, model)
  for fashionId, fashionRow in pairs(fashionTbl.GetDatas()) do
    local row = fashionVM.GetFashionAdvanced(fashionId)
    if not row then
      local itemRow = itemTbl.GetRow(fashionId, true)
      if itemRow and itemRow.Type == region and checkStyleVisible(model, fashionRow) then
        table.insert(dataList, fashionId)
      end
    end
  end
end
local function getStyleDataListByRegion(model, region)
  -- copy paste unfortuantely
  local fashionIdList = {}
  addFashionWearData(fashionIdList, region, model)
  local otherRegion
  if region == E.FashionRegion.Headwear then
    otherRegion = E.FashionRegion.HeadWearSecond
  elseif region == E.FashionRegion.HeadWearSecond then
    otherRegion = E.FashionRegion.Headwear
  end
  if otherRegion then
    addFashionWearData(fashionIdList, otherRegion, model)
  end

  local needSortList = createStyleDataList(region, fashionIdList)
  table.sort(needSortList, sortStyleData)

  local nullData = {}
  nullData.fashionId = 0
  table.insert(needSortList, 1, nullData)

  return needSortList
end

-- fashion_settting_vm
local checkFashionRegionWear = function(region, isHide)
  if isHide then
    return
  end
  local data = Z.DataMgr.Get("fashion_data")
  local styleData = data:GetWear(region)
  if not styleData or styleData.fashionId <= 0 then
    return
  end
  local colorData = data:GetColor(styleData.fashionId)
  if not colorData then
    return
  end
  local fashionVM = Z.VMMgr.GetVM("fashion")
  fashionVM.ShowFashionColor(styleData.fashionId)
end

return {
  GetStyleDataListByRegion = getStyleDataListByRegion,

  CheckFashionRegionWear = checkFashionRegionWear,
}