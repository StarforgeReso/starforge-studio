local R = require('ext.utils.reflection')

local emptyArray = tolua.toarray({}, typeof(System.Object))
local oneElementArray = tolua.toarray({0}, typeof(System.Object))

local function zlistCount(zlist)
  local get_Count = R.GetPublicMethod(zlist:GetType(), 'get_Count')
  return get_Count:Invoke(zlist, emptyArray)
end

local function zlistGet(zlist, index)
  R.SetArrayInt(oneElementArray, 0, index)
  local get_Item = R.GetPublicMethod(zlist:GetType(), 'get_Item')
  return get_Item:Invoke(zlist, oneElementArray)
end

local function zlistClear(zlist)
  local Clear = R.GetPublicMethod(zlist:GetType(), 'Clear')
  return Clear:Invoke(zlist, emptyArray)
end

local function zlist_Add(zlist, item)
  local Add = R.GetPublicMethod(zlist:GetType(), 'Add')
  local array = tolua.toarray({item}, typeof(System.Object))
  return Add:Invoke(zlist, array)
end

return {
  Count = zlistCount,
  Get = zlistGet,
  Clear = zlistClear,
  Add = zlist_Add,
}