require 'tolua.reflection'
tolua.loadassembly('mscorlib')
tolua.loadassembly('UnityEngine')
tolua.loadassembly('UnityEngine.UI')
tolua.loadassembly('Assembly-CSharp')
tolua.loadassembly('Panda.Script')
tolua.loadassembly('Panda.ZShowData')
tolua.loadassembly('ZPhysx')
tolua.loadassembly('ZPhysx.Unity')
tolua.loadassembly('Protobuf')
tolua.loadassembly('ECSModel')
tolua.loadassembly('Unity.Mathematics')
tolua.loadassembly('Unity.Entities')

local R_Type = {
    GetMethod_pub = tolua.getmethod(typeof(System.Type), 'GetMethod', typeof('System.String')),
    GetMethod = tolua.getmethod(typeof(System.Type), 'GetMethod', typeof('System.String'), typeof('System.Reflection.BindingFlags')),
    GetMethods_pub = tolua.getmethod(typeof(System.Type), 'GetMethods', typeof('System.Reflection.BindingFlags')),
    GetField_pub = tolua.getmethod(typeof(System.Type), 'GetField', typeof('System.String')),
    GetField = tolua.getmethod(typeof(System.Type), 'GetField', typeof('System.String'), typeof('System.Reflection.BindingFlags'))
} 
local R_MethodBase = {
    get_Name = tolua.getmethod(typeof('System.Reflection.MethodBase'), 'get_Name'),
    Invoke = tolua.getmethod(typeof('System.Reflection.MethodBase'), 'Invoke', typeof(System.Object), typeof(System.Object):MakeArrayType()),
    MakeGenericMethod = tolua.getmethod(typeof('System.Reflection.MethodInfo'), 'MakeGenericMethod', typeof(System.Type):MakeArrayType())
}
local R_FieldInfo = {
    GetValue = tolua.getmethod(typeof('System.Reflection.FieldInfo'), 'GetValue', typeof(System.Object)),
    SetValue = tolua.getmethod(typeof('System.Reflection.FieldInfo'), 'SetValue', typeof(System.Object), typeof(System.Object))
}
local bfNonPublicInstance = System.Enum.ToObject(typeof('System.Reflection.BindingFlags'), System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)
local bfAllPublic = System.Enum.ToObject(typeof('System.Reflection.BindingFlags'), System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Static | System.Reflection.BindingFlags.Public)


-- FieldInfoWrapper

local FieldInfoWrapper = {}
local FieldInfoWrapper_mt = {__index = FieldInfoWrapper}

function FieldInfoWrapper.New(fieldInfo)
    local o = {}
    setmetatable(o, FieldInfoWrapper_mt)
    o.obj = fieldInfo
    return o
end

function FieldInfoWrapper:SetValue(instance, value)
    R_FieldInfo.SetValue:Call(self.obj, instance, value)
end

function FieldInfoWrapper:GetValue(instance)
    return R_FieldInfo.GetValue:Call(self.obj, instance)
end

local function getField(type, fieldName)
    return FieldInfoWrapper.New(R_Type.GetField_pub:Call(type, fieldName))
end

local function getNonPublicField(type, fieldName)
    return FieldInfoWrapper.New(R_Type.GetField:Call(type, fieldName, bfNonPublicInstance))
end

local LuaField_ctor = tolua.getconstructor(typeof(LuaInterface.LuaField), typeof('System.Reflection.FieldInfo'), typeof(System.Type))
local function getNonPublicFieldTolua(type, fieldName)
    return LuaField_ctor:Call(R_Type.GetField:Call(type, fieldName, bfNonPublicInstance), type)
end



-- MethodBaseWrapper

local MethodBaseWrapper = {}
local MethodBaseWrapper_mt = {__index = MethodBaseWrapper}

function MethodBaseWrapper.New(methodBase)
    local o = {}
    setmetatable(o, MethodBaseWrapper_mt)
    o.obj = methodBase
    return o
end

function MethodBaseWrapper:GetName()
    return R_MethodBase.get_Name:Call(self.obj)
end

function MethodBaseWrapper:Invoke(instance, params)
    return R_MethodBase.Invoke:Call(self.obj, instance, params)
end

function MethodBaseWrapper:MakeGenericMethod(...)
    local genericMethod = R_MethodBase.MakeGenericMethod:Call(self.obj, tolua.toarray({...}, typeof(System.Type)))
    return MethodBaseWrapper.New(genericMethod)
end

local function getMethod(type, methodName)
    return MethodBaseWrapper.New(R_Type.GetMethod_pub:Call(type, methodName))
end

local function getMethods(type, methodName)
    local methods = R_Type.GetMethods_pub:Call(type, bfAllPublic)
    local result = {}
    for i = 0, methods.Length - 1 do
        local method = methods[i]
        if R_MethodBase.get_Name:Call(method) == methodName then
            table.insert(result, MethodBaseWrapper.New(method))
        end
    end
    return result
end

local function getNonPublicMethod(type, methodName)
    return MethodBaseWrapper.New(R_Type.GetMethod:Call(type, methodName, bfNonPublicInstance))
end

-- Array helpers

local function setArrayInt(array, idx, value)
  local arrayValues = ZUtil.Pool.Collections.ZList_int.Rent()
  local get_RawData = tolua.getmethod(arrayValues:GetType(), 'get_RawData')
  arrayValues:Add(value)
  System.Array.Copy(get_RawData:Call(arrayValues), 0, array, idx, 1)
  ZUtil.Pool.Collections.ZList_int.Return(arrayValues)
end
local function setArrayLong(array, idx, value)
  local arrayValues = ZUtil.Pool.Collections.ZList_long.Rent()
  local get_RawData = tolua.getmethod(arrayValues:GetType(), 'get_RawData')
  arrayValues:Add(value)
  System.Array.Copy(get_RawData:Call(arrayValues), 0, array, idx, 1)
  ZUtil.Pool.Collections.ZList_long.Return(arrayValues)
end




return {
    Type = R_Type,
    MethodBase = R_MethodBase,
    FieldInfo = R_FieldInfo,
    BFNonPublicInstance = bfNonPublicInstance,
    FieldInfoWrapper = FieldInfoWrapper,
    MethodBaseWrapper = MethodBaseWrapper,

    GetPublicField = getField,
    GetNonPublicField = getNonPublicField,
    GetNonPublicFieldTolua = getNonPublicFieldTolua,
    GetPublicMethod = getMethod,
    GetNonPublicMethod = getNonPublicMethod,
    GetPublicMethods = getMethods,
    
    SetArrayInt = setArrayInt,
    SetArrayLong = setArrayLong,
}