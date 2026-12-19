-- Lamp lights without a furniture lamp in the scene.
--
-- A house lamp's light (e.g. Lantern Nappo's "Point Light") is a Light, a
-- VolumeLightObject, and a MeshFilter + MeshRenderer (a unit sphere and a
-- material the lamp code draws with). The poser copies that object when a
-- furniture lamp is around; this module records what it's made of the first
-- time (Record) so later it can be built from scratch (Build): Unity's sphere,
-- a material made from the recorded shader + properties, and the recorded
-- VolumeLightObject settings.

local plog = require('ext.camera.poser_log')

local cjson = cjson or require('cjson')

local M = {}
M.FILE_NAME = "lamp_light.json"

local function file() return require('ext.utils.mod_root').Get() .. "/" .. M.FILE_NAME end

local methods = {}
local function method(typeName, name, ...)
  local types = {...}
  local key = typeName .. "." .. name .. "/" .. table.concat(types, ",")
  local m = methods[key]
  if m == nil then
    local args = {}
    for k, t in ipairs(types) do args[k] = typeof(t) end
    local ok, r = pcall(tolua.getmethod, typeof(typeName), name, table.unpack(args))
    m = ok and r or false
    methods[key] = m
  end
  return m or nil
end
local function call(typeName, name, types, obj, ...)
  local m = method(typeName, name, table.unpack(types))
  if not m then error("no " .. typeName .. "." .. name) end
  return m:Call(obj, ...)
end
local function prop(typeName, name, obj)
  return tolua.getproperty(typeof(typeName), name):Get(obj, nil)
end
local function setProp(typeName, name, obj, v)
  tolua.getproperty(typeof(typeName), name):Set(obj, v, nil)
end

-- UnityEngine.Rendering.ShaderPropertyType
local P_COLOR, P_VECTOR, P_FLOAT, P_RANGE, P_TEXTURE, P_INT = 0, 1, 2, 3, 4, 5

M.VLO_FIELDS = {"Resolution", "IsEssential", "IsBakeLight", "FalloffExponent", "MaxDistance", "ShadowStrength",
  "UpdateRealtimeShadow", "drawLightSwitch"}

local function num(v) v = tonumber(v); return v end
local function rgba(c) return {num(c.r), num(c.g), num(c.b), num(c.a)} end
local function xyzw(v) return {num(v.x), num(v.y), num(v.z), num(v.w)} end

-- what a lamp's light object is made of -> table (nil + why if it can't tell)
function M.Describe(go)
  local mr = go:GetComponent(typeof('UnityEngine.MeshRenderer'))
  local mf = go:GetComponent(typeof('UnityEngine.MeshFilter'))
  if mr == nil or mf == nil then return nil, "no mesh renderer" end
  local mat = prop('UnityEngine.Renderer', 'sharedMaterial', mr)
  if mat == nil then return nil, "no material" end
  local shader = prop('UnityEngine.Material', 'shader', mat)
  local d = {version = 1, props = {}, keywords = {}}
  d.material = tostring(prop('UnityEngine.Object', 'name', mat))
  d.shader = tostring(prop('UnityEngine.Object', 'name', shader))
  pcall(function() d.mesh = tostring(prop('UnityEngine.Object', 'name', prop('UnityEngine.MeshFilter', 'sharedMesh', mf))) end)
  pcall(function() d.renderQueue = num(prop('UnityEngine.Material', 'renderQueue', mat)) end)
  pcall(function() d.rendererOn = prop('UnityEngine.Renderer', 'enabled', mr) and true or false end)
  pcall(function() d.shadowCasting = num(tostring(prop('UnityEngine.Renderer', 'shadowCastingMode', mr):ToInt())) end)
  pcall(function()
    local kw = prop('UnityEngine.Material', 'shaderKeywords', mat)
    for k = 0, kw.Length - 1 do d.keywords[#d.keywords + 1] = tostring(kw[k]) end
  end)
  local n = 0
  pcall(function() n = call('UnityEngine.Shader', 'GetPropertyCount', {}, shader) end)
  for i = 0, (tonumber(n) or 0) - 1 do
    pcall(function()
      local name = tostring(call('UnityEngine.Shader', 'GetPropertyName', {'System.Int32'}, shader, i))
      local kind = tonumber(tostring(call('UnityEngine.Shader', 'GetPropertyType', {'System.Int32'}, shader, i):ToInt()))
      local p = {name = name, kind = kind}
      if kind == P_COLOR then
        p.value = rgba(call('UnityEngine.Material', 'GetColor', {'System.String'}, mat, name))
      elseif kind == P_VECTOR then
        p.value = xyzw(call('UnityEngine.Material', 'GetVector', {'System.String'}, mat, name))
      elseif kind == P_FLOAT or kind == P_RANGE or kind == P_INT then
        p.value = num(call('UnityEngine.Material', 'GetFloat', {'System.String'}, mat, name))
      elseif kind == P_TEXTURE then
        local t = call('UnityEngine.Material', 'GetTexture', {'System.String'}, mat, name)
        p.value = t ~= nil and tostring(prop('UnityEngine.Object', 'name', t)) or nil
      end
      d.props[#d.props + 1] = p
    end)
  end
  pcall(function()
    local T = typeof('VolumeLightObject')
    local v = go:GetComponent(T)
    d.vlo = {}
    for _, f in ipairs(M.VLO_FIELDS) do
      pcall(function()
        local x = tolua.getfield(T, f):Get(v)
        if type(x) == "boolean" or type(x) == "number" then d.vlo[f] = x end
      end)
    end
  end)
  return d
end

-- Lantern Nappo's light, for when nothing has been recorded yet: its
-- material is looked up by name among the loaded ones
M.DEFAULT = {version = 1, material = "mi_home_interior_lighting_light002_a_light", mesh = "Sphere",
  props = {}, keywords = {}, rendererOn = true, shadowCasting = 1,
  vlo = {Resolution = 256, IsEssential = true, IsBakeLight = false, FalloffExponent = 4, MaxDistance = 64,
    ShadowStrength = 0.6, UpdateRealtimeShadow = false, drawLightSwitch = true}}

-- the recorded lamp, from memory or the file, else Lantern Nappo's
function M.Data()
  if M.data ~= nil then return M.data or M.DEFAULT end
  M.data = false
  local f = io.open(file(), "r")
  if f then
    local txt = f:read("*a")
    f:close()
    local ok, d = pcall(cjson.decode, txt)
    if ok and type(d) == "table" and d.version == 1 and type(d.material) == "string" then M.data = d end
  end
  return M.data or M.DEFAULT
end

-- note what a furniture lamp's light is made of (once per session)
function M.Record(go)
  if M.recorded then return end
  M.recorded = true
  local ok, d, why = pcall(M.Describe, go)
  if not ok or not d then plog.log("lamp lights: can't record the lamp's light: %s", tostring(ok and why or d)); return end
  local found = M.FindShader(d.shader) ~= nil
  plog.log("lamp lights: the lamp's light: mesh %s, material %s, shader %s (%s by name), %d properties, keywords [%s], drawn %s",
    tostring(d.mesh), d.material, d.shader, found and "can be found" or "can't be found",
    #d.props, table.concat(d.keywords, " "), tostring(d.rendererOn))
  M.data = d
  local okw, err = pcall(function()
    local f = assert(io.open(file(), "w"))
    f:write(cjson.encode(d))
    f:close()
  end)
  if not okw then plog.log("lamp lights: can't save %s: %s", M.FILE_NAME, tostring(err)) end
end

local shaders = {}
function M.FindShader(name)
  if shaders[name] ~= nil then return shaders[name] or nil end
  local s
  pcall(function() s = UnityEngine.Shader.Find(name) end)
  if s == nil then
    -- not found by name when it came in an asset bundle: look through the loaded ones
    pcall(function()
      local arr = call('UnityEngine.Resources', 'FindObjectsOfTypeAll', {'System.Type'}, nil, typeof('UnityEngine.Shader'))
      for k = 0, arr.Length - 1 do
        if tostring(arr[k].name) == name then s = arr[k]; break end
      end
    end)
  end
  shaders[name] = s or false
  return s
end

local textures
local function findTexture(name)
  if not textures then
    textures = {}
    pcall(function()
      local arr = call('UnityEngine.Resources', 'FindObjectsOfTypeAll', {'System.Type'}, nil, typeof('UnityEngine.Texture'))
      for k = 0, arr.Length - 1 do
        local n = tostring(arr[k].name)
        if textures[n] == nil then textures[n] = arr[k] end
      end
    end)
  end
  return textures[name]
end

local sphere
local function sphereMesh()
  if sphere then return sphere end
  local p = call('UnityEngine.GameObject', 'CreatePrimitive', {'UnityEngine.PrimitiveType'}, nil,
    System.Enum.ToObject(typeof('UnityEngine.PrimitiveType'), 0))  -- Sphere
  sphere = prop('UnityEngine.MeshFilter', 'sharedMesh', p:GetComponent(typeof('UnityEngine.MeshFilter')))
  pcall(UnityEngine.Object.Destroy, p)
  return sphere
end

-- a loaded material by name (the lamp's own, when the game has it in memory)
function M.FindMaterial(name)
  local found
  pcall(function()
    local arr = call('UnityEngine.Resources', 'FindObjectsOfTypeAll', {'System.Type'}, nil, typeof('UnityEngine.Material'))
    for k = 0, arr.Length - 1 do
      if tostring(arr[k].name) == name then found = arr[k]; break end
    end
  end)
  return found
end

-- the material: the lamp's own if it's loaded, else made from the record
function M.Material(d)
  if M.mat and (pcall(function() local _ = M.mat.name end)) then return M.mat end
  M.mat = nil
  local own = M.FindMaterial(d.material)
  if own then M.mat, M.how = own, "the lamp's own material"; return own end
  if not d.shader then return nil, "material " .. d.material .. " isn't loaded (spawn a furniture lamp such as Lantern Nappo once)" end
  local shader = M.FindShader(d.shader)
  if shader == nil then return nil, "material " .. d.material .. " and shader " .. d.shader .. " aren't loaded" end
  M.how = "a material made from shader " .. d.shader
  local mat = UnityEngine.Material.New(shader)
  for _, p in ipairs(d.props) do
    pcall(function()
      local v = p.value
      if v == nil then return end
      if p.kind == P_COLOR then
        call('UnityEngine.Material', 'SetColor', {'System.String', 'UnityEngine.Color'}, mat, p.name, Color.New(v[1], v[2], v[3], v[4]))
      elseif p.kind == P_VECTOR then
        call('UnityEngine.Material', 'SetVector', {'System.String', 'UnityEngine.Vector4'}, mat, p.name, Vector4.New(v[1], v[2], v[3], v[4]))
      elseif p.kind == P_TEXTURE then
        local t = findTexture(v)
        if t then call('UnityEngine.Material', 'SetTexture', {'System.String', 'UnityEngine.Texture'}, mat, p.name, t) end
      else
        call('UnityEngine.Material', 'SetFloat', {'System.String', 'System.Single'}, mat, p.name, v)
      end
    end)
  end
  for _, k in ipairs(d.keywords or {}) do pcall(function() mat:EnableKeyword(k) end) end
  if d.renderQueue then pcall(setProp, 'UnityEngine.Material', 'renderQueue', mat, d.renderQueue) end
  pcall(setProp, 'UnityEngine.Object', 'name', mat, "PoserLamp " .. tostring(d.material))
  M.mat = mat
  return mat
end

-- a lamp light object made from the record, inactive (nil + why if it can't)
function M.Build(name)
  local d = M.Data()
  if not d then return nil, "no lamp recorded yet (spawn a furniture lamp such as Lantern Nappo once)" end
  local mat, why = M.Material(d)
  if not mat then return nil, why end
  local go = UnityEngine.GameObject.New(name)
  go:SetActive(false)
  local ok, err = pcall(function()
    go:AddComponent(typeof('UnityEngine.Light'))
    local mf = go:AddComponent(typeof('UnityEngine.MeshFilter'))
    setProp('UnityEngine.MeshFilter', 'sharedMesh', mf, sphereMesh())
    local mr = go:AddComponent(typeof('UnityEngine.MeshRenderer'))
    setProp('UnityEngine.Renderer', 'sharedMaterial', mr, mat)
    if d.shadowCasting then
      pcall(setProp, 'UnityEngine.Renderer', 'shadowCastingMode', mr,
        System.Enum.ToObject(typeof('UnityEngine.Rendering.ShadowCastingMode'), d.shadowCasting))
    end
    if d.rendererOn == false then pcall(setProp, 'UnityEngine.Renderer', 'enabled', mr, false) end
    local T = typeof('VolumeLightObject')
    local v = go:AddComponent(T)
    for f, x in pairs(d.vlo or {}) do pcall(function() tolua.getfield(T, f):Set(v, x) end) end
  end)
  if not ok then pcall(UnityEngine.Object.Destroy, go); return nil, tostring(err) end
  return go
end

return M
