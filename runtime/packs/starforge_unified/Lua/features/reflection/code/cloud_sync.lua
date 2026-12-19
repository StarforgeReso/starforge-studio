-- StarForge Cloud Sync — Pure-Lua Fallback Client (Zero Memory Touch)
-- Talks to localhost `sync_sidecar.py` (127.0.0.1:17421) over LuaSocket to:
--   1. Publish local player's custom outfit (7099001+), 10-slot dyes, and standalone custom emote (99001+)
--   2. Fetch nearby modded peers in the current scene and render their custom outfits/dyes/emotes via ZModel/ZAnimActionPlayMgr

local M = {}

M.HOST = "127.0.0.1"
M.PORT = 17421
M.ENABLED = true
M.REGION = "global"
M._applied = {}
M._lastPoll = 0
M._pollInterval = 2.0

local function try_require(name)
  local ok, mod = pcall(require, name)
  return ok and mod or nil
end

local socket = try_require("socket")
local cjson = try_require("cjson")

local function http_request(method, path, body_str)
  if not socket or not socket.tcp then return nil, "luasocket_unavailable" end
  local tcp = socket.tcp()
  if not tcp then return nil, "tcp_create_failed" end
  tcp:settimeout(0.35)
  local ok, err = tcp:connect(M.HOST, M.PORT)
  if not ok then
    pcall(function() tcp:close() end)
    return nil, err
  end
  local payload = body_str or ""
  local req = table.concat({
    method .. " " .. path .. " HTTP/1.1",
    "Host: " .. M.HOST .. ":" .. tostring(M.PORT),
    "Connection: close",
    "Content-Type: application/json",
    "Content-Length: " .. tostring(#payload),
    "",
    payload,
  }, "\r\n")
  tcp:send(req)
  local chunks = {}
  while true do
    local data, rerr, partial = tcp:receive("*a")
    if data and #data > 0 then chunks[#chunks + 1] = data end
    if partial and #partial > 0 then chunks[#chunks + 1] = partial end
    if not data then break end
  end
  pcall(function() tcp:close() end)
  local raw = table.concat(chunks)
  local sep = raw:find("\r\n\r\n", 1, true)
  if not sep then return nil, "bad_http_response" end
  local body = raw:sub(sep + 4)
  if cjson and cjson.decode then
    local dok, decoded = pcall(cjson.decode, body)
    if dok then return decoded end
  end
  return body
end

function M.GetLocalPlayerUid()
  local ok, uid = pcall(function() return Z and Z.EntityMgr and Z.EntityMgr.PlayerUuid end)
  if ok and uid then return tonumber(tostring(uid)) or 0 end
  return 0
end

function M.GetCurrentSceneId()
  local ok, sid = pcall(function()
    if Z and Z.StageMgr and Z.StageMgr.GetCurrentSceneId then
      return Z.StageMgr.GetCurrentSceneId()
    end
    return 0
  end)
  return (ok and tonumber(sid)) or 0
end

function M.PlayLocalCustomEmote(action_id)
  action_id = tonumber(action_id)
  if not action_id or action_id < 99001 then return false end
  local ok = pcall(function()
    local ent = Z and Z.EntityMgr and Z.EntityMgr.PlayerEnt
    local model = ent and ent.Model
    if model and Z.ZAnimActionPlayMgr then
      Z.ZAnimActionPlayMgr:PlayAction(model, action_id, false, 0, -1, true, 0, false, true, 0, 0)
    end
  end)
  if ok then
    M.PublishLocalState({ active_emote_id = action_id, emote_loop = true })
  end
  return ok
end

function M.PublishLocalState(opts)
  if not M.ENABLED or not (cjson and cjson.encode) then return false end
  opts = opts or {}
  local uid = M.GetLocalPlayerUid()
  if uid <= 0 then return false end
  local payload = {
    player_uid = uid,
    region = M.REGION,
    scene_id = M.GetCurrentSceneId(),
    outfit_fashion_id = opts.outfit_fashion_id,
    outfit_dyes = opts.outfit_dyes or {},
    active_emote_id = opts.active_emote_id,
    emote_loop = opts.emote_loop ~= false,
    client_version = "1.0.0-lua",
  }
  local res = http_request("POST", "/sync/publish", cjson.encode(payload))
  return type(res) == "table" and res.ok == true
end

function M.ApplyPeerState(peer)
  if type(peer) ~= "table" then return false end
  local uid = tonumber(peer.player_uid)
  if not uid or uid <= 0 then return false end
  local fp = tostring(peer.outfit_fashion_id or "") .. "|" .. tostring(peer.active_emote_id or "") .. "|" .. tostring(peer.emote_started_at or "")
  if M._applied[uid] == fp then return true end

  local ok = pcall(function()
    if not (Z and Z.EntityMgr) then return end
    local ent = Z.EntityMgr:GetEntity(uid)
    local model = ent and ent.Model
    if not model then return end

    local fid = tonumber(peer.outfit_fashion_id)
    if fid and fid >= 7099001 and _G.StarForgeApplyOutfitToModel then
      pcall(_G.StarForgeApplyOutfitToModel, model, fid)
    end
    if type(peer.outfit_dyes) == "table" and _G.StarForgeApplyDyesToModel then
      pcall(_G.StarForgeApplyDyesToModel, model, peer.outfit_dyes)
    end
    local aid = tonumber(peer.active_emote_id)
    if aid and aid >= 99001 and Z.ZAnimActionPlayMgr then
      Z.ZAnimActionPlayMgr:PlayAction(model, aid, false, 0, -1, true, 0, false, true, 0, 0)
    end
  end)
  if ok then M._applied[uid] = fp end
  return ok
end

function M.PollPeers()
  if not M.ENABLED then return 0 end
  local uid = M.GetLocalPlayerUid()
  local sid = M.GetCurrentSceneId()
  local res = http_request("GET", string.format("/sync/peers?region=%s&scene_id=%d&exclude_uid=%d", M.REGION, sid, uid))
  if type(res) ~= "table" or type(res.peers) ~= "table" then return 0 end
  local count = 0
  for _, peer in ipairs(res.peers) do
    if M.ApplyPeerState(peer) then count = count + 1 end
  end
  return count
end

function M.CheckCatalogStatus()
  return http_request("GET", "/catalog/status")
end

function M.Tick(now_sec)
  if not M.ENABLED then return end
  now_sec = now_sec or os.clock()
  if (now_sec - M._lastPoll) < M._pollInterval then return end
  M._lastPoll = now_sec
  pcall(M.PollPeers)
end

return M
