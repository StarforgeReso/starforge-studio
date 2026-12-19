local R = require 'ext.utils.reflection'
local BoneTransformBinder = typeof('ECSModel.BoneTransformBinder')
local BoneTransformBinder_get_Position = R.GetPublicMethod(BoneTransformBinder, 'get_Position')
local BoneTransformBinder_get_Rotation = R.GetPublicMethod(BoneTransformBinder, 'get_Rotation')
local BoneTransformBinder_get_IsBound = R.GetPublicMethod(BoneTransformBinder, 'get_IsBound')
local ECSModelResourceManager_SetPosition = tolua.getmethod(typeof('ECSModel.ECSModelResourceManager'), 'SetPosition', typeof('System.UInt32'), typeof('Unity.Mathematics.float3'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
local ECSModelResourceManager_SetRotation = tolua.getmethod(typeof('ECSModel.ECSModelResourceManager'), 'SetRotation', typeof('System.UInt32'), typeof('Unity.Mathematics.quaternion'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
local FixedStringExtensions_CalculateHash128 = tolua.getmethod(typeof('ECSModel.FixedStringExtensions'), 'CalculateHash128', typeof(System.String))
local ECSModelResourceManager_StopAnimatorLayer = tolua.getmethod(typeof('ECSModel.ECSModelResourceManager'), 'StopAnimatorLayer', typeof('System.UInt32'), typeof('System.UInt16'), typeof('System.Single'))
local quaternion_ctor = tolua.getconstructor(typeof('Unity.Mathematics.quaternion'), typeof('System.Single'), typeof('System.Single'), typeof('System.Single'), typeof('System.Single'))
local emptyArray = tolua.toarray({}, typeof(System.Object))

local boneTree = {
  "Root_J", {
    "Rot_J", {
      "Hip_J", {
        "HLP_L_Butt",
        "HLP_R_Butt",
        "HLP_L_Hip",
        "HLP_R_Hip",
        "L_UpLeg_J", {
          "L_Leg_J", {
            "L_Foot_J", {
              "L_Sole_J",
              "L_Toe_J"
            }
          }
        },
        "R_UpLeg_J", {
          "R_Leg_J", {
            "R_Foot_J", {
              "R_Sole_J",
              "R_Toe_J"
            }
          }
        },
        "Hip_J__offset",
        "HLP_Spine1", {
          "HLP_Spine1__offset"
        },
        "Spine1_J", {
          "Spine1_J__offset",
          "Spine2_J", {
            "Spine2_J__offset",
            "Chest_J", {
              "L_Pectoral_OPT001", {
                "L_Pectoral_OPT002", {
                  "L_Pectoral_OPT003", {
                    "L_Pectoral_point"
                  }
                }
              },
              "R_Pectoral_OPT001", {
                "R_Pectoral_OPT002", {
                  "R_Pectoral_OPT003", {
                    "R_Pectoral_point"
                  }
                }
              }
            },
            "Rear_J",
            "Spine3_J", {
              "HLP_L_CollarBone",
              "HLP_R_CollarBone",
              "Neck_J", {
                "Head_J"
              },
              "L_Clavicle_J", {
                "L_Clavicle_J__offset",
                "HLP_L_ShldrBlade",
                "L_Arm_J", {
                  "L_Arm_J__offset",
                  "HLP_L_Arm_Mid",
                  "HLP_L_Arm_Top",
                  "HLP_L_Arm_Slide",
                  "HLP_L_Elbow",
                  "L_ForeArm_J", {
                    "L_ForeArm_J__offset",
                    "HLP_L_ForeArm_Mid",
                    "HLP_L_ForeArm_Btm",
                    "HLP_L_ForeArm_Slide",
                    "L_Wrist_J", {
                      "L_Hand_J", {
                        "L_FingerBase_J", {
                          "L_Thumb1_J", {
                            "L_Thumb2_J", {
                              "L_Thumb3_J"
                            }
                          },
                          "L_Index1_J", {
                            "L_Index2_J", {
                              "L_Index3_J"
                            }
                          },
                          "L_Middle_J", {
                            "L_Middle1_J", {
                              "L_Middle2_J", {
                                "L_Middle3_J"
                              }
                            },
                            "L_Ring_J", {
                              "L_Ring1_J", {
                                "L_Ring2_J", {
                                  "L_Ring3_J"
                                }
                              },
                              "L_Pinky_J", {
                                "L_Pinky1_J", {
                                  "L_Pinky2_J", {
                                    "L_Pinky3_J"
                                  }
                                }
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              },
              "R_Clavicle_J", {
                "R_Clavicle_J__offset",
                "HLP_R_ShldrBlade",
                "R_Arm_J", {
                  "R_Arm_J__offset",
                  "HLP_R_Arm_Mid",
                  "HLP_R_Arm_Top",
                  "HLP_R_Arm_Slide",
                  "HLP_R_Elbow",
                  "R_ForeArm_J", {
                    "R_ForeArm_J__offset",
                    "HLP_R_ForeArm_Mid",
                    "HLP_R_ForeArm_Btm",
                    "HLP_R_ForeArm_Slide",
                    "R_Wrist_J", {
                      "R_Hand_J", {
                        "R_FingerBase_J", {
                          "R_Thumb1_J", {
                            "R_Thumb2_J", {
                              "R_Thumb3_J"
                            }
                          },
                          "R_Index1_J", {
                            "R_Index2_J", {
                              "R_Index3_J"
                            }
                          },
                          "R_Middle_J", {
                            "R_Middle1_J", {
                              "R_Middle2_J", {
                                "R_Middle3_J"
                              }
                            },
                            "R_Ring_J", {
                              "R_Ring1_J", {
                                "R_Ring2_J", {
                                  "R_Ring3_J"
                                }
                              },
                              "R_Pinky_J", {
                                "R_Pinky1_J", {
                                  "R_Pinky2_J", {
                                    "R_Pinky3_J"
                                  }
                                }
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  },
}

-- flatten boneTree
local function flattenBoneTree(result, tab, parent)
  for i, v in ipairs(tab) do
    if type(v) == "string" then
      table.insert(result, {name=v, parent=parent})
    elseif type(v) == "table" then
      flattenBoneTree(result, v, tab[i-1])
    end
  end
end
local bones = {}
flattenBoneTree(bones, boneTree, nil)

--- calculate nameHash
for i, boneInfo in ipairs(bones) do
  boneInfo.nameHash = FixedStringExtensions_CalculateHash128:Call(boneInfo.name)
end

-- Hamilton product (a * b)
local function quatMul(a, b)
  return {
    w = a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z,
    x = a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
    y = a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
    z = a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w
  }
end

local quatNormalize = function(q)
  local len = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
  if len > 0 then
    return { x = q.x/len, y = q.y/len, z = q.z/len, w = q.w/len }
  else
    return { x = 0, y = 0, z = 0, w = 1 }
  end
end

local function getLocalRotation(childAbs, parentAbs)
  -- Inverse for general quaternion (conjugate / |q|^2)
  local function quatInverse(q)
    local ls = q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w
    if ls == 0 then
      -- Degenerate: return identity
      return { x = 0, y = 0, z = 0, w = 1 }
    end
    return { x = -q.x/ls, y = -q.y/ls, z = -q.z/ls, w = q.w/ls }
  end

  local localRot = quatMul(quatInverse(parentAbs), childAbs)
  return quatNormalize(localRot)
end


local BoneTransform = {}
local BoneTransform_mt = {__index = BoneTransform}
function BoneTransform.New(model)
  local comp = tolua.getmethod(model:GetType(), 'get_ModelGoComp'):Call(model)
  local comp_OnBindTransform = R.GetNonPublicMethod(comp:GetType(), 'OnBindTransform')

  local binders = {}
  for _, boneInfo in ipairs(bones) do
    local binder = tolua.createinstance(BoneTransformBinder)
    table.insert(binders, binder)
    comp_OnBindTransform:Invoke(comp, tolua.toarray({boneInfo.name, binder}, typeof(System.Object)))
  end

  return setmetatable({
    model = model,
    binders = binders
  }, BoneTransform_mt)
end

function BoneTransform:IsBound()
  return BoneTransformBinder_get_IsBound:Invoke(self.binders[1], emptyArray)
end

function BoneTransform:ToJson()
  local rootPos = BoneTransformBinder_get_Position:Invoke(self.binders[1], emptyArray)
  local rootRot = BoneTransformBinder_get_Rotation:Invoke(self.binders[1], emptyArray)
  rootRot = quatNormalize(quatMul(rootRot, {x=0.7071067811865476, y=0, z=0, w=0.7071067811865476}))  -- the root bone has a fixed rotation, since 

  local jsonData = {}
  for i, boneInfo in ipairs(bones) do
    local pos = BoneTransformBinder_get_Position:Invoke(self.binders[i], emptyArray)
    local rot = BoneTransformBinder_get_Rotation:Invoke(self.binders[i], emptyArray)
    jsonData[boneInfo.name] = {
      pos={x=pos.x-rootPos.x, y=pos.y-rootPos.y, z=pos.z-rootPos.z},
      rot=getLocalRotation(rot, rootRot),  --{x=rot.x, y=rot.y, z=rot.z, w=rot.w},
      eulerAngles={x=rot.eulerAngles.x, y=rot.eulerAngles.y, z=rot.eulerAngles.z}
    }
  end
  return jsonData
end

local function getModelEcsUID(model)
  local comp = tolua.getmethod(model:GetType(), 'get_ModelGoComp'):Call(model)
  local uid = tolua.getmethod(comp:GetType(), 'get_EcsUID'):Call(comp)
  return uid
end

function BoneTransform:ApplyJson(jsonData)
  local uid = getModelEcsUID(self.model)
  -- local rootPos = BoneTransformBinder_get_Position:Invoke(self.binders[1], emptyArray)

  for i, boneInfo in ipairs(bones) do
    local data = jsonData[boneInfo.name]
    if not data then
      goto continue
    end
    local parentData = jsonData[boneInfo.parent]
    local rot = data.rot
    if parentData then
      rot = getLocalRotation(data.rot, parentData.rot)
    end
    local quat = quaternion_ctor:Call(rot.x, rot.y, rot.z, rot.w)
    ECSModelResourceManager_SetRotation:Call(uid, quat, boneInfo.nameHash)
    ::continue::
  end
end

function BoneTransform.GetPackInfo()
  local packInfo = {}
  for i, boneInfo in ipairs(bones) do
    table.insert(packInfo, {name=boneInfo.name, parent=boneInfo.parent})
  end
  return packInfo
end

function BoneTransform:StopGameAnim()
  local uid = getModelEcsUID(self.model)
  ECSModelResourceManager_StopAnimatorLayer:Call(uid, 0, 0)
  ECSModelResourceManager_StopAnimatorLayer:Call(uid, 1, 0)
  ECSModelResourceManager_StopAnimatorLayer:Call(uid, 2, 0)
end

return BoneTransform