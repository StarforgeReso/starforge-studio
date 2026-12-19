local socket = require("socket")
local unload = require("ext.utils.unload")
local inspect = require("ext.vendor.inspect")
local log = require("ext.utils.log")("C:/lua/logs/test.log")
local cjson = require('cjson')
local ikHelper = require("ext.camera.ik_helper")

local loaded = true
local server = assert(socket.bind("127.0.0.1", 5005))
server:settimeout(0)
local clients = {}

local function handleCommand(text)
  local data = cjson.decode(text)
  local cmd = data.cmd
  if cmd == "echo" then
    return {response = data.message}
  elseif cmd == "camera/get_members" then
    local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
    local members = {}
    for key, row in pairs(cameraMemberData.MemberListData) do
      local model = row.baseData.model
      if model == nil then
        log("skipping member with nil model, uid: %s", tostring(row.charId))
        goto continue
      end
      local member = {
        uid = row.charId,
        name = row.socialData.basicData.name,
        pos = model:GetAttrGoPosition(),
        rot = model:GetAttrGoRotation(),
        actionData = {
          actionId = math.floor(model:GetLuaAttrActionInfoActionId()),
          actionPauseTime = model:GetLuaAttrActionInfoPassedTime()
        }
      }
      members[#members + 1] = member
      ::continue::
    end
    return {members = members}
  elseif cmd == "camera/set_member_param" then
    local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
    local member = cameraMemberData.MemberListData[data.uid]
    if member == nil then
      error("member not found, uid: " .. tostring(data.uid))
    end
    local model = member.baseData.model
    if model == nil then
      error("member model is nil, uid: " .. tostring(data.uid))
    end
    if data.pos then
      model:SetAttrGoPosition(Vector3.New(data.pos.x, data.pos.y, data.pos.z))
    end
    if data.rot then
      model:SetAttrGoRotation(Quaternion.New(data.rot.x, data.rot.y, data.rot.z, data.rot.w))
    end
    if data.actionData and data.actionData.actionId ~= 0 then
      local emoteTableMgr = Z.TableMgr.GetTable("EmoteTableMgr")
      local tableRow = emoteTableMgr.GetRow(data.actionData.actionId)
      local fishingData = Z.DataMgr.Get("fishing_data")
      local accessoryId = 0
      local fishSize = 0
      if tableRow then
        if tableRow.Accessory[1] == E.ActionAccessory.Fish then
          fishSize = fishingData:GetCurActionSize()
          accessoryId = fishingData:GetActionFishId()
        elseif tableRow.Accessory[1] == E.ActionAccessory.Pendant then
          accessoryId = tableRow.Accessory[2]
        end
      end
      Z.ZAnimActionPlayMgr:PlayAction(model, data.actionData.actionId, false, 0, data.actionData.actionPauseTime, true, 0, false, true, accessoryId, fishSize)
      -- member.actionData.actionPauseTime = data.actionData.actionTime
      -- model:SetLuaAttr(Z.ModelAttr.EModelAnimPersistTime, data.actionData.actionTime)
      -- Z.ZAnimActionPlayMgr:SetActionPersistTime(model, data.actionData.actionTime)
    end
  elseif cmd == "camera/get_camera_param" then
    local freeCam = require "ext.camera.free_camera"
    return {
      dutch = freeCam:GetCurrentCameraDutch(),
      free = {
        active = freeCam.active,
        pos = freeCam.pos,
        rot = freeCam.rot
      }
    }
  elseif cmd == "camera/set_camera_param" then
    local freeCam = require "ext.camera.free_camera"
    Z.CameraFrameCtrl:SetAngle(data.dutch or 0)
    if data.free then
      freeCam.pos = Vector3.New(data.free.pos.x, data.free.pos.y, data.free.pos.z)
      freeCam.rot = Vector3.New(data.free.rot.x, data.free.rot.y, data.free.rot.z)
      freeCam:CommitPos()
    end
  elseif cmd == "camera/get_all_emotes" then
    local actionData = Z.DataMgr.Get("action_data")
    local tableRowDatas = Z.TableMgr.GetTable("EmoteTableMgr").GetDatas()
    local ret = {}
    for _, v in pairs(tableRowDatas) do
      if v.EmoteType == 1 or v.EmoteType == 2 then
        local data = {}
        data.id = v.Id
        data.name = v.Name
        data.time = actionData:GetDurationSumTime(v.Id, E.ExpressionType.Action)
        data.type = v.EmoteType
        table.insert(ret, data)
      end
    end
    return {actions = ret}
  elseif cmd == "camera/get_bone_transform" then
    local boneTransformManager = require("ext.camera.bone_transform_manager")
    local transform = boneTransformManager:Get(data.uid)
    if not transform:IsBound() then
      return {retry = true}  -- need to try again on next frame since the pose is not loaded yet
    end
    return {data = transform:ToJson()}
  elseif cmd == "camera/set_bone_transform" then
    local boneTransformManager = require("ext.camera.bone_transform_manager")
    local transform = boneTransformManager:Get(data.uid)
    ikHelper.SetIKEnabled(transform.model, false)
    transform:StopGameAnim()
    transform:ApplyJson(data.data)
  elseif cmd == "camera/get_bone_transform_pack_info" then
    local BoneTransform = require("ext.camera.bone_transform")
    return BoneTransform.GetPackInfo()
  elseif cmd == "eval" then
    local func, err = load(data.code)
    if not func then
      error("error compiling code: " .. tostring(err))
    end
    return {result = func()}
  else
    error("unknown command: " .. tostring(cmd))
  end
end

local function handleCommandWrap(text)
  local res = handleCommand(text)
  return cjson.encode(res)
end

-- ignore bad code...
Z.CoroUtil.create_coro_xpcall(function()
  log("starting server")
  while loaded do
    for client in pairs(clients) do
      local run = true
      while run do
        run = false
        local line, err = client:receive("*l")
        if not line then
          if err ~= "timeout" then
            log("error: %s", err)
            clients[client] = nil
            client:close()
          end
        else
          --log("received: %s", require("ext.vendor.inspect")(line))
          local status, res = xpcall(handleCommandWrap, debug.traceback, line)
          if not status then
            log("error handling %s: %s", line, tostring(res))
            res = cjson.encode({error = tostring(res)})
          end
          client:send(res .. "\n")
          run = true
        end
      end
    end
    local client = server:accept()
    if client then
      client:settimeout(0)
      clients[client] = true
      log("client connected")
    end
    Z.Delay(0, Z.CancelSource.NeverCancelToken)
  end
  log("stopping server")
end)()


unload.AddUnloadHook(function()
  server:close()
  loaded = false
end)
