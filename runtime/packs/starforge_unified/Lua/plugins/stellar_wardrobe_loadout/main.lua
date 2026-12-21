-- Wardrobe Loadout Switcher (Ported from StellarProtocol/StellarWardrobeLoadout)
local Plugin = {}
local api = nil
local slots = {}
local activeSlot = nil

local function captureCurrentOutfit(slotName)
  local ok, err = pcall(function()
    local ent = api.GetPlayer()
    if not ent or not ent.Model then error("Player model unavailable") end
    local snap = { name = slotName, savedAt = os.time(), regions = {} }
    local fdata = Z.DataMgr and Z.DataMgr.Get("fashion_data")
    if fdata and type(fdata.GetWears) == "function" then
      local wears = fdata:GetWears()
      if type(wears) == "table" then
        for region, fid in pairs(wears) do
          snap.regions[tostring(region)] = fid
        end
      end
    end
    slots[slotName] = snap
    api.SetConfig("saved_slots", slots)
    activeSlot = slotName
  end)
  if not ok then return "Capture failed: " .. tostring(err) end
  return "Saved outfit -> " .. slotName
end

local function applySlot(slotName)
  local snap = slots[slotName]
  if not snap then return "Slot empty: " .. slotName end
  pcall(function()
    local fvm = Z.VMMgr and Z.VMMgr.GetVM("fashion")
    if fvm and type(fvm.SetFashionWear) == "function" then
      for regionStr, fid in pairs(snap.regions or {}) do
        pcall(fvm.SetFashionWear, tonumber(regionStr), fid)
      end
    end
  end)
  pcall(function()
    local mod = package.loaded["ext.misc.local_wardrobe_emotes"]
    if mod and type(mod.ApplyDefaultDyeForOutfit) == "function" then
      mod.ApplyDefaultDyeForOutfit(nil, false)
    end
  end)
  activeSlot = slotName
  return "Applied outfit: " .. slotName
end

local function openWardrobeAnywhere()
  local mod = package.loaded["ext.misc.local_wardrobe_emotes"]
  if mod and type(mod.OpenLocalWardrobe) == "function" then
    local _, msg = mod.OpenLocalWardrobe()
    return msg or "Opened Wardrobe"
  end
  pcall(function() Z.UIMgr:OpenView("fashion_system") end)
  return "Opened Wardrobe"
end

local function saveCurrentDyesAsDefault()
  local mod = package.loaded["ext.misc.local_wardrobe_emotes"]
  if not (mod and type(mod.SaveCurrentAsDefaultDye) == "function") then
    return "Wardrobe dye manager not loaded"
  end
  local _, msg = mod.SaveCurrentAsDefaultDye("Default", nil)
  return msg
end

local function reapplyOutfitDefaultDyes()
  local mod = package.loaded["ext.misc.local_wardrobe_emotes"]
  if not (mod and type(mod.ApplyDefaultDyeForOutfit) == "function") then
    return "Wardrobe dye manager not loaded"
  end
  local _, msg = mod.ApplyDefaultDyeForOutfit(nil, true)
  return msg
end

function Plugin.OnLoad(a)
  api = a
  local saved = api.GetConfig("saved_slots", nil)
  if type(saved) == "table" then slots = saved end

  api.RegisterAction("Open Wardrobe", openWardrobeAnywhere)
  api.RegisterAction("Save Current Dyes as Default", saveCurrentDyesAsDefault, "wardrobe.save_default_dye")
  api.RegisterAction("Apply Outfit Default Dyes", reapplyOutfitDefaultDyes, "wardrobe.apply_default_dye")
  api.RegisterAction("Save Slot 1", function() return captureCurrentOutfit("Slot 1") end)
  api.RegisterAction("Load Slot 1", function() return applySlot("Slot 1") end)
  api.RegisterAction("Save Slot 2", function() return captureCurrentOutfit("Slot 2") end)
  api.RegisterAction("Load Slot 2", function() return applySlot("Slot 2") end)

  api.SetStatusProvider(function()
    local n = 0
    for _ in pairs(slots) do n = n + 1 end
    return string.format("Saved Presets: %d | Active: %s", n, tostring(activeSlot or "None"))
  end)
end

function Plugin.OnUnload() end
return Plugin
