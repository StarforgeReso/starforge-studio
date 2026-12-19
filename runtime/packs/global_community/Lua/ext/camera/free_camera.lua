
require 'ext.utils.reflection'
local customInput = require 'ext.camera.custom_input'
local InputBlockHelper = require("ext.camera.input_block_helper").InputBlockHelper

tolua.loadassembly('Cinemachine')
local F_get_Machine = tolua.getmethod(typeof('Panda.ZGame.CameraManager'), 'get_Machine')
local F_get_Brain = tolua.getmethod(typeof('Panda.ZGame.CameraManager'), 'get_Brain')
local F_get_CurrentCinemachine = tolua.getmethod(typeof('Panda.ZGame.CameraStateMachine'), 'get_CurrentCinemachine')
local F_get_CmFreeLook = tolua.getmethod(typeof('Panda.ZGame.CameraStateMachine'), 'get_CmFreeLook')
local F_ManualUpdate = tolua.getmethod(typeof('Cinemachine.CinemachineBrain'), 'ManualUpdate', typeof('System.Single'))
local f_CinemachineVirtualCamera_m_Lens = tolua.getfield(typeof('Cinemachine.CinemachineVirtualCamera'), 'm_Lens')
local f_CinemachineFreeLook_m_Lens = tolua.getfield(typeof('Cinemachine.CinemachineFreeLook'), 'm_Lens')
local f_LensSettings_Dutch = tolua.getfield(typeof('Cinemachine.LensSettings'), 'Dutch')

local FreeCam = {}
local FreeCam_mt = {__index = FreeCam}

function FreeCam.New()
  return setmetatable({
    inputBlockHelper=InputBlockHelper.New(),
    active=false,
    freeCamCheck=false,
    usePlayerMovementInput=false,
    speed=0,
    speedPlayerMovementInput=0,
    zoomDelta=0,
    cm=nil,
    cmFree=nil,
    savedLens=nil
  }, FreeCam_mt)
end

function FreeCam:Start()
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
  --self:EnableFreeCam()
end

function FreeCam:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
  self:DisableFreeCam()
  self:SetUsePlayerMovementInput(false)
end

function FreeCam:SetUsePlayerMovementInput(useInput)
  self.usePlayerMovementInput = useInput
  self.inputBlockHelper:SetBlocked(useInput)
end

function FreeCam:GetCurrentCameraDutch()
  local machine = F_get_Machine:Call(Z.CameraMgr)
  local cmFree = F_get_CmFreeLook:Call(machine)
  return f_LensSettings_Dutch:Get(f_CinemachineFreeLook_m_Lens:Get(cmFree))
end

function FreeCam:EnableFreeCam()
  if self.active then
    return
  end
  self.active = true

  local machine = F_get_Machine:Call(Z.CameraMgr)
  self.cmFree = F_get_CmFreeLook:Call(machine)

  local oldDutch = f_LensSettings_Dutch:Get(f_CinemachineFreeLook_m_Lens:Get(self.cmFree))
  Z.CameraFrameCtrl:SetAngle(0)
  F_ManualUpdate:Call(F_get_Brain:Call(Z.CameraMgr), -1)
  F_ManualUpdate:Call(F_get_Brain:Call(Z.CameraMgr), 0.1)
  self.pos = Z.CameraMgr.MainCamTrans.position
  self.rot = Z.CameraMgr.MainCamTrans.eulerAngles
  Z.CameraFrameCtrl:SetAngle(oldDutch)

  Z.CameraMgr:CameraInvoke(E.CameraState.Position, true, {4001}, true) -- activate
  Z.CameraMgr:CameraInvoke(E.CameraState.Position, true, {4001}, false) -- activate

  self.cm = F_get_CurrentCinemachine:Call(machine)
  self.savedLens = f_CinemachineVirtualCamera_m_Lens:Get(self.cm)
end

function FreeCam:DisableFreeCam()
  if not self.active then
    return
  end
  self.active = false

  if self.savedLens ~= nil then
    f_CinemachineVirtualCamera_m_Lens:Set(self.cm, self.savedLens)
    self.savedLens = nil
  end
  Z.CameraMgr:CameraInvoke(E.CameraState.Position, false, {4001}, false) -- deactivate
end

function FreeCam:Update()
  local freeCamCheck = Z.InputMgr:GetButton(Z.InputActionIds.ExitDungeon)
  if freeCamCheck and not self.freeCamCheck then
    if not self.active then
      self:EnableFreeCam()
    else
      self:DisableFreeCam()
    end
  end
  self.freeCamCheck = freeCamCheck

  if self.active then
    local cameraMoveDir = Z.InputMgr:GetVector2(Z.InputActionIds.CameraMove)
    if cameraMoveDir.x == 0 and cameraMoveDir.y == 0 then
      self.speed = 0
    else
      self.speed = math.min(self.speed + 5 * Time.deltaTime, 5)
    end

    local deltaPos = Vector3.New(0,0,0)
    deltaPos.x = cameraMoveDir.x * self.speed
    deltaPos.y = cameraMoveDir.y * self.speed
    deltaPos.z = self.zoomDelta * 10
    self.zoomDelta = 0
    
    if self.usePlayerMovementInput then
      local elevation = customInput:GetElevationInput()
      local moveDir = Z.InputMgr:GetVector2(Z.InputActionIds.Move)
      if moveDir.x == 0 and moveDir.y == 0 and elevation == 0 then
        self.speedPlayerMovementInput = 0
      else
        self.speedPlayerMovementInput = math.min(self.speedPlayerMovementInput + 5 * Time.deltaTime, 5)
      end

      local speed = self.speedPlayerMovementInput
      if Z.InputMgr:GetButton(Z.InputActionIds.Dash) then
        speed = 25
      end

      deltaPos.x = deltaPos.x + moveDir.x * speed
      deltaPos.z = deltaPos.z + moveDir.y * speed
      deltaPos.y = deltaPos.y + elevation * speed
    end

    local rotQuat = Quaternion.Euler(self.rot)
    deltaPos = rotQuat * deltaPos * Time.deltaTime
    self.pos = self.pos + deltaPos
    self:CommitPos()
  end
end

function FreeCam:CommitPos()
  if self.cm ~= nil then
    Z.CameraMgr:SetUnionCameraParam(10000, Vector3.New(0,0,0), Vector3.New(self.rot.x,self.rot.y,self.rot.z))
    Z.CameraMgr:UnionCameraInvoke({10000}, Vector3.New(self.pos.x,self.pos.y,self.pos.z), Vector3.New(self.rot.x,self.rot.y,self.rot.z))
    f_CinemachineVirtualCamera_m_Lens:Set(self.cm, f_CinemachineFreeLook_m_Lens:Get(self.cmFree))
  end
end

function FreeCam:OnCameraRotation(x,y)
  if self.active then
   self.rot.x = self.rot.x - y * 0.1
   self.rot.y = self.rot.y + x * 0.1
  end
end

function FreeCam:OnCameraZoom(zoom)
  if self.active then
    self.zoomDelta = self.zoomDelta + zoom
  end
end


local instance = FreeCam.New()
return instance
