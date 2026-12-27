-- StarForge Local Wardrobe & Out-of-Camera All-Emote Sandbox (100% Client-Side)
--
-- 1. Local Wardrobe Anywhere:
--    Opens the full unlocked Wardrobe (fashion_system) directly on Z.EntityMgr.PlayerEnt
--    outside of Camera Mode with zero server packets.
--    Optionally captures the local EWearFashion / EWearSetting / WeaponSkin attributes
--    and automatically re-applies them after scene transitions or server appearance refreshes.
--
-- 2. Local Any-Emote Anywhere:
--    Plays ANY emote/action or facial expression from EmoteTableMgr locally on your live
--    character outside Camera Mode using PlayAction(..., false, true) / ZAnimActionPlayMgr
--    (strictly isSyncServer = false — never sends unowned emote RPCs to the server).
--    Also patches the normal in-game Expression/Action menu (when available) so locked
--    emotes can be clicked to play client-side while owned emotes continue syncing normally.

local lifecycle = require("ext.utils.lifecycle")
local R = require("ext.utils.reflection")
local cjson = require("cjson")

local M = {}

local SESSION_KEY = "__EXT_LOCAL_SANDBOX_SESSION"
local session = rawget(_G, SESSION_KEY)
if type(session) ~= "table" then
  session = {
    keepOutfit = true,
    savedWearList = nil,
    savedWearSetting = nil,
    savedWeaponR = nil,
    savedWeaponL = nil,
    hasSavedOutfit = false,
    lastAppliedAt = 0,
    lastEmoteId = nil,
    lastEmoteName = nil,
    unlockActionMenu = true,
  }
  rawset(_G, SESSION_KEY, session)
end

local Object_GetType = nil
local EAttrLocalType_type = nil
pcall(function()
  Object_GetType = tolua.getmethod(typeof(System.Object), "GetType")
  EAttrLocalType_type = typeof("Panda.ZGame.EAttrLocalType")
end)

local fashionAttrWatcher = nil
local FashionAttrWatcher_host_ = nil
local FashionAttrWatcher_OnAttrChanged = nil
pcall(function()
  fashionAttrWatcher = tolua.createinstance(typeof("Panda.ZGame.FashionAttrWatcher"))
  FashionAttrWatcher_host_ = R.GetNonPublicField(typeof("Panda.ZGame.FashionAttrWatcher"), "host_")
  FashionAttrWatcher_OnAttrChanged = tolua.getmethod(typeof("Panda.ZGame.FashionAttrWatcher"), "OnAttrChanged")
end)

local function getPlayerEntity()
  local ok, ent = pcall(function() return Z.EntityMgr and Z.EntityMgr.PlayerEnt end)
  return ok and ent or nil
end

local function readPlayerModel()
  local ent = Z.EntityMgr and Z.EntityMgr.PlayerEnt
  return ent and ent.Model
end

local function getPlayerModel()
  local ok, mdl = pcall(readPlayerModel)
  return ok and mdl or nil
end

local function cloneWearList(src)
  if src == nil then return nil end
  local ok, res = pcall(function()
    local cloneList = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
    for i = 0, src.count - 1 do
      cloneList:Add(src[i]:Clone())
    end
    return cloneList
  end)
  return ok and res or nil
end

local function recycleWearList(list)
  if list ~= nil then
    pcall(function() list:Recycle() end)
  end
end

-- Capture current local appearance on PlayerEnt so it can survive scene/line changes
function M.CaptureCurrentOutfit()
  local ent = getPlayerEntity()
  local mdl = getPlayerModel()
  if ent == nil or mdl == nil then
    return false, "Player model unavailable."
  end

  local wear = nil
  pcall(function()
    local attr = mdl:GetLuaAttr(Z.LocalAttr.EWearFashion)
    if attr and attr.Value ~= nil then wear = attr.Value end
  end)
  if wear == nil then
    pcall(function()
      local attr = ent:GetLuaAttr(Z.LocalAttr.EWearFashion)
      if attr and attr.Value ~= nil then wear = attr.Value end
    end)
  end

  if wear ~= nil then
    local cloned = cloneWearList(wear)
    if cloned ~= nil then
      recycleWearList(session.savedWearList)
      session.savedWearList = cloned
      session.hasSavedOutfit = true
    end
  end

  pcall(function()
    local sAttr = mdl:GetLuaAttr(Z.LocalAttr.EWearSetting)
    if sAttr and sAttr.Value ~= nil then
      session.savedWearSetting = sAttr.Value
    end
  end)

  pcall(function()
    local rAttr = mdl:GetLuaAttr(Z.ModelAttr.EModelCMountWeaponR)
    local lAttr = mdl:GetLuaAttr(Z.ModelAttr.EModelCMountWeaponL)
    if rAttr and rAttr.Value ~= nil and rAttr.Value ~= "" then
      session.savedWeaponR = rAttr.Value
    end
    if lAttr and lAttr.Value ~= nil and lAttr.Value ~= "" then
      session.savedWeaponL = lAttr.Value
    end
  end)

  return session.hasSavedOutfit, session.hasSavedOutfit and "Saved local outfit snapshot." or "No wear data found."
end

-- Re-apply the captured local outfit directly onto PlayerEnt (client-side only)
function M.ApplySavedOutfit()
  if not session.hasSavedOutfit or session.savedWearList == nil then
    return false, "No saved local outfit yet."
  end
  local ent = getPlayerEntity()
  local mdl = getPlayerModel()
  if ent == nil or mdl == nil then
    return false, "Player model unavailable."
  end

  local applied = false
  local cloned = cloneWearList(session.savedWearList)
  if cloned ~= nil then
    pcall(function()
      mdl:SetLuaAttr(Z.LocalAttr.EWearFashion, cloned)
      ent:SetLuaAttr(Z.LocalAttr.EWearFashion, mdl:GetLuaAttr(Z.LocalAttr.EWearFashion))
      applied = true
    end)
  end

  if session.savedWearSetting ~= nil then
    pcall(function()
      mdl:SetLuaAttr(Z.LocalAttr.EWearSetting, session.savedWearSetting)
      ent:SetLuaAttr(Z.LocalAttr.EWearSetting, mdl:GetLuaAttr(Z.LocalAttr.EWearSetting))
    end)
  end

  -- Only mount weapon skin if the user explicitly picked a custom weapon skin
  -- inside Local Wardrobe (never force-mount the default equipped weapon into hand!)
  if session.customWeaponSelected and (session.savedWeaponR ~= nil or session.savedWeaponL ~= nil) then
    pcall(function()
      if session.savedWeaponR then
        mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, "")
        mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, session.savedWeaponR)
      end
      if session.savedWeaponL then
        mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, "")
        mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, session.savedWeaponL)
      end
    end)
  end

  session.lastAppliedAt = os.clock()
  return applied, applied and "Applied local outfit (client-side)." or "Could not apply outfit."
end

-- Restore your character's real server-equipped appearance
function M.RestoreRealOutfit()
  session.hasSavedOutfit = false
  recycleWearList(session.savedWearList)
  session.savedWearList = nil
  session.savedWearSetting = nil
  session.savedWeaponR = nil
  session.savedWeaponL = nil
  session.customWeaponSelected = false

  local ent = getPlayerEntity()
  if ent == nil then
    return false, "Player entity unavailable."
  end

  local mdl = getPlayerModel()
  if mdl ~= nil then
    pcall(function()
      mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, "")
      mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, "")
    end)
  end

  if fashionAttrWatcher and FashionAttrWatcher_host_ and FashionAttrWatcher_OnAttrChanged then
    local ok = pcall(function()
      FashionAttrWatcher_host_:SetValue(fashionAttrWatcher, ent)
      FashionAttrWatcher_OnAttrChanged:Call(fashionAttrWatcher)
      FashionAttrWatcher_host_:SetValue(fashionAttrWatcher, nil)
    end)
    if ok then
      return true, "Restored real server outfit."
    end
  end
  return false, "FashionAttrWatcher unavailable; change lines or open Wardrobe to refresh."
end

-- Hide / sheathe a weapon that got stuck mounted in-hand (e.g. after weapon skin preview)
function M.SheatheWeapon()
  session.savedWeaponR = nil
  session.savedWeaponL = nil
  session.customWeaponSelected = false
  local mdl = getPlayerModel()
  if mdl == nil then return false, "Player model unavailable." end
  pcall(function()
    mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponR, "")
    mdl:SetLuaAttr(Z.ModelAttr.EModelCMountWeaponL, "")
  end)
  return true, "Sheathed weapon from hand."
end

function M.MarkCustomWeaponSelected()
  session.customWeaponSelected = true
end

-- Open the full unlocked Wardrobe on yourself anywhere (outside Camera Mode!)
function M.OpenLocalWardrobe()
  local ent = getPlayerEntity()
  local mdl = getPlayerModel()
  if ent == nil or mdl == nil then
    return false, "Wait until you are in-world with your character loaded."
  end

  local fashionView = package.loaded["ext.camera_hooks.fashion_view"]
  if type(fashionView) ~= "table" or type(fashionView.SetCustomMode) ~= "function" then
    local ok, mod = pcall(require, "ext.camera_hooks.fashion_view")
    if ok and type(mod) == "table" then fashionView = mod end
  end
  if type(fashionView) ~= "table" or type(fashionView.SetCustomMode) ~= "function" then
    return false, "Enable 'Camera Wardrobe & Try-On' in Global Suite first."
  end

  -- Check CN pose editor guard so we never fight active bone transforms
  local guardOk, guard = pcall(require, "ext.pose_editor.appearance_guard")
  if guardOk and type(guard) == "table" and type(guard.CanEdit) == "function" then
    local canEdit, reason = guard.CanEdit(mdl)
    if not canEdit then
      return false, tostring(reason or "Pose editor is currently active on your model.")
    end
  end

  local charId = 0
  pcall(function() charId = ent.EntId or Z.ContainerMgr.CharSerialize.charBase.charId or 0 end)
  local origWear = nil
  pcall(function()
    local attr = ent:GetLuaAttr(Z.LocalAttr.EWearFashion)
    if attr and attr.Value ~= nil then origWear = cloneWearList(attr.Value) end
  end)

  pcall(function()
    if Z.UIMgr and Z.UIMgr.IsActive and Z.UIMgr:IsActive("fashion_system") then
      Z.UIMgr:CloseView("fashion_system")
    end
  end)
  fashionView.SetCustomMode(charId, mdl, origWear)
  local ok, err = pcall(function()
    Z.UIMgr:OpenView("fashion_system")
  end)
  if not ok then
    return false, "Failed to open Wardrobe: " .. tostring(err)
  end
  return true, "Opened Local Wardrobe (all outfits/dyes unlocked, client-side only)."
end

-- Open Face Editor on yourself anywhere (outside Camera Mode!)
function M.OpenLocalFaceEditor()
  local ent = getPlayerEntity()
  local mdl = getPlayerModel()
  if ent == nil or mdl == nil then
    return false, "Wait until you are in-world with your character loaded."
  end

  local faceView = package.loaded["ext.camera_hooks.face_view"]
  if type(faceView) ~= "table" or type(faceView.SetCustomMode) ~= "function" then
    local ok, mod = pcall(require, "ext.camera_hooks.face_view")
    if ok and type(mod) == "table" then faceView = mod end
  end
  if type(faceView) ~= "table" or type(faceView.SetCustomMode) ~= "function" then
    return false, "Enable 'Camera Face Editor' in Global Suite first."
  end

  local origFaceData = nil
  pcall(function()
    local pb = require("pb2")
    local attr = ent:GetLuaAttr(Z.PbAttrEnum("AttrFaceData"))
    if attr ~= nil then
      local ms = tolua.createinstance(typeof("System.IO.MemoryStream"))
      local writeTo = tolua.getmethod(typeof("Google.Protobuf.MessageExtensions"), "WriteTo",
        typeof("Google.Protobuf.IMessage"), typeof("System.IO.Stream"))
      local toArr = tolua.getmethod(typeof("System.IO.MemoryStream"), "ToArray")
      local val = tolua.getmethod(attr:GetType(), "get_Value"):Call(attr)
      writeTo:Call(val, ms)
      origFaceData = pb.decode("zproto.FaceData", tolua.tolstring(toArr:Call(ms)))
    end
  end)

  faceView.SetCustomMode(mdl, origFaceData, origFaceData, function() end)
  local ok, err = pcall(function()
    Z.UIMgr:OpenView("face_edit")
  end)
  if not ok then
    return false, "Failed to open Face Editor: " .. tostring(err)
  end
  return true, "Opened Local Face Editor (client-side only)."
end

function M.SetKeepOutfit(enabled)
  session.keepOutfit = enabled == true
  return session.keepOutfit
end

function M.GetKeepOutfit()
  return session.keepOutfit == true
end

function M.HasSavedOutfit()
  return session.hasSavedOutfit == true and session.savedWearList ~= nil
end

function M.SetUnlockActionMenu(enabled)
  session.unlockActionMenu = enabled == true
  return session.unlockActionMenu
end

function M.GetUnlockActionMenu()
  return session.unlockActionMenu == true
end

-- ============================================================================
-- Custom Standalone Outfits Registry & Persistent 10-Slot Dye Preset Manager
-- ============================================================================

local BUILTIN_CUSTOM_OUTFITS = {
  { fashionId = 7099011, prefix = "ch_f_simplesuit_sf11", name = "Sky Kitty Pajama Set",    dyeSlots = 10, sortId = 1 },
  { fashionId = 7099010, prefix = "ch_f_simplesuit_sf10", name = "Moonlit Cloud Nightgown", dyeSlots = 10, sortId = 2 },
  { fashionId = 7099009, prefix = "ch_f_simplesuit_sf09", name = "Royal Jingle Santa",      dyeSlots = 10, sortId = 3 },
  { fashionId = 7099008, prefix = "ch_f_simplesuit_sf08", name = "Velvet Jingle Santa",     dyeSlots = 10, sortId = 4 },
  { fashionId = 7099004, prefix = "ch_f_simplesuit_sf04", name = "Ethereal Ocean Swimsuit", dyeSlots = 10, sortId = 5 },
  { fashionId = 7099005, prefix = "ch_f_simplesuit_sf05", name = "Sakura Blossom Kimono",   dyeSlots = 10, sortId = 6 },
  { fashionId = 7099006, prefix = "ch_f_simplesuit_sf06", name = "Diner Cherry Set",        dyeSlots = 10, sortId = 7 },
  { fashionId = 7099003, prefix = "ch_f_simplesuit_sf03", name = "Idol Ribbon Swimsuit",    dyeSlots = 4,  sortId = 8 },
  { fashionId = 7099002, prefix = "ch_f_simplesuit_sf02", name = "Jirai-Kei Ribbon V2",     dyeSlots = 4,  sortId = 9 },
  { fashionId = 7099001, prefix = "ch_f_simplesuit_sf01", name = "StarForge Street Set",    dyeSlots = 4,  sortId = 10 },
}

local cachedCustomOutfits = nil
local cachedCustomById = nil
local dyeStoreCache = nil

local function getDyeStorePath()
  local dir = ""
  pcall(function()
    dir = UnityEngine.Application.persistentDataPath .. "/starforge_wardrobe/"
    Z.LuaBridge.MakeDirectoryExist(dir)
  end)
  if dir == "" then dir = "./" end
  return dir .. "custom_dye_presets.json"
end

local function loadDyeStore(force)
  if dyeStoreCache ~= nil and not force then return dyeStoreCache end
  local store = { schema_version = 1, byFashionId = {} }
  pcall(function()
    local path = getDyeStorePath()
    local f = io.open(path, "rb")
    if f then
      local raw = f:read("*a")
      f:close()
      local ok, decoded = pcall(cjson.decode, raw)
      if ok and type(decoded) == "table" then
        store = decoded
        if type(store.byFashionId) ~= "table" then store.byFashionId = {} end
      end
    end
  end)
  dyeStoreCache = store
  return store
end

local function saveDyeStore()
  if type(dyeStoreCache) ~= "table" then return false end
  local ok = pcall(function()
    local path = getDyeStorePath()
    local f = io.open(path, "wb")
    if f then
      f:write(cjson.encode(dyeStoreCache))
      f:close()
    end
  end)
  return ok
end

local function loadCustomOutfitsManifest()
  local candidates = {}
  pcall(function()
    local pathsMod = package.loaded["ext.utils.paths"]
    if type(pathsMod) == "table" and type(pathsMod.Resolve) == "function" then
      candidates[#candidates + 1] = pathsMod.Resolve("features/global/qol/data/custom_outfits.json")
    end
  end)
  pcall(function()
    local dataPath = UnityEngine.Application.dataPath
    if type(dataPath) == "string" and dataPath ~= "" then
      candidates[#candidates + 1] = dataPath .. "/../Lua/features/global/qol/data/custom_outfits.json"
    end
  end)
  candidates[#candidates + 1] = "F:/bpsrmodding/bpsr_mod_data/custom_outfits.json"

  for _, p in ipairs(candidates) do
    local ok, parsed = pcall(function()
      local f = io.open(p, "rb")
      if not f then return nil end
      local txt = f:read("*a")
      f:close()
      return cjson.decode(txt)
    end)
    if ok and type(parsed) == "table" and type(parsed.outfits) == "table" and #parsed.outfits > 0 then
      return parsed.outfits
    end
  end
  return BUILTIN_CUSTOM_OUTFITS
end

function M.GetCustomOutfits(refresh)
  if cachedCustomOutfits ~= nil and not refresh then
    return cachedCustomOutfits
  end
  local list = loadCustomOutfitsManifest()
  local copy = {}
  local byId = {}
  for _, item in ipairs(list) do
    local fid = tonumber(item.fashionId)
    if fid and fid > 0 then
      local rec = {
        fashionId = fid,
        prefix = tostring(item.prefix or ""),
        name = tostring(item.name or ("Custom #" .. tostring(fid))),
        dyeSlots = tonumber(item.dyeSlots) or 10,
        sortId = tonumber(item.sortId) or 99,
      }
      copy[#copy + 1] = rec
      byId[fid] = rec
    end
  end
  table.sort(copy, function(a, b)
    if a.sortId ~= b.sortId then return a.sortId < b.sortId end
    return a.fashionId > b.fashionId
  end)
  cachedCustomOutfits = copy
  cachedCustomById = byId
  return copy
end

local function lookupFashionName(fid)
  fid = tonumber(fid) or 0
  if fid <= 0 then return "None" end
  M.GetCustomOutfits(false)
  if cachedCustomById and cachedCustomById[fid] then
    return cachedCustomById[fid].name
  end
  local name = nil
  pcall(function()
    local it = Z.TableMgr.GetTable("ItemTableMgr")
    local row = it and it.GetRow(fid, true)
    if row and row.Name and tostring(row.Name) ~= "" then
      name = tostring(row.Name)
    end
  end)
  if not name then
    pcall(function()
      local adv = Z.TableMgr.GetTable("FashionAdvancedTableMgr")
      local arow = adv and adv.GetRow(fid, true)
      if arow and arow.Name and tostring(arow.Name) ~= "" then
        name = tostring(arow.Name)
      elseif arow and arow.FashionId then
        local it = Z.TableMgr.GetTable("ItemTableMgr")
        local irow = it and it.GetRow(arow.FashionId, true)
        if irow and irow.Name and tostring(irow.Name) ~= "" then
          name = tostring(irow.Name)
        end
      end
    end)
  end
  return name or ("Outfit #" .. tostring(fid))
end

local function getFashionRegionType(fid)
  fid = tonumber(fid) or 0
  if fid <= 0 then return 0 end
  M.GetCustomOutfits(false)
  if cachedCustomById and cachedCustomById[fid] then
    return 701
  end
  local ftype = 0
  pcall(function()
    local ft = Z.TableMgr.GetTable("FashionTableMgr")
    local row = ft and ft.GetRow(fid, true)
    if row and row.Type then ftype = tonumber(row.Type) or 0 end
  end)
  return ftype
end

local function readVecList(zlist)
  local out = {}
  if zlist == nil then return out end
  pcall(function()
    for j = 0, zlist.count - 1 do
      local v = zlist[j]
      if v ~= nil then
        local okW, w = pcall(function() return v.w end)
        if okW and type(w) == "number" then
          out[j + 1] = { v.x, v.y, v.z, w }
        else
          out[j + 1] = { v.x, v.y, v.z }
        end
      end
    end
  end)
  return out
end

local function writeVecList(zlist, arr)
  if zlist == nil then return end
  pcall(function() zlist:Clear() end)
  if type(arr) ~= "table" or #arr == 0 then return end
  local isVec4 = false
  pcall(function()
    local tn = tostring(zlist:GetType())
    if tn:find("Vector4", 1, true) then isVec4 = true end
  end)
  for _, v in ipairs(arr) do
    if type(v) == "table" and v[1] ~= nil then
      local r = tonumber(v[1]) or 0
      local g = tonumber(v[2]) or 0
      local b = tonumber(v[3]) or 0
      local a = tonumber(v[4]) or 1
      pcall(function()
        if isVec4 and Vector4 and Vector4.New then
          zlist:Add(Vector4.New(r, g, b, a))
        else
          zlist:Add(Vector3.New(r, g, b))
        end
      end)
    end
  end
end

local function getLiveWearList()
  local mdl = getPlayerModel()
  local ent = getPlayerEntity()
  local wear = nil
  if mdl ~= nil then
    pcall(function()
      local attr = mdl:GetLuaAttr(Z.LocalAttr.EWearFashion)
      if attr and attr.Value ~= nil then wear = attr.Value end
    end)
  end
  if wear == nil and ent ~= nil then
    pcall(function()
      local attr = ent:GetLuaAttr(Z.LocalAttr.EWearFashion)
      if attr and attr.Value ~= nil then wear = attr.Value end
    end)
  end
  return wear
end

local function isSuitOrBodyRegion(rtype)
  return rtype == 701 or rtype == 702 or rtype == 703 or rtype == 718
end

function M.GetCurrentSuitInfo()
  local wear = getLiveWearList()
  if wear == nil then return nil end
  M.GetCustomOutfits(false)
  local chosen = nil
  pcall(function()
    for i = 0, wear.count - 1 do
      local el = wear[i]
      if el ~= nil then
        local fid = tonumber(el.FashionID) or 0
        local rtype = getFashionRegionType(fid)
        if rtype == 701 or (cachedCustomById and cachedCustomById[fid]) then
          chosen = el
          break
        elseif chosen == nil and isSuitOrBodyRegion(rtype) then
          chosen = el
        end
      end
    end
  end)
  if chosen == nil then return nil end
  local fid = tonumber(chosen.FashionID) or 0
  local base = readVecList(chosen.BaseColor)
  local attach = readVecList(chosen.AttachmentColor)
  local customRec = cachedCustomById and cachedCustomById[fid] or nil
  return {
    fashionId = fid,
    name = lookupFashionName(fid),
    isCustom = customRec ~= nil,
    dyeSlots = customRec and customRec.dyeSlots or 10,
    base = base,
    attach = attach,
    hasDye = (#base > 0) or (#attach > 0),
  }
end

local function applyFashionWithDye(targetFid, dyeData)
  local ent = getPlayerEntity()
  local mdl = getPlayerModel()
  if ent == nil or mdl == nil then
    return false, "Wait until you are in-world with your character loaded."
  end
  targetFid = tonumber(targetFid)
  if not targetFid or targetFid <= 0 then
    return false, "Invalid Fashion ID."
  end

  local srcWear = getLiveWearList()
  local newList = nil
  local templateItem = nil
  local okBuild, errBuild = pcall(function()
    newList = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
    if srcWear ~= nil then
      for i = 0, srcWear.count - 1 do
        local el = srcWear[i]
        if el ~= nil then
          if templateItem == nil then templateItem = el end
          local fid = tonumber(el.FashionID) or 0
          local rtype = getFashionRegionType(fid)
          if not isSuitOrBodyRegion(rtype) and fid ~= targetFid then
            newList:Add(el:Clone())
          else
            if rtype == 701 then templateItem = el end
          end
        end
      end
    end

    local suitItem = nil
    if templateItem ~= nil then
      suitItem = templateItem:Clone()
    else
      suitItem = tolua.createinstance(typeof("Panda.ZGame.SingleWearData"))
    end
    suitItem.FashionID = targetFid
    pcall(function() suitItem.SlotID = 701 end)
    if type(dyeData) == "table" then
      writeVecList(suitItem.BaseColor, dyeData.base)
      writeVecList(suitItem.AttachmentColor, dyeData.attach)
    else
      writeVecList(suitItem.BaseColor, nil)
      writeVecList(suitItem.AttachmentColor, nil)
    end
    newList:Add(suitItem)

    mdl:SetLuaAttr(Z.LocalAttr.EWearFashion, newList)
    ent:SetLuaAttr(Z.LocalAttr.EWearFashion, mdl:GetLuaAttr(Z.LocalAttr.EWearFashion))
  end)

  if not okBuild then
    recycleWearList(newList)
    return false, "Equip failed: " .. tostring(errBuild)
  end

  pcall(M.CaptureCurrentOutfit)
  return true, "Equipped: " .. lookupFashionName(targetFid)
end

local function getOutfitDyeBucket(fid, create)
  local store = loadDyeStore(false)
  local key = tostring(tonumber(fid) or 0)
  local bucket = store.byFashionId[key]
  if type(bucket) ~= "table" and create then
    bucket = { defaultPreset = nil, lastDye = nil, presets = {} }
    store.byFashionId[key] = bucket
  end
  if type(bucket) == "table" and type(bucket.presets) ~= "table" then
    bucket.presets = {}
  end
  return bucket
end

function M.GetDyePresetsForOutfit(fid)
  local bucket = getOutfitDyeBucket(fid, false)
  if not bucket then
    return { defaultPreset = nil, hasLastDye = false, presets = {} }
  end
  return {
    defaultPreset = bucket.defaultPreset,
    hasLastDye = type(bucket.lastDye) == "table",
    presets = bucket.presets or {},
  }
end

function M.GetAllDyePresets()
  local store = loadDyeStore(false)
  local rows = {}
  for fidStr, bucket in pairs(store.byFashionId or {}) do
    local fid = tonumber(fidStr)
    if fid and type(bucket) == "table" and type(bucket.presets) == "table" then
      for _, p in ipairs(bucket.presets) do
        rows[#rows + 1] = {
          fashionId = fid,
          outfitName = lookupFashionName(fid),
          presetName = tostring(p.name or "Preset"),
          isDefault = (bucket.defaultPreset == p.name),
          savedAt = tonumber(p.savedAt) or 0,
          base = p.base,
          attach = p.attach,
        }
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.savedAt ~= b.savedAt then return a.savedAt > b.savedAt end
    return a.presetName < b.presetName
  end)
  return rows
end

local suppressAutoDyeUntil = 0
local lastObservedSuitFid = nil

local function findPresetInBucket(bucket, presetName)
  if type(bucket) ~= "table" or type(presetName) ~= "string" or presetName == "" then return nil end
  for _, p in ipairs(bucket.presets or {}) do
    if p.name == presetName then return p end
  end
  return nil
end

function M.EquipCustomOutfit(fashionId, presetName)
  local fid = tonumber(fashionId)
  if not fid or fid <= 0 then return false, "Invalid outfit ID." end
  local bucket = getOutfitDyeBucket(fid, false)
  local dyeData = nil
  local dyeLabel = "Default"
  if bucket then
    if type(presetName) == "string" and presetName ~= "" then
      local p = findPresetInBucket(bucket, presetName)
      if p then
        dyeData = p
        dyeLabel = p.name
      end
    elseif type(bucket.defaultPreset) == "string" and bucket.defaultPreset ~= "" then
      local p = findPresetInBucket(bucket, bucket.defaultPreset)
      if p then
        dyeData = p
        dyeLabel = p.name .. " (Default)"
      end
    elseif type(bucket.lastDye) == "table" then
      dyeData = bucket.lastDye
      dyeLabel = "Last Used"
    end
  end
  suppressAutoDyeUntil = (tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0) + 0.8
  lastObservedSuitFid = fid
  local ok, msg = applyFashionWithDye(fid, dyeData)
  if ok then
    return true, string.format("Equipped %s [%s]", lookupFashionName(fid), dyeLabel)
  end
  return false, msg
end

function M.OpenDyeEditorForOutfit(fashionId)
  local fid = tonumber(fashionId)
  if fid and fid > 0 then
    local cur = M.GetCurrentSuitInfo()
    if not cur or cur.fashionId ~= fid then
      local ok, err = M.EquipCustomOutfit(fid, nil)
      if not ok then return false, err end
    end
  end
  return M.OpenLocalWardrobe()
end

function M.SaveDyePreset(presetName, targetFid)
  local cur = M.GetCurrentSuitInfo()
  if not cur then
    return false, "No active suit found on your character."
  end
  local fid = tonumber(targetFid) or cur.fashionId
  if fid ~= cur.fashionId then
    return false, "Equip that outfit first before saving its live dyes."
  end
  local cleanName = tostring(presetName or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if cleanName == "" then
    local bucket = getOutfitDyeBucket(fid, false)
    local nextNum = (bucket and #(bucket.presets or {}) or 0) + 1
    cleanName = "Preset " .. tostring(nextNum)
  end
  local bucket = getOutfitDyeBucket(fid, true)
  local entry = {
    name = cleanName,
    base = cur.base,
    attach = cur.attach,
    savedAt = os.time(),
  }
  local replaced = false
  for i, p in ipairs(bucket.presets) do
    if p.name == cleanName then
      bucket.presets[i] = entry
      replaced = true
      break
    end
  end
  if not replaced then
    table.insert(bucket.presets, 1, entry)
  end
  bucket.lastDye = { base = cur.base, attach = cur.attach, savedAt = entry.savedAt }
  saveDyeStore()
  return true, string.format("Saved dye preset '%s' for %s (%d base + %d sheer channels).",
    cleanName, cur.name, #(cur.base or {}), #(cur.attach or {}))
end

function M.AutoSaveActiveOutfitDye()
  local cur = M.GetCurrentSuitInfo()
  if not cur or not cur.hasDye then return false end
  local bucket = getOutfitDyeBucket(cur.fashionId, true)
  bucket.lastDye = { base = cur.base, attach = cur.attach, savedAt = os.time() }
  return saveDyeStore()
end

function M.ApplyDyePreset(fashionId, presetName)
  local fid = tonumber(fashionId)
  if not fid or fid <= 0 then
    local cur = M.GetCurrentSuitInfo()
    if cur then fid = cur.fashionId end
  end
  if not fid or fid <= 0 then return false, "No outfit selected." end
  local bucket = getOutfitDyeBucket(fid, false)
  if not bucket then return false, "No saved presets for this outfit." end
  local found = nil
  for _, p in ipairs(bucket.presets or {}) do
    if p.name == presetName then found = p; break end
  end
  if not found then return false, "Preset not found: " .. tostring(presetName) end
  local ok, msg = applyFashionWithDye(fid, found)
  if ok then
    bucket.lastDye = { base = found.base, attach = found.attach, savedAt = os.time() }
    saveDyeStore()
    return true, string.format("Applied dye '%s' -> %s", found.name, lookupFashionName(fid))
  end
  return false, msg
end

function M.SaveCurrentAsDefaultDye(presetName, targetFid)
  local cur = M.GetCurrentSuitInfo()
  if not cur then
    return false, "No active suit found on your character."
  end
  local fid = tonumber(targetFid) or cur.fashionId
  if fid ~= cur.fashionId then
    return false, "Equip that outfit first before saving its default dyes."
  end
  local cleanName = tostring(presetName or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if cleanName == "" then
    cleanName = "Default"
  end
  local ok, err = M.SaveDyePreset(cleanName, fid)
  if not ok then return false, err end
  local bucket = getOutfitDyeBucket(fid, true)
  bucket.defaultPreset = cleanName
  saveDyeStore()
  return true, string.format("Saved '%s' as permanent auto-default dye for %s.", cleanName, cur.name)
end

function M.ApplyDefaultDyeForOutfit(targetFid, allowLastFallback)
  local cur = M.GetCurrentSuitInfo()
  local fid = tonumber(targetFid) or (cur and cur.fashionId)
  if not fid or fid <= 0 then return false, "No active outfit found." end
  local bucket = getOutfitDyeBucket(fid, false)
  if not bucket then return false, "No saved default dye for this outfit." end
  local found = findPresetInBucket(bucket, bucket.defaultPreset)
  local label = bucket.defaultPreset
  if not found and allowLastFallback and type(bucket.lastDye) == "table" then
    found = bucket.lastDye
    label = "Last Used"
  end
  if not found then return false, "No default dye preset set for " .. lookupFashionName(fid) end
  suppressAutoDyeUntil = (tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0) + 0.8
  lastObservedSuitFid = fid
  local ok, msg = applyFashionWithDye(fid, found)
  if ok then
    return true, string.format("Applied default dye '%s' -> %s", tostring(label), lookupFashionName(fid))
  end
  return false, msg
end

function M.SetDefaultDyePreset(fashionId, presetName)
  local fid = tonumber(fashionId)
  if not fid or fid <= 0 then return false, "Invalid outfit ID." end
  local bucket = getOutfitDyeBucket(fid, true)
  if bucket.defaultPreset == presetName then
    bucket.defaultPreset = nil
    saveDyeStore()
    return true, "Cleared default dye preset for " .. lookupFashionName(fid)
  end
  bucket.defaultPreset = presetName
  saveDyeStore()
  return true, string.format("Set '%s' as auto-default for %s", tostring(presetName), lookupFashionName(fid))
end

function M.DeleteDyePreset(fashionId, presetName)
  local fid = tonumber(fashionId)
  if not fid or fid <= 0 then return false, "Invalid outfit ID." end
  local bucket = getOutfitDyeBucket(fid, false)
  if not bucket then return false, "No presets found." end
  for i, p in ipairs(bucket.presets or {}) do
    if p.name == presetName then
      table.remove(bucket.presets, i)
      if bucket.defaultPreset == presetName then bucket.defaultPreset = nil end
      saveDyeStore()
      return true, "Deleted preset: " .. tostring(presetName)
    end
  end
  return false, "Preset not found."
end

function M.ResetOutfitToDefaultColors(fashionId)
  local fid = tonumber(fashionId)
  if not fid or fid <= 0 then
    local cur = M.GetCurrentSuitInfo()
    if cur then fid = cur.fashionId end
  end
  if not fid or fid <= 0 then return false, "No outfit active." end
  local bucket = getOutfitDyeBucket(fid, false)
  if bucket then
    bucket.lastDye = nil
    saveDyeStore()
  end
  local ok, msg = applyFashionWithDye(fid, nil)
  if ok then
    return true, "Reset colors to outfit default: " .. lookupFashionName(fid)
  end
  return false, msg
end

-- ============================================================================
-- Local Any-Emote Catalog & Strictly Client-Side Playback (isSyncServer=false)
-- ============================================================================

local cachedCatalog = nil

local function emoteTypeLabel(etype)
  if etype == 1 then return "Action"
  elseif etype == 2 then return "Dance"
  elseif etype == 3 then return "Duo"
  elseif etype == 4 then return "Face"
  elseif etype == 5 then return "Special"
  elseif etype == 99 then return "Custom"
  end
  return "Action"
end

local function isValidPlayerEmote(row, numId)
  if not numId or numId <= 0 then return false end
  local isShow = row.IsShow
  if isShow == 0 or isShow == false or tostring(isShow or "") == "0" then return false end
  if type(row.Icon) ~= "string" or row.Icon == "" then return false end
  if type(row.Name) ~= "string" or row.Name == "" then return false end
  if numId >= 99001 and numId <= 99999 then return true end
  if numId >= 1001 and numId <= 1999 then return true end
  if numId >= 9001 and numId <= 9900 then return true end
  return false
end

function M.GetEmoteCatalog(refresh)
  if cachedCatalog ~= nil and not refresh then
    return cachedCatalog
  end
  local items = {}
  pcall(function()
    local mgr = Z.TableMgr.GetTable("EmoteTableMgr")
    local datas = mgr and mgr.GetDatas and mgr.GetDatas() or nil
    if type(datas) ~= "table" then return end
    for id, row in pairs(datas) do
      local numId = tonumber(row.Id or id)
      if isValidPlayerEmote(row, numId) then
        local name = tostring(row.Name or "")
        local isCustom = numId >= 99001 and numId <= 99999
        local etype = isCustom and 5 or (tonumber(row.EmoteType) or tonumber(row.Type) or 1)
        local lbl = isCustom and "Custom" or emoteTypeLabel(etype)
        items[#items + 1] = {
          id = numId,
          sortId = tonumber(row.SortId) or 999999,
          name = name,
          type = etype,
          typeLabel = lbl,
          icon = row.Icon,
          search = (name .. " " .. tostring(numId) .. " " .. lbl):lower(),
        }
      end
    end
  end)
  table.sort(items, function(a, b)
    local ac = (a.id >= 99001) and 0 or 1
    local bc = (b.id >= 99001) and 0 or 1
    if ac ~= bc then return ac < bc end
    if a.sortId ~= b.sortId then return a.sortId < b.sortId end
    return a.id < b.id
  end)
  cachedCatalog = items
  return items
end

-- Play ANY emote/action ID client-side on PlayerEnt (NEVER syncs unowned emote to server!)
function M.PlayLocalEmote(emoteId)
  local syncBridge = rawget(_G, "__STARFORGE_EMOTE_SYNC")
  if type(syncBridge) == "table" and type(syncBridge.PlayClientSide) == "function" then
    local ok, msg = syncBridge.PlayClientSide(emoteId, true)
    if ok then
      local id = tonumber(emoteId)
      local row = nil
      pcall(function() row = Z.TableMgr.GetTable("EmoteTableMgr").GetRow(id, true) end)
      session.lastEmoteId = id
      session.lastEmoteName = (row and row.Name and row.Name ~= "" and tostring(row.Name)) or ("Emote #" .. tostring(id))
      return true, msg
    end
  end
  local id = tonumber(emoteId)
  if not id or id <= 0 then
    return false, "Invalid emote ID."
  end
  local ent = getPlayerEntity()
  local mdl = getPlayerModel()
  if ent == nil or mdl == nil then
    return false, "Player model unavailable."
  end

  local row = nil
  pcall(function()
    row = Z.TableMgr.GetTable("EmoteTableMgr").GetRow(id, true)
  end)
  local label = (row and row.Name and row.Name ~= "" and tostring(row.Name)) or ("Emote #" .. tostring(id))
  local etype = row and tonumber(row.Type) or nil

  -- 1. Try facial expression locally if Type == Emote/Face (E.ExpressionType.Emote)
  local isFace = false
  pcall(function()
    if E and E.ExpressionType and etype == E.ExpressionType.Emote then
      isFace = true
    end
  end)

  if isFace then
    local ok = pcall(function()
      local expressionVM = Z.VMMgr.GetVM("expression")
      if expressionVM and type(expressionVM.PlayEmote) == "function" then
        -- isSyncServer = false, isNotCheck = true
        expressionVM.PlayEmote(id, id, false, true)
      else
        Z.ZAnimActionPlayMgr:PlayEmote(mdl, id, false)
      end
    end)
    if ok then
      session.lastEmoteId = id
      session.lastEmoteName = label
      return true, "Playing local face expression: " .. label
    end
  end

  -- 2. Try expressionVM.PlayAction(id, false, true) — proven non-synced local playback
  local played = false
  local okVm, resVm = pcall(function()
    local expressionVM = Z.VMMgr.GetVM("expression")
    if expressionVM and type(expressionVM.PlayAction) == "function" then
      expressionVM.PlayAction(id, false, true)
      return true
    end
    return false
  end)
  if okVm and resVm then
    played = true
  end

  -- 3. Fallback: direct Z.ZAnimActionPlayMgr:PlayAction on PlayerEnt.Model (purely local animation)
  if not played then
    local okDirect = pcall(function()
      Z.ZAnimActionPlayMgr:PlayAction(mdl, id, false, 0, -1, true, 0, false, true, 0, 0)
    end)
    if okDirect then
      played = true
    end
  end

  if played then
    session.lastEmoteId = id
    session.lastEmoteName = label
    return true, "Playing locally (client-side): " .. label
  end
  return false, "Could not play emote #" .. tostring(id)
end

function M.StopLocalEmote()
  local syncBridge = rawget(_G, "__STARFORGE_EMOTE_SYNC")
  if type(syncBridge) == "table" and type(syncBridge.StopLocal) == "function" then
    return syncBridge.StopLocal()
  end
  local mdl = getPlayerModel()
  if mdl == nil then return false, "Player model unavailable." end
  pcall(function()
    local expressionVM = Z.VMMgr.GetVM("expression")
    if expressionVM and type(expressionVM.StopAction) == "function" then
      expressionVM.StopAction()
    end
  end)
  pcall(function()
    Z.ZAnimActionPlayMgr:StopAction(mdl)
  end)
  pcall(function()
    Z.ZAnimActionPlayMgr:ResetEmote(mdl)
  end)
  return true, "Stopped local emote."
end

-- ============================================================================
-- Hooks:
--  A) Auto-reapply saved local outfit after scene loads / channel changes (if Keep Outfit is ON)
--  B) Normal out-of-camera Action Menu: clicking a LOCKED emote plays it client-side!
-- (Note: fashion_view.lua calls M.CaptureCurrentOutfit() directly inside CustomClose
--  so there is zero hook conflict on Fashion_systemView.CustomClose!)
-- ============================================================================

-- A) Auto-reapply saved local outfit after scene changes or model rebuilds
local reapplyPending = false
local reapplyDelay = 0
local lastModelRef = nil

local function onSceneChange()
  if session.keepOutfit and session.hasSavedOutfit then
    reapplyPending = true
    reapplyDelay = 1.2
  end
end

local eventRegistered = false
pcall(function()
  if Z and Z.EventMgr and Z.ConstValue then
    if Z.ConstValue.SceneActionEvent and Z.ConstValue.SceneActionEvent.EnterScene then
      Z.EventMgr:Add(Z.ConstValue.SceneActionEvent.EnterScene, onSceneChange, nil)
      eventRegistered = true
    end
  end
end)

-- Zero-allocation fast reader for the worn suit's FashionId (avoids allocating color tables on idle poll!)
local function getCurrentSuitFashionIdFast()
  local fid = nil
  pcall(function()
    local list = getLiveWearList()
    if list == nil or list.Count == nil then return end
    for i = 0, list.Count - 1 do
      local item = list[i]
      if item ~= nil and item.FashionId ~= nil and item.FashionId > 0 then
        local rtype = getFashionRegionType(item.FashionId)
        if isSuitOrBodyRegion(rtype) or item.SlotID == 701 then
          fid = item.FashionId
          return
        end
      end
    end
  end)
  return fid
end

local tickHandle = nil
local lastSuitPollAt = 0
local function reapplyDelta() return UnityEngine.Time.unscaledDeltaTime end
local function onUpdate()
  local now = tonumber(UnityEngine and UnityEngine.Time and UnityEngine.Time.realtimeSinceStartup) or 0

  -- Zero-alloc 0.5s check: auto-apply saved default dye whenever the player equips ANY outfit with a saved default
  if (now - lastSuitPollAt) >= 0.5 then
    lastSuitPollAt = now
    local fid = getCurrentSuitFashionIdFast()
    if fid and fid > 0 then
      if fid ~= lastObservedSuitFid then
        lastObservedSuitFid = fid
        if now >= suppressAutoDyeUntil then
          local bucket = getOutfitDyeBucket(fid, false)
          if bucket then
            local defPreset = findPresetInBucket(bucket, bucket.defaultPreset)
            if defPreset then
              suppressAutoDyeUntil = now + 0.8
              pcall(applyFashionWithDye, fid, defPreset)
            end
          end
        end
      end
    end
  end

  if not (session.keepOutfit and session.hasSavedOutfit and session.savedWearList ~= nil) then
    return
  end
  local mdl = getPlayerModel()
  if mdl == nil then
    lastModelRef = nil
    return
  end
  if lastModelRef ~= nil and mdl ~= lastModelRef then
    -- Player model was recreated (zone transition, respawn, line switch) -> re-apply local outfit!
    reapplyPending = true
    reapplyDelay = 0.6
  end
  lastModelRef = mdl

  if reapplyPending then
    local ok, dt = pcall(reapplyDelta)
    reapplyDelay = reapplyDelay - (ok and dt or 0.016)
    if reapplyDelay <= 0 then
      reapplyPending = false
      pcall(M.ApplySavedOutfit)
    end
  end
end

pcall(function()
  if UpdateBeat then
    tickHandle = UpdateBeat:CreateListener(onUpdate)
    UpdateBeat:AddListener(tickHandle)
  end
end)

-- C) Out-of-camera Action / Expression Menu unlock (strictly client-side for locked emotes!)
--    We inspect expression_vm safely at runtime:
--      - If the player ALREADY owns the emote -> let the stock game code run (syncs to server normally).
--      - If the emote is LOCKED -> mark it clickable in the menu and intercept PlayAction/PlayEmote
--        with isSyncServer=false so clicking any locked emote plays it locally without server RPCs!
local okExprVm, expressionVM = pcall(function() return Z.VMMgr.GetVM("expression") end)
if okExprVm and type(expressionVM) == "table" then
  local origCheckUnlock = nil
  local unlockFnName = nil
  for _, cand in ipairs({ "CheckActionIsUnlock", "CheckIsUnlock", "CheckExpressionIsUnlock", "IsActionUnlock" }) do
    if type(rawget(expressionVM, cand)) == "function" then
      unlockFnName = cand
      break
    end
  end

  local function isNaturallyUnlocked(id, ...)
    if origCheckUnlock == nil then return true end
    local ok, res = pcall(origCheckUnlock, id, ...)
    return ok and res == true
  end

  if unlockFnName then
    origCheckUnlock = lifecycle.InstallHook(expressionVM, unlockFnName, function(id, ...)
      if rawget(_G, "__STARFORGE_EMOTE_SYNC") ~= nil then
        return origCheckUnlock(id, ...)
      end
      if session.unlockActionMenu then
        return true
      end
      return origCheckUnlock(id, ...)
    end, "local_sandbox." .. unlockFnName)
  end

  if type(rawget(expressionVM, "PlayAction")) == "function" then
    local origPlayAction
    origPlayAction = lifecycle.InstallHook(expressionVM, "PlayAction", function(actionId, isSyncServer, isNotCheck, ...)
      if rawget(_G, "__STARFORGE_EMOTE_SYNC") ~= nil then
        return origPlayAction(actionId, isSyncServer, isNotCheck, ...)
      end
      if session.unlockActionMenu and isSyncServer ~= false and origCheckUnlock ~= nil then
        -- If this emote is NOT actually owned by the account, force client-side only!
        if not isNaturallyUnlocked(actionId) then
          return origPlayAction(actionId, false, true, ...)
        end
      end
      return origPlayAction(actionId, isSyncServer, isNotCheck, ...)
    end, "local_sandbox.PlayAction")
  end

  if type(rawget(expressionVM, "PlayEmote")) == "function" then
    local origPlayEmote
    origPlayEmote = lifecycle.InstallHook(expressionVM, "PlayEmote", function(cfgId, emoteId, isSyncServer, isNotCheck, ...)
      if rawget(_G, "__STARFORGE_EMOTE_SYNC") ~= nil then
        return origPlayEmote(cfgId, emoteId, isSyncServer, isNotCheck, ...)
      end
      if session.unlockActionMenu and isSyncServer ~= false and origCheckUnlock ~= nil then
        if not isNaturallyUnlocked(cfgId) then
          return origPlayEmote(cfgId, emoteId, false, true, ...)
        end
      end
      return origPlayEmote(cfgId, emoteId, isSyncServer, isNotCheck, ...)
    end, "local_sandbox.PlayEmote")
  end
end

lifecycle.AddCleanup(function()
  if tickHandle and UpdateBeat then
    pcall(UpdateBeat.RemoveListener, UpdateBeat, tickHandle)
    tickHandle = nil
  end
  if eventRegistered and Z and Z.EventMgr and Z.ConstValue and Z.ConstValue.SceneActionEvent and Z.ConstValue.SceneActionEvent.EnterScene then
    pcall(function() Z.EventMgr:Remove(Z.ConstValue.SceneActionEvent.EnterScene, onSceneChange, nil) end)
  end
  return true
end, "stop local wardrobe & emote sandbox", "ext.misc.local_wardrobe_emotes")

function M.GetStatus()
  return {
    keepOutfit = session.keepOutfit == true,
    hasSavedOutfit = session.hasSavedOutfit == true and session.savedWearList ~= nil,
    unlockActionMenu = session.unlockActionMenu == true,
    lastEmoteId = session.lastEmoteId,
    lastEmoteName = session.lastEmoteName,
    catalogCount = cachedCatalog and #cachedCatalog or nil,
  }
end

return M
