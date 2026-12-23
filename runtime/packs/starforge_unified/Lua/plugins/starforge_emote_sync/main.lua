-- StarForge All-Emote Unlocker & Supabase Cloud Sync v1.0.0 (`starforge_emote_sync`)
--
-- 1. Out-of-Camera All-Emote Unlocker (100% Client-Side):
--    Hooks BPSR's native `expression` VM (`GetExpressionShowDataByType`, `CheckEmoteCondition`,
--    `PlayAction`, `PlayEmote`, `StopAction`) so EVERY stock, locked, and standalone custom
--    emote (99001..99999) is unlocked and playable outside Camera Mode.
--    - Naturally owned stock emotes (<99001) pass straight through to the game server normally.
--    - Locked stock emotes & standalone custom emotes (99001+) ALWAYS force `isSyncServer = false`
--      (zero unowned emote RPCs ever sent to BPSR game servers!).
--
-- 2. Direct Supabase Peer Sync (Zero Sidecar Required):
--    Uses Unity's non-blocking `UnityEngine.Networking.UnityWebRequest` to publish your active
--    client-side/custom emote to `public.upsert_player_sync_state` and poll nearby players in
--    your current `scene_id` via `public.get_scene_sync_peers`.
--    Any nearby player with this plugin sees locked vanilla emotes immediately, and sees custom
--    99001+ dances automatically when they also have the Emotes pack installed.
--
-- 3. Floating All-Emote Quick Picker (`Alt+E` or F1 -> Plugins -> Workspace):
--    Searchable picker with Custom / Dances / Actions / Duo / Faces tabs + live peer telemetry.

local Plugin = {}
local api = nil

local cjson = require("cjson")
local okWin, uiWindow = pcall(require, "ext.ui.window")
if not okWin then uiWindow = nil end

local SUPABASE_URL = "https://ahoppodutvkznenvpqqa.supabase.co"
local SUPABASE_KEY = "sb_publishable_k9FD9al79sF79R599gptiw_eEVzOcPm"
local CUSTOM_EMOTE_MIN_ID = 99001
local CUSTOM_EMOTE_MAX_ID = 99999

local SESSION_KEY = "__STARFORGE_EMOTE_SYNC_V1"
local S = rawget(_G, SESSION_KEY)
if type(S) ~= "table" then
  S = {
    naturallyOwned = {},
    ownedSeeded = false,
    activeLocalEmoteId = nil,
    activeLocalEmoteType = 1,
    activeLocalEmoteName = nil,
    activeLocalStartedAt = 0,
    activeLocalHeartbeatAt = 0,
    emoteSeq = 0,
    lastSceneId = 0,
    appliedPeers = {},       -- uid -> { fp, aid, etype, name, seenAt }
    lastPeerCount = 0,
    lastSyncAt = 0,
    lastSyncError = nil,
    syncStateText = "Ready",
    -- Picker UI state
    search = "",
    tab = "all",             -- all | custom | loop | action | duo | face
    page = 1,
  }
  rawset(_G, SESSION_KEY, S)
end

local pickerWin = nil
local cachedCatalog = nil
local inFlightPublish = false
local pendingPublish = nil
local inFlightPoll = false
local lastPollAt = 0
local keyListener = nil
local activeWebReqs = {}

-- ---------------------------------------------------------------------------
-- Helpers: Time, IDs, Camera State, Entity/Model Lookup
-- ---------------------------------------------------------------------------

local function nowSec()
  local ok, t = pcall(function() return tonumber(UnityEngine.Time.realtimeSinceStartup) end)
  return (ok and t) or os.clock()
end

local function isCustomEmoteId(id)
  local n = tonumber(id)
  return n ~= nil and n >= CUSTOM_EMOTE_MIN_ID and n <= CUSTOM_EMOTE_MAX_ID
end

local function isInCameraMode()
  local ok, active = pcall(function()
    return Z and Z.UIMgr and (Z.UIMgr:IsActive("camerasys_main_pc") == true or Z.UIMgr:IsActive("camerasys") == true)
  end)
  return ok and active == true
end

local function getPlayerEntity()
  local ok, ent = pcall(function() return Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt end)
  return ok and ent or nil
end

local function getPlayerModel()
  local ent = getPlayerEntity()
  if not ent then return nil end
  local ok, mdl = pcall(function() return ent.Model end)
  return ok and mdl or nil
end

local function getLocalCharId()
  local cid = nil
  if api and type(api.GetPlayerCharId) == "function" then
    pcall(function() cid = tonumber(api.GetPlayerCharId()) end)
  end
  if not cid or cid <= 0 then
    pcall(function()
      if Z and Z.ContainerMgr and Z.ContainerMgr.CharSerialize and Z.ContainerMgr.CharSerialize.charBase then
        cid = tonumber(Z.ContainerMgr.CharSerialize.charBase.charId)
      end
    end)
  end
  if not cid or cid <= 0 then
    pcall(function() cid = tonumber(tostring(Z.EntityMgr.PlayerUuid)) end)
  end
  return (cid and cid > 0) and math.floor(cid) or 0
end

local function getCurrentSceneId()
  local sid = 0
  pcall(function()
    if Z and Z.StageMgr and type(Z.StageMgr.GetCurrentSceneId) == "function" then
      sid = tonumber(Z.StageMgr.GetCurrentSceneId()) or 0
    end
  end)
  return math.floor(sid)
end

local function getRegion()
  local r = api and api.GetConfig("region", "global") or "global"
  r = tostring(r or "global"):lower()
  if r ~= "global" and r ~= "sea" and r ~= "jp" and r ~= "cn" then r = "global" end
  return r
end

local function isUnlockEnabled()
  return not api or api.GetConfig("unlock_outside_camera", true) ~= false
end

local function isSyncEnabled()
  return not api or api.GetConfig("sync_enabled", true) ~= false
end

local function getEmoteRow(id)
  id = tonumber(id)
  if not id or id <= 0 then return nil end
  local row = nil
  pcall(function()
    local mgr = Z and Z.TableMgr and Z.TableMgr.GetTable("EmoteTableMgr")
    if mgr and type(mgr.GetRow) == "function" then
      row = mgr.GetRow(id, true)
    end
  end)
  return row
end

local function getEmoteName(id, row)
  row = row or getEmoteRow(id)
  if row and row.Name and tostring(row.Name) ~= "" then
    return tostring(row.Name)
  end
  return "Emote #" .. tostring(id)
end

local function isFaceEmoteRow(row)
  if not row then return false end
  local t = tonumber(row.Type)
  local et = tonumber(row.EmoteType)
  if E and E.ExpressionType and t == E.ExpressionType.Emote then return true end
  return t == 2 or et == 4
end

local function isLoopEmoteRow(row)
  if not row then return true end
  local et = tonumber(row.EmoteType)
  return et == 2 or isCustomEmoteId(row.Id)
end

local function resolveFaceIdForModel(emoteId, row, model)
  row = row or getEmoteRow(emoteId)
  local fid = nil
  if row and row.FaceDataId ~= nil then
    local gender = 2
    pcall(function()
      if model and model.ModelGender and type(model.ModelGender.ToInt) == "function" then
        gender = tonumber(model.ModelGender:ToInt()) or 2
      end
    end)
    local maleEnum = 1
    pcall(function() maleEnum = Z.PbEnum("EGender", "GenderMale") or 1 end)
    local slot = (gender == maleEnum) and 1 or 2
    pcall(function()
      local v = tonumber(row.FaceDataId[slot])
      if v and v > 0 then fid = v end
    end)
    if not fid then
      pcall(function()
        local v1 = tonumber(row.FaceDataId[1])
        local v2 = tonumber(row.FaceDataId[2])
        fid = (v2 and v2 > 0 and v2) or (v1 and v1 > 0 and v1) or nil
      end)
    end
  end
  if not fid then
    pcall(function()
      local vm = Z and Z.VMMgr and Z.VMMgr.GetVM("expression")
      if vm and type(vm.FacialIdConversion) == "function" then
        local v = tonumber(vm.FacialIdConversion(emoteId))
        if v and v > 0 then fid = v end
      end
    end)
  end
  return fid or tonumber(emoteId)
end

local function resolvePendantAccessory(row)
  local accId = 0
  if not row or row.Accessory == nil then return 0 end
  pcall(function()
    local a1 = row.Accessory[1]
    if type(a1) == "table" or type(a1) == "userdata" then
      for _, entry in ipairs(row.Accessory) do
        if E and E.ActionAccessory and entry[1] == E.ActionAccessory.Pendant then
          accId = tonumber(entry[2]) or 0
          break
        end
      end
    elseif E and E.ActionAccessory and a1 == E.ActionAccessory.Pendant then
      accId = tonumber(row.Accessory[2]) or 0
    end
  end)
  return accId
end

-- ---------------------------------------------------------------------------
-- Non-Blocking Supabase HTTPS POST (UnityWebRequest, Zero Sidecar Needed!)
-- ---------------------------------------------------------------------------

local UWR = { bound = false, ok = false }

local function bindHttp()
  if UWR.bound then return UWR.ok end
  UWR.bound = true
  local ok = pcall(function()
    pcall(tolua.loadassembly, "UnityEngine.UnityWebRequestModule")
    UWR.uwrT = assert(typeof("UnityEngine.Networking.UnityWebRequest"))
    UWR.uhRawT = assert(typeof("UnityEngine.Networking.UploadHandlerRaw"))
    UWR.dhBufT = assert(typeof("UnityEngine.Networking.DownloadHandlerBuffer"))
    UWR.dhBaseT = assert(typeof("UnityEngine.Networking.DownloadHandler"))
    UWR.uhBaseT = assert(typeof("UnityEngine.Networking.UploadHandler"))
    UWR.encT = assert(typeof("System.Text.Encoding"))
    UWR.mUtf8 = assert(tolua.getmethod(UWR.encT, "get_UTF8"))
    UWR.mGetBytes = assert(tolua.getmethod(UWR.encT, "GetBytes", typeof("System.String")))
    UWR.ctorReq = assert(tolua.getconstructor(UWR.uwrT, typeof("System.String"), typeof("System.String")))
    UWR.ctorUh = assert(tolua.getconstructor(UWR.uhRawT, typeof("System.Byte[]")))
    UWR.ctorDh = assert(tolua.getconstructor(UWR.dhBufT))
    UWR.mSetUh = assert(tolua.getmethod(UWR.uwrT, "set_uploadHandler", UWR.uhBaseT))
    UWR.mSetDh = assert(tolua.getmethod(UWR.uwrT, "set_downloadHandler", UWR.dhBaseT))
    UWR.mSetHdr = assert(tolua.getmethod(UWR.uwrT, "SetRequestHeader", typeof("System.String"), typeof("System.String")))
    UWR.mTimeout = tolua.getmethod(UWR.uwrT, "set_timeout", typeof("System.Int32"))
    UWR.mSend = assert(tolua.getmethod(UWR.uwrT, "SendWebRequest"))
    UWR.mDone = assert(tolua.getmethod(UWR.uwrT, "get_isDone"))
    UWR.mErr = tolua.getmethod(UWR.uwrT, "get_error")
    UWR.mCode = tolua.getmethod(UWR.uwrT, "get_responseCode")
    UWR.mGetDh = assert(tolua.getmethod(UWR.uwrT, "get_downloadHandler"))
    UWR.mText = assert(tolua.getmethod(UWR.dhBaseT, "get_text"))
    UWR.mDispose = tolua.getmethod(UWR.uwrT, "Dispose")
  end)
  UWR.ok = ok == true
  return UWR.ok
end

local function supabaseRpcPost(rpcName, payloadTable, onDone)
  local okEnc, bodyJson = pcall(cjson.encode, payloadTable or {})
  if not okEnc then
    if onDone then pcall(onDone, false, "json_encode_failed") end
    return false
  end
  local url = SUPABASE_URL .. "/rest/v1/rpc/" .. tostring(rpcName)

  if bindHttp() and UpdateBeat then
    local okStart, errStart = pcall(function()
      local utf8 = UWR.mUtf8:Call()
      local bytes = UWR.mGetBytes:Call(utf8, bodyJson)
      local req = UWR.ctorReq:Call(url, "POST")
      local uh = UWR.ctorUh:Call(bytes)
      local dh = UWR.ctorDh:Call()
      UWR.mSetUh:Call(req, uh)
      UWR.mSetDh:Call(req, dh)
      UWR.mSetHdr:Call(req, "Content-Type", "application/json")
      UWR.mSetHdr:Call(req, "Accept", "application/json")
      UWR.mSetHdr:Call(req, "apikey", SUPABASE_KEY)
      if UWR.mTimeout then pcall(function() UWR.mTimeout:Call(req, 8) end) end
      UWR.mSend:Call(req)

      local entry = { req = req, listener = nil }
      entry.listener = UpdateBeat:CreateListener(function()
        local done = false
        pcall(function() done = UWR.mDone:Call(req) == true end)
        if not done then return end
        pcall(UpdateBeat.RemoveListener, UpdateBeat, entry.listener)
        activeWebReqs[entry] = nil
        local errStr, code, text = nil, 0, ""
        pcall(function()
          if UWR.mErr then errStr = UWR.mErr:Call(req) end
          if UWR.mCode then code = tonumber(UWR.mCode:Call(req)) or 0 end
          local h = UWR.mGetDh:Call(req)
          if h then text = tostring(UWR.mText:Call(h) or "") end
        end)
        if UWR.mDispose then pcall(function() UWR.mDispose:Call(req) end) end
        if errStr and tostring(errStr) ~= "" then
          if onDone then pcall(onDone, false, tostring(errStr) .. (code > 0 and (" (" .. tostring(code) .. ")") or "")) end
          return
        end
        if code >= 400 then
          if onDone then pcall(onDone, false, "HTTP " .. tostring(code) .. ": " .. text:sub(1, 140)) end
          return
        end
        local dok, decoded = pcall(cjson.decode, text)
        if dok and type(decoded) == "table" then
          if onDone then pcall(onDone, true, decoded) end
        else
          if onDone then pcall(onDone, true, { raw = text }) end
        end
      end, nil)
      activeWebReqs[entry] = true
      UpdateBeat:AddListener(entry.listener)
    end)
    if okStart then return true end
    if onDone then pcall(onDone, false, tostring(errStart)) end
    return false
  end

  -- Fallback: System.Net.WebClient (only if UnityWebRequest unavailable)
  local okWc, resOrErr = pcall(function()
    pcall(tolua.loadassembly, "System")
    local wcT = assert(typeof("System.Net.WebClient"))
    local wc = assert(tolua.createinstance(wcT))
    local hdrs = assert(tolua.getmethod(wcT, "get_Headers")):Call(wc)
    local addM = assert(tolua.getmethod(typeof("System.Net.WebHeaderCollection"), "Add", typeof("System.String"), typeof("System.String")))
    addM:Call(hdrs, "Content-Type", "application/json")
    addM:Call(hdrs, "Accept", "application/json")
    addM:Call(hdrs, "apikey", SUPABASE_KEY)
    local mUp = assert(tolua.getmethod(wcT, "UploadString", typeof("System.String"), typeof("System.String"), typeof("System.String")))
    local raw = tostring(mUp:Call(wc, url, "POST", bodyJson) or "")
    pcall(function() local d = tolua.getmethod(wcT, "Dispose"); if d then d:Call(wc) end end)
    local dok, dec = pcall(cjson.decode, raw)
    return dok and dec or { raw = raw }
  end)
  if onDone then pcall(onDone, okWc == true, resOrErr) end
  return okWc == true
end

-- ---------------------------------------------------------------------------
-- Supabase Publish & Nearby Peer Receiver
-- ---------------------------------------------------------------------------

local function sendPublishPayload(payload)
  if not isSyncEnabled() then return end
  if inFlightPublish then
    pendingPublish = payload
    return
  end
  inFlightPublish = true
  supabaseRpcPost("upsert_player_sync_state", payload, function(ok, res)
    inFlightPublish = false
    if ok then
      S.lastSyncAt = nowSec()
      S.lastSyncError = nil
      S.syncStateText = payload.p_active_emote_id
        and ("Synced #" .. tostring(payload.p_active_emote_id))
        or "Cleared sync"
    else
      S.lastSyncError = tostring(res)
      S.syncStateText = "Sync error"
    end
    local nextP = pendingPublish
    pendingPublish = nil
    if nextP then sendPublishPayload(nextP) end
  end)
end

local function publishEmoteState(emoteId, emoteType, isLoop)
  if not isSyncEnabled() then return false end
  local uid = getLocalCharId()
  if uid <= 0 then return false end
  local sid = getCurrentSceneId()
  S.lastSceneId = sid
  S.emoteSeq = (S.emoteSeq or 0) + 1
  local aid = tonumber(emoteId)
  if not aid or aid <= 0 then aid = nil end
  sendPublishPayload({
    p_player_uid = uid,
    p_region = getRegion(),
    p_scene_id = sid,
    p_active_emote_id = aid,
    p_emote_type = tonumber(emoteType) or 1,
    p_emote_seq = S.emoteSeq,
    p_emote_loop = isLoop ~= false,
    p_client_version = "starforge_emote_sync/1.0.0",
  })
  return true
end

local function clearLocalCloudBroadcast()
  if S.activeLocalEmoteId ~= nil then
    S.activeLocalEmoteId = nil
    S.activeLocalEmoteName = nil
    publishEmoteState(nil, 1, false)
  end
end

-- Apply or clear a remote peer's synced emote on their live world ZModel (strictly client-side)
local function findPeerModel(uid)
  local mdl = nil
  pcall(function()
    local mgr = Z and Z.EntityMgr
    if not mgr then return end
    local ent = nil
    if type(mgr.GetCharEntity) == "function" then
      ent = mgr:GetCharEntity(uid)
    end
    if ent == nil and type(mgr.GetEntity) == "function" then
      ent = mgr:GetEntity(uid)
    end
    if ent ~= nil and ent.Model ~= nil then
      mdl = ent.Model
    end
  end)
  return mdl
end

local function stopEmoteOnModel(mdl, etype)
  if not mdl or not (Z and Z.ZAnimActionPlayMgr) then return end
  if etype == 2 then
    pcall(function() Z.ZAnimActionPlayMgr:ResetEmote(mdl) end)
  else
    local ok = pcall(function() Z.ZAnimActionPlayMgr:ResetAction(mdl, false) end)
    if not ok then
      pcall(function() Z.ZAnimActionPlayMgr:ResetAction(mdl) end)
    end
  end
end

local function playEmoteOnModel(mdl, emoteId, etype)
  if not mdl or not (Z and Z.ZAnimActionPlayMgr) then return false, "no_model" end
  local row = getEmoteRow(emoteId)
  if not row then
    return false, "missing_emote_pack"
  end
  if etype == 2 or isFaceEmoteRow(row) then
    local faceId = resolveFaceIdForModel(emoteId, row, mdl)
    local ok = pcall(function() Z.ZAnimActionPlayMgr:PlayEmote(mdl, faceId, false, 0) end)
    if not ok then
      ok = pcall(function() Z.ZAnimActionPlayMgr:PlayEmote(mdl, faceId, false) end)
    end
    return ok, ok and nil or "play_emote_failed"
  end

  local accId = resolvePendantAccessory(row)
  -- Exact PoseActionCalls 14-arg ZModel overload (syncServer=false, zero server packets!)
  local ok = pcall(function()
    Z.ZAnimActionPlayMgr:PlayAction(mdl, emoteId, false, 0, -1, true, 0, false, true, accId, 0, false, false, false)
  end)
  if not ok then
    ok = pcall(function()
      Z.ZAnimActionPlayMgr:PlayAction(mdl, emoteId, false, 0, -1, true, 0, false, true, accId, 0)
    end)
  end
  return ok, ok and nil or "play_action_failed"
end

local function applyPeersList(peers)
  local now = nowSec()
  local seenUids = {}
  local activeSynced = 0

  for _, peer in ipairs(peers or {}) do
    local uid = tonumber(peer.player_uid)
    if uid and uid > 0 then
      seenUids[uid] = true
      local aid = tonumber(peer.active_emote_id)
      local etype = tonumber(peer.emote_type) or 1
      local seq = tonumber(peer.emote_seq) or 0
      local started = tostring(peer.emote_started_at or "")
      local fp = tostring(aid or 0) .. "|" .. tostring(etype) .. "|" .. tostring(seq) .. "|" .. started
      local prev = S.appliedPeers[uid]

      if not aid or aid <= 0 then
        if prev and prev.aid and prev.aid > 0 then
          local mdl = findPeerModel(uid)
          if mdl then stopEmoteOnModel(mdl, prev.etype) end
          S.appliedPeers[uid] = nil
        end
      else
        local mdl = findPeerModel(uid)
        if mdl then
          activeSynced = activeSynced + 1
          if not prev or prev.fp ~= fp or prev.model ~= mdl then
            local ok, why = playEmoteOnModel(mdl, aid, etype)
            if ok then
              S.appliedPeers[uid] = {
                fp = fp,
                aid = aid,
                etype = etype,
                model = mdl,
                name = getEmoteName(aid),
                seenAt = now,
              }
            elseif why == "missing_emote_pack" then
              S.appliedPeers[uid] = {
                fp = fp,
                aid = 0,
                etype = etype,
                model = mdl,
                name = "Pack emote #" .. tostring(aid) .. " (not installed)",
                seenAt = now,
              }
            end
          else
            prev.seenAt = now
          end
        end
      end
    end
  end

  -- Clean up peers who disappeared / aged out of active window
  for uid, prev in pairs(S.appliedPeers) do
    if not seenUids[uid] then
      if prev.aid and prev.aid > 0 then
        local mdl = findPeerModel(uid)
        if mdl then stopEmoteOnModel(mdl, prev.etype) end
      end
      S.appliedPeers[uid] = nil
    end
  end

  S.lastPeerCount = activeSynced
  S.lastSyncAt = now
  S.lastSyncError = nil
end

local function hasNearbyPlayers()
  local count = 0
  pcall(function()
    local mgr = Z and Z.EntityMgr
    if mgr and mgr.CharIdList then
      count = tonumber(mgr.CharIdList.Count) or 0
    end
  end)
  return count > 1
end

local function pollPeers(force)
  if not isSyncEnabled() or inFlightPoll then return false end
  if not force and isInCameraMode() then return false end
  if not (api and api.IsWorldReady()) then return false end
  if not force and not hasNearbyPlayers() and next(S.appliedPeers) == nil then return false end

  local uid = getLocalCharId()
  if uid <= 0 then return false end
  local sid = getCurrentSceneId()
  lastPollAt = nowSec()
  inFlightPoll = true

  supabaseRpcPost("get_scene_sync_peers", {
    p_region = getRegion(),
    p_scene_id = sid,
    p_exclude_uid = uid,
    p_max_age_sec = 180,
  }, function(ok, res)
    inFlightPoll = false
    if ok and type(res) == "table" and type(res.peers) == "table" then
      applyPeersList(res.peers)
      S.syncStateText = string.format("Online · %d peer%s emoting", S.lastPeerCount, S.lastPeerCount == 1 and "" or "s")
    elseif not ok then
      S.lastSyncError = tostring(res)
      S.syncStateText = "Offline (" .. tostring(res):sub(1, 36) .. ")"
    end
  end)
  return true
end

-- ---------------------------------------------------------------------------
-- Strictly Client-Side Playback (Self) + Cloud Broadcast
-- ---------------------------------------------------------------------------

local origPlayAction = nil
local origPlayEmote = nil
local origGetShowData = nil
local origCheckCondition = nil
local origCheckUnlock = nil

local function seedOwnedCacheFromOriginal()
  if S.ownedSeeded or type(origGetShowData) ~= "function" then return end
  local activeState = (E and E.ExpressionState and E.ExpressionState.Active) or 1
  local foundAny = false
  for _, dt in ipairs({ 1, 2, 3, 4, 5 }) do
    local ok, list = pcall(origGetShowData, dt, true, nil, true)
    if not ok or type(list) ~= "table" then
      ok, list = pcall(origGetShowData, dt, false)
    end
    if ok and type(list) == "table" then
      for _, item in ipairs(list) do
        local id = tonumber(item and item.tableData and item.tableData.Id)
        if id and id > 0 and not isCustomEmoteId(id) then
          S.naturallyOwned[id] = (item.activeType == activeState)
          foundAny = true
        end
      end
    end
  end
  if foundAny then S.ownedSeeded = true end
end

local function isNaturallyOwned(emoteId)
  local id = tonumber(emoteId)
  if not id or id <= 0 or isCustomEmoteId(id) then return false end
  if not S.ownedSeeded then seedOwnedCacheFromOriginal() end
  if S.naturallyOwned[id] ~= nil then
    return S.naturallyOwned[id] == true
  end
  if type(origCheckUnlock) == "function" then
    local ok, res = pcall(origCheckUnlock, id)
    if ok then
      S.naturallyOwned[id] = (res == true)
      return res == true
    end
  end
  return false
end

local function playClientSideEmote(emoteId, broadcast)
  local id = tonumber(emoteId)
  if not id or id <= 0 then return false, "Invalid emote ID" end
  local mdl = getPlayerModel()
  if not mdl then return false, "Enter the world first" end

  local row = getEmoteRow(id)
  if not row then return false, "Emote #" .. tostring(id) .. " not installed" end
  local name = getEmoteName(id, row)
  local isFace = isFaceEmoteRow(row)
  local etype = isFace and 2 or 1
  local played = false

  if isFace then
    local faceId = resolveFaceIdForModel(id, row, mdl)
    if type(origPlayEmote) == "function" then
      played = pcall(origPlayEmote, id, faceId, false, true)
    end
    if not played and Z and Z.ZAnimActionPlayMgr then
      played = pcall(function() Z.ZAnimActionPlayMgr:PlayEmote(faceId, false) end)
      if not played then
        played = pcall(function() Z.ZAnimActionPlayMgr:PlayEmote(mdl, faceId, false, 0) end)
      end
    end
  else
    if type(origPlayAction) == "function" then
      played = pcall(origPlayAction, id, false, true)
    end
    if not played and Z and Z.ZAnimActionPlayMgr then
      local accId = resolvePendantAccessory(row)
      played = pcall(function()
        Z.ZAnimActionPlayMgr:PlayAction(id, false, 0, -1, false, 0, false, true, accId, 0, false)
      end)
      if not played then
        played = pcall(function()
          Z.ZAnimActionPlayMgr:PlayAction(mdl, id, false, 0, -1, true, 0, false, true, accId, 0, false, false, false)
        end)
      end
    end
  end

  if played then
    S.activeLocalEmoteId = id
    S.activeLocalEmoteType = etype
    S.activeLocalEmoteName = name
    S.activeLocalStartedAt = nowSec()
    S.activeLocalHeartbeatAt = S.activeLocalStartedAt
    if broadcast ~= false then
      publishEmoteState(id, etype, isLoopEmoteRow(row))
    end
    return true, "Playing client-side" .. (isSyncEnabled() and " (synced via Supabase): " or ": ") .. name
  end
  return false, "Could not play " .. name
end

local function stopLocalEmote()
  local mdl = getPlayerModel()
  if mdl and Z and Z.ZAnimActionPlayMgr then
    pcall(function() Z.ZAnimActionPlayMgr:ResetAction() end)
    pcall(function() Z.ZAnimActionPlayMgr:ResetEmote() end)
    pcall(function() Z.ZAnimActionPlayMgr:ResetAction(mdl, false) end)
    pcall(function() Z.ZAnimActionPlayMgr:ResetEmote(mdl) end)
  end
  clearLocalCloudBroadcast()
  return true, "Stopped local emote & cleared cloud sync"
end

-- ---------------------------------------------------------------------------
-- Native Out-of-Camera `expression` VM Hooks
-- ---------------------------------------------------------------------------

local function installExpressionVmHooks()
  local okVm, vm = pcall(function() return Z and Z.VMMgr and Z.VMMgr.GetVM("expression") end)
  if not (okVm and type(vm) == "table") then
    api.Warn("expression VM not available yet; picker + Supabase sync still active")
    return false
  end

  local activeState = (E and E.ExpressionState and E.ExpressionState.Active) or 1

  -- 1. Unlock every emote row returned to the out-of-camera Emote Wheel / Expression Menu
  if type(rawget(vm, "GetExpressionShowDataByType")) == "function" then
    api.HookMethod(vm, "GetExpressionShowDataByType", function(orig)
      origGetShowData = orig
      return function(displayType, isShowAll, ...)
        local res = orig(displayType, isShowAll, ...)
        if not isUnlockEnabled() or isInCameraMode() then
          return res
        end
        local out = {}
        local seen = {}
        if type(res) == "table" then
          for _, item in ipairs(res) do
            local tid = tonumber(item and item.tableData and item.tableData.Id)
            if tid and tid > 0 then
              if not isCustomEmoteId(tid) and S.naturallyOwned[tid] == nil then
                S.naturallyOwned[tid] = (item.activeType == activeState)
              end
              seen[tid] = true
              out[#out + 1] = {
                activeType = activeState,
                tableData = item.tableData,
                unlockType = item.unlockType,
              }
            else
              out[#out + 1] = item
            end
          end
        end
        -- Append any locked / hidden-until-owned / standalone custom emotes matching this tab
        pcall(function()
          local mgr = Z and Z.TableMgr and Z.TableMgr.GetTable("EmoteTableMgr")
          local datas = mgr and mgr.GetDatas and mgr.GetDatas() or nil
          if type(datas) ~= "table" then return end
          local dtNum = tonumber(displayType)
          local extras = {}
          for key, row in pairs(datas) do
            local tid = tonumber(row and row.Id or key)
            if tid and tid > 0 and not seen[tid] then
              local rowEt = tonumber(row.EmoteType)
              local isShow = row.IsShow
              local match = (rowEt == dtNum) and (isShow == nil or isShow ~= 0)
              if match then
                seen[tid] = true
                if not isCustomEmoteId(tid) and S.naturallyOwned[tid] == nil then
                  S.naturallyOwned[tid] = false
                end
                extras[#extras + 1] = {
                  activeType = activeState,
                  tableData = row,
                }
              end
            end
          end
          table.sort(extras, function(a, b)
            local ac = isCustomEmoteId(a.tableData.Id) and 1 or 0
            local bc = isCustomEmoteId(b.tableData.Id) and 1 or 0
            if ac ~= bc then return ac > bc end
            return (tonumber(a.tableData.Id) or 0) < (tonumber(b.tableData.Id) or 0)
          end)
          for _, ex in ipairs(extras) do out[#out + 1] = ex end
        end)
        S.ownedSeeded = true
        return out
      end
    end)
  end

  -- 2. Allow clicking locked & custom emotes outside Camera Mode
  if type(rawget(vm, "CheckEmoteCondition")) == "function" then
    api.HookMethod(vm, "CheckEmoteCondition", function(orig)
      origCheckCondition = orig
      return function(actionId, showTips, ...)
        if isUnlockEnabled() and not isInCameraMode() then
          local id = tonumber(actionId)
          if id and id > 0 and not isNaturallyOwned(id) then
            return true
          end
        end
        return orig(actionId, showTips, ...)
      end
    end)
  end

  for _, cand in ipairs({ "CheckActionIsUnlock", "CheckIsUnlock", "CheckExpressionIsUnlock", "IsActionUnlock" }) do
    if type(rawget(vm, cand)) == "function" then
      api.HookMethod(vm, cand, function(orig)
        if not origCheckUnlock then origCheckUnlock = orig end
        return function(id, ...)
          if isUnlockEnabled() and not isInCameraMode() then
            return true
          end
          return orig(id, ...)
        end
      end)
    end
  end

  -- 3. Intercept PlayAction: unowned/custom -> force isSyncServer=false + Supabase broadcast!
  if type(rawget(vm, "PlayAction")) == "function" then
    api.HookMethod(vm, "PlayAction", function(orig)
      origPlayAction = orig
      return function(actionId, isSyncServer, isNotCheck, ...)
        if isUnlockEnabled() and not isInCameraMode() then
          local id = tonumber(actionId)
          if id and id > 0 then
            if not isNaturallyOwned(id) then
              local res = orig(id, false, true, ...)
              local row = getEmoteRow(id)
              S.activeLocalEmoteId = id
              S.activeLocalEmoteType = 1
              S.activeLocalEmoteName = getEmoteName(id, row)
              S.activeLocalStartedAt = nowSec()
              S.activeLocalHeartbeatAt = S.activeLocalStartedAt
              publishEmoteState(id, 1, isLoopEmoteRow(row))
              return res
            else
              -- Real owned stock emote: clear any prior cloud-synced override so peers see real server anim
              clearLocalCloudBroadcast()
            end
          end
        end
        return orig(actionId, isSyncServer, isNotCheck, ...)
      end
    end)
  end

  -- 4. Intercept PlayEmote (facial expressions): unowned -> isSyncServer=false + Supabase broadcast!
  if type(rawget(vm, "PlayEmote")) == "function" then
    api.HookMethod(vm, "PlayEmote", function(orig)
      origPlayEmote = orig
      return function(cfgId, emoteId, isSyncServer, isNotCheck, ...)
        if isUnlockEnabled() and not isInCameraMode() then
          local id = tonumber(cfgId)
          if id and id > 0 then
            if not isNaturallyOwned(id) then
              local res = orig(cfgId, emoteId, false, true, ...)
              S.activeLocalEmoteId = id
              S.activeLocalEmoteType = 2
              S.activeLocalEmoteName = getEmoteName(id)
              S.activeLocalStartedAt = nowSec()
              S.activeLocalHeartbeatAt = S.activeLocalStartedAt
              publishEmoteState(id, 2, false)
              return res
            else
              clearLocalCloudBroadcast()
            end
          end
        end
        return orig(cfgId, emoteId, isSyncServer, isNotCheck, ...)
      end
    end)
  end

  -- 5. Intercept ExpressionSinglePlay (covers UI clicks that call upvalue playAction directly!)
  if type(rawget(vm, "ExpressionSinglePlay")) == "function" then
    api.HookMethod(vm, "ExpressionSinglePlay", function(orig)
      return function(modelData, ...)
        if isUnlockEnabled() and not isInCameraMode() then
          local curId = nil
          pcall(function()
            local ed = Z and Z.DataMgr and Z.DataMgr.Get("expression_data")
            if ed and type(ed.GetCurPlayingId) == "function" then
              curId = tonumber(ed:GetCurPlayingId())
            end
          end)
          if curId and curId > 0 then
            if not isNaturallyOwned(curId) then
              playClientSideEmote(curId, true)
              return true
            else
              clearLocalCloudBroadcast()
            end
          end
        end
        return orig(modelData, ...)
      end
    end)
  end

  -- 6. Clear cloud broadcast on StopAction
  if type(rawget(vm, "StopAction")) == "function" then
    api.HookMethod(vm, "StopAction", function(orig)
      return function(...)
        clearLocalCloudBroadcast()
        return orig(...)
      end
    end)
  end

  return true
end

-- ---------------------------------------------------------------------------
-- Emote Catalog & Floating Quick-Picker Window (Alt+E)
-- ---------------------------------------------------------------------------

local function buildCatalog(refresh)
  if cachedCatalog and not refresh then return cachedCatalog end
  local items = {}
  pcall(function()
    local mgr = Z and Z.TableMgr and Z.TableMgr.GetTable("EmoteTableMgr")
    local datas = mgr and mgr.GetDatas and mgr.GetDatas() or nil
    if type(datas) ~= "table" then return end
    for key, row in pairs(datas) do
      local id = tonumber(row and row.Id or key)
      if id and id > 0 then
        local name = getEmoteName(id, row)
        local et = tonumber(row.EmoteType) or 1
        local isCustom = isCustomEmoteId(id)
        local isFace = isFaceEmoteRow(row)
        local tag = isCustom and "Custom"
          or isFace and "Face"
          or (et == 2 and "Dance")
          or (et == 3 and "Duo")
          or "Action"
        items[#items + 1] = {
          id = id,
          name = name,
          emoteType = et,
          isCustom = isCustom,
          isFace = isFace,
          tag = tag,
          search = (name .. " " .. tostring(id) .. " " .. tag):lower(),
        }
      end
    end
  end)
  table.sort(items, function(a, b)
    if a.isCustom ~= b.isCustom then return a.isCustom end
    if a.name ~= b.name then return a.name < b.name end
    return a.id < b.id
  end)
  cachedCatalog = items
  return items
end

local PICKER_TABS = {
  { id = "all",    label = "All" },
  { id = "custom", label = "Custom" },
  { id = "loop",   label = "Dances" },
  { id = "action", label = "Actions" },
  { id = "duo",    label = "Duo" },
  { id = "face",   label = "Faces" },
}

local function paintPickerWindow(W, root, x, y, w, h)
  local draw = W.draw
  local left = draw.Api().left
  local center = draw.Api().center
  local C_CARD   = draw.Color(0.094, 0.106, 0.135, 0.98)
  local C_BORDER = draw.Color(0.195, 0.220, 0.280, 1.00)
  local C_ACCENT = draw.Color(0.920, 0.720, 0.280, 1.00)
  local C_TEAL   = draw.Color(0.120, 0.560, 0.440, 1.00)
  local C_RED    = draw.Color(0.560, 0.200, 0.220, 1.00)
  local C_TEXT   = draw.Color(0.955, 0.965, 0.985, 1.00)
  local C_MUTED  = draw.Color(0.620, 0.665, 0.750, 1.00)
  local C_OK     = draw.Color(0.350, 0.920, 0.680, 1.00)

  local unlockOn = isUnlockEnabled()
  local syncOn = isSyncEnabled()

  -- Top status & quick toggles
  draw.Box(root, x, y, w, 66, C_BORDER)
  draw.Box(root, x + 1, y + 1, w - 2, 64, C_CARD)
  draw.Box(root, x + 1, y + 1, 3, 64, syncOn and C_TEAL or C_ACCENT)

  local statusLine = (S.activeLocalEmoteName and ("Playing: " .. S.activeLocalEmoteName) or "Idle · Pick any emote below")
    .. "   ·   Supabase: " .. tostring(S.syncStateText or "Ready")
  draw.Text(root, x + 12, y + 6, w - 24, 20, statusLine, 12, S.lastSyncError and C_RED or C_OK, left)

  draw.Button(root, x + 12, y + 32, 168, 26, unlockOn and "Wheel Unlock: ON" or "Wheel Unlock: OFF", function()
    api.SetConfig("unlock_outside_camera", not unlockOn)
    W:Render()
  end, { size = 11, selected = unlockOn })

  draw.Button(root, x + 186, y + 32, 168, 26, syncOn and "Supabase Sync: ON" or "Supabase Sync: OFF", function()
    api.SetConfig("sync_enabled", not syncOn)
    if not syncOn then pollPeers(true) end
    W:Render()
  end, { size = 11, selected = syncOn })

  draw.Button(root, x + 360, y + 32, 92, 26, "Sync Now", function()
    pollPeers(true)
    W:Render()
  end, { size = 11 })

  draw.Button(root, x + w - 104, y + 32, 92, 26, "Stop", function()
    stopLocalEmote()
    W:Render()
  end, { size = 11, textColor = C_RED })

  -- Search + Category tabs
  local sy = y + 74
  draw.Input(root, x, sy, w, 28, S.search or "", "Search all emotes, dances, faces, or ID (e.g. 99003)...", function(val)
    val = tostring(val or "")
    if val ~= S.search then S.search = val; S.page = 1; W:Render() end
  end)

  local ty = sy + 34
  local tw = math.floor((w + 4) / #PICKER_TABS)
  for i, t in ipairs(PICKER_TABS) do
    local bx = x + (i - 1) * tw
    local bw = (i == #PICKER_TABS) and (x + w - bx) or (tw - 4)
    draw.Button(root, bx, ty, bw, 26, t.label, function()
      S.tab = t.id
      S.page = 1
      W:Render()
    end, { size = 11, selected = (S.tab == t.id) })
  end

  -- Filtered catalog grid
  local catalog = buildCatalog(false)
  local q = tostring(S.search or ""):lower():match("^%s*(.-)%s*$")
  local filtered = {}
  for _, item in ipairs(catalog) do
    local okTab = (S.tab == "all")
      or (S.tab == "custom" and item.isCustom)
      or (S.tab == "loop" and (item.emoteType == 2 and not item.isCustom))
      or (S.tab == "action" and ((item.emoteType == 1 or item.emoteType == 5) and not item.isCustom))
      or (S.tab == "duo" and item.emoteType == 3)
      or (S.tab == "face" and item.isFace)
    if okTab and (q == "" or item.search:find(q, 1, true)) then
      filtered[#filtered + 1] = item
    end
  end

  local gridY = ty + 34
  local footY = y + h - 30
  local rowH = 38
  local rows = math.max(2, math.floor((footY - 6 - gridY) / rowH))
  local perPage = rows * 2
  local pages = math.max(1, math.ceil(#filtered / perPage))
  S.page = math.max(1, math.min(pages, S.page or 1))
  local first = (S.page - 1) * perPage + 1
  local colW = math.floor((w - 8) / 2)

  if #filtered == 0 then
    draw.Text(root, x, gridY + 12, w, 28,
      S.tab == "custom" and "No custom emotes (99001+) installed yet. Add them in StarForge Studio or Plugins -> Download & Packs."
      or "No matching emotes.", 12, C_MUTED, left)
  else
    for i = first, math.min(#filtered, first + perPage - 1) do
      local item = filtered[i]
      local idx = i - first
      local bx = x + (idx % 2) * (colW + 8)
      local by = gridY + math.floor(idx / 2) * rowH
      local isActive = S.activeLocalEmoteId == item.id
      draw.Box(root, bx, by, colW, 34, C_CARD)
      if item.isCustom or isActive then
        draw.Box(root, bx, by, 3, 34, isActive and C_OK or C_ACCENT)
      end
      draw.Text(root, bx + 10, by, colW - 72, 34,
        item.name .. "  ·  " .. item.tag, 12, isActive and C_OK or C_TEXT, left)
      draw.Button(root, bx + colW - 58, by + 3, 54, 28, "Play", function()
        local ok, msg = playClientSideEmote(item.id, true)
        if not ok and api then api.Toast(msg) end
        W:Render()
      end, { size = 11, selected = isActive })
    end
  end

  -- Footer pager
  draw.Text(root, x, footY, w - 190, 26,
    string.format("%d emotes · %d synced peer%s · Alt+E", #filtered, S.lastPeerCount, S.lastPeerCount == 1 and "" or "s"),
    11, C_MUTED, left)
  if pages > 1 then
    draw.Button(root, x + w - 184, footY, 56, 26, "Prev", function() S.page = S.page - 1; W:Render() end, { size = 11, disabled = S.page <= 1 })
    draw.Text(root, x + w - 124, footY, 64, 26, S.page .. " / " .. pages, 11, C_MUTED, center)
    draw.Button(root, x + w - 56, footY, 56, 26, "Next", function() S.page = S.page + 1; W:Render() end, { size = 11, disabled = S.page >= pages })
  end
end

local function togglePickerWindow()
  if not uiWindow then
    return "Floating window UI unavailable"
  end
  if not pickerWin then
    pickerWin = uiWindow.Create({
      id = "starforge_emote_sync_picker",
      title = "All-Emote Unlocker & Supabase Sync",
      width = 660,
      height = 500,
      render = paintPickerWindow,
    })
  end
  if pickerWin.visible then
    pickerWin:Close()
    return "Closed Emote Picker"
  else
    buildCatalog(true)
    pickerWin:Open()
    return "Opened All-Emote Picker (Alt+E)"
  end
end

-- ---------------------------------------------------------------------------
-- Plugin Lifecycle
-- ---------------------------------------------------------------------------

function Plugin.OnLoad(a)
  api = a
  installExpressionVmHooks()

  -- Expose bridge so F1 -> Wardrobe -> Emotes also broadcasts to Supabase automatically!
  rawset(_G, "__STARFORGE_EMOTE_SYNC", {
    PlayClientSide = playClientSideEmote,
    StopLocal = stopLocalEmote,
    PublishEmote = publishEmoteState,
    ClearBroadcast = clearLocalCloudBroadcast,
    PollPeers = pollPeers,
    IsActive = function() return true end,
    IsUnlockEnabled = isUnlockEnabled,
    IsSyncEnabled = isSyncEnabled,
  })

  -- Alt+E hotkey for floating quick picker (never conflicts with gameplay movement)
  pcall(function()
    local kb = require("ext.utils.keyboard")
    local kcE = kb.KeyCode and kb.KeyCode.E
    local kcLAlt = kb.KeyCode and kb.KeyCode.LeftAlt
    local kcRAlt = kb.KeyCode and kb.KeyCode.RightAlt
    if kcE and kcLAlt and UpdateBeat then
      keyListener = UpdateBeat:CreateListener(function()
        if (kb.GetKey(kcLAlt) or (kcRAlt and kb.GetKey(kcRAlt))) and kb.GetKeyDown(kcE) then
          pcall(togglePickerWindow)
        end
      end, nil)
      UpdateBeat:AddListener(keyListener)
    end
  end)

  -- 0.5s lightweight watcher: detects emote stop/movement, scene change, heartbeat, & peer poll cadence
  api.Every(0.5, function()
    if not api.IsWorldReady() then return end
    local now = nowSec()

    -- Scene change detection -> clear stale peers & active emote cleanly
    local sid = getCurrentSceneId()
    if S.lastSceneId ~= 0 and sid ~= 0 and sid ~= S.lastSceneId then
      S.appliedPeers = {}
      S.lastPeerCount = 0
      if S.activeLocalEmoteId ~= nil then
        clearLocalCloudBroadcast()
      end
    end
    if sid ~= 0 then S.lastSceneId = sid end

    -- Detect when player walks away / cancels a local client-side emote
    if S.activeLocalEmoteId ~= nil and S.activeLocalEmoteType == 1 and (now - S.activeLocalStartedAt) > 1.8 then
      local curAction = nil
      pcall(function()
        local mdl = getPlayerModel()
        if mdl and type(mdl.GetLuaAttrActionInfoActionId) == "function" then
          curAction = math.floor(tonumber(mdl:GetLuaAttrActionInfoActionId()) or 0)
        end
      end)
      if curAction ~= nil and curAction ~= S.activeLocalEmoteId then
        clearLocalCloudBroadcast()
      elseif (now - S.activeLocalHeartbeatAt) >= 60.0 then
        -- Keep long dance loops alive in Supabase's active window
        S.activeLocalHeartbeatAt = now
        local row = getEmoteRow(S.activeLocalEmoteId)
        publishEmoteState(S.activeLocalEmoteId, S.activeLocalEmoteType, isLoopEmoteRow(row))
      end
    end

    -- Periodic non-blocking Supabase peer poll
    local interval = math.max(1.5, tonumber(api.GetConfig("poll_interval_sec", 2.5)) or 2.5)
    if (now - lastPollAt) >= interval then
      pollPeers(false)
    end
  end)

  api.RegisterAction("Open All-Emote Picker (Alt+E)", function()
    return togglePickerWindow()
  end, "emote_sync.picker")

  api.RegisterAction("Toggle Out-of-Camera Wheel Unlock", function()
    local nextVal = not isUnlockEnabled()
    api.SetConfig("unlock_outside_camera", nextVal)
    return "Out-of-Camera Emote Wheel Unlock: " .. (nextVal and "ON" or "OFF")
  end, "emote_sync.toggle_unlock")

  api.RegisterAction("Toggle Supabase Peer Sync", function()
    local nextVal = not isSyncEnabled()
    api.SetConfig("sync_enabled", nextVal)
    if nextVal then pollPeers(true) else clearLocalCloudBroadcast() end
    return "Supabase Emote Sync: " .. (nextVal and "ON" or "OFF")
  end, "emote_sync.toggle_sync")

  api.RegisterAction("Sync Nearby Peers Now", function()
    pollPeers(true)
    return "Polling Supabase for nearby peers in scene #" .. tostring(getCurrentSceneId())
  end, "emote_sync.poll_now")

  api.RegisterAction("Stop Active Local Emote", function()
    local _, msg = stopLocalEmote()
    return msg
  end, "emote_sync.stop")

  api.SetStatusProvider(function()
    local unlockStr = isUnlockEnabled() and "Unlock ON" or "Unlock OFF"
    local syncStr = isSyncEnabled() and ("Supabase ON · " .. tostring(S.syncStateText)) or "Supabase OFF"
    local playing = S.activeLocalEmoteName and (" · Playing: " .. S.activeLocalEmoteName) or ""
    return unlockStr .. "  ·  " .. syncStr .. playing
  end)

  api.Log("All-Emote Unlocker & Supabase Cloud Sync v1.0.0 loaded (Alt+E)")
end

function Plugin.OnUnload()
  if keyListener and UpdateBeat then
    pcall(UpdateBeat.RemoveListener, UpdateBeat, keyListener)
    keyListener = nil
  end
  for entry in pairs(activeWebReqs) do
    if entry.listener and UpdateBeat then
      pcall(UpdateBeat.RemoveListener, UpdateBeat, entry.listener)
    end
    if entry.req and UWR.mDispose then
      pcall(function() UWR.mDispose:Call(entry.req) end)
    end
    activeWebReqs[entry] = nil
  end
  if pickerWin then
    pcall(function() pickerWin:Close() end)
    pickerWin = nil
  end
  if rawget(_G, "__STARFORGE_EMOTE_SYNC") ~= nil then
    rawset(_G, "__STARFORGE_EMOTE_SYNC", nil)
  end
  inFlightPublish = false
  inFlightPoll = false
  pendingPublish = nil
end

return Plugin
