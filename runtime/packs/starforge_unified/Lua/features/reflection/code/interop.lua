-- StarForge Reflection Interop Floor (`ext.reflection.interop`)
-- Adapted from JP/SEA StellarResonanceModSystem (`StellarInterop.cs`):
--   * Pure managed reflection over tolua# — ZERO raw memory addresses or struct offsets.
--   * Caches only successful (non-null) type/method/property/field lookups so lazily-loaded
--     hot-update assemblies still resolve once initialized.
--   * Bind-once helper primitives keep hot ticks allocation-light and patch-resilient.

local R = require("ext.utils.reflection")

local M = {}

local ASSEMBLIES = {
  "mscorlib",
  "UnityEngine",
  "UnityEngine.CoreModule",
  "UnityEngine.UI",
  "UnityEngine.InputLegacyModule",
  "Assembly-CSharp",
  "Panda.Script",
  "Panda.ZShowData",
  "ZRenderPipeline",
  "ECSModel",
  "Cinemachine",
  "Unity.Mathematics",
  "Unity.Entities",
}

local loadedAssemblies = {}
local typeCache = {}
local methodCache = {}
local propCache = {}
local stats = { typeHits = 0, typeMisses = 0, methodHits = 0, methodMisses = 0 }

local function ensureAssemblies()
  for _, asm in ipairs(ASSEMBLIES) do
    if not loadedAssemblies[asm] then
      local ok = pcall(tolua.loadassembly, asm)
      if ok then loadedAssemblies[asm] = true end
    end
  end
end

ensureAssemblies()

function M.LoadAssembly(name)
  if type(name) ~= "string" or name == "" then return false end
  if loadedAssemblies[name] then return true end
  local ok = pcall(tolua.loadassembly, name)
  if ok then loadedAssemblies[name] = true end
  return ok
end

-- Resolves a CLR type by full name. Caches only non-null hits (never misses).
function M.FindType(fullName)
  if type(fullName) ~= "string" or fullName == "" then return nil end
  local hit = typeCache[fullName]
  if hit ~= nil then
    stats.typeHits = stats.typeHits + 1
    return hit
  end
  stats.typeMisses = stats.typeMisses + 1
  local ok, t = pcall(typeof, fullName)
  if ok and t ~= nil then
    typeCache[fullName] = t
    return t
  end
  -- Retry after ensuring assemblies in case a hot-update DLL just loaded.
  ensureAssemblies()
  ok, t = pcall(typeof, fullName)
  if ok and t ~= nil then
    typeCache[fullName] = t
    return t
  end
  return nil
end

local function resolveType(typeOrName)
  if type(typeOrName) == "string" then
    return M.FindType(typeOrName)
  end
  return typeOrName
end

-- Cached tolua.getmethod lookup with optional non-public fallback.
function M.FindMethod(typeOrName, methodName, ...)
  local t = resolveType(typeOrName)
  if t == nil then return nil end
  local nargs = select("#", ...)
  local argTypes = {}
  local keyParts = { tostring(t), methodName }
  for i = 1, nargs do
    local a = resolveType(select(i, ...))
    if a == nil then return nil end
    argTypes[i] = a
    keyParts[#keyParts + 1] = tostring(a)
  end
  local cacheKey = table.concat(keyParts, "|")
  local hit = methodCache[cacheKey]
  if hit ~= nil then
    stats.methodHits = stats.methodHits + 1
    return hit
  end
  stats.methodMisses = stats.methodMisses + 1
  local ok, m = pcall(function()
    if nargs == 0 then
      return R.MethodAny(t, methodName)
    end
    return R.MethodAny(t, methodName, table.unpack(argTypes))
  end)
  if ok and m ~= nil then
    methodCache[cacheKey] = m
    return m
  end
  return nil
end

-- Finds first public method by name and exact parameter count (matches StellarInterop.FindMethod).
local M_GetParameters = nil
pcall(function()
  M_GetParameters = tolua.getmethod(typeof("System.Reflection.MethodBase"), "GetParameters")
end)

function M.FindMethodByArity(typeOrName, methodName, paramCount)
  local t = resolveType(typeOrName)
  if t == nil then return nil end
  local cacheKey = tostring(t) .. "|arity|" .. tostring(methodName) .. "|" .. tostring(paramCount)
  local hit = methodCache[cacheKey]
  if hit ~= nil then
    stats.methodHits = stats.methodHits + 1
    return hit
  end
  stats.methodMisses = stats.methodMisses + 1
  local ok, methods = pcall(R.GetPublicMethods, t, methodName)
  if ok and type(methods) == "table" then
    for _, mw in ipairs(methods) do
      local pok, ps = pcall(function() return M_GetParameters:Call(mw.obj) end)
      if pok and ps ~= nil and ps.Length == paramCount then
        methodCache[cacheKey] = mw
        return mw
      end
    end
  end
  return nil
end

-- Cached property getter/setter pair.
function M.FindProperty(typeOrName, propName)
  local t = resolveType(typeOrName)
  if t == nil then return nil end
  local key = tostring(t) .. "|prop|" .. tostring(propName)
  local hit = propCache[key]
  if hit ~= nil then return hit end
  local getter = M.FindMethod(t, "get_" .. propName)
  local setter = nil
  local ok, methods = pcall(R.GetPublicMethods, t, "set_" .. propName)
  if ok and type(methods) == "table" and methods[1] then
    setter = methods[1]
  end
  if getter ~= nil or setter ~= nil then
    local pair = { get = getter, set = setter }
    propCache[key] = pair
    return pair
  end
  return nil
end

-- Reads a static readonly value (IL2CPP exposes static readonly fields as properties first, then fields).
function M.GetStaticValue(typeOrName, memberName)
  local t = resolveType(typeOrName)
  if t == nil then return nil, false end
  local getter = M.FindMethod(t, "get_" .. memberName)
  if getter ~= nil then
    local ok, val = pcall(function() return getter:Call() end)
    if ok then return val, true end
  end
  local okF, field = pcall(R.Field, t, memberName, 56, true) -- Public|NonPublic|Static
  if okF and field ~= nil then
    local okV, val = pcall(function() return field:Get(nil) end)
    if okV then return val, true end
  end
  return nil, false
end

-- Reads an instance field (inherited walk supported) or property safely.
function M.GetMember(instance, memberName)
  if instance == nil then return nil, false end
  local okDirect, direct = pcall(function() return instance[memberName] end)
  if okDirect and direct ~= nil then return direct, true end
  local okT, t = pcall(R.TypeOf, instance)
  if not okT or t == nil then return nil, false end
  local getter = M.FindMethod(t, "get_" .. memberName)
  if getter ~= nil then
    local okV, val = pcall(function() return getter:Call(instance) end)
    if okV then return val, true end
  end
  local okF, field = pcall(R.Field, t, memberName, 52, true) -- Instance|Public|NonPublic
  if okF and field ~= nil then
    local okV, val = pcall(function() return field:Get(instance) end)
    if okV then return val, true end
  end
  return nil, false
end

function M.SetMember(instance, memberName, value)
  if instance == nil then return false end
  local okT, t = pcall(R.TypeOf, instance)
  if not okT or t == nil then return false end
  local prop = M.FindProperty(t, memberName)
  if prop and prop.set then
    local ok = pcall(function()
      prop.set:Invoke(instance, tolua.toarray({ value }, typeof(System.Object)))
    end)
    if ok then return true end
  end
  local okF, field = pcall(R.Field, t, memberName, 52, true)
  if okF and field ~= nil then
    local ok = pcall(function() field:Set(instance, value) end)
    if ok then return true end
  end
  local okD = pcall(function() instance[memberName] = value end)
  return okD
end

-- Resolves ZSingleton<T>.Instance via property or field walk.
function M.GetSingleton(typeOrName)
  local val, ok = M.GetStaticValue(typeOrName, "Instance")
  if ok and val ~= nil then return val end
  return nil
end

-- Safe System.Enum conversion from integer or string name.
function M.EnumValue(typeOrName, value)
  local t = resolveType(typeOrName)
  if t == nil then return nil end
  if type(value) == "number" then
    local ok, e = pcall(System.Enum.ToObject, t, value)
    if ok then return e end
  elseif type(value) == "string" then
    local ok, e = pcall(System.Enum.Parse, t, value, true)
    if ok then return e end
  end
  return nil
end

-- Walks an IL2CPP ZList<T> / List<T> via Count + indexer without IEnumerable allocations.
function M.IterZList(list, fn)
  if list == nil or type(fn) ~= "function" then return 0 end
  local okC, count = pcall(function() return list.Count end)
  if not okC or type(count) ~= "number" or count <= 0 then return 0 end
  local n = 0
  for i = 0, count - 1 do
    local okI, item = pcall(function() return list[i] end)
    if okI and item ~= nil then
      n = n + 1
      if fn(item, i) == false then break end
    end
  end
  return n
end

M.Alive = R.Alive
M.Same = R.Same
M.TypeOf = R.TypeOf
M.Raw = R

function M.Stats()
  return {
    typeHits = stats.typeHits,
    typeMisses = stats.typeMisses,
    methodHits = stats.methodHits,
    methodMisses = stats.methodMisses,
  }
end

return M
