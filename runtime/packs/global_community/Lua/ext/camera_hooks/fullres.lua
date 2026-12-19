local unload = require("ext.utils.unload")


local keyboard = require "ext.utils.keyboard"
local KeyCode = keyboard.KeyCode


local function isFullResEnabled()
  return keyboard.GetKey(KeyCode.LeftControl)
end

-- hook Camera_photo_mainView
local Camera_photo_mainView = require("ui.view.camera_photo_main_view")
local Camera_photo_mainView_initParam_orig = Camera_photo_mainView.initParam
local function Camera_photo_mainView_initParam(self)
  Camera_photo_mainView_initParam_orig(self)
  if isFullResEnabled() then
    self.designWidth_ = self.curSceenSize_.x
    self.designHeight_ = self.curSceenSize_.y
  end
end
Camera_photo_mainView.initParam = Camera_photo_mainView_initParam

-- hook camerasys VM
local camerasys = Z.VMMgr.GetVM("camerasys")
local camerasys_GetTakePhotoSize_orig = camerasys.GetTakePhotoSize
local function camerasys_GetTakePhotoSize()
  if isFullResEnabled() then
    return Z.UIRoot.CurScreenSize.x, Z.UIRoot.CurScreenSize.y
  end
  return camerasys_GetTakePhotoSize_orig()
end
camerasys.GetTakePhotoSize = camerasys_GetTakePhotoSize

-- Hook Camerasys_main_pcView
local Camerasys_main_pcView = require("ui.view.camerasys_main_pc_view")
local Camerasys_main_pcView_getScreenshotRect_orig = Camerasys_main_pcView.getScreenshotRect
local function Camerasys_main_pcView_getScreenshotRect(self, photoWidth, photoHeight)
  if isFullResEnabled() then
    return Vector2.New(0, 0)
  end
  return Camerasys_main_pcView_getScreenshotRect_orig(self, photoWidth, photoHeight)
end
Camerasys_main_pcView.getScreenshotRect = Camerasys_main_pcView_getScreenshotRect

local Camerasys_main_pcView_getResizeTexture_orig = Camerasys_main_pcView.getResizeTexture
local function Camerasys_main_pcView_getResizeTexture(self, oriId, effectId)
  if isFullResEnabled() then
    return oriId
  end
  return Camerasys_main_pcView_getResizeTexture_orig(self, oriId, effectId)
end
Camerasys_main_pcView.getResizeTexture = Camerasys_main_pcView_getResizeTexture



unload.AddUnloadHook(function()
  Camera_photo_mainView.initParam = Camera_photo_mainView_initParam_orig
  camerasys.GetTakePhotoSize = camerasys_GetTakePhotoSize_orig
  Camerasys_main_pcView.getScreenshotRect = Camerasys_main_pcView_getScreenshotRect_orig
  Camerasys_main_pcView.getResizeTexture = Camerasys_main_pcView_getResizeTexture_orig
end)
