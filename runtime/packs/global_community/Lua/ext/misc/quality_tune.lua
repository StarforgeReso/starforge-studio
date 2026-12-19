-- Runtime quality tuner.
-- Applies config overrides onto the LIVE QualityGradeSetting.curQualityData_
-- object. Runs once on load (F4 / loading screen). Values are not persisted
-- by the game unless you also save quality settings in-game.
--
-- Config keys (all optional; omitted = untouched):
--   npcLimit, charLimit, bulletLimit  (int)   crowd & projectile caps
--   enableVSync, enableBloom, enableSsr, enableVolumeFog, enableMotionBlur,
--     enableAA, enableOutline, enableLightScattering, enableBloomLensflare (bool)
--   sharpness (float 0..1)
--   lodBias (float, optional; applied via applyLodBias)
--   dump (bool) - write current values to quality_tune_log.txt
local config = require("ext.utils.config")("quality_tune")
local unload = require("ext.utils.unload")

local function log(msg)
  pcall(function() logError("[quality_tune] " .. tostring(msg)) end)
end

local function run()
  require("ext.utils.reflection")
  local R = require("ext.utils.reflection")
  local bfGetFields = tolua.getmethod(typeof("System.Type"), "GetFields", typeof("System.Reflection.BindingFlags"))
  local fiGetName = tolua.getmethod(typeof("System.Reflection.FieldInfo"), "get_Name")
  local fiGetValue = tolua.getmethod(typeof("System.Reflection.FieldInfo"), "GetValue", typeof("System.Object"))
  local fiSetValue = tolua.getmethod(typeof("System.Reflection.FieldInfo"), "SetValue", typeof("System.Object"), typeof("System.Object"))
  local bfAll = System.Enum.ToObject(typeof("System.Reflection.BindingFlags"),
    System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.Static
    | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.NonPublic)
  local arrGet = tolua.getmethod(typeof("System.Array"), "GetValue", typeof("System.Int32"))

  local qType = typeof("Panda.Utility.Quality.QualityGradeSetting")
  if not qType then log("type missing") return end
  local fields = nil
  pcall(function() fields = bfGetFields:Call(qType, bfAll) end)
  local n = 0
  pcall(function() n = fields.Length end)

  local target = nil
  for i = 0, n - 1 do
    local f = fields[i]
    local name = ""
    pcall(function() name = fiGetName:Call(f) end)
    if name == "curQualityData_" then
      pcall(function() target = fiGetValue:Call(f, nil) end)
      break
    end
  end
  if not target then log("curQualityData_ not found") return end
  pcall(function()
    local af = io.open("qcaddr.txt", "w")
    if af then af:write(tostring(target)) af:close() end
  end)

  local out = nil
  if config.dump then
    out = io.open("quality_tune_log.txt", "w")
  end

  local numericFields = { npcLimit = "ToInt32", charLimit = "ToInt32", bulletLimit = "ToInt32" }
  local boolFields = {
    enableVSync = "ToBoolean", enableBloom = "ToBoolean", enableSsr = "ToBoolean", enableVolumeFog = "ToBoolean",
    enableMotionBlur = "ToBoolean", enableAA = "ToBoolean", enableOutline = "ToBoolean",
    enableLightScattering = "ToBoolean", enableBloomLensflare = "ToBoolean",
  }
  local applied = 0

  local function boxFor(convertFn, v)
    local tmap = { ToInt32 = "System.Int32", ToBoolean = "System.Boolean", ToSingle = "System.Single" }
    local tname = tmap[convertFn]
    if not tname then return v end
    local okb, boxed = pcall(function()
      local a = tolua.toarray({ v }, typeof(tname))
      return arrGet:Call(a, 0)
    end)
    if okb and boxed ~= nil then return boxed end
    return v
  end

  local t, tErr = nil, nil
  pcall(function() t = target:GetType() end)
  log("target type: " .. (t and (tGetName and "" or "") or "nil") .. tostring(t ~= nil))
  local fs = nil
  if t then
    pcall(function() fs = bfGetFields:Call(t, bfAll) end)
  end
  local m = 0
  pcall(function() m = fs and fs.Length or 0 end)
  log("target fields: " .. tostring(m))

  for k, v in pairs(config) do
    if numericFields[k] or boolFields[k] or k == "sharpness" then
      if fs then
        for i = 0, m - 1 do
          local f = fs[i]
          local fname = ""
          pcall(function() fname = fiGetName:Call(f) end)
          if fname == k then
            local old = nil
            pcall(function() old = fiGetValue:Call(f, target) end)
            local boxed = boxFor(numericFields[k] or boolFields[k], v)
            local okSet, setErr = pcall(function() fiSetValue:Call(f, target, boxed) end)
            if okSet then
              applied = applied + 1
              local msg = k .. ": " .. tostring(old) .. " -> " .. tostring(v)
              log(msg)
              if out then out:write(msg .. "\n") end
            else
              local msg = "set failed for " .. k .. ": " .. tostring(setErr)
              log(msg)
              if out then out:write(msg .. "\n") end
            end
            break
          end
        end
      end
    end
  end

  if config.lodBias then
    pcall(function()
      local setBias = R.GetPublicMethod(qType, "set_LodBias")
      if setBias then setBias:Invoke(nil, { config.lodBias }) end
      local apply = R.GetPublicMethod(qType, "applyLodBias")
      if apply then apply:Invoke(nil, {}) end
    end)
    log("lodBias applied: " .. tostring(config.lodBias))
  end

  log("applied " .. tostring(applied) .. " quality tweak(s)")
  if out then out:close() end
end

run()
unload.AddUnloadHook(function()
  -- nothing persistent; values live until the game overwrites them
end)

return {}
