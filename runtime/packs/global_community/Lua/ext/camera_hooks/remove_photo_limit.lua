local unload = require("ext.utils.unload")

local album_main_data = Z.DataMgr.Get("album_main_data")
album_main_data.TemporaryPhotoMaxNum = 10000

local LsqLiteMgr_GetDataByKey_orig = Z.LsqLiteMgr.GetDataByKey
local function LsqLiteMgr_GetDataByKey(dbTableName, pbName, key)
  if dbTableName == "album_info" then
    dbTableName = dbTableName .. "_unlimited"
    Z.LsqLiteMgr.CreateTable(dbTableName)
  end
  return LsqLiteMgr_GetDataByKey_orig(dbTableName, pbName, key)
end
Z.LsqLiteMgr.GetDataByKey = LsqLiteMgr_GetDataByKey

local LsqLiteMgr_UpdataData_orig = Z.LsqLiteMgr.UpdataData
local function LsqLiteMgr_UpdataData(dbTableName, pbName, key, data)
  if dbTableName == "album_info" then
    dbTableName = dbTableName .. "_unlimited"
    Z.LsqLiteMgr.CreateTable(dbTableName)
  end
  return LsqLiteMgr_UpdataData_orig(dbTableName, pbName, key, data)
end
Z.LsqLiteMgr.UpdataData = LsqLiteMgr_UpdataData

local LsqLiteMgr_DeleteByKey_orig = Z.LsqLiteMgr.DeleteByKey
local function LsqLiteMgr_DeleteByKey(dbTableName, key)
  if dbTableName == "album_info" then
    dbTableName = dbTableName .. "_unlimited"
    Z.LsqLiteMgr.CreateTable(dbTableName)
  end
  return LsqLiteMgr_DeleteByKey_orig(dbTableName, key)
end
Z.LsqLiteMgr.DeleteByKey = LsqLiteMgr_DeleteByKey



local Album_container_temporaryView = require("ui.view.album_container_temporary_view")
local Album_container_temporaryView_OnActive_orig = Album_container_temporaryView.OnActive
local function Album_container_temporaryView_OnActive(self)
  Album_container_temporaryView_OnActive_orig(self)
  self.uiBinder.total_num_lab.text = ""
end
Album_container_temporaryView.OnActive = Album_container_temporaryView_OnActive


unload.AddUnloadHook(function()
  Z.LsqLiteMgr.GetDataByKey = LsqLiteMgr_GetDataByKey_orig
  Z.LsqLiteMgr.UpdataData = LsqLiteMgr_UpdataData_orig
  Z.LsqLiteMgr.DeleteByKey = LsqLiteMgr_DeleteByKey_orig
  Album_container_temporaryView.OnActive = Album_container_temporaryView_OnActive_orig
end)
