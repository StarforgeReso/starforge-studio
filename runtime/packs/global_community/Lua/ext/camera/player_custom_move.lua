
local R = require 'ext.utils.reflection'

local keyboard = require "ext.utils.keyboard"
local KeyCode = keyboard.KeyCode
local mouse = require "ext.utils.mouse"
local customInput = require "ext.camera.custom_input"
local freeCam = require "ext.camera.free_camera"
local lookUtils = require "ext.camera.look_utils"
local InputBlockHelper = require("ext.camera.input_block_helper").InputBlockHelper

local F_get_MoveModuleComp = tolua.getmethod(typeof(Panda.ZGame.ZEntity), 'get_MoveModuleComp')
local f_modelSyncType_ = R.GetNonPublicField(typeof('Panda.ZGame.MoveModuleComp'), 'modelSyncType_')

local EModelBelongFlags_0 = System.Enum.ToObject(typeof('Panda.ZGame.EModelBelongFlags'), 0)

local PlayerCustomMove = {}
local PlayerCustomMove_mt = {__index = PlayerCustomMove}

function PlayerCustomMove.New()
  return setmetatable({
    inputBlockHelper=InputBlockHelper.New(),
    targetUid=0,
    mode=nil,
    savedBelongFlags=nil,
    speed=0,
    rotSpeed=0,
    pointVisObject=nil
  }, PlayerCustomMove_mt)
end

function PlayerCustomMove:Start(targetUid, mode)
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
  self.inputBlockHelper:SetBlocked(true)
  self.targetUid = targetUid
  self.mode = mode

  if self.savedBelongFlags == nil and Z.EntityMgr.PlayerEnt.EntId == targetUid and mode == nil then
    local moveModuleComp = F_get_MoveModuleComp:Call(Z.EntityMgr.PlayerEnt)
    self.savedBelongFlags = f_modelSyncType_:GetValue(moveModuleComp)
    --  logError(tostring(self.savedBelongFlags) .. " save")
    f_modelSyncType_:SetValue(moveModuleComp, EModelBelongFlags_0)
  end

  if self.pointVisObject == nil and mode ~= nil then
    local PrimitiveType_Cube = System.Enum.ToObject(typeof('UnityEngine.PrimitiveType'), 3)
    local prim = UnityEngine.GameObject.CreatePrimitive(PrimitiveType_Cube)
    prim.name = "PlayerCustomMove_PointVis"
    --prim:GetComponent(typeof(UnityEngine.Renderer)):SetMaterial(Z.ResMgr:GetMaterial("Materials/DefaultUnlitColor.mat"))
    prim.transform.localScale = Vector3.New(0.1,0.1,0.1)
    self.pointVisObject = prim
  end
  if self.pointVisObject ~= nil and mode == nil then
    self.pointVisObject:Destroy()
    self.pointVisObject = nil
  end
end

function PlayerCustomMove:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
  if self.savedBelongFlags ~= nil then
    -- logError(tostring(self.savedBelongFlags) .. " restore")
    local moveModuleComp = F_get_MoveModuleComp:Call(Z.EntityMgr.PlayerEnt)
    f_modelSyncType_:SetValue(moveModuleComp, self.savedBelongFlags)
    self.savedBelongFlags = nil
  end
  self.inputBlockHelper:SetBlocked(false)

  if self.pointVisObject ~= nil then
    self.pointVisObject:Destroy()
    self.pointVisObject = nil
  end
end

local EntityAttrExtensions = typeof('Panda.ZGame.EntityAttrExtensions')
local F_GetAttrModelWeaponId = tolua.getmethod(EntityAttrExtensions, 'GetAttrModelWeaponId', typeof(Panda.ZGame.ZModel))
local ZEntity_GetComponent = R.GetPublicMethod(typeof('Panda.ZGame.ZEntity'), 'GetComponent')
local ZEntity_GetComponent_WeaponComp = ZEntity_GetComponent:MakeGenericMethod(typeof('Panda.ZGame.WeaponComp'))
local WeaponComp_ChangeWeapon = tolua.getmethod(typeof('Panda.ZGame.WeaponComp'), 'ChangeWeapon', typeof('System.Int32'))

local PhysxContext_get_DefaultScene = tolua.getmethod(typeof('ZPhysx.Unity.PhysxContext'), 'get_DefaultScene')
local PhysxExt_Raycast = tolua.getmethod(typeof('ZPhysx.PhysxExt'), 'Raycast', typeof('ZPhysx.Easy.PhysxScene'), typeof(UnityEngine.Vector3):MakeByRefType(), typeof(UnityEngine.Vector3):MakeByRefType(), typeof('System.Int32'), typeof('System.Single'), typeof('ZPhysx.RaycastHit'):MakeByRefType())
local RaycastHit_Point = tolua.getfield(typeof('ZPhysx.RaycastHit'), 'Point')
local raycastHit = tolua.createinstance(typeof('ZPhysx.RaycastHit'))

local ModelHelper_LocalPosToWorld = tolua.getmethod(typeof('Panda.ZGame.ZModelHelper'), 'LocalPosToWorld', typeof('Panda.ZGame.ZModel'), typeof(UnityEngine.Vector3):MakeByRefType())

function PlayerCustomMove:Update()
  local isFreeCamPlayerMovement = freeCam.active and freeCam.usePlayerMovementInput

  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  local member = cameraMemberData.MemberListData[self.targetUid]
  if member == nil or member.baseData.model == nil then
    return
  end

  local model = member.baseData.model
  local moveDir = Z.InputMgr:GetVector2(Z.InputActionIds.Move)
  local elevation = customInput:GetElevationInput()
  if moveDir.x == 0 and moveDir.y == 0 and elevation == 0 then
    self.speed = 0
  else
    self.speed = math.min(self.speed + 5 * Time.deltaTime, 5)
  end
  if isFreeCamPlayerMovement then
    self.speed = 0
  end
  

  local deltaPos = Vector3.New(0,0,0)
  deltaPos.x = moveDir.x * self.speed
  deltaPos.z = moveDir.y * self.speed
  deltaPos.y = elevation * self.speed

  local angles = Z.CameraMgr.MainCamera.transform.eulerAngles
  local rotQuat = Quaternion.Euler(Vector3.New(0, angles.y, 0))
  deltaPos = rotQuat * deltaPos * Time.deltaTime

  local pos
  if self.mode == "head" or self.mode == "eyes" then
    local isHead = (self.mode == "head")
    pos = lookUtils.GetHeadOrEyesCurPos(member, isHead)
    pos = ModelHelper_LocalPosToWorld:Call(model, pos)
    pos = pos + deltaPos
    if deltaPos.x ~= 0 or deltaPos.y ~= 0 or deltaPos.z ~= 0 or true then
      local localPos = Z.ModelHelper.LuaWorldPosToLocal(model, pos)
      lookUtils.UpdateHeadOrEyesCurPos(member, localPos, pos, isHead)
    end
  else
    pos = model:GetAttrGoPosition()
    pos = pos + deltaPos
    model:SetAttrGoPosition(pos)
  end

  if self.pointVisObject ~= nil then
    self.pointVisObject.transform.position = pos
  end

  local rotation = customInput:GetPlayerRotationInput()
  if rotation == 0 then
    self.rotSpeed = 0
  else
    self.rotSpeed = math.min(self.rotSpeed + 100 * Time.deltaTime, 100)
  end

  if rotation ~= 0 then
    local cameraVM = Z.VMMgr.GetVM("camerasys")
    local curRotation = cameraVM.GetModelDefaultRotation(model)
    local newRotation = Quaternion.Euler(Vector3.New(0, curRotation + rotation * self.rotSpeed * Time.deltaTime, 0))
    model:SetAttrGoRotation(newRotation)
    --Z.LuaBridge.SetEntityRotation(Z.EntityMgr.MainEnt, newRotation)
  end

  if keyboard.GetKeyDown(KeyCode.Backslash) then
    model:SetLuaAttr(Z.ModelAttr.EModelAnimIKClose, not model:GetLuaAttr(Z.ModelAttr.EModelAnimIKClose).Value)
  end

  if keyboard.GetKeyDown(KeyCode.Backspace) then
    if model:GetLuaAttr(Z.ModelAttr.EModelCMountWeaponL).Value == "" and model:GetLuaAttr(Z.ModelAttr.EModelCMountWeaponR).Value == "" then
      local cameraMemberVM = Z.VMMgr.GetVM("camera_member")
      local entity = cameraMemberVM:GetMemberEntity(self.targetUid)
      if entity == Z.EntityMgr.PlayerEnt then
        local weaponId = F_GetAttrModelWeaponId:Call(model)
        local emptyArray = tolua.toarray({}, typeof(System.Object))
        local weaponComp = ZEntity_GetComponent_WeaponComp:Invoke(entity, emptyArray)
        WeaponComp_ChangeWeapon:Call(weaponComp, weaponId)
      elseif entity then
        local origModel = entity.Model
        model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, origModel:GetLuaAttr(Z.ModelAttr.EModelCMountWeaponL).Value)
        model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, origModel:GetLuaAttr(Z.ModelAttr.EModelCMountWeaponR).Value)
      end
    else
      model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, "")
      model:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, "")
    end
  end

  if customInput:IsTeleportToPoint() then
    local pos = mouse.GetMousePosition()
    
    local scene = PhysxContext_get_DefaultScene:Call()
    local ray = UnityEngine.Camera.main:ScreenPointToRay(pos)

    local mask = Panda.Utility.ZLayerUtils.LAYER_MASK_DEFAULT | Panda.Utility.ZLayerUtils.LAYER_MASK_FIELD | Panda.Utility.ZLayerUtils.LAYER_MASK_SMALL_OBJECT | Panda.Utility.ZLayerUtils.LAYER_MASK_SCENE_OBJECT
    if PhysxExt_Raycast:Call(scene, ray.origin, ray.direction, mask, 1000, raycastHit) then
      local point = RaycastHit_Point:Get(raycastHit)
      model:SetAttrGoPosition(point)
    end
  end
end


local instance = PlayerCustomMove.New()
return instance