-- StarForge Camera UID Studio (`starforge_camera_uid_studio`) v1.1.0
-- 1. Pull ANY player into Camera Mode by UID (ShowId / CharId / Name) or 1-click from:
--      - Live Nearby Players (exact CloneModelForPhoto)
--      - Guild Members (`union_data.MemberDict`) & Friends (`friend_main_data.AllList`)
--      - Recent / Left Players (`uid_pull_cache.json` — auto-saved from Nearby, IDCard, and Guild Preview!)
--      - Remote Server Lookup (`friends_main.SearchFriend` + `socialVM.AsyncGetSocialData`)
-- 2. Interactive Click-to-Place mode: move mouse over scene ground (Scroll/Z/X rotate,
--    Q/E height, F face camera, LMB drop, RMB/Esc cancel).
-- 3. Registers pulled characters cleanly into `camerasys_member_data` so Ctrl+Click (Wardrobe),
--    Alt+Click (Face), Emotes, Dances, Pose Editor, and movement all work natively.

local Plugin = {}
local api = nil

local cjson = require("cjson")
local R = require("ext.utils.reflection")
local keyboard = require("ext.utils.keyboard")
local KeyCode = keyboard.KeyCode
local mouse = require("ext.utils.mouse")
local uiWindow = require("ext.ui.window")
local paths = require("ext.utils.paths")
local pb = require("pb2")

local atan2Fn = math.atan2 or math.atan

-- Safe reflection handles
local PhysxContext_get_DefaultScene = nil
local PhysxExt_Raycast = nil
local RaycastHit_Point = nil
local raycastHit = nil
local F_ZModelManager_GenerateModelUI = nil
local F_SetAttrIgnoreAnimTemplate = nil
local memoryStream = nil
local MemoryStream_SetLength = nil
local MemoryStream_ToArray = nil
local MessageExtensions_WriteTo = nil

pcall(function()
  PhysxContext_get_DefaultScene = tolua.getmethod(typeof("ZPhysx.Unity.PhysxContext"), "get_DefaultScene")
  PhysxExt_Raycast = tolua.getmethod(
    typeof("ZPhysx.PhysxExt"),
    "Raycast",
    typeof("ZPhysx.Easy.PhysxScene"),
    typeof(UnityEngine.Vector3):MakeByRefType(),
    typeof(UnityEngine.Vector3):MakeByRefType(),
    typeof("System.Int32"),
    typeof("System.Single"),
    typeof("ZPhysx.RaycastHit"):MakeByRefType()
  )
  RaycastHit_Point = tolua.getfield(typeof("ZPhysx.RaycastHit"), "Point")
  raycastHit = tolua.createinstance(typeof("ZPhysx.RaycastHit"))
end)

pcall(function()
  F_ZModelManager_GenerateModelUI = tolua.getmethod(
    typeof(Panda.ZGame.ZModelManager),
    "GenerateModelUI",
    typeof("System.Int32"),
    typeof("System.Int32"),
    typeof("System.Boolean"),
    typeof("System.Action`1[Panda.ZGame.ZModel]"),
    typeof("System.Action`1[Panda.ZGame.ZModel]"),
    typeof("System.Action`1[System.Exception]"),
    typeof("System.Boolean")
  )
end)

pcall(function()
  local EntityAttrExtensions = typeof("Panda.ZGame.EntityAttrExtensions")
  F_SetAttrIgnoreAnimTemplate = tolua.getmethod(
    EntityAttrExtensions,
    "SetAttrIgnoreAnimTemplate",
    typeof(Panda.ZGame.ZModel),
    typeof("System.Boolean")
  )
end)

pcall(function()
  memoryStream = tolua.createinstance(typeof("System.IO.MemoryStream"))
  MemoryStream_SetLength = tolua.getmethod(typeof("System.IO.MemoryStream"), "SetLength", typeof("System.Int32"))
  MemoryStream_ToArray = tolua.getmethod(typeof("System.IO.MemoryStream"), "ToArray")
  MessageExtensions_WriteTo = tolua.getmethod(
    typeof("Google.Protobuf.MessageExtensions"),
    "WriteTo",
    typeof("Google.Protobuf.IMessage"),
    typeof("System.IO.Stream")
  )
end)

-- Persistent session across hot-reloads
local SESSION_KEY = "__STARFORGE_CAMERA_UID_STUDIO"
local S = rawget(_G, SESSION_KEY)
if type(S) ~= "table" then
  S = {
    uidInput = "",
    tab = "guild", -- "scene" | "guild" | "recent" | "nearby"
    page = 1,
    status = "Ready — Type a UID or pick from Guild/Friends, Recent, or Nearby.",
    statusKind = "info",
    spawnCount = 0,
    spawnedCharIds = {},
    cacheByCharId = {},
    cacheByShowId = {},
    placing = nil,
    apiProbedV2 = false,
    apiProbedV3 = false,
    lastRpcAt = 0,
  }
  rawset(_G, SESSION_KEY, S)
end
S.page = S.page or 1
S.lastRpcAt = S.lastRpcAt or 0

local studioWin = nil
local frameListener = nil
local idcardHookOrig = nil
local idcardViewRef = nil
local camDeactiveOrig = nil
local camViewRef = nil
local unrealGenOrig = nil
local unloaded = false

local CACHE_MAX = 80

local function setStatus(msg, kind)
  S.status = tostring(msg or "")
  S.statusKind = kind or "info"
  if studioWin and studioWin.state and studioWin.state.open then
    pcall(studioWin.Render)
  end
end

local function isInCameraMode()
  local ok, active = pcall(function()
    return Z and Z.UIMgr and Z.UIMgr:IsActive("camerasys_main_pc") == true
  end)
  return ok and active == true
end

local function trimStr(s)
  return tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function cleanUidText(s)
  local t = trimStr(s)
  local hashNum = t:match("#(%d+)")
  if hashNum then return hashNum end
  local firstNum = t:match("^(%d+)")
  if firstNum then return firstNum end
  return t
end

local function numStr(v)
  local n = tonumber(v)
  if not n or n <= 0 then return nil end
  return string.format("%.0f", n)
end

local function getDataDir()
  local ok, p = pcall(function() return paths.Runtime("uid_pull_cache.json") end)
  if ok and type(p) == "string" and p ~= "" then return p end
  return "data/system/services/state/uid_pull_cache.json"
end

local function getProbePath()
  local ok, p = pcall(function() return paths.Runtime("uid_puller_api_probe_v5.json") end)
  if ok and type(p) == "string" and p ~= "" then return p end
  return "data/system/services/state/uid_puller_api_probe_v5.json"
end

local function safeReadFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local raw = f:read("*a")
  f:close()
  return raw
end

local function safeWriteFile(path, text)
  local f = io.open(path, "wb")
  if not f then return false end
  f:write(text)
  f:close()
  return true
end

-- ============================================================================
-- 1. PERSISTENT APPEARANCE CACHE + DEEP MODEL/SOCIAL CAPTURE
-- ============================================================================
local function hasValidAppearanceSnapshot(rec)
  if type(rec) ~= "table" or not rec.modelId or type(rec.attrs) ~= "table" then
    return false
  end
  if type(rec.originalFashionData) == "table" and #rec.originalFashionData > 0 then
    return true
  end
  local a = rec.attrs
  if type(a.EModelHalfSuit) == "string" and a.EModelHalfSuit ~= "" then return true end
  if type(a.EModelSuit) == "string" and a.EModelSuit ~= "" then return true end
  if type(a.EModelClothes) == "string" and a.EModelClothes ~= "" and not a.EModelClothes:find("moren", 1, true) then
    return true
  end
  return false
end

local function loadCacheFromDisk()
  local raw = safeReadFile(getDataDir())
  if not raw or raw == "" then return end
  local ok, decoded = pcall(cjson.decode, raw)
  if not ok or type(decoded) ~= "table" then return end
  if type(decoded.byCharId) == "table" then
    for k, rec in pairs(decoded.byCharId) do
      if type(rec) == "table" and rec.charId then
        if not hasValidAppearanceSnapshot(rec) then
          -- Strip poisoned default-skin attrs so pulls always fetch real appearance from server!
          rec.attrs = nil
          rec.originalFashionData = nil
        end
        S.cacheByCharId[tostring(k)] = rec
        local sid = numStr(rec.showId)
        if sid then S.cacheByShowId[sid] = tostring(k) end
      end
    end
  end
end

local function saveCacheToDisk()
  local list = {}
  for k, rec in pairs(S.cacheByCharId) do
    list[#list + 1] = { k = k, seenAt = tonumber(rec.seenAt) or 0 }
  end
  table.sort(list, function(a, b) return a.seenAt > b.seenAt end)
  local kept = {}
  S.cacheByShowId = {}
  for i = 1, math.min(#list, CACHE_MAX) do
    local k = list[i].k
    local rec = S.cacheByCharId[k]
    kept[k] = rec
    local sid = numStr(rec.showId)
    if sid then S.cacheByShowId[sid] = k end
  end
  S.cacheByCharId = kept
  local ok, encoded = pcall(cjson.encode, { schema_version = 1, byCharId = kept })
  if ok and encoded then
    safeWriteFile(getDataDir(), encoded)
  end
end

local function fixFaceDataKeys(faceData)
  if type(faceData) ~= "table" then return nil end
  if type(faceData.faceInfo) == "table" then
    local f = {}
    for k, v in pairs(faceData.faceInfo) do f[tonumber(k) or k] = v end
    faceData.faceInfo = f
  end
  if type(faceData.colorInfo) == "table" then
    local c = {}
    for k, v in pairs(faceData.colorInfo) do c[tonumber(k) or k] = v end
    faceData.colorInfo = c
  end
  return faceData
end

local function getSerializationAttr()
  local ok, mod = pcall(require, "ext.camera.serialization_model_attr")
  return ok and type(mod) == "table" and mod or nil
end

local function readEntityFaceData(entity)
  if not entity or not memoryStream or not MessageExtensions_WriteTo then return nil end
  local ok, res = pcall(function()
    local attr = entity:GetLuaAttr(Z.PbAttrEnum("AttrFaceData"))
    if not attr then return nil end
    local val = tolua.getmethod(attr:GetType(), "get_Value"):Call(attr)
    if not val then return nil end
    MemoryStream_SetLength:Call(memoryStream, 0)
    MessageExtensions_WriteTo:Call(val, memoryStream)
    local bytesData = tolua.tolstring(MemoryStream_ToArray:Call(memoryStream))
    return pb.decode("zproto.FaceData", bytesData)
  end)
  return ok and res or nil
end

local function cloneWearListFromSource(srcObj)
  if not srcObj then return nil end
  local ok, res = pcall(function()
    local attr = srcObj:GetLuaAttr(Z.LocalAttr.EWearFashion)
    local data = attr and attr.Value
    if not data then return nil end
    local cloneList = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
    for i = 0, data.count - 1 do
      cloneList:Add(data[i]:Clone())
    end
    return cloneList
  end)
  return ok and res or nil
end

local function readAttrNum(entity, attrName)
  local ok, val = pcall(function()
    local aid = Z.PbAttrEnum(attrName)
    if not aid then return nil end
    local a = entity:GetLuaAttr(aid)
    return a and tonumber(a.Value) or nil
  end)
  return ok and val or nil
end

local function readAttrStr(entity, attrName)
  local ok, val = pcall(function()
    local aid = Z.PbAttrEnum(attrName)
    if not aid then return nil end
    local a = entity:GetLuaAttr(aid)
    return a and tostring(a.Value) or nil
  end)
  return ok and val or nil
end

local function captureModelSnapshot(charId, model, socialData, entityOpt)
  local cidKey = numStr(charId)
  if not cidKey then return nil end
  local cidNum = tonumber(cidKey)

  local ok, rec = pcall(function()
    local bd = socialData and socialData.basicData or {}
    local name = (entityOpt and readAttrStr(entityOpt, "AttrName")) or bd.name or ("Player #" .. cidKey)
    local showId = (entityOpt and readAttrNum(entityOpt, "AttrShowId")) or tonumber(bd.showId) or 0
    local level = (entityOpt and readAttrNum(entityOpt, "AttrLevel")) or tonumber(bd.level) or 1
    local gender = (entityOpt and readAttrNum(entityOpt, "AttrGender")) or tonumber(bd.gender) or 2
    local bodySize = (entityOpt and readAttrNum(entityOpt, "AttrBodySize")) or tonumber(bd.bodySize) or 1

    local modelId = nil
    local attrs = nil
    local origFashionSer = nil
    local sma = getSerializationAttr()
    if model ~= nil then
      pcall(function()
        local idAttr = model:GetLuaAttr(Z.ModelAttr.EModelID)
        modelId = idAttr and tonumber(idAttr.Value) or nil
      end)
      if sma and type(sma.SaveModelAttrs) == "function" then
        pcall(function() attrs = sma.SaveModelAttrs(model) end)
      end
      if sma and type(sma.serialize_ZList_SingleWearData_impl) == "function" then
        pcall(function()
          local wAttr = (entityOpt and entityOpt:GetLuaAttr(Z.LocalAttr.EWearFashion))
            or model:GetLuaAttr(Z.LocalAttr.EWearFashion)
          if wAttr and wAttr.Value then
            origFashionSer = sma.serialize_ZList_SingleWearData_impl(wAttr.Value)
          end
        end)
      end
    end

    local origFace = (entityOpt and readEntityFaceData(entityOpt)) or (socialData and socialData.faceData) or nil

    return {
      charId = cidNum,
      showId = showId > 0 and math.floor(showId) or nil,
      name = tostring(name),
      level = level,
      gender = gender,
      bodySize = bodySize,
      modelId = modelId,
      attrs = attrs,
      originalFashionData = origFashionSer,
      originalFaceData = origFace,
      socialData = {
        basicData = {
          charID = cidNum,
          showId = showId > 0 and math.floor(showId) or cidNum,
          name = tostring(name),
          level = level,
          gender = gender,
          bodySize = bodySize,
        },
        faceData = socialData and socialData.faceData or nil,
      },
      seenAt = os.time(),
    }
  end)

  if not ok or type(rec) ~= "table" then return nil end
  -- Guard against poisoning cache with an unhydrated default-skin (moren01) model!
  if not hasValidAppearanceSnapshot(rec) then
    rec.attrs = nil
    rec.originalFashionData = nil
  end
  local prev = S.cacheByCharId[cidKey]
  if prev then
    if not rec.modelId and prev.modelId then rec.modelId = prev.modelId end
    if not rec.attrs and hasValidAppearanceSnapshot(prev) then
      rec.attrs = prev.attrs
      rec.originalFashionData = prev.originalFashionData
    end
    if not rec.originalFaceData and prev.originalFaceData then rec.originalFaceData = prev.originalFaceData end
    if not rec.showId and prev.showId then rec.showId = prev.showId end
  end
  S.cacheByCharId[cidKey] = rec
  local sid = numStr(rec.showId)
  if sid then S.cacheByShowId[sid] = cidKey end
  return rec
end

local function captureNearbyPlayers(silent)
  if not api or not api.IsWorldReady() then return 0 end
  local count = 0
  pcall(function()
    local EntChar = Z.PbEnum("EEntityType", "EntChar")
    local entityVM = Z.VMMgr.GetVM("entity")
    local ids = Z.EntityMgr and Z.EntityMgr.CharIdList
    if not ids or not entityVM then return end
    local selfEnt = Z.EntityMgr.PlayerEnt
    for i = 0, ids.Count - 1 do
      local entId = ids[i]
      local uuid = entityVM.EntIdToUuid(entId, EntChar)
      local ent = Z.EntityMgr:GetEntity(uuid)
      if ent ~= nil and ent ~= selfEnt and ent.Model ~= nil then
        if captureModelSnapshot(entId, ent.Model, nil, ent) then
          count = count + 1
        end
      end
    end
  end)
  if count > 0 and not silent then
    saveCacheToDisk()
  end
  return count
end

-- ============================================================================
-- 2. GUILD / FRIENDS / PARTY / NEARBY ROSTER DISCOVERY (instant ShowId <-> CharId!)
-- ============================================================================
local function extractRecordFromEntry(k, entry, sourceTag)
  if type(entry) ~= "table" then return nil end
  local sd = entry.socialData or entry.SocialData or entry.socialInfo or entry
  local bd = (type(sd) == "table" and (sd.basicData or sd.BasicData)) or entry.basicData or entry.BasicData or entry
  local cid = tonumber(
    (type(bd) == "table" and (bd.charID or bd.charId or bd.CharId))
    or entry.charId or entry.charID or entry.CharId or entry.friendId
    or (entry.baseData and (entry.baseData.charId or entry.baseData.charID))
    or k
  )
  if not cid or cid <= 0 then return nil end
  local sid = tonumber(
    (type(bd) == "table" and (bd.showId or bd.ShowId))
    or entry.showId or entry.ShowId
    or (entry.baseData and entry.baseData.showId)
    or 0
  )
  local nm = (type(bd) == "table" and (bd.name or bd.Name))
    or entry.name or entry.Name or entry.playerName or entry.remark
    or ("Player #" .. string.format("%.0f", cid))
  return {
    charId = math.floor(cid),
    showId = (sid and sid > 0) and math.floor(sid) or nil,
    name = tostring(nm),
    source = sourceTag,
    socialData = (type(sd) == "table" and (sd.basicData or sd.BasicData)) and sd or nil,
  }
end

local function listGuildAndFriends()
  local byCid = {}
  local function addRec(rec)
    if not rec or not rec.charId then return end
    local k = string.format("%.0f", rec.charId)
    local prev = byCid[k]
    if not prev then
      byCid[k] = rec
    else
      if not prev.showId and rec.showId then prev.showId = rec.showId end
      if not prev.socialData and rec.socialData then prev.socialData = rec.socialData end
      if prev.name:match("^Player #") and not rec.name:match("^Player #") then prev.name = rec.name end
    end
  end

  -- 1) Guild members (`union_data.MemberDict`)
  pcall(function()
    local ud = Z.DataMgr.Get("union_data")
    if ud and type(ud.MemberDict) == "table" then
      for k, v in pairs(ud.MemberDict) do
        addRec(extractRecordFromEntry(k, v, "Guild"))
      end
    end
  end)

  -- 2) Friends (`friend_main_data.AllList` & `friendBaseDataList_`)
  pcall(function()
    local fd = Z.DataMgr.Get("friend_main_data")
    if fd then
      for _, tblName in ipairs({ "AllList", "friendBaseDataList_", "suggestionList_" }) do
        local tbl = fd[tblName]
        if type(tbl) == "table" then
          for k, v in pairs(tbl) do
            addRec(extractRecordFromEntry(k, v, "Friend"))
          end
        end
      end
    end
  end)

  -- 3) Party / Team (`team_data.TeamInfo.members`)
  pcall(function()
    local td = Z.DataMgr.Get("team_data")
    local mems = td and td.TeamInfo and td.TeamInfo.members
    if type(mems) == "table" then
      for k, v in pairs(mems) do
        addRec(extractRecordFromEntry(k, v, "Party"))
      end
    end
  end)

  local out = {}
  local selfCid = nil
  pcall(function() selfCid = tonumber(Z.EntityMgr.PlayerEnt.EntId) end)
  for _, rec in pairs(byCid) do
    if not selfCid or rec.charId ~= selfCid then
      out[#out + 1] = rec
    end
  end
  table.sort(out, function(a, b)
    if a.source ~= b.source then return a.source < b.source end
    return a.name:lower() < b.name:lower()
  end)
  return out
end

local function listNearbyPlayers()
  local out = {}
  pcall(function()
    local EntChar = Z.PbEnum("EEntityType", "EntChar")
    local entityVM = Z.VMMgr.GetVM("entity")
    local ids = Z.EntityMgr and Z.EntityMgr.CharIdList
    if not ids or not entityVM then return end
    local selfEnt = Z.EntityMgr.PlayerEnt
    for i = 0, ids.Count - 1 do
      local entId = ids[i]
      local uuid = entityVM.EntIdToUuid(entId, EntChar)
      local ent = Z.EntityMgr:GetEntity(uuid)
      if ent ~= nil and ent ~= selfEnt then
        local name = readAttrStr(ent, "AttrName") or ("Player #" .. tostring(entId))
        local showId = readAttrNum(ent, "AttrShowId") or 0
        out[#out + 1] = {
          charId = tonumber(entId),
          showId = showId > 0 and math.floor(showId) or nil,
          name = name,
          entity = ent,
        }
      end
    end
  end)
  table.sort(out, function(a, b) return tostring(a.name) < tostring(b.name) end)
  return out
end

local function findNearbyEntityByUid(query)
  local q = cleanUidText(query)
  local qLower = q:lower()
  if q == "" then return nil, nil end
  local foundEnt, foundCharId = nil, nil
  pcall(function()
    local EntChar = Z.PbEnum("EEntityType", "EntChar")
    local entityVM = Z.VMMgr.GetVM("entity")
    local ids = Z.EntityMgr and Z.EntityMgr.CharIdList
    if not ids or not entityVM then return end
    local selfEnt = Z.EntityMgr.PlayerEnt
    for i = 0, ids.Count - 1 do
      local entId = ids[i]
      local uuid = entityVM.EntIdToUuid(entId, EntChar)
      local ent = Z.EntityMgr:GetEntity(uuid)
      if ent ~= nil and ent ~= selfEnt then
        local showId = readAttrNum(ent, "AttrShowId")
        local name = readAttrStr(ent, "AttrName") or ""
        if numStr(entId) == q
            or (showId and numStr(showId) == q)
            or (not q:match("^%d+$") and name:lower():find(qLower, 1, true)) then
          foundEnt = ent
          foundCharId = tonumber(entId)
          return
        end
      end
    end
  end)
  return foundEnt, foundCharId
end

-- ============================================================================
-- 3. DEEP PROBE V2 (UnrealSceneMgr, ModelHelper, sample Guild MemberDict schema)
-- ============================================================================
local function getLuaParamNames(fn)
  local params = {}
  if type(fn) ~= "function" or type(debug) ~= "table" or type(debug.getinfo) ~= "function" then
    return params
  end
  pcall(function()
    local info = debug.getinfo(fn, "u")
    local n = (info and info.nparams) or 0
    for i = 1, n do
      local pname = debug.getlocal(fn, i)
      params[#params + 1] = tostring(pname or ("arg" .. i))
    end
    if info and info.isvararg then
      params[#params + 1] = "..."
    end
  end)
  return params
end

local function probeLiveApisV3()
  if S.apiProbedV3 then return end
  S.apiProbedV3 = true
  pcall(function()
    local rep = {}
    if Z.UnrealSceneMgr and type(Z.UnrealSceneMgr.GenModelByLuaSocialData) == "function" then
      rep.GenModelByLuaSocialData_params = getLuaParamNames(Z.UnrealSceneMgr.GenModelByLuaSocialData)
    end
    local svm = Z.VMMgr.GetVM("social")
    if svm then
      rep.social_AsyncGetSocialData_params = getLuaParamNames(svm.AsyncGetSocialData)
      rep.social_GetSocialDataTypeMask_params = getLuaParamNames(svm.GetSocialDataTypeMask)
      rep.social_GetModelId_params = getLuaParamNames(svm.GetModelId)
      rep.social_AsyncGetFaceData_params = getLuaParamNames(svm.AsyncGetFaceData)
    end
    local ivm = Z.VMMgr.GetVM("idcard")
    if ivm then
      rep.idcard_AsyncGetCardData_params = getLuaParamNames(ivm.AsyncGetCardData)
    end
    local fvm = Z.VMMgr.GetVM("friends_main")
    if fvm then
      rep.friends_SearchFriend_params = getLuaParamNames(fvm.SearchFriend)
    end
    local cmvm = Z.VMMgr.GetVM("camera_member")
    if cmvm then
      rep.camera_member_GenerateModelAsync_params = getLuaParamNames(cmvm.GenerateModelAsync)
      rep.camera_member_AddMemberToList_params = getLuaParamNames(cmvm.AddMemberToList)
    end
    local fashvm = Z.VMMgr.GetVM("fashion")
    if fashvm then
      rep.fashion_WearDataListToZList_params = getLuaParamNames(fashvm.WearDataListToZList)
    end
    -- Discover valid Z.PbEnum("ESocialDataType", ...) values!
    local validEnums = {}
    local candidates = {
      "SocialDataTypeBase", "SocialDataTypeBasic", "SocialDataTypeScene", "SocialDataTypeTeam",
      "SocialDataTypeUnion", "SocialDataTypeAccount", "SocialDataTypeUserAttr", "SocialDataTypeEquip",
      "SocialDataTypeFashion", "SocialDataTypeSetting", "SocialDataTypeFace", "SocialDataTypeAvatar",
      "SocialDataTypeWeapon", "SocialDataTypeProfession", "SocialDataTypePersonalZone",
      "SocialDataTypePrivilege", "SocialDataTypeCommunity", "SocialDataTypeAll",
    }
    for _, cname in ipairs(candidates) do
      local ok, val = pcall(function() return Z.PbEnum("ESocialDataType", cname) end)
      if ok and val ~= nil then
        validEnums[cname] = val
      end
    end
    rep.ESocialDataType_pb = validEnums
    -- Also check Z.ConstValue.SocialDataType or global SocialDataType enums
    pcall(function()
      if Z.ConstValue and type(Z.ConstValue.SocialDataType) == "table" then
        rep.ConstValue_SocialDataType = Z.ConstValue.SocialDataType
      end
    end)
    safeWriteFile(getProbePath(), cjson.encode(rep))
  end)
end

-- ============================================================================
-- 4. GROUND RAYCAST & SPAWN POSITIONING
-- ============================================================================
local function groundRaycast(origin, dir, maxDist)
  if not PhysxContext_get_DefaultScene or not PhysxExt_Raycast or not raycastHit then
    return nil
  end
  local ok, hitPt = pcall(function()
    local scene = PhysxContext_get_DefaultScene:Call()
    local mask = Panda.Utility.ZLayerUtils.LAYER_MASK_DEFAULT
      | Panda.Utility.ZLayerUtils.LAYER_MASK_FIELD
      | Panda.Utility.ZLayerUtils.LAYER_MASK_SMALL_OBJECT
      | Panda.Utility.ZLayerUtils.LAYER_MASK_SCENE_OBJECT
    if PhysxExt_Raycast:Call(scene, origin, dir, mask, maxDist or 200, raycastHit) then
      return RaycastHit_Point:Get(raycastHit)
    end
    return nil
  end)
  return ok and hitPt or nil
end

local function computeNextToPlayerTransform()
  local selfEnt = Z.EntityMgr and Z.EntityMgr.PlayerEnt
  local selfModel = selfEnt and selfEnt.Model
  if not selfModel then
    return Vector3.New(0, 0, 0), Quaternion.identity
  end
  local basePos = selfModel:GetAttrGoPosition()
  local baseRot = selfModel:GetAttrGoRotation()
  S.spawnCount = (S.spawnCount or 0) + 1
  local side = (S.spawnCount % 2 == 1) and 1 or -1
  local tier = math.floor((S.spawnCount + 1) / 2)
  local rightVec = baseRot * Vector3.New(1, 0, 0)
  local fwdVec = baseRot * Vector3.New(0, 0, 1)
  local targetPos = basePos + rightVec * (side * (1.15 * tier)) + fwdVec * (0.15 * (tier - 1))

  local hit = groundRaycast(Vector3.New(targetPos.x, targetPos.y + 1.8, targetPos.z), Vector3.New(0, -1, 0), 8.0)
  if hit then targetPos = hit end
  return targetPos, baseRot
end

local function faceCameraRotation(pos)
  local cam = Z.CameraMgr and Z.CameraMgr.MainCamera
  if not cam then return Quaternion.identity, 0 end
  local cp = cam.transform.position
  local dx = cp.x - pos.x
  local dz = cp.z - pos.z
  local yaw = math.deg(atan2Fn(dx, dz))
  return Quaternion.Euler(Vector3.New(0, yaw, 0)), yaw
end

-- ============================================================================
-- 5. CAMERA MODE MEMBER REGISTRATION & NATIVE EDITING
-- ============================================================================
local function selectAndBindInCamera(charId, model)
  pcall(function()
    local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
    if cameraMemberData and type(cameraMemberData.SetSelectMemberCharId) == "function" then
      pcall(cameraMemberData.SetSelectMemberCharId, cameraMemberData, charId)
    end
  end)
  pcall(function()
    Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberListUpdate)
    Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberDataUpdate)
  end)
  pcall(function()
    local pcm = package.loaded["ext.camera.player_custom_move"]
    if type(pcm) == "table" and type(pcm.Start) == "function" then
      pcm:Start(charId, nil)
    end
  end)
end

local function openOutfitForMember(charId)
  local cameraMemberData = Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
  local member = cameraMemberData and cameraMemberData.MemberListData and cameraMemberData.MemberListData[charId]
  if not member or not member.baseData or not member.baseData.model then
    setStatus("Select or pull a member with a loaded model first.", "warn")
    return
  end
  local fashionHook = package.loaded["ext.camera_hooks.fashion_view"]
  if type(fashionHook) ~= "table" or type(fashionHook.SetCustomMode) ~= "function" then
    setStatus("Enable 'Camera Wardrobe & Try-On' (fashion_view) first.", "err")
    return
  end
  if studioWin and studioWin.state and studioWin.state.open then studioWin.Close() end
  fashionHook.SetCustomMode(charId, member.baseData.model, member.baseData.originalFashionData)
  local camView = Z.UIMgr:GetView("camerasys_main_pc")
  if camView then pcall(camView.showOrHideView, camView, false) end
  Z.UIMgr:OpenView("fashion_system")
end

local function openFaceForMember(charId)
  local cameraMemberData = Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
  local member = cameraMemberData and cameraMemberData.MemberListData and cameraMemberData.MemberListData[charId]
  if not member or not member.baseData or not member.baseData.model then
    setStatus("Select or pull a member with a loaded model first.", "warn")
    return
  end
  local faceHook = package.loaded["ext.camera_hooks.face_view"]
  if type(faceHook) ~= "table" or type(faceHook.SetCustomMode) ~= "function" then
    setStatus("Enable 'Camera Face Editor' (face_view) first.", "err")
    return
  end
  if studioWin and studioWin.state and studioWin.state.open then studioWin.Close() end
  local origFace = member.baseData.originalFaceData
  local faceData = member.baseData.editedFaceData or origFace
  faceHook.SetCustomMode(member.baseData.model, faceData, origFace, function(newProto)
    member.baseData.editedFaceData = newProto
  end)
  local camView = Z.UIMgr:GetView("camerasys_main_pc")
  if camView then pcall(camView.showOrHideView, camView, false) end
  Z.UIMgr:OpenView("face_edit")
end

local function removePulledMember(charId)
  local cameraMemberData = Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
  local rec = S.spawnedCharIds[charId]
  if S.placing and S.placing.charId == charId then S.placing = nil end
  pcall(function()
    local pcm = package.loaded["ext.camera.player_custom_move"]
    if type(pcm) == "table" and pcm.targetUid == charId and type(pcm.Stop) == "function" then pcm:Stop() end
  end)
  if cameraMemberData and cameraMemberData.MemberListData and cameraMemberData.MemberListData[charId] then
    pcall(function()
      if type(cameraMemberData.RemoveMemberListData) == "function" then
        cameraMemberData:RemoveMemberListData(charId)
      elseif type(cameraMemberData.ReleaseMemberModelByCharId) == "function" then
        cameraMemberData:ReleaseMemberModelByCharId(charId)
        cameraMemberData.MemberListData[charId] = nil
      else
        cameraMemberData.MemberListData[charId] = nil
      end
    end)
  end
  if rec and rec.model then
    pcall(function()
      local mv = api and api.ModelVisibility and api.ModelVisibility()
      if mv and type(mv.UntrackGhost) == "function" then
        mv.UntrackGhost("uid_studio_" .. tostring(charId))
      end
    end)
    pcall(function()
      if rec.isGenerated then
        Z.ModelManager:RecycleModel(rec.model)
      else
        Z.ModelManager:RecyclePhotoModel(rec.model)
      end
    end)
  end
  S.spawnedCharIds[charId] = nil
  pcall(function()
    Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberListUpdate)
    Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberDataUpdate)
  end)
  setStatus("Removed member #" .. tostring(charId) .. " from Camera Mode.", "info")
end

local function cleanupAllSpawned()
  S.placing = nil
  local ids = {}
  for cid in pairs(S.spawnedCharIds) do ids[#ids + 1] = cid end
  for _, cid in ipairs(ids) do
    local rec = S.spawnedCharIds[cid]
    if rec and rec.model then
      pcall(function()
        if rec.isGenerated then
          Z.ModelManager:RecycleModel(rec.model)
        else
          Z.ModelManager:RecyclePhotoModel(rec.model)
        end
      end)
    end
    S.spawnedCharIds[cid] = nil
  end
  S.spawnCount = 0
end

-- ============================================================================
-- 6. INTERACTIVE CLICK-TO-PLACE MODE
-- ============================================================================
local function startClickToPlace(charId, name)
  local cameraMemberData = Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
  local member = cameraMemberData and cameraMemberData.MemberListData and cameraMemberData.MemberListData[charId]
  local model = member and member.baseData and member.baseData.model
  if not model then
    setStatus("Model not ready for placement yet.", "warn")
    return false
  end
  pcall(function()
    local pcm = package.loaded["ext.camera.player_custom_move"]
    if type(pcm) == "table" and type(pcm.Stop) == "function" then pcm:Stop() end
  end)

  local origPos = model:GetAttrGoPosition()
  local origRot = model:GetAttrGoRotation()
  local _, camYaw = faceCameraRotation(origPos)
  local hadOpen = studioWin and studioWin.state and studioWin.state.open == true
  if hadOpen then studioWin.Close() end

  S.placing = {
    charId = charId,
    model = model,
    name = tostring(name or ("#" .. tostring(charId))),
    origPos = origPos,
    origRot = origRot,
    yaw = camYaw or 0,
    yOffset = 0,
    hadWindowOpen = hadOpen,
    startFrame = tonumber(UnityEngine.Time.frameCount) or 0,
  }
  pcall(function()
    Z.TipsVM.ShowTips(100001, {
      val = string.format("Placing %s — Move mouse · Scroll/Z/X rotate · Q/E height · F face cam · LMB place · RMB cancel", S.placing.name),
    })
  end)
  S.status = "Placing " .. S.placing.name .. " — LMB to drop, RMB/Esc to cancel"
  S.statusKind = "ok"
  return true
end

local function tickClickToPlace()
  local pl = S.placing
  if not pl then return end
  if not isInCameraMode() then S.placing = nil; return end
  local frame = tonumber(UnityEngine.Time.frameCount) or 0
  if frame <= (pl.startFrame or 0) + 1 then return end

  local model = pl.model
  if not model then S.placing = nil; return end

  if mouse.GetMouseButtonDown(1) or keyboard.GetKeyDown(KeyCode.Escape) then
    pcall(function()
      model:SetAttrGoPosition(pl.origPos)
      model:SetAttrGoRotation(pl.origRot)
    end)
    local reopen = pl.hadWindowOpen
    local nm = pl.name
    S.placing = nil
    S.status = "Cancelled placement for " .. nm .. "."
    S.statusKind = "info"
    if reopen and studioWin then studioWin.Open() end
    return
  end

  local dt = tonumber(Time.deltaTime) or 0.016
  if keyboard.GetKey(KeyCode.Z) then pl.yaw = pl.yaw + 115 * dt end
  if keyboard.GetKey(KeyCode.X) then pl.yaw = pl.yaw - 115 * dt end
  pcall(function()
    local wheel = UnityEngine.Input.GetAxis("Mouse ScrollWheel")
    if wheel and math.abs(wheel) > 0.001 then pl.yaw = pl.yaw + wheel * 160 end
  end)
  if keyboard.GetKey(KeyCode.Q) then pl.yOffset = pl.yOffset - 1.5 * dt end
  if keyboard.GetKey(KeyCode.E) then pl.yOffset = pl.yOffset + 1.5 * dt end

  local hit = nil
  pcall(function()
    local cam = UnityEngine.Camera.main or (Z.CameraMgr and Z.CameraMgr.MainCamera)
    if cam then
      local ray = cam:ScreenPointToRay(mouse.GetMousePosition())
      hit = groundRaycast(ray.origin, ray.direction, 500)
    end
  end)

  if hit then
    local targetPos = Vector3.New(hit.x, hit.y + pl.yOffset, hit.z)
    if keyboard.GetKeyDown(KeyCode.F) then
      local _, camYaw = faceCameraRotation(targetPos)
      pl.yaw = camYaw or pl.yaw
    end
    pcall(function()
      model:SetAttrGoPosition(targetPos)
      model:SetAttrGoRotation(Quaternion.Euler(Vector3.New(0, pl.yaw, 0)))
    end)
  else
    pcall(function()
      model:SetAttrGoRotation(Quaternion.Euler(Vector3.New(0, pl.yaw, 0)))
    end)
  end

  if mouse.GetMouseButtonDown(0) then
    local cid = pl.charId
    local nm = pl.name
    S.placing = nil
    selectAndBindInCamera(cid, model)
    pcall(function()
      Z.TipsVM.ShowTips(100001, {
        val = string.format("Placed %s! Ctrl+Click portrait = Outfit · Alt+Click portrait = Face · Alt+Click ground = Move", nm),
      })
    end)
    setStatus("Placed " .. nm .. " — ready for Ctrl+Click / Alt+Click / Emotes!", "ok")
  end
end

-- ============================================================================
-- 7. SPAWN PIPELINES (1: Nearby Clone, 2: Cached Snapshot, 3: Guild/Friends/Server SocialData!)
-- ============================================================================
local function attachModelToCameraMember(charId, socialData, model, origFashion, origFace, isGenerated, placeMode)
  local cameraMemberData = Z.DataMgr.Get("camerasys_member_data")
  if not cameraMemberData then
    setStatus("Open Camera Mode first before pulling players!", "warn")
    return false
  end

  if S.spawnedCharIds[charId] then
    removePulledMember(charId)
  end

  local pos, rot = computeNextToPlayerTransform()
  pcall(function()
    if F_SetAttrIgnoreAnimTemplate then F_SetAttrIgnoreAnimTemplate:Call(model, false) end
    model:SetAttrGoPosition(pos)
    model:SetAttrGoRotation(rot)
    model:SetAttrGoLayer(Panda.Utility.ZLayerUtils.LAYER_CHARACTER)
    -- Apply JP/SEA StellarPhotoStudioPlugin ModelShow 4-step Layer-10 + ECS visibility pass & 0.4s keepalive
    local mv = api and api.ModelVisibility and api.ModelVisibility()
    if mv and type(mv.TrackGhost) == "function" then
      mv.TrackGhost("uid_studio_" .. tostring(charId), model, nil, { hideWeapon = false })
    end
  end)

  if cameraMemberData.MemberListData[charId] == nil then
    cameraMemberData:SetMemberListData(charId, socialData, false)
  end
  local member = cameraMemberData.MemberListData[charId]
  if member and member.baseData then
    member.baseData.model = model
    member.baseData.isSelf = false
    if origFashion ~= nil then
      member.baseData.originalFashionData = origFashion
    else
      local cloned = cloneWearListFromSource(model)
      if cloned then member.baseData.originalFashionData = cloned end
    end
    if origFace ~= nil then
      member.baseData.originalFaceData = origFace
    end
  end

  local displayName = (socialData and socialData.basicData and socialData.basicData.name) or ("#" .. tostring(charId))
  local showId = (socialData and socialData.basicData and socialData.basicData.showId) or charId
  S.spawnedCharIds[charId] = {
    charId = charId,
    showId = showId,
    name = displayName,
    model = model,
    isGenerated = isGenerated == true,
  }

  -- Only auto-cache genuine in-world clones (remote server pulls always hydrate fresh live appearance!)
  if not isGenerated then
    captureModelSnapshot(charId, model, socialData, nil)
    saveCacheToDisk()
  end

  selectAndBindInCamera(charId, model)
  if placeMode then
    startClickToPlace(charId, displayName)
  else
    setStatus("Pulled " .. displayName .. " (#" .. tostring(showId) .. ") next to you! Use Ctrl+Click / Alt+Click to edit.", "ok")
  end
  return true
end

local function spawnFromNearbyEntity(charId, entity, placeMode)
  local snap = captureModelSnapshot(charId, entity.Model, nil, entity)
  saveCacheToDisk()
  local ok, model = pcall(function()
    return Z.ModelManager:CloneModelForPhoto(entity)
  end)
  if not ok or not model then
    setStatus("Failed to clone nearby player model: " .. tostring(model), "err")
    return false
  end
  local origFashion = cloneWearListFromSource(entity)
  local origFace = readEntityFaceData(entity)
  local socialData = (snap and snap.socialData) or {
    basicData = {
      charID = charId,
      showId = charId,
      name = readAttrStr(entity, "AttrName") or ("Player #" .. tostring(charId)),
      level = readAttrNum(entity, "AttrLevel") or 1,
      gender = readAttrNum(entity, "AttrGender") or 2,
      bodySize = readAttrNum(entity, "AttrBodySize") or 1,
    },
  }
  return attachModelToCameraMember(charId, socialData, model, origFashion, origFace, false, placeMode)
end

local function spawnFromCachedSnapshot(snap, placeMode)
  if not snap or not snap.modelId or not F_ZModelManager_GenerateModelUI then
    return false, "Cached snapshot missing modelId"
  end
  local sma = getSerializationAttr()
  if not sma then return false, "serialization_model_attr unavailable" end

  local charId = tonumber(snap.charId)
  local socialData = snap.socialData or {
    basicData = {
      charID = charId,
      showId = snap.showId or charId,
      name = snap.name or ("Player #" .. tostring(charId)),
      level = snap.level or 1,
      gender = snap.gender or 2,
      bodySize = snap.bodySize or 1,
    },
  }
  local origFashion = nil
  if snap.originalFashionData and type(sma.deserialize_ZList_SingleWearData_impl) == "function" then
    pcall(function() origFashion = sma.deserialize_ZList_SingleWearData_impl(snap.originalFashionData) end)
  end
  local origFace = fixFaceDataKeys(snap.originalFaceData)

  setStatus("Spawning cached " .. tostring(snap.name) .. " (#" .. tostring(snap.showId or charId) .. ")...", "info")
  local pos, rot = computeNextToPlayerTransform()

  local ok, callErr = pcall(function()
    F_ZModelManager_GenerateModelUI:Call(
      Z.ModelManager,
      tonumber(snap.modelId),
      0,
      false,
      System.Action_Panda_ZGame_ZModel(function(model)
        if unloaded then return end
        pcall(function()
          if F_SetAttrIgnoreAnimTemplate then F_SetAttrIgnoreAnimTemplate:Call(model, false) end
          model:SetAttrGoPosition(pos)
          model:SetAttrGoRotation(rot)
          model:SetAttrGoLayer(Panda.Utility.ZLayerUtils.LAYER_CHARACTER)
          if snap.attrs and type(sma.LoadModelAttrs) == "function" then
            sma.LoadModelAttrs(model, snap.attrs)
          end
        end)
      end),
      System.Action_Panda_ZGame_ZModel(function(model)
        if unloaded then return end
        attachModelToCameraMember(charId, socialData, model, origFashion, origFace, true, placeMode)
      end),
      System.Action_System_Exception(function(err)
        if unloaded then return end
        setStatus("Model spawn failed: " .. tostring(err), "err")
      end),
      false
    )
  end)
  if not ok then return false, tostring(callErr) end
  return true
end

local function buildValidAppearanceMask(svm)
  local sdt = Z and Z.ConstValue and Z.ConstValue.SocialDataType
  if type(sdt) ~= "table" or not svm or type(svm.GetSocialDataTypeMask) ~= "function" then
    return nil
  end
  local want = {
    sdt.SocialDataTypeBase,
    sdt.SocialDataTypeAvatar,
    sdt.SocialDataTypeFace,
    sdt.SocialDataTypeWeapon,
    sdt.SocialDataTypeEquip,
    sdt.SocialDataTypeFashion,
    sdt.SocialDataTypeSetting,
  }
  local mask = 0
  for _, v in ipairs(want) do
    if type(v) == "number" then
      local ok, nextMask = pcall(svm.GetSocialDataTypeMask, v, mask)
      if ok and type(nextMask) == "number" then
        mask = nextMask
      end
    end
  end
  return mask > 0 and mask or nil
end

local function invokeGenModelBySocial(socialData, pos, rot, onReady)
  if not Z.UnrealSceneMgr or type(Z.UnrealSceneMgr.GenModelByLuaSocialData) ~= "function" then
    return false, "no_method"
  end
  local ok, mdl = pcall(Z.UnrealSceneMgr.GenModelByLuaSocialData, Z.UnrealSceneMgr, socialData, function(m)
    if m then onReady(m) end
  end)
  if ok and mdl ~= nil then
    api.After(0.5, function() onReady(mdl) end)
    return true, "returned_model"
  end
  return false, "ok=" .. tostring(ok) .. " res=" .. tostring(mdl)
end

-- Apply full zproto.FaceData (hair, hair gradient, skin tone, face sliders, eye color, height)
-- directly onto any spawned ZModel using BPSR's official faceVM pipeline!
local function applyFaceDataToModel(model, socialData)
  if not model or type(socialData) ~= "table" or type(socialData.faceData) ~= "table" then
    return false, "no_faceData"
  end
  local ok, err = pcall(function()
    local faceVM = Z.VMMgr.GetVM("face")
    local faceDataMgr = Z.DataMgr.Get("face_data")
    local templateVM = Z.VMMgr.GetVM("face_template")
    if not faceVM or not faceDataMgr or not templateVM then
      error("face VMs unavailable")
    end

    local protoData = fixFaceDataKeys(socialData.faceData)
    local bd = socialData.basicData or {}
    local modelId = nil
    pcall(function()
      local a = model:GetLuaAttr(Z.ModelAttr.EModelID)
      modelId = a and tonumber(a.Value)
    end)

    -- Temporarily intercept FaceAttrChange (and any Face*Attr* events) and route them straight to `model`!
    local appliedCount = 0
    local firedEvents = {}
    local listenerObj = {}
    local function handleFaceAttr(attrType, ...)
      if not model or attrType == nil then return end
      appliedCount = appliedCount + 1
      if attrType == Z.ModelAttr.EModelCHairGradient then
        pcall(model.SetLuaHairGradientAttr, model, ...)
      elseif attrType == Z.ModelAttr.EModelHairWearId then
        pcall(model.SetLuaIntAttr, model, attrType, ...)
      else
        pcall(model.SetLuaAttr, model, attrType, ...)
      end
    end
    function listenerObj:onFaceAttr(attrType, ...)
      handleFaceAttr(attrType, ...)
    end

    local evList = {}
    local faceConstKeys = {}
    if Z.ConstValue then
      if Z.ConstValue.FaceAttrChange then
        evList[#evList + 1] = Z.ConstValue.FaceAttrChange
      end
      if type(Z.ConstValue.Face) == "table" then
        for k, v in pairs(Z.ConstValue.Face) do
          faceConstKeys[#faceConstKeys + 1] = "Face." .. tostring(k) .. "=" .. tostring(v)
        end
      end
      for k, v in pairs(Z.ConstValue) do
        if type(k) == "string" and k:lower():find("face", 1, true) and type(v) ~= "table" then
          faceConstKeys[#faceConstKeys + 1] = tostring(k) .. "=" .. tostring(v)
          if v ~= Z.ConstValue.FaceAttrChange and k:lower():find("attr", 1, true) then
            evList[#evList + 1] = v
          end
        end
      end
    end
    table.sort(faceConstKeys)
    for _, ev in ipairs(evList) do
      pcall(Z.EventMgr.Add, Z.EventMgr, ev, listenerObj.onFaceAttr, listenerObj)
    end

    -- Save & temporarily set face_data context to target character
    local oldGender, oldBody, oldModelId, oldState = faceDataMgr.Gender, faceDataMgr.BodySize, faceDataMgr.ModelId, faceDataMgr.FaceState
    faceDataMgr.Gender = tonumber(bd.gender) or (model.ModelGender and model.ModelGender:ToInt()) or oldGender
    faceDataMgr.BodySize = tonumber(bd.bodySize) or oldBody
    faceDataMgr.ModelId = modelId or oldModelId
    if E and E.FaceDataState then faceDataMgr.FaceState = E.FaceDataState.Edit end

    pcall(templateVM.UpdateOptionDictByModelId, faceDataMgr.ModelId, false)

    -- Collect metadata on faceDataMgr & sample FaceOption for diagnostics
    local sampleOptKeys = {}
    local faceDataMethods = {}
    pcall(function()
      local mt = getmetatable(faceDataMgr)
      local src = (type(mt) == "table" and type(mt.__index) == "table") and mt.__index or faceDataMgr
      for k, v in pairs(src) do
        if type(v) == "function" then faceDataMethods[#faceDataMethods + 1] = tostring(k) end
      end
      table.sort(faceDataMethods)
    end)

    local optionMap = {}
    local optObjMap = {}
    if type(protoData.faceInfo) == "table" then
      for optionEnum, value in pairs(protoData.faceInfo) do
        local opt = faceDataMgr.FaceOptionDict and faceDataMgr.FaceOptionDict[optionEnum]
        if opt and type(opt.GetLocalValue) == "function" then
          if #sampleOptKeys == 0 then
            for k, v in pairs(opt) do sampleOptKeys[#sampleOptKeys + 1] = tostring(k) .. ":" .. type(v) end
            local omt = getmetatable(opt)
            if type(omt) == "table" and type(omt.__index) == "table" then
              for k, v in pairs(omt.__index) do sampleOptKeys[#sampleOptKeys + 1] = "mt." .. tostring(k) .. ":" .. type(v) end
            end
            table.sort(sampleOptKeys)
          end
          local okV, lv = pcall(opt.GetLocalValue, opt, value)
          if okV and lv ~= nil then
            optionMap[optionEnum] = lv
            optObjMap[optionEnum] = opt
          end
        end
      end
    end
    if type(protoData.colorInfo) == "table" then
      for optionEnum, value in pairs(protoData.colorInfo) do
        local opt = faceDataMgr.FaceOptionDict and faceDataMgr.FaceOptionDict[optionEnum]
        if opt and type(opt.GetLocalValue) == "function" then
          local okV, lv = pcall(opt.GetLocalValue, opt, value)
          if okV and lv ~= nil then
            optionMap[optionEnum] = lv
            optObjMap[optionEnum] = opt
          end
        end
      end
    end

    -- 1) FIRST call SetFaceOptionByAttrType on fresh defaults so curValue ~= lv triggers FaceAttrChange!
    if type(faceVM.SetFaceOptionByAttrType) == "function" then
      for optionEnum, lv in pairs(optionMap) do
        pcall(faceVM.SetFaceOptionByAttrType, optionEnum, lv)
      end
    end
    -- 2) If still 0 attrs, try UseFashionLuaDataWithDefaultValue(optionMap, true, false) (ignoreTips=true, checkUnlock=false!)
    if appliedCount == 0 then
      pcall(faceVM.UseFashionLuaDataWithDefaultValue, optionMap, true, false)
    end
    -- 3) Also check if Face_editView has a helper or if faceVM.SetFaceOptionByAttrType wants opt:GetOptionEnum()
    if appliedCount == 0 and type(faceVM.SetFaceOptionByAttrType) == "function" then
      for optionEnum, lv in pairs(optionMap) do
        local opt = optObjMap[optionEnum]
        if opt and type(opt.GetOptionEnum) == "function" then
          local okE, oe = pcall(opt.GetOptionEnum, opt)
          if okE and oe ~= nil and oe ~= optionEnum then
            pcall(faceVM.SetFaceOptionByAttrType, oe, lv)
          end
        end
      end
    end

    -- Also apply height directly if present in protoData
    if tonumber(protoData.height) and tonumber(protoData.height) > 0 and Z.ModelAttr and Z.ModelAttr.EModelPinchHeight then
      pcall(model.SetLuaAttr, model, Z.ModelAttr.EModelPinchHeight, tonumber(protoData.height))
    end

    for _, ev in ipairs(evList) do
      pcall(Z.EventMgr.Remove, Z.EventMgr, ev, listenerObj.onFaceAttr, listenerObj)
    end
    -- Restore local player's face_data cleanly
    faceDataMgr.Gender, faceDataMgr.BodySize, faceDataMgr.ModelId, faceDataMgr.FaceState = oldGender, oldBody, oldModelId, oldState
    pcall(faceVM.UpdateFaceDataByContainerData)
    local optCnt = 0
    for _ in pairs(optionMap) do optCnt = optCnt + 1 end
    return {
      applied = appliedCount,
      optCount = optCnt,
      evList = evList,
      faceConstKeys = faceConstKeys,
      sampleOptKeys = sampleOptKeys,
      faceDataMethods = faceDataMethods,
    }
  end)
  return ok, err
end

-- Convert proto HSV/Vector3 color into Unity RGB Vector3 (0..1)
local function protoColorToRgbVec3(v)
  if type(v) ~= "table" then return nil end
  local x = tonumber(v.x or v.X or v.h or v[1]) or 0
  local y = tonumber(v.y or v.Y or v.s or v[2]) or 0
  local z = tonumber(v.z or v.Z or v.v or v[3]) or 0
  -- BPSR proto colors are HSV ints (h: 0..360, s: 0..100, v: 0..100) OR already 0..1 RGB floats
  if x > 1.01 or y > 1.01 or z > 1.01 then
    local c = Color.HSVToRGB((x % 360) / 360.0, math.max(0, math.min(1, y / 100.0)), math.max(0, math.min(1, z / 100.0)))
    return Vector3.New(c.r, c.g, c.b)
  end
  return Vector3.New(x, y, z)
end

-- Apply full socialData.fashionData.fashionInfos (all worn outfits + dyes + sheer colors!) onto ZModel!
local function applyFashionDataToModel(model, socialData)
  if not model or type(socialData) ~= "table" or type(socialData.fashionData) ~= "table" then
    return false, "no_fashionData", nil
  end
  local infos = socialData.fashionData.fashionInfos
  if type(infos) ~= "table" then
    return false, "no_fashionInfos", nil
  end

  local fvm = Z.VMMgr.GetVM("fashion")
  local fashionTbl = Z.TableMgr and Z.TableMgr.GetTable("FashionTableMgr")
  local fashionAdvTbl = Z.TableMgr and Z.TableMgr.GetTable("FashionAdvancedTableMgr")

    -- Inspect all fashionInfos entry shapes & raw dye/setting structure for probe diagnostics
    local sampleInfo = { count = 0, unionKeys = {}, firstItem = nil, dyedRaw = nil, settingMap = nil, selfWearSetting = nil }
    pcall(function()
      local smap = socialData.settingData and socialData.settingData.settingMap
      if type(smap) == "table" then
        local out = {}
        for sk, sv in pairs(smap) do out[tostring(sk)] = tostring(sv) end
        sampleInfo.settingMap = out
      end
      local mySet = Z.EntityMgr and Z.EntityMgr.PlayerEnt and Z.EntityMgr.PlayerEnt:GetLuaAttr(Z.LocalAttr.EWearSetting)
      if mySet then sampleInfo.selfWearSetting = tostring(mySet.Value) end
    end)
    local seenKeys = {}
    for k, v in pairs(infos) do
      sampleInfo.count = sampleInfo.count + 1
      if type(v) == "table" then
        local ks = {}
        for fk, fv in pairs(v) do
          local tag = tostring(fk) .. ":" .. type(fv)
          ks[#ks + 1] = tag
          seenKeys[tag] = true
          if (fk == "colors" or fk == "colorInfo" or fk == "attachmentColor" or fk == "dyeInfo") and type(fv) == "table" and next(fv) ~= nil and not sampleInfo.dyedRaw then
            sampleInfo.dyedRaw = { key = tostring(k), fashionId = v.fashionId, slot = v.slot, field = tostring(fk), raw = fv }
          end
        end
        table.sort(ks)
        if not sampleInfo.firstItem then
          sampleInfo.firstItem = { key = tostring(k), keys = ks }
        end
      end
    end
    for tag in pairs(seenKeys) do sampleInfo.unionKeys[#sampleInfo.unionKeys + 1] = tag end
    table.sort(sampleInfo.unionKeys)

  -- Attempt 1: Native fashionVM.WearDataListToZList(infos)
  local nativeZList = nil
  if fvm and type(fvm.WearDataListToZList) == "function" then
    local ok, zl = pcall(fvm.WearDataListToZList, infos)
    if ok and zl ~= nil then
      local cnt = 0
      pcall(function() cnt = tonumber(zl.count) or 0 end)
      if cnt > 0 then
        nativeZList = zl
      end
    end
  end
  if nativeZList then
    local okSet = pcall(function()
      model:SetLuaAttr(Z.LocalAttr.EWearFashion, nativeZList)
      local smap = socialData.settingData and socialData.settingData.settingMap
      if type(smap) == "table" and smap[201] ~= nil then
        model:SetLuaAttr(Z.LocalAttr.EWearSetting, tostring(smap[201]))
      end
    end)
    if okSet then
      return true, "native_WearDataListToZList", sampleInfo, nativeZList
    end
  end

  -- Attempt 2: Build ZList_Panda_ZGame_SingleWearData directly from fashionInfos using .Rent()!
  local okBuild, builtOrErr = pcall(function()
    local zlist = ZUtil.Pool.Collections.ZList_Panda_ZGame_SingleWearData.Rent()
    local fashionDataMgr = Z.DataMgr and Z.DataMgr.Get("fashion_data")
    local added = 0
    for regionKey, item in pairs(infos) do
      local fid = nil
      local colorsTbl = nil
      local attTbl = nil
      local slotId = tonumber(regionKey)
      if type(item) == "number" then
        fid = item
      elseif type(item) == "table" then
        fid = tonumber(item.fashionId or item.FashionId or item.FashionID or item.wearFashionId or item.id)
        slotId = tonumber(item.slot or item.slotId or item.SlotID or item.region or regionKey)
        local rawColors = item.colors or item.Colors or item.colorInfo or item.baseColors
        attTbl = item.attachmentColor or item.AttachmentColor or item.attachmentColors
        -- Unwrap nested FashionColorInfo { colors = {...}, attachmentColor = {...} } if present!
        if type(rawColors) == "table" and (type(rawColors.colors) == "table" or type(rawColors.attachmentColor) == "table") then
          colorsTbl = rawColors.colors
          if not attTbl then attTbl = rawColors.attachmentColor end
        else
          colorsTbl = rawColors
        end
      end
      if fid and fid > 0 then
        -- Resolve canonical SlotID from FashionTable if needed
        if (not slotId or slotId <= 0) and fashionTbl then
          pcall(function()
            local baseId = fid
            if fashionAdvTbl then
              local arow = fashionAdvTbl.GetRow(fid, true)
              if arow and arow.FashionId then baseId = arow.FashionId end
            end
            local row = fashionTbl.GetRow(baseId, true)
            if row and row.Type then slotId = tonumber(row.Type) end
          end)
        end
        local wear = Panda.ZGame.SingleWearData.Rent()
        wear.FashionID = math.floor(fid)
        wear.SlotID = (slotId and slotId > 0) and math.floor(slotId) or 0
        local baseList = ZUtil.Pool.Collections.ZList_UnityEngine_Vector3.Rent()
        local attList = ZUtil.Pool.Collections.ZList_UnityEngine_Vector3.Rent()

        local function decodeColorVec(cv)
          if type(cv) ~= "table" then return nil end
          if fashionDataMgr and type(fashionDataMgr.convertProtoVectorToHSV) == "function" then
            local okH, hsv = pcall(fashionDataMgr.convertProtoVectorToHSV, fashionDataMgr, fid, cv)
            if okH and type(hsv) == "table" and hsv.h ~= nil then
              local c = Color.HSVToRGB((hsv.h % 360) / 360.0, math.max(0, math.min(1, (hsv.s or 0) / 100.0)), math.max(0, math.min(1, (hsv.v or 0) / 100.0)))
              return Vector3.New(c.r, c.g, c.b)
            end
          end
          return protoColorToRgbVec3(cv)
        end

        -- Populate BaseColor (handles BOTH integer and string keys, 0-based or 1-based!)
        if type(colorsTbl) == "table" then
          local byIdx = {}
          local maxIdx = -1
          local minIdx = 999
          for ci, cv in pairs(colorsTbl) do
            local n = tonumber(ci)
            if n then
              byIdx[n] = cv
              if n > maxIdx then maxIdx = n end
              if n < minIdx then minIdx = n end
            end
          end
          if maxIdx >= 0 then
            local baseStart = (minIdx == 0) and 0 or 1
            for ci = baseStart, maxIdx do
              local vec = decodeColorVec(byIdx[ci])
              if vec then
                baseList:Add(vec)
              else
                -- Try default color from fashionVM if slot wasn't dyed, else white
                local defVec = nil
                pcall(function()
                  if fvm and type(fvm.GetFashionDefaultColorByArea) == "function" then
                    local hsv = fvm.GetFashionDefaultColorByArea(fid, ci)
                    if type(hsv) == "table" and hsv.h ~= nil then
                      local c = Color.HSVToRGB((hsv.h % 360) / 360.0, math.max(0, math.min(1, (hsv.s or 0) / 100.0)), math.max(0, math.min(1, (hsv.v or 0) / 100.0)))
                      defVec = Vector3.New(c.r, c.g, c.b)
                    end
                  end
                end)
                baseList:Add(defVec or Vector3.New(1, 1, 1))
              end
            end
          end
        end
        -- Populate AttachmentColor (Sheer Socks Slots 9..10+, handles integer or string keys!)
        if type(attTbl) == "table" then
          local byIdx = {}
          local maxA = -1
          local minA = 999
          for ci, cv in pairs(attTbl) do
            local n = tonumber(ci)
            if n then
              byIdx[n] = cv
              if n > maxA then maxA = n end
              if n < minA then minA = n end
            end
          end
          if maxA >= 0 then
            local aStart = (minA == 0) and 0 or 1
            for ci = aStart, maxA do
              local vec = decodeColorVec(byIdx[ci])
              if vec then attList:Add(vec) end
            end
          end
        end
        wear.BaseColor = baseList
        wear.AttachmentColor = attList
        zlist:Add(wear)
        added = added + 1
      end
    end
    if added > 0 then
      model:SetLuaAttr(Z.LocalAttr.EWearFashion, zlist)
      -- Also apply fashion visibility settingMap[201] (number or string key!) if present
      pcall(function()
        local smap = socialData.settingData and socialData.settingData.settingMap
        if type(smap) == "table" then
          local ws = smap[201] or smap["201"]
          if ws ~= nil and tostring(ws) ~= "" then
            model:SetLuaAttr(Z.LocalAttr.EWearSetting, tostring(ws))
          end
        end
      end)
      return zlist
    end
    zlist:Recycle()
    return nil
  end)

  if okBuild and builtOrErr ~= nil then
    return true, "manual_SingleWearData", sampleInfo, builtOrErr
  end
  return false, tostring(builtOrErr), sampleInfo, nil
end

local function spawnFromSocialData(charId, socialData, placeMode)
  local displayName = tostring((socialData and socialData.basicData and socialData.basicData.name) or ("Player #" .. tostring(charId)))
  local showId = (socialData and socialData.basicData and socialData.basicData.showId) or charId
  setStatus("Spawning " .. displayName .. " (#" .. tostring(showId) .. ") with full appearance...", "info")

  local pos, rot = computeNextToPlayerTransform()
  local attached = false
  local function onModelReady(mdl, explicitWearList)
    if unloaded or attached or not mdl then return end
    attached = true
    local origFashion = explicitWearList or cloneWearListFromSource(mdl)
    local origFace = fixFaceDataKeys(socialData.faceData)
    attachModelToCameraMember(charId, socialData, mdl, origFashion, origFace, true, placeMode)
  end

  -- Method 1: Native UnrealSceneMgr:GenModelByLuaSocialData (works when UnrealScene is active)
  local genOk, genNote = invokeGenModelBySocial(socialData, pos, rot, function(m) onModelReady(m, nil) end)
  if genOk then
    return true
  end

  -- Method 2: GenerateModelUI(modelId) + FULL hydration of fashionInfos (outfits + dyes) AND faceData!
  local modelId = nil
  pcall(function()
    local svm = Z.VMMgr.GetVM("social")
    if svm and type(svm.GetModelId) == "function" then
      modelId = tonumber(svm.GetModelId(socialData))
    end
  end)
  if not modelId or modelId <= 0 then
    pcall(function()
      local m = Z.EntityMgr.PlayerEnt and Z.EntityMgr.PlayerEnt.Model
      local a = m and m:GetLuaAttr(Z.ModelAttr.EModelID)
      modelId = a and tonumber(a.Value) or 100002
    end)
  end

  if not modelId or not F_ZModelManager_GenerateModelUI then
    setStatus("Found " .. displayName .. ", but model generator unavailable.", "err")
    return false
  end

  local hydratedWear = nil
  F_ZModelManager_GenerateModelUI:Call(
    Z.ModelManager,
    modelId,
    0,
    false,
    System.Action_Panda_ZGame_ZModel(function(model)
      if unloaded then return end
      pcall(function()
        if F_SetAttrIgnoreAnimTemplate then F_SetAttrIgnoreAnimTemplate:Call(model, false) end
        model:SetAttrGoPosition(pos)
        model:SetAttrGoRotation(rot)
        model:SetAttrGoLayer(Panda.Utility.ZLayerUtils.LAYER_CHARACTER)
      end)
      -- Apply BOTH real Outfit/Dyes AND real Face/Hair before model finishes loading!
      local fOk, fNote, fSample, wearList = applyFashionDataToModel(model, socialData)
      hydratedWear = wearList
      local faceOk, faceNote = applyFaceDataToModel(model, socialData)
      pcall(function()
        local prevRaw = safeReadFile(getProbePath())
        local probeObj = (prevRaw and pcall(cjson.decode, prevRaw) and cjson.decode(prevRaw)) or {}
        probeObj.last_gen_by_social = genNote
        probeObj.last_fashion_apply = { ok = fOk, note = tostring(fNote), sample = fSample }
        probeObj.last_face_apply = { ok = faceOk, data = faceNote }
        safeWriteFile(getProbePath(), cjson.encode(probeObj))
      end)
    end),
    System.Action_Panda_ZGame_ZModel(function(model)
      if unloaded then return end
      -- Re-apply face AND wear visibility setting after load completion as well!
      pcall(applyFaceDataToModel, model, socialData)
      pcall(function()
        local smap = socialData.settingData and socialData.settingData.settingMap
        if type(smap) == "table" then
          local ws = smap[201] or smap["201"]
          if ws ~= nil and tostring(ws) ~= "" then
            model:SetLuaAttr(Z.LocalAttr.EWearSetting, tostring(ws))
          end
        end
      end)
      onModelReady(model, hydratedWear)
    end),
    System.Action_System_Exception(function(err)
      if unloaded then return end
      setStatus("Model spawn error for " .. displayName .. ": " .. tostring(err), "err")
    end),
    false
  )
  return true
end

local function pullByResolvedCharId(charId, knownSocial, placeMode)
  if not isInCameraMode() then
    setStatus("Open Camera Mode first, then Pull & Place!", "warn")
    return false
  end
  local cidNum = tonumber(charId)
  if not cidNum or cidNum <= 0 then
    setStatus("Invalid CharId.", "err")
    return false
  end
  local cidKey = string.format("%.0f", cidNum)

  -- 1) Live nearby entity (instant 100% exact clone!)
  local ent, _ = findNearbyEntityByUid(cidKey)
  if ent then
    return spawnFromNearbyEntity(cidNum, ent, placeMode)
  end

  -- 2) Full cached model snapshot (ONLY if we captured real non-default appearance!)
  local snap = S.cacheByCharId[cidKey]
  if hasValidAppearanceSnapshot(snap) then
    local ok = spawnFromCachedSnapshot(snap, placeMode)
    if ok then return true end
  end

  -- 3) Rate-limit guard (prevent "Server is busy"!)
  local now = tonumber(UnityEngine.Time.realtimeSinceStartup) or 0
  if now - (S.lastRpcAt or 0) < 1.5 then
    setStatus("Waiting 1s to avoid server rate limit...", "warn")
    return false
  end
  S.lastRpcAt = now

  -- 4) Single clean official server RPC for full appearance (faceData + fashionData + equipData!)
  setStatus("Fetching full appearance for #" .. cidKey .. " from server...", "info")
  api.RunCoro(function()
    local cs = Z.CancelSource.Rent()
    local token = cs:CreateToken()
    local fullSocial = nil

    -- Try 1: Exact Z.ConstValue.SocialDataType bitmask via socialVM.AsyncGetSocialData(mask, charId, token, isSilent=true)!
    pcall(function()
      local svm = Z.VMMgr.GetVM("social")
      local mask = buildValidAppearanceMask(svm)
      if svm and mask and type(svm.AsyncGetSocialData) == "function" then
        local ok, res = pcall(svm.AsyncGetSocialData, mask, cidNum, token, true)
        if ok and type(res) == "table" and res.basicData then
          fullSocial = res
        end
      end
    end)

    -- Try 2: SocialDataTypeAll (0) if specific mask returned partial data
    if not fullSocial or (not fullSocial.faceData and not fullSocial.fashionData and not fullSocial.fashion) then
      pcall(function()
        local svm = Z.VMMgr.GetVM("social")
        if svm and type(svm.AsyncGetSocialData) == "function" then
          local ok, res = pcall(svm.AsyncGetSocialData, 0, cidNum, token, true)
          if ok and type(res) == "table" and res.basicData then
            fullSocial = res
          end
        end
      end)
    end

    cs:Recycle()
    if unloaded then return end

    local finalSocial = fullSocial or knownSocial
    if not finalSocial or not finalSocial.basicData then
      setStatus("Server returned no appearance data for #" .. cidKey .. ".", "err")
      return
    end

    -- Save keys of fetched socialData into v3 probe so we can verify exact outfit/face fields!
    pcall(function()
      local ks = {}
      for k, v in pairs(finalSocial) do ks[#ks + 1] = tostring(k) .. ":" .. type(v) end
      table.sort(ks)
      local prevRaw = safeReadFile(getProbePath())
      local probeObj = (prevRaw and pcall(cjson.decode, prevRaw) and cjson.decode(prevRaw)) or {}
      probeObj.last_fetched_socialData_keys = ks
      if type(finalSocial.fashionData) == "table" then
        local fk = {}
        for k, v in pairs(finalSocial.fashionData) do fk[#fk + 1] = tostring(k) .. ":" .. type(v) end
        probeObj.last_fashionData_keys = fk
      end
      if type(finalSocial.avatarInfo) == "table" then
        local ak = {}
        for k, v in pairs(finalSocial.avatarInfo) do ak[#ak + 1] = tostring(k) .. ":" .. type(v) end
        probeObj.last_avatarInfo_keys = ak
      end
      safeWriteFile(getProbePath(), cjson.encode(probeObj))
    end)

    spawnFromSocialData(cidNum, finalSocial, placeMode)
  end)
  return true
end

local function pullByUid(rawInput, placeMode)
  if not isInCameraMode() then
    setStatus("Enter Camera Mode first, then Pull & Place!", "warn")
    return false
  end
  local q = cleanUidText(rawInput or S.uidInput)
  local qLower = q:lower()
  if q == "" then
    setStatus("Type or paste a UID (or pick from Guild/Friends, Recent, or Nearby).", "warn")
    return false
  end

  -- 1) Live nearby entity (instant exact clone!)
  local ent, entCharId = findNearbyEntityByUid(q)
  if ent and entCharId then
    return spawnFromNearbyEntity(entCharId, ent, placeMode)
  end

  -- 2) Cached snapshot with full model attrs (players who left / were previewed!)
  local cachedKey = S.cacheByShowId[q] or (S.cacheByCharId[q] and q) or nil
  if not cachedKey and not q:match("^%d+$") then
    for k, rec in pairs(S.cacheByCharId) do
      if tostring(rec.name or ""):lower():find(qLower, 1, true) then
        cachedKey = k
        break
      end
    end
  end
  if cachedKey and S.cacheByCharId[cachedKey] then
    local rec = S.cacheByCharId[cachedKey]
    if hasValidAppearanceSnapshot(rec) then
      local ok = spawnFromCachedSnapshot(rec, placeMode)
      if ok then return true end
    else
      return pullByResolvedCharId(rec.charId, rec.socialData, placeMode)
    end
  end

  -- 3) Guild / Friends / Party roster (translates ShowId or Name -> CharId INSTANTLY!)
  local gfList = listGuildAndFriends()
  for _, g in ipairs(gfList) do
    if numStr(g.charId) == q
        or (g.showId and numStr(g.showId) == q)
        or (not q:match("^%d+$") and g.name:lower():find(qLower, 1, true)) then
      return pullByResolvedCharId(g.charId, g.socialData, placeMode)
    end
  end

  -- 4) Remote Server Search via friends_main.SearchFriend (resolves ANY public UID ShowId -> CharId!)
  setStatus("Searching server for UID / Name '" .. q .. "'...", "info")
  api.RunCoro(function()
    local cs = Z.CancelSource.Rent()
    local token = cs:CreateToken()
    local resolvedCid = nil
    local resolvedSocial = nil

    pcall(function()
      local fvm = Z.VMMgr.GetVM("friends_main")
      if fvm and type(fvm.SearchFriend) == "function" then
        local ok, res = pcall(fvm.SearchFriend, q, token)
        if not ok then
          pcall(fvm.SearchFriend, fvm, q, token)
        end
        local list = (type(res) == "table" and (res.data or res)) or nil
        if (not list or next(list) == nil) and type(fvm.GetSearchDataList) == "function" then
          local ok2, l2 = pcall(fvm.GetSearchDataList)
          if ok2 and type(l2) == "table" then list = l2 end
        end
        if type(list) == "table" then
          for k, item in pairs(list) do
            local rec = extractRecordFromEntry(k, item, "Search")
            if rec and rec.charId then
              resolvedCid = rec.charId
              resolvedSocial = rec.socialData
              break
            end
          end
        end
      end
    end)

    cs:Recycle()
    if unloaded then return end

    if resolvedCid then
      pullByResolvedCharId(resolvedCid, resolvedSocial, placeMode)
    elseif q:match("^%d+$") then
      -- Fallback: try numeric input directly as CharId
      pullByResolvedCharId(tonumber(q), nil, placeMode)
    else
      setStatus("Could not find '" .. q .. "' in Nearby, Guild/Friends, Cache, or Server Search.", "err")
    end
  end)
  return true
end

-- ============================================================================
-- 8. FLOATING CAMERA UID STUDIO WINDOW (Alt+U)
-- ============================================================================
local function paintStudioWindow(W, root, x, y, w, h)
  local draw = W.draw
  local alignLeft = draw.Api().left
  local C_CARD   = draw.Color(0.094, 0.106, 0.135, 0.98)
  local C_CARD2  = draw.Color(0.125, 0.140, 0.178, 0.98)
  local C_BORDER = draw.Color(0.190, 0.215, 0.275, 1.00)
  local C_BLUE   = draw.Color(0.180, 0.455, 0.880, 1.00)
  local C_TEAL   = draw.Color(0.110, 0.560, 0.440, 1.00)
  local C_PURP   = draw.Color(0.420, 0.280, 0.720, 1.00)
  local C_RED    = draw.Color(0.520, 0.180, 0.200, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)
  local C_WARN   = draw.Color(0.980, 0.740, 0.340, 1.00)
  local C_ERR    = draw.Color(1.000, 0.450, 0.450, 1.00)

  local inCam = isInCameraMode()

  -- Top UID Input Card
  draw.Box(root, x, y, w, 108, C_BORDER)
  draw.Box(root, x + 1, y + 1, w - 2, 106, C_CARD)
  draw.Box(root, x + 1, y + 1, 3, 106, inCam and C_TEAL or C_WARN)

  draw.Text(root, x + 12, y + 8, w - 24, 20, "PULL PLAYER BY UID (SHOW ID / CHAR ID / NAME)", 11, C_MUTED, alignLeft)

  local inputW = w - 12 - 12 - 74
  local uidBox = draw.Input(root, x + 12, y + 30, inputW, 30, S.uidInput or "", "Type or paste UID / player name...", function(val)
    S.uidInput = tostring(val or "")
  end)

  local function readCurrentUid()
    local live = nil
    pcall(function()
      if uidBox ~= nil and uidBox.text ~= nil then live = tostring(uidBox.text) end
    end)
    if live and live ~= "" then
      S.uidInput = live
      return live
    end
    return S.uidInput or ""
  end

  draw.Button(root, x + 12 + inputW + 6, y + 30, 68, 30, "Paste", function()
    pcall(function()
      local clip = UnityEngine.GUIUtility.systemCopyBuffer
      if clip and clip ~= "" then
        S.uidInput = cleanUidText(clip)
        setStatus("Pasted UID: " .. S.uidInput, "info")
      else
        setStatus("Clipboard is empty.", "warn")
      end
    end)
  end, { size = 11, background = C_CARD2, textColor = C_TEXT })

  local bw = math.floor((w - 24 - 8) / 2)
  draw.Button(root, x + 12, y + 68, bw, 30, "Pull Next to Me", function()
    pullByUid(readCurrentUid(), false)
  end, { size = 12, background = C_BLUE, textColor = C_TEXT, disabled = not inCam })

  draw.Button(root, x + 12 + bw + 8, y + 68, bw, 30, "Pull & Click to Place", function()
    pullByUid(readCurrentUid(), true)
  end, { size = 12, background = C_TEAL, textColor = C_TEXT, disabled = not inCam })

  -- Status Bar
  local sy = y + 114
  local sCol = (S.statusKind == "ok" and C_OK) or (S.statusKind == "warn" and C_WARN) or (S.statusKind == "err" and C_ERR) or C_MUTED
  local statusMsg = inCam and S.status or "Open Camera Mode to pull & place players (Guild/Recent/Nearby lists still live)."
  draw.Text(root, x + 4, sy, w - 8, 28, statusMsg, 11, inCam and sCol or C_WARN, alignLeft)

  -- 4 Tabs: In Scene | Guild/Friends | Recent | Nearby
  local ty = sy + 32
  local tw = math.floor((w - 18) / 4)
  local tabs = {
    { id = "scene",  label = "In Scene" },
    { id = "guild",  label = "Guild/Friends" },
    { id = "recent", label = "Recent/Left" },
    { id = "nearby", label = "Nearby" },
  }
  for i, tb in ipairs(tabs) do
    local active = (S.tab == tb.id)
    draw.Button(root, x + (i - 1) * (tw + 6), ty, tw, 28, tb.label, function()
      S.tab = tb.id
      S.page = 1
      if tb.id == "nearby" or tb.id == "recent" then
        captureNearbyPlayers(false)
      end
      W.Render()
    end, { size = 10, background = active and C_BLUE or C_CARD2, textColor = C_TEXT })
  end

  -- Roster List Area
  local ly = ty + 34
  local listH = math.max(120, h - (ly - y) - 56)
  draw.Box(root, x, ly, w, listH, C_BORDER)
  draw.Box(root, x + 1, ly + 1, w - 2, listH - 2, C_CARD)

  local rowY = ly + 8
  local rowH = 34
  local maxRows = math.max(1, math.floor((listH - 16) / (rowH + 4)))

  local totalPages = 1
  local function slicePage(items)
    totalPages = math.max(1, math.ceil(#items / maxRows))
    if S.page > totalPages then S.page = totalPages end
    if S.page < 1 then S.page = 1 end
    local startIdx = (S.page - 1) * maxRows + 1
    local endIdx = math.min(#items, startIdx + maxRows - 1)
    return startIdx, endIdx
  end

  if S.tab == "scene" then
    local cameraMemberData = Z.DataMgr and Z.DataMgr.Get("camerasys_member_data")
    local members = {}
    if cameraMemberData and type(cameraMemberData.MemberListData) == "table" then
      for cid, m in pairs(cameraMemberData.MemberListData) do
        local nm = (m.socialData and m.socialData.basicData and m.socialData.basicData.name)
          or (m.baseData and m.baseData.name)
          or ("#" .. tostring(cid))
        local sid = (m.socialData and m.socialData.basicData and m.socialData.basicData.showId) or cid
        members[#members + 1] = {
          charId = cid,
          showId = sid,
          name = tostring(nm),
          isSelf = m.baseData and m.baseData.isSelf == true,
          isPulled = S.spawnedCharIds[cid] ~= nil,
          model = m.baseData and m.baseData.model,
        }
      end
    end
    table.sort(members, function(a, b)
      if a.isSelf ~= b.isSelf then return a.isSelf end
      return a.name < b.name
    end)

    if #members == 0 then
      draw.Text(root, x + 14, rowY + 12, w - 28, 30, "No members in Camera Mode yet. Enter Camera Mode or Pull a player.", 11, C_MUTED, alignLeft)
    else
      local sIdx, eIdx = slicePage(members)
      for i = sIdx, eIdx do
        local m = members[i]
        draw.Box(root, x + 6, rowY, w - 12, rowH, C_CARD2)
        local tag = m.isSelf and " [You]" or (m.isPulled and " [Pulled]" or "")
        draw.Text(root, x + 12, rowY + 6, w - 236, 22, m.name .. tag, 11, C_TEXT, alignLeft)

        local bx = x + w - 222
        draw.Button(root, bx, rowY + 4, 50, 26, "Place", function()
          startClickToPlace(m.charId, m.name)
        end, { size = 10, background = C_TEAL, textColor = C_TEXT, disabled = not m.model })

        draw.Button(root, bx + 54, rowY + 4, 52, 26, "Outfit", function()
          openOutfitForMember(m.charId)
        end, { size = 10, background = C_BLUE, textColor = C_TEXT, disabled = not m.model })

        draw.Button(root, bx + 110, rowY + 4, 46, 26, "Face", function()
          openFaceForMember(m.charId)
        end, { size = 10, background = C_PURP, textColor = C_TEXT, disabled = not m.model })

        if m.isPulled then
          draw.Button(root, bx + 160, rowY + 4, 52, 26, "Del", function()
            removePulledMember(m.charId)
            W.Render()
          end, { size = 10, background = C_RED, textColor = C_TEXT })
        else
          draw.Button(root, bx + 160, rowY + 4, 52, 26, "Cam", function()
            if m.model then
              local rot = faceCameraRotation(m.model:GetAttrGoPosition())
              pcall(function() m.model:SetAttrGoRotation(rot) end)
              setStatus("Turned " .. m.name .. " toward camera.", "ok")
            end
          end, { size = 10, background = C_CARD, textColor = C_TEXT, disabled = not m.model })
        end
        rowY = rowY + rowH + 4
      end
    end

  elseif S.tab == "guild" then
    local items = listGuildAndFriends()
    if #items == 0 then
      draw.Text(root, x + 14, rowY + 12, w - 28, 42, "Open Guild or Friends list once to populate your roster, then click Guild/Friends again.", 11, C_MUTED, alignLeft)
    else
      local sIdx, eIdx = slicePage(items)
      for i = sIdx, eIdx do
        local g = items[i]
        draw.Box(root, x + 6, rowY, w - 12, rowH, C_CARD2)
        local uidLbl = g.showId and (" #" .. tostring(g.showId)) or (" #" .. tostring(g.charId))
        draw.Text(root, x + 12, rowY + 6, w - 154, 22, "[" .. g.source .. "] " .. g.name .. uidLbl, 11, C_TEXT, alignLeft)

        local bx = x + w - 138
        draw.Button(root, bx, rowY + 4, 58, 26, "Pull", function()
          S.uidInput = tostring(g.showId or g.charId)
          pullByResolvedCharId(g.charId, g.socialData, false)
        end, { size = 10, background = C_BLUE, textColor = C_TEXT, disabled = not inCam })

        draw.Button(root, bx + 62, rowY + 4, 66, 26, "Place", function()
          S.uidInput = tostring(g.showId or g.charId)
          pullByResolvedCharId(g.charId, g.socialData, true)
        end, { size = 10, background = C_TEAL, textColor = C_TEXT, disabled = not inCam })
        rowY = rowY + rowH + 4
      end
    end

  elseif S.tab == "recent" then
    local recents = {}
    for _, rec in pairs(S.cacheByCharId) do recents[#recents + 1] = rec end
    table.sort(recents, function(a, b) return (tonumber(a.seenAt) or 0) > (tonumber(b.seenAt) or 0) end)

    if #recents == 0 then
      draw.Text(root, x + 14, rowY + 12, w - 28, 42, "No cached players yet. Stand near players or view their character in Guild/IDCard to auto-save them!", 11, C_MUTED, alignLeft)
    else
      local sIdx, eIdx = slicePage(recents)
      for i = sIdx, eIdx do
        local rec = recents[i]
        draw.Box(root, x + 6, rowY, w - 12, rowH, C_CARD2)
        local uidLabel = tostring(rec.showId or rec.charId)
        draw.Text(root, x + 12, rowY + 6, w - 154, 22, tostring(rec.name) .. "  #" .. uidLabel, 11, C_TEXT, alignLeft)

        local bx = x + w - 138
        draw.Button(root, bx, rowY + 4, 58, 26, "Pull", function()
          S.uidInput = uidLabel
          pullByResolvedCharId(rec.charId, rec.socialData, false)
        end, { size = 10, background = C_BLUE, textColor = C_TEXT, disabled = not inCam })

        draw.Button(root, bx + 62, rowY + 4, 66, 26, "Place", function()
          S.uidInput = uidLabel
          pullByResolvedCharId(rec.charId, rec.socialData, true)
        end, { size = 10, background = C_TEAL, textColor = C_TEXT, disabled = not inCam })
        rowY = rowY + rowH + 4
      end
    end

  else -- "nearby"
    local nearby = listNearbyPlayers()
    if #nearby == 0 then
      draw.Text(root, x + 14, rowY + 12, w - 28, 30, "No other players currently nearby.", 11, C_MUTED, alignLeft)
    else
      local sIdx, eIdx = slicePage(nearby)
      for i = sIdx, eIdx do
        local n = nearby[i]
        draw.Box(root, x + 6, rowY, w - 12, rowH, C_CARD2)
        local uidLabel = tostring(n.showId or n.charId)
        draw.Text(root, x + 12, rowY + 6, w - 154, 22, tostring(n.name) .. "  #" .. uidLabel, 11, C_TEXT, alignLeft)

        local bx = x + w - 138
        draw.Button(root, bx, rowY + 4, 58, 26, "Pull", function()
          S.uidInput = uidLabel
          spawnFromNearbyEntity(n.charId, n.entity, false)
        end, { size = 10, background = C_BLUE, textColor = C_TEXT, disabled = not inCam })

        draw.Button(root, bx + 62, rowY + 4, 66, 26, "Place", function()
          S.uidInput = uidLabel
          spawnFromNearbyEntity(n.charId, n.entity, true)
        end, { size = 10, background = C_TEAL, textColor = C_TEXT, disabled = not inCam })
        rowY = rowY + rowH + 4
      end
    end
  end

  -- Pagination + Hint Bar
  local py = ly + listH + 6
  if totalPages > 1 then
    draw.Button(root, x, py, 64, 22, "< Prev", function()
      S.page = math.max(1, S.page - 1)
      W.Render()
    end, { size = 10, background = C_CARD2, disabled = S.page <= 1 })
    draw.Text(root, x + 70, py + 2, 90, 18, string.format("Page %d / %d", S.page, totalPages), 10, C_MUTED, alignLeft)
    draw.Button(root, x + 162, py, 64, 22, "Next >", function()
      S.page = math.min(totalPages, S.page + 1)
      W.Render()
    end, { size = 10, background = C_CARD2, disabled = S.page >= totalPages })
  end

  draw.Text(
    root,
    x + 4,
    y + h - 22,
    w - 8,
    18,
    "Alt+U toggle · Ctrl+Click portrait = Outfit · Alt+Click = Face · Scroll/Z/X rotate in Place mode",
    10,
    C_MUTED,
    alignLeft
  )
end

local function ensureWindow()
  if studioWin and not studioWin.IsDisposed() then return studioWin end
  studioWin = uiWindow.New("StarForgeCameraUIDStudio", "__STARFORGE_UID_WIN_SESSION", paintStudioWindow)
  studioWin.title = "Camera UID Pull & Place Studio"
  studioWin.ResumeParentOnClose = false
  studioWin.Measure = function() return 496, 540 end
  studioWin.ResizeLimits = { min_width = 440, min_height = 440 }
  return studioWin
end

local function toggleWindow()
  local w = ensureWindow()
  if w.state and w.state.open then
    w.Close()
    return "Closed Camera UID Studio"
  else
    captureNearbyPlayers(false)
    w.Open()
    return "Opened Camera UID Studio (Alt+U)"
  end
end

-- ============================================================================
-- 9. LIFECYCLE
-- ============================================================================
function Plugin.OnLoad(a)
  api = a
  unloaded = false
  loadCacheFromDisk()

  -- Hook IDCard opens to auto-record inspected players
  pcall(function()
    idcardViewRef = require("ui.view.idcard_view")
    if idcardViewRef and type(idcardViewRef.setPlayerInfo) == "function" then
      idcardHookOrig = idcardViewRef.setPlayerInfo
      idcardViewRef.setPlayerInfo = function(self, cardData)
        local res = idcardHookOrig(self, cardData)
        pcall(function()
          if type(cardData) == "table" and cardData.basicData and cardData.basicData.charID then
            captureModelSnapshot(cardData.basicData.charID, nil, cardData, nil)
            saveCacheToDisk()
          end
        end)
        return res
      end
    end
  end)

  -- Hook UnrealSceneMgr.GenModelByLuaSocialData (on BOTH class & instance!) so clicking ANY guild/friend/IDCard preview caches their FULL 3D model!
  pcall(function()
    local targetTbl = (Z.UnrealSceneMgr and type(Z.UnrealSceneMgr.class) == "table" and type(Z.UnrealSceneMgr.class.GenModelByLuaSocialData) == "function")
      and Z.UnrealSceneMgr.class
      or Z.UnrealSceneMgr
    if targetTbl and type(targetTbl.GenModelByLuaSocialData) == "function" then
      unrealGenOrig = targetTbl.GenModelByLuaSocialData
      targetTbl.GenModelByLuaSocialData = function(self, socialData, cb, ...)
        local wrappedCb = cb
        if type(socialData) == "table" and socialData.basicData and socialData.basicData.charID then
          local cid = socialData.basicData.charID
          wrappedCb = function(mdl, ...)
            pcall(function()
              if mdl then
                captureModelSnapshot(cid, mdl, socialData, nil)
                saveCacheToDisk()
              end
            end)
            if type(cb) == "function" then return cb(mdl, ...) end
          end
        end
        local res = unrealGenOrig(self, socialData, wrappedCb, ...)
        if res ~= nil and type(socialData) == "table" and socialData.basicData and socialData.basicData.charID then
          local cid = socialData.basicData.charID
          for _, delaySec in ipairs({ 0.8, 2.0 }) do
            api.After(delaySec, function()
              if not unloaded then
                pcall(function()
                  captureModelSnapshot(cid, res, socialData, nil)
                  saveCacheToDisk()
                end)
              end
            end)
          end
        end
        return res
      end
    end
  end)

  -- Clean up locally spawned models when exiting Camera Mode
  pcall(function()
    camViewRef = require("ui.view.camerasys_main_pc_view")
    if camViewRef and type(camViewRef.OnDeActive) == "function" then
      camDeactiveOrig = camViewRef.OnDeActive
      camViewRef.OnDeActive = function(self, ...)
        cleanupAllSpawned()
        return camDeactiveOrig(self, ...)
      end
    end
  end)

  -- Low-frequency passive cache of nearby players (every 4s, skipped in combat -> 0 FPS cost)
  api.Every(4.0, function()
    if unloaded or not api.IsWorldReady() then return end
    probeLiveApisV3()
    local inCombat = false
    pcall(function()
      local ent = Z.EntityMgr and Z.EntityMgr.PlayerEnt
      local attr = ent and ent:GetLuaAttr(Z.PbAttrEnum("AttrState"))
      inCombat = attr and tonumber(attr.Value) == 2
    end)
    if not inCombat then
      captureNearbyPlayers(true)
    end
  end)

  frameListener = UpdateBeat:CreateListener(function()
    if unloaded then return end
    if (keyboard.GetKey(KeyCode.LeftAlt) or keyboard.GetKey(KeyCode.RightAlt)) and keyboard.GetKeyDown(KeyCode.U) then
      pcall(toggleWindow)
    end
    if S.placing then
      pcall(tickClickToPlace)
    end
  end)
  UpdateBeat:AddListener(frameListener)

  api.RegisterAction("Open UID Pull & Place (Alt+U)", toggleWindow, "open_uid_studio")
  api.RegisterAction("Capture Nearby Now", function()
    local n = captureNearbyPlayers(false)
    return "Cached " .. tostring(n) .. " nearby player(s)."
  end)
  api.RegisterAction("Clear Pulled Models", function()
    cleanupAllSpawned()
    return "Cleared all pulled Camera Mode models."
  end)

  api.SetStatusProvider(function()
    local cachedN, pulledN = 0, 0
    for _ in pairs(S.cacheByCharId) do cachedN = cachedN + 1 end
    for _ in pairs(S.spawnedCharIds) do pulledN = pulledN + 1 end
    return string.format("Alt+U Studio | Pulled: %d | Cached: %d", pulledN, cachedN)
  end)

  api.Log("Camera UID Studio v1.6.0 loaded (nested FashionColorInfo dyes + EWearSetting + SetFaceOptionByAttrType first)")
end

function Plugin.OnUnload()
  unloaded = true
  S.placing = nil
  if frameListener then
    pcall(UpdateBeat.RemoveListener, UpdateBeat, frameListener)
    frameListener = nil
  end
  if idcardViewRef and idcardHookOrig then
    pcall(function() idcardViewRef.setPlayerInfo = idcardHookOrig end)
    idcardHookOrig = nil
  end
  if unrealGenOrig and Z and Z.UnrealSceneMgr then
    pcall(function()
      if type(Z.UnrealSceneMgr.class) == "table" and rawget(Z.UnrealSceneMgr.class, "GenModelByLuaSocialData") ~= nil then
        Z.UnrealSceneMgr.class.GenModelByLuaSocialData = unrealGenOrig
      end
      if rawget(Z.UnrealSceneMgr, "GenModelByLuaSocialData") ~= nil then
        Z.UnrealSceneMgr.GenModelByLuaSocialData = unrealGenOrig
      end
    end)
    unrealGenOrig = nil
  end
  if camViewRef and camDeactiveOrig then
    pcall(function() camViewRef.OnDeActive = camDeactiveOrig end)
    camDeactiveOrig = nil
  end
  if studioWin then
    pcall(studioWin.Destroy)
    studioWin = nil
  end
  saveCacheToDisk()
end

return Plugin
