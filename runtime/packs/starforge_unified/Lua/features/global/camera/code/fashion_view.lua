local R = require 'ext.utils.reflection'
local unload = require("ext.utils.unload")
local fashionColorCache = require("ext.camera.fashion_color_cache")

local uiConfig = require "ui.ui_config"

local customActive = false
local function isUseGameBg()
  return customActive or not uiConfig.fashion_system.IsUnrealScene
end

local charId = -1
local model = nil
local originalFashionData = nil
local function setCustomMode(targetCharId, targetModel, targetOriginalFashionData)
  customActive = true
  charId = targetCharId
  model = targetModel
  originalFashionData = targetOriginalFashionData
  uiConfig.fashion_system.ViewType = Z.UI.EType.Standalone
  uiConfig.fashion_system.IsUnrealScene = false
end
local function resetCustomMode()
  customActive = false
  charId = -1
  model = nil
  originalFashionData = nil
  uiConfig.fashion_system.ViewType = Z.UI.EType.Exclusive
  uiConfig.fashion_system.IsUnrealScene = true
end

local function cloneFashionData(data)
  local cloneList = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
  for i = 0, data.count-1 do
    cloneList:Add(data[i]:Clone())
  end
  return cloneList
end

local fashionAttrWatcher = tolua.createinstance(typeof('Panda.ZGame.FashionAttrWatcher'))
local FashionAttrWatcher_host_ = R.GetNonPublicField(typeof('Panda.ZGame.FashionAttrWatcher'), 'host_')
local FashionAttrWatcher_OnAttrChanged = tolua.getmethod(typeof('Panda.ZGame.FashionAttrWatcher'), 'OnAttrChanged')
local function resetPlayerApperance()
  FashionAttrWatcher_host_:SetValue(fashionAttrWatcher, Z.EntityMgr.PlayerEnt)
  FashionAttrWatcher_OnAttrChanged:Call(fashionAttrWatcher)
  FashionAttrWatcher_host_:SetValue(fashionAttrWatcher, nil)
end

local FashionData = require("ui.model.fashion_data")

local function convertRgbToHsv(r, g, b)
  local h, s, v = Color.RGBToHSV(Color.New(r, g, b, 1))
  return { h = h * 360, s = s * 100, v = v * 100 }
end

local FashionData_InitFashionData_orig = FashionData.InitFashionData
local function FashionData_InitFashionData(self, ...)
  if isUseGameBg() and model ~= nil then
    self:Clear()

    -- copy over OUR dye info first
    for fashionId, dyeingInfo in pairs(Z.ContainerMgr.CharSerialize.fashion.fashionDatas) do
      for area, vec3 in pairs(dyeingInfo.colors) do
        local hsv = self:convertProtoVectorToHSV(fashionId, vec3)
        self:SetColor(fashionId, area, hsv)
      end
      if dyeingInfo.attachmentColor then
        for area = E.EFashionColorAreaType.Socks1, E.EFashionColorAreaType.Socks4 do
          local vec3 = dyeingInfo.attachmentColor[area - E.EFashionColorAreaType.Socks1 + 1]
          if vec3 ~= nil then
            local hsv = self:convertProtoVectorToHSV(fashionId, vec3)
            self:SetColor(fashionId, area, hsv)
          end
        end
      end
    end

    -- try to load cached data (supports both legacy flat arrays and v2 {base, attach} 10-slot format)
    local cachedColorData = fashionColorCache.LoadOutfitData(charId)
    if cachedColorData then
      for fashionId, entry in pairs(cachedColorData) do
        local fidNum = tonumber(fashionId)
        if fidNum and type(entry) == "table" then
          if entry.v == 2 then
            for j, rgb in ipairs(entry.base or {}) do
              if type(rgb) == "table" and rgb[1] ~= nil then
                self:SetColor(fidNum, j - 1, convertRgbToHsv(rgb[1], rgb[2], rgb[3]))
              end
            end
            for j, rgb in ipairs(entry.attach or {}) do
              if j >= 2 and type(rgb) == "table" and rgb[1] ~= nil and E and E.EFashionColorAreaType and E.EFashionColorAreaType.Socks1 then
                local area = E.EFashionColorAreaType.Socks1 + (j - 2)
                self:SetColor(fidNum, area, convertRgbToHsv(rgb[1], rgb[2], rgb[3]))
              end
            end
          else
            for area, rgb in pairs(entry) do
              if type(area) == "number" and type(rgb) == "table" and rgb[1] ~= nil then
                self:SetColor(fidNum, area - 1, convertRgbToHsv(rgb[1], rgb[2], rgb[3]))
              end
            end
          end
        end
      end
    end
    
    local list = model:GetLuaAttr(Z.LocalAttr.EWearFashion).Value
    if list == nil then
      list = Z.EntityMgr.PlayerEnt:GetLuaAttr(Z.LocalAttr.EWearFashion).Value
    end
    local fashionTbl = Z.TableMgr.GetTable("FashionTableMgr")
    local fashionAdvancedTbl = Z.TableMgr.GetTable("FashionAdvancedTableMgr")
    for i = 0, list.count - 1 do
      local el = list[i]

      for j = 0, el.BaseColor.count - 1 do
        local el2 = el.BaseColor[j]
        self:SetColor(el.FashionID, j, convertRgbToHsv(el2.x, el2.y, el2.z))
      end
      for area = E.EFashionColorAreaType.Socks1, E.EFashionColorAreaType.Socks4 do
        local j = area - E.EFashionColorAreaType.Socks1 + 1
        if el.AttachmentColor.count >= j then
          local el2 = el.AttachmentColor[j]
          self:SetColor(el.FashionID, area, convertRgbToHsv(el2.x, el2.y, el2.z))
        end
      end
    
      local styleData = {}
      styleData.wearFashionId = el.FashionID
      styleData.fashionId = el.FashionID
      local row = fashionAdvancedTbl.GetRow(el.FashionID, true)
      if row then
        styleData.fashionId = row.FashionId
      end
      styleData.isUnlock = true

      local row = fashionTbl.GetRow(styleData.fashionId, true)
      if row then
        if row.Type == E.FashionRegion.Headwear and self.wearDict_[row.Type] ~= nil then
          self.wearDict_[E.FashionRegion.HeadWearSecond] = styleData
        else
          self.wearDict_[row.Type] = styleData
        end
      end
    end
    return
  end
  FashionData_InitFashionData_orig(self, ...)
end
FashionData.InitFashionData = FashionData_InitFashionData

local Fashion_systemView = require("ui.view.fashion_system_view")

local Fashion_systemView_CustomClose_orig = Fashion_systemView.CustomClose
local function Fashion_systemView_CustomClose(self)
  if isUseGameBg() and model ~= nil and model == Z.EntityMgr.PlayerEnt.Model then
    local lwe = package.loaded["ext.misc.local_wardrobe_emotes"]
    if type(lwe) == "table" then
      if type(lwe.CaptureCurrentOutfit) == "function" then
        pcall(lwe.CaptureCurrentOutfit)
      end
      if type(lwe.AutoSaveActiveOutfitDye) == "function" then
        pcall(lwe.AutoSaveActiveOutfitDye)
      end
    end
  end
  Fashion_systemView_CustomClose_orig(self)
  local cameraView = Z.UIMgr:GetView("camerasys_main_pc")
  if cameraView then
    cameraView:showOrHideView(true) -- show back ui
  end
  resetCustomMode()
end
Fashion_systemView.CustomClose = Fashion_systemView_CustomClose

local Fashion_systemView_OnDestory_orig = Fashion_systemView.OnDestory
local function Fashion_systemView_OnDestory(self)
  if isUseGameBg() then
    return
  end
  Fashion_systemView_OnDestory_orig(self)
end
Fashion_systemView.OnDestory = Fashion_systemView_OnDestory

local Fashion_systemView_OnActive_orig = Fashion_systemView.OnActive
local function Fashion_systemView_OnActive(self)
  Fashion_systemView_OnActive_orig(self)

  if isUseGameBg() then
    self.uiBinder.Ref:SetVisible(self.uiBinder.btn_member_center, false) -- always hide member center
    self.uiBinder.node_schedule.Ref.UIComp:SetVisible(false) -- always hide collection progress

    Z.UIMgr:SetUIViewInputIgnore(self.viewConfigKey, 4294967293, false) -- bring back rotation and movement control
  end
end
Fashion_systemView.OnActive = Fashion_systemView_OnActive

local Fashion_systemView_OnDeActive_orig = Fashion_systemView.OnDeActive
local function Fashion_systemView_OnDeActive(self)
  if isUseGameBg() then
    pcall(function()
      Z.UIMgr:SetUIViewInputIgnore(self.viewConfigKey, 4294967293, true) -- undo code in OnActive to avoid error (SetUIViewInputIgnore is a counter, not a flag)
    end)
    pcall(Fashion_systemView_OnDeActive_orig, self)
    return
  end
  pcall(Fashion_systemView_OnDeActive_orig, self)
end
Fashion_systemView.OnDeActive = Fashion_systemView_OnDeActive

local Fashion_systemView_initPlayerModel_orig = Fashion_systemView.initPlayerModel
local function Fashion_systemView_initPlayerModel(self)
  if isUseGameBg() then
    return
  end
  Fashion_systemView_initPlayerModel_orig(self)
end
Fashion_systemView.initPlayerModel = Fashion_systemView_initPlayerModel

local Fashion_systemView_initFashionCamera_orig = Fashion_systemView.initFashionCamera
local function Fashion_systemView_initFashionCamera(self)
  if isUseGameBg() then
    return
  end
  Fashion_systemView_initFashionCamera_orig(self)
end
Fashion_systemView.initFashionCamera = Fashion_systemView_initFashionCamera

local Fashion_systemView_refreshModelAction_orig = Fashion_systemView.refreshModelAction
local function Fashion_systemView_refreshModelAction(self)
  if isUseGameBg() then
    return
  end
  Fashion_systemView_refreshModelAction_orig(self)
end
Fashion_systemView.refreshModelAction = Fashion_systemView_refreshModelAction

local Fashion_systemView_changeCameraFocus_orig = Fashion_systemView.changeCameraFocus
local function Fashion_systemView_changeCameraFocus(self)
  if isUseGameBg() then
    return
  end
  pcall(Fashion_systemView_changeCameraFocus_orig, self)
end
Fashion_systemView.changeCameraFocus = Fashion_systemView_changeCameraFocus

local Fashion_systemView_onModelDrag_orig = Fashion_systemView.onModelDrag
local function Fashion_systemView_onModelDrag(self, eventData)
  if isUseGameBg() then
    Z.PlayerInputController:Rotation(eventData.delta)
    return
  end
  Fashion_systemView_onModelDrag_orig(self, eventData)
end
Fashion_systemView.onModelDrag = Fashion_systemView_onModelDrag

local Object_GetType = tolua.getmethod(typeof(System.Object), 'GetType')
local EAttrLocalType_type = typeof('Panda.ZGame.EAttrLocalType')

local Fashion_systemView_onFashionAttrChange_orig = Fashion_systemView.onFashionAttrChange
local function Fashion_systemView_onFashionAttrChange(self, attrType, ...)
  if isUseGameBg() and model ~= nil then
    model:SetLuaAttr(attrType, ...)
    if model == Z.EntityMgr.PlayerEnt.Model and Object_GetType:Call(attrType) == EAttrLocalType_type then
      Z.EntityMgr.PlayerEnt:SetLuaAttr(attrType, model:GetLuaAttr(attrType))
    end
    return
  end
  Fashion_systemView_onFashionAttrChange_orig(self, attrType, ...)
end
Fashion_systemView.onFashionAttrChange = Fashion_systemView_onFashionAttrChange

local Fashion_systemView_SetLuaIntModelAttr_orig = Fashion_systemView.SetLuaIntModelAttr
local function Fashion_systemView_SetLuaIntModelAttr(self, attrType, v)
  if isUseGameBg() and model ~= nil and attrType == Z.ModelAttr.EModelDisplayWeaponSkinId and v ~= 0 then
    local weaponSkinTable = Z.TableMgr.GetTable("WeaponSkinTableMgr").GetRow(v, true)
    if weaponSkinTable then
      model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, "")
      model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, "")
      model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, weaponSkinTable.Model[1])
      model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, weaponSkinTable.Model[2])
      if model == Z.EntityMgr.PlayerEnt.Model then
        local lwe = package.loaded["ext.misc.local_wardrobe_emotes"]
        if type(lwe) == "table" and type(lwe.MarkCustomWeaponSelected) == "function" then
          pcall(lwe.MarkCustomWeaponSelected)
        end
      end
    end
    return
  end
  Fashion_systemView_SetLuaIntModelAttr_orig(self, attrType, v)
end
Fashion_systemView.SetLuaIntModelAttr = Fashion_systemView_SetLuaIntModelAttr

local Fashion_systemView_refreshDpd_orig = Fashion_systemView.refreshDpd
local function Fashion_systemView_refreshDpd(self)
  if isUseGameBg() then
    -- mark as professions as unlocked
    local weaponVm = Z.VMMgr.GetVM("weapon")
    local CheckWeaponUnlock_orig = weaponVm.CheckWeaponUnlock
    weaponVm.CheckWeaponUnlock = function(self, weaponId)
      return true
    end
    Fashion_systemView_refreshDpd_orig(self)
    weaponVm.CheckWeaponUnlock = CheckWeaponUnlock_orig
    return
  end
  Fashion_systemView_refreshDpd_orig(self)
end
Fashion_systemView.refreshDpd = Fashion_systemView_refreshDpd

local Fashion_systemView_refreshCustomBtn_orig = Fashion_systemView.refreshCustomBtn
local function Fashion_systemView_refreshCustomBtn(self, isShowCustom, customlab, func, isDisable, view)
  if isUseGameBg() then
    Fashion_systemView_refreshCustomBtn_orig(self, false)
    return
  end
  Fashion_systemView_refreshCustomBtn_orig(self, isShowCustom, customlab, func, isDisable, view)
end
Fashion_systemView.refreshCustomBtn = Fashion_systemView_refreshCustomBtn

local Fashion_systemView_OnInputBack_orig = Fashion_systemView.OnInputBack
local function Fashion_systemView_OnInputBack(self, isShowCustom, customlab, func, isDisable, view)
  if isUseGameBg() then
    if self.isOpenStyle_ then
      self.fashionVM_.CloseFashionSystemView()
    else
      self:OpenStyleView()
    end
    return
  end
  Fashion_systemView_OnInputBack_orig(self, isShowCustom, customlab, func, isDisable, view)
end
Fashion_systemView.OnInputBack = Fashion_systemView_OnInputBack


-- fashionVM
local vmCode = require("ext.camera_hooks.fashion_view_vm_code")
local fashionVM = Z.VMMgr.GetVM("fashion")
local fashionVM_GetStyleDataListByRegion_orig = fashionVM.GetStyleDataListByRegion
local function fashionVM_GetStyleDataListByRegion(region)
  if isUseGameBg() and model ~= nil then
    return vmCode.GetStyleDataListByRegion(model, region)
  end
  return fashionVM_GetStyleDataListByRegion_orig(region)
end
fashionVM.GetStyleDataListByRegion = fashionVM_GetStyleDataListByRegion

local fashionVM_RevertAllFashionWear_orig = fashionVM.RevertAllFashionWear
local function fashionVM_RevertAllFashionWear()
  if isUseGameBg() and model ~= nil then
    if model == Z.EntityMgr.PlayerEnt.Model then
      resetPlayerApperance()
    elseif originalFashionData ~= nil then
      model:SetLuaAttr(Z.LocalAttr.EWearFashion, cloneFashionData(originalFashionData))
    end
  end
  return fashionVM_RevertAllFashionWear_orig()
end
fashionVM.RevertAllFashionWear = fashionVM_RevertAllFashionWear


-- fashionSettingVM
local fashionSettingVM = Z.VMMgr.GetVM("fashion_setting")
local fashionSettingVM_GetCurFashionSettingRegionDict_orig = fashionSettingVM.GetCurFashionSettingRegionDict
local function fashionSettingVM_GetCurFashionSettingRegionDict()
  if isUseGameBg() and model ~= nil then
    local list = model:GetLuaAttr(Z.LocalAttr.EWearSetting).Value
    if list == nil then
      list = Z.EntityMgr.PlayerEnt:GetLuaAttr(Z.LocalAttr.EWearSetting).Value
    end
    local ContainerMgr_bak = Z.ContainerMgr
    Z.ContainerMgr = { CharSerialize = { settingData = { settingMap = { [201] = list } } } }
    local ret = fashionSettingVM_GetCurFashionSettingRegionDict_orig()
    Z.ContainerMgr = ContainerMgr_bak
    return ret
  end
  return fashionSettingVM_GetCurFashionSettingRegionDict_orig()
end
fashionSettingVM.GetCurFashionSettingRegionDict = fashionSettingVM_GetCurFashionSettingRegionDict

local fashionSettingVM_GetFashionRegionIsHide_orig = fashionSettingVM.GetFashionRegionIsHide
local function fashionSettingVM_GetFashionRegionIsHide(region)
  if isUseGameBg() and model ~= nil then
    local allSetting = fashionSettingVM_GetCurFashionSettingRegionDict()
    return allSetting[region] == 2
  end
  return fashionSettingVM_GetFashionRegionIsHide_orig(region)
end
fashionSettingVM.GetFashionRegionIsHide = fashionSettingVM_GetFashionRegionIsHide

local fashionSettingVM_SetSingleFashionRegionIsHide_orig = fashionSettingVM.SetSingleFashionRegionIsHide
local function fashionSettingVM_SetSingleFashionRegionIsHide(region, isHide)
  if isUseGameBg() and model ~= nil then
    local regionDict = fashionSettingVM_GetCurFashionSettingRegionDict()
    local orig = regionDict[region]
    regionDict[region] = isHide and 2 or 1
    local str = fashionSettingVM.RegionDictToSettingStr(regionDict)
    Z.EventMgr:Dispatch(Z.ConstValue.FashionAttrChange, Z.LocalAttr.EWearSetting, str)
    Z.EventMgr:Dispatch(Z.ConstValue.Fashion.FashionSettingChange)
    return
  end
  return fashionSettingVM_SetSingleFashionRegionIsHide_orig(region, isHide)
end
fashionSettingVM.SetSingleFashionRegionIsHide = fashionSettingVM_SetSingleFashionRegionIsHide


unload.AddUnloadHook(function()
  FashionData.InitFashionData = FashionData_InitFashionData_orig
  Fashion_systemView.CustomClose = Fashion_systemView_CustomClose_orig
  Fashion_systemView.OnActive = Fashion_systemView_OnActive_orig
  Fashion_systemView.OnDestory = Fashion_systemView_OnDestory_orig
  Fashion_systemView.OnDeActive = Fashion_systemView_OnDeActive_orig
  Fashion_systemView.initPlayerModel = Fashion_systemView_initPlayerModel_orig
  Fashion_systemView.initFashionCamera = Fashion_systemView_initFashionCamera_orig
  Fashion_systemView.refreshModelAction = Fashion_systemView_refreshModelAction_orig
  Fashion_systemView.changeCameraFocus = Fashion_systemView_changeCameraFocus_orig
  Fashion_systemView.onModelDrag = Fashion_systemView_onModelDrag_orig
  Fashion_systemView.onFashionAttrChange = Fashion_systemView_onFashionAttrChange_orig
  Fashion_systemView.SetLuaIntModelAttr = Fashion_systemView_SetLuaIntModelAttr_orig
  Fashion_systemView.refreshDpd = Fashion_systemView_refreshDpd_orig
  Fashion_systemView.refreshCustomBtn = Fashion_systemView_refreshCustomBtn_orig
  Fashion_systemView.OnInputBack = Fashion_systemView_OnInputBack_orig
  fashionVM.GetStyleDataListByRegion = fashionVM_GetStyleDataListByRegion_orig
  fashionVM.RevertAllFashionWear = fashionVM_RevertAllFashionWear_orig
  fashionSettingVM.GetCurFashionSettingRegionDict = fashionSettingVM_GetCurFashionSettingRegionDict_orig
  fashionSettingVM.GetFashionRegionIsHide = fashionSettingVM_GetFashionRegionIsHide_orig
  fashionSettingVM.SetSingleFashionRegionIsHide = fashionSettingVM_SetSingleFashionRegionIsHide_orig
end)

return {
  SetCustomMode = setCustomMode,
  GetEditingModel = function() return isUseGameBg() and model or nil end,
}