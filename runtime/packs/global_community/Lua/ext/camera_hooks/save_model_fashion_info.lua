require("ext.utils.reflection")
local unload = require("ext.utils.unload")
local pb = require("pb2")


local memoryStream = tolua.createinstance(typeof('System.IO.MemoryStream'))
local MemoryStream_SetLength = tolua.getmethod(typeof('System.IO.MemoryStream'), 'SetLength', typeof('System.Int32'))
local MemoryStream_ToArray = tolua.getmethod(typeof('System.IO.MemoryStream'), 'ToArray')
local MessageExtensions_WriteTo = tolua.getmethod(typeof('Google.Protobuf.MessageExtensions'), 'WriteTo', typeof('Google.Protobuf.IMessage'), typeof('System.IO.Stream'))

local CameraMemberVM = require("ui.view_model.camera_member_vm")
local CameraMemberVM_CreateModel_orig = CameraMemberVM.CreateModel
local function CameraMemberVM_CreateModel(self, entity, charID)
  if not entity then
    return
  end


  local ret = {_extended=true}

  local data = entity:GetLuaAttr(Z.LocalAttr.EWearFashion).Value
  if data ~= nil then
    local cloneList = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
    for i = 0, data.count-1 do
      cloneList:Add(data[i]:Clone())
    end
    ret.originalFashionData = cloneList
  end
  
  local attr = entity:GetLuaAttr(Z.PbAttrEnum("AttrFaceData"))
  if attr ~= nil then
    local data = tolua.getmethod(attr:GetType(), "get_Value"):Call(attr)
    MemoryStream_SetLength:Call(memoryStream, 0)
    MessageExtensions_WriteTo:Call(data, memoryStream)
    local bytesData = tolua.tolstring(MemoryStream_ToArray:Call(memoryStream))
    local luaData = pb.decode("zproto.FaceData", bytesData)
    ret.originalFaceData = luaData
  end
  

  ret.model = CameraMemberVM_CreateModel_orig(self, entity, charID)
  return ret
end
CameraMemberVM.CreateModel = CameraMemberVM_CreateModel

local CameraMemberVM_SetModelForCurrentMember_orig = CameraMemberVM.SetModelForCurrentMember
local function CameraMemberVM_SetModelForCurrentMember(self, model)
  -- this function calling CameraMemberData:SetModelForCurrentSelectedMember is a bug - the model is already updated by UpdateOtherMemberListData, and this just introduces an extra race condition
  Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberDataUpdate)
end
CameraMemberVM.SetModelForCurrentMember = CameraMemberVM_SetModelForCurrentMember



local CameraMemberData = require("ui.model.camerasys_member_data")
local CameraMemberData_InitMemberData_orig = CameraMemberData.InitMemberData
local function CameraMemberData_InitMemberData(self, charId, socialData, isSelf, model)
  if model ~= nil and type(model) == 'table' and model._extended then
    local memberData = CameraMemberData_InitMemberData_orig(self, charId, socialData, isSelf, model.model)
    memberData.baseData.originalFashionData = model.originalFashionData
    memberData.baseData.originalFaceData = model.originalFaceData
    return memberData
  end
  return CameraMemberData_InitMemberData_orig(self, charId, socialData, isSelf, model)
end
CameraMemberData.InitMemberData = CameraMemberData_InitMemberData


local CameraMemberData_ReleaseMemberModelByCharId_orig = CameraMemberData.ReleaseMemberModelByCharId
local function CameraMemberData_ReleaseMemberModelByCharId(self, charId)
  local memberData = self.MemberListData[charId]
  if memberData ~= nil and memberData.baseData.originalFashionData ~= nil then
    memberData.baseData.originalFashionData:Recycle()
    memberData.baseData.originalFashionData = nil
  end
  CameraMemberData_ReleaseMemberModelByCharId_orig(self, charId)
end
CameraMemberData.ReleaseMemberModelByCharId = CameraMemberData_ReleaseMemberModelByCharId


unload.AddUnloadHook(function()
  CameraMemberVM.CreateModel = CameraMemberVM_CreateModel_orig
  CameraMemberVM.SetModelForCurrentMember = CameraMemberVM_SetModelForCurrentMember_orig
  CameraMemberData.InitMemberData = CameraMemberData_InitMemberData_orig
  CameraMemberData.ReleaseMemberModelByCharId = CameraMemberData_ReleaseMemberModelByCharId_orig
end)