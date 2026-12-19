local BoneTransform = require("ext.camera.bone_transform")

local BoneTransformManager = {}
local BoneTransformManager_mt = {__index = BoneTransformManager}

function BoneTransformManager.New()
  return setmetatable({
    transforms = {}
  }, BoneTransformManager_mt)
end

function BoneTransformManager:Get(uid)
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  local member = cameraMemberData.MemberListData[uid]
  if member == nil then
    error("member not found, uid: " .. tostring(uid))
  end
  local model = member.baseData.model
  if model == nil then
    error("member model is nil, uid: " .. tostring(uid))
  end
    
  local transform = self.transforms[uid]
  if transform ~= nil and transform.model ~= model then
    -- model changed, create new transform
    transform = nil
  end
  if transform == nil then
    transform = BoneTransform.New(model)
    self.transforms[uid] = transform
  end
  return transform
end

function BoneTransformManager:Clear()
  self.transforms = {}
end

local instance = BoneTransformManager.New()
return instance
