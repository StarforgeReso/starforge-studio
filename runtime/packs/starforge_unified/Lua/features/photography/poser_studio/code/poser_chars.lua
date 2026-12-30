-- Saved characters: keep how a character looks (clothes, hair, body, colours)
-- in a file and bring it back in photo mode later, even if the player it came
-- from isn't around.
--
-- A spawned character is a plain client-side model put into photo mode's own
-- member list (camerasys_member_data.MemberListData), so posing, emotes, the
-- timeline and the rest treat it like any other. It is NOT added to
-- MemberCharIdList: that list is remembered between photo sessions and looked
-- up on the server, and our ids are made up. Nothing is sent anywhere.

local cjson = require 'cjson'
local plog = require 'ext.camera.poser_log'
local Attr = require 'ext.camera.serialization_model_attr'

local M = {}
M.VERSION = 1
M.KEY_BASE = -1000        -- member ids: below 0, so never a real player's (-1 is the game's own)
M.PER_CHAR = 100          -- copies of one saved character
M.LOAD_TIMEOUT = 20
M.SETTLE = 0.3            -- seconds between loaded and joining the list (idle starts)
M.NPC_BASE = -100000000   -- member ids of spawned NPCs and monsters

-- pieces the older list in serialization_model_attr doesn't have; saved when
-- they are text or whole numbers
M.EXTRA = {
  "EModelHairCombineType", "EModelCMountHeadWear", "EModelCMountHeadWear2", "EModelCMountHeadWear2WearData", "EModelCMountFaceWear", "EModelCMountMouthWear", "EModelCMountArmBand",
  "EModelCMountBackWearData", "EModelCMountFaceWearWearData", "EModelCMountHeadWearWearData", "EModelCMountMouthWearWearData",
  "EModelCMountTailWearData", "EModelClothesWearData", "EModelSuitWearData", "EModelHeadEarsWearData",
  "EModelGlovesWearData", "EModelPantsWearData", "EModelShoesWearData", "EModelNeckWearData", "EModelRingWearData",
  "EModelHalfSuitWearData", "EModelSimpleSuitWearData", "EModelHeadwearEffect", "EModelHeadwear2Effect",
  "EModelAnimHeadBasePrefix", "EModelAnimHeadBrowPrefix", "EModelAnimHeadEyePrefix", "EModelAnimHeadMouthPrefix", "EModelAnimEmoPrefix",
}
-- belongs to the moment, not to the look (posing switches IK off)
M.SKIP = {"EModelAnimIKClose", "EModelAnimIKType"}

-- (older Lua has one number type: nothing to convert there)
local mtype = math.type or function(v) return type(v) == "number" and (v % 1 == 0 and "integer" or "float") or nil end
local mint = math.tointeger or function(v) return v % 1 == 0 and v or nil end

local function data() return Z.DataMgr.Get("camerasys_member_data") end
local function isint(v) return mtype(v) == "integer" end

-- text keys only, plain values only: JSON can hold it whatever the key gaps
function M.Plain(v, depth)
  depth = depth or 0
  local t = type(v)
  if t == "number" or t == "string" or t == "boolean" then return v end
  if t ~= "table" or depth > 12 then return nil end
  local n, count = #v, 0
  for _ in pairs(v) do count = count + 1 end
  local out = {}
  if n > 0 and n == count then
    for i = 1, n do out[i] = M.Plain(v[i], depth + 1) end
    if #out == n then return out end
    out = {}
  end
  for k, x in pairs(v) do
    if type(k) == "string" or type(k) == "number" then out[tostring(k)] = M.Plain(x, depth + 1) end
  end
  return out
end

local function toInt(v) return type(v) == "number" and (mint(v) or v) or v end
local function ints(v)
  if type(v) == "table" then local o = {} for k, x in pairs(v) do o[k] = ints(x) end return o end
  return toInt(v)
end
local function numKeys(t)
  if type(t) ~= "table" then return t end
  local o = {}
  for k, v in pairs(t) do o[toInt(tonumber(k)) or k] = v end
  return o
end
-- face data back from JSON
function M.Face(f)
  if type(f) ~= "table" then return nil end
  f = ints(f)
  f.faceInfo, f.colorInfo = numKeys(f.faceInfo) or {}, numKeys(f.colorInfo) or {}
  return f
end
local function wears(list)
  if type(list) ~= "table" then return nil end
  for _, w in ipairs(list) do w.FashionID = toInt(w.FashionID); w.SlotID = toInt(w.SlotID) end
  return list
end

------------------------------------------------------------------------------
-- reading and writing a look
------------------------------------------------------------------------------

local function skipSet()
  local s = {}
  for _, n in ipairs(M.SKIP) do
    local ok, id = pcall(function() return Z.ModelAttr[n] end)
    if ok and id ~= nil then s[id] = true end
  end
  return s
end

local function extraId(name)
  local ok, id = pcall(function() return Z.ModelAttr[name] end)
  return ok and id or nil
end

function M.ReadLook(model)
  local skip = skipSet()
  local look = {attrs = {}, floats = {}, extra = {}}
  local failed = 0
  for _, info in pairs((type(Attr) == "table" and Attr.List) or {}) do
    local id = info[1]
    if id ~= nil and not skip[id] then
      local ok, v = pcall(function()
        local a = model:GetLuaAttr(id)
        if a == nil then return nil end
        return info[2](a)
      end)
      if not ok then failed = failed + 1
      elseif v ~= nil then
        look.attrs[tostring(id)] = v
        if mtype(v) == "float" then look.floats[tostring(id)] = true end
      end
    end
  end
  for _, name in ipairs(M.EXTRA) do
    local id = extraId(name)
    if id ~= nil then
      local ok, v = pcall(function() return model:GetLuaAttr(id).Value end)
      if ok and (type(v) == "string" or isint(v)) then look.extra[name] = v end
    end
  end
  return look, failed
end

-- an empty wear list would undress the model (other members' models don't
-- carry theirs, so it's saved empty); the parts below say what is worn
local WEAR = {EWearEquip = true, EWearFashion = true}
local function emptyWear(id, v)
  if type(v) ~= "table" or next(v) ~= nil then return false end
  for name in pairs(WEAR) do
    local ok, w = pcall(function() return Z.LocalAttr[name] end)
    if ok and w ~= nil and w == id then return true end
  end
  return false
end

-- Attr.List in its own order (it may have gaps)
local function inOrder()
  local list = type(Attr) == "table" and Attr.List or nil
  if type(list) ~= "table" then return {} end
  local keys, out = {}, {}
  for k in pairs(list) do keys[#keys + 1] = k end
  table.sort(keys)
  for i, k in ipairs(keys) do out[i] = list[k] end
  return out
end

-- the named parts (clothes, hair...) that aren't on the model as saved
function M.Missing(model, look)
  local out = {}
  if type(look) ~= "table" or type(look.attrs) ~= "table" or next(look.attrs) == nil then return out end
  for _, info in ipairs(inOrder()) do
    local id = info[1]
    local v = id ~= nil and look.attrs[tostring(id)]
    if type(v) == "string" then
      local ok, have = pcall(function() return model:GetLuaAttr(id).Value end)
      if ok and (have or "") ~= v then out[#out + 1] = tostring(id) end
    end
  end
  return out
end

function M.WriteLook(model, look)
  if type(look) ~= "table" then return 0, nil end
  local hasAttrs = type(look.attrs) == "table" and next(look.attrs) ~= nil
  local hasExtra = type(look.extra) == "table" and next(look.extra) ~= nil
  if not hasAttrs and not hasExtra then return 0, nil end
  local skip = skipSet()
  local failed, first = 0, nil
  local function try(id, f)
    local ok, err = pcall(f)
    if not ok then failed = failed + 1; first = first or (tostring(id) .. ": " .. tostring(err)) end
  end
  if hasAttrs then
    for _, info in ipairs(inOrder()) do
      local id = info[1]
      local v
      if id ~= nil and not skip[id] then v = look.attrs[tostring(id)] end
      if emptyWear(id, v) then v = nil end
      if v ~= nil then
        if type(v) == "number" then
          if look.floats and look.floats[tostring(id)] then v = v + 0.0 else v = toInt(v) end
        elseif type(v) == "table" then
          if type(v[1]) == "table" and v[1].FashionID ~= nil then wears(v)
          elseif type(v[1]) == "number" then v = ints(v) end
        end
        try(id, function() info[3](model, id, v) end)
      end
    end
  end
  if hasExtra then
    for name, v in pairs(look.extra) do
      local id = extraId(name)
      if id ~= nil then
        try(name, function()
          if type(v) == "number" then model:SetLuaIntAttr(id, toInt(v)) else model:SetLuaAttr(id, v) end
        end)
      end
    end
  end
  return failed, first
end

-- the player's own face data (other members already carry theirs)
local function ownFace()
  local ok, f = pcall(function()
    local attr = Z.EntityMgr.PlayerEnt:GetLuaAttr(Z.PbAttrEnum("AttrFaceData"))
    local msg = tolua.getmethod(attr:GetType(), "get_Value"):Call(attr)
    local ms = tolua.createinstance(typeof('System.IO.MemoryStream'))
    tolua.getmethod(typeof('Google.Protobuf.MessageExtensions'), 'WriteTo', typeof('Google.Protobuf.IMessage'), typeof('System.IO.Stream')):Call(msg, ms)
    local bytes = tolua.tolstring(tolua.getmethod(typeof('System.IO.MemoryStream'), 'ToArray'):Call(ms))
    return require("pb2").decode("zproto.FaceData", bytes)
  end)
  return ok and type(f) == "table" and f or nil
end

-- everything to save about a photo mode member
function M.Read(member)
  local model = member.baseData.model
  local rec = {version = M.VERSION}
  rec.modelId = model:GetLuaAttr(Z.ModelAttr.EModelID).Value
  local b = {}
  pcall(function() b = member.socialData.basicData or {} end)
  rec.name = b.name and tostring(b.name) or "Character"
  rec.gender, rec.bodySize = tonumber(b.gender), tonumber(b.bodySize)
  local failed
  rec.look, failed = M.ReadLook(model)
  if next(rec.look.attrs) == nil then error("nothing could be read from the model") end
  pcall(function()
    if member.baseData.originalFashionData ~= nil then
      rec.fashion = Attr.serialize_ZList_SingleWearData_impl(member.baseData.originalFashionData)
    end
  end)
  local orig = member.baseData.originalFaceData
  if orig == nil and member.baseData.isSelf then orig = ownFace() end
  rec.face = M.Plain(orig)
  rec.faceEdited = M.Plain(member.baseData.editedFaceData)
  plog.log("characters: read %s (model %s), %d parts unreadable", rec.name, tostring(rec.modelId), failed)
  return rec
end

------------------------------------------------------------------------------
-- files: <dir>/char_<id>.json and <dir>/index.json
------------------------------------------------------------------------------

local Chars = {}
Chars.__index = Chars

function M.New(dir)
  local self = setmetatable({dir = dir, live = {}}, Chars)
  self:LoadIndex()
  return self
end

local function readJson(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local txt = f:read("*a"); f:close()
  local ok, d = pcall(cjson.decode, txt)
  if ok and type(d) == "table" then return d end
  return nil, "damaged"
end

local function writeFile(path, text)
  local f = io.open(path, "wb")
  if not f then return false end
  local ok = f:write(text)
  f:close()
  return ok ~= nil
end

function Chars:LoadIndex()
  local d, why = readJson(self.dir .. "/index.json")
  self.list, self.nextId = {}, 1
  if why then plog.log("characters: index.json is damaged, starting a new one (kept as index.bad.json)")
    local f = io.open(self.dir .. "/index.json", "rb")
    if f then local t = f:read("*a"); f:close(); writeFile(self.dir .. "/index.bad.json", t) end
  end
  for _, e in ipairs(d and type(d.list) == "table" and d.list or {}) do
    local id = toInt(tonumber(e.id))
    if isint(id) then
      self.list[#self.list + 1] = {id = id, name = tostring(e.name or ("Character " .. id))}
      self.nextId = math.max(self.nextId, id + 1)
    end
  end
  if d and tonumber(d.next) then self.nextId = math.max(self.nextId, toInt(math.floor(d.next))) end
  -- never reuse a file, even if the index was lost
  while true do
    local f = io.open(self:Path(self.nextId), "rb")
    if not f then break end
    f:close()
    self.nextId = self.nextId + 1
  end
end

function Chars:Path(id) return string.format("%s/char_%d.json", self.dir, id) end
function Chars:SaveIndex()
  return writeFile(self.dir .. "/index.json", cjson.encode({next = self.nextId, list = self.list}))
end
function Chars:Entry(id)
  for k, e in ipairs(self.list) do if e.id == id then return e, k end end
end

-- own: saving your own character (the public build saves only those; a save
-- says whose it is, and so does its index entry)
function Chars:Save(member)
  local own = false
  pcall(function() own = member.baseData.isSelf == true end)
  --@if RESTRICTED
  if not own then return nil, "Only your own character can be saved" end
  --@end
  local ok, rec = pcall(M.Read, member)
  if not ok then plog.log("characters: can't read: %s", tostring(rec)); return nil, "Couldn't read that character, see " .. plog.where end
  local used = {}
  for _, e in ipairs(self.list) do used[e.name] = true end
  local name, n = rec.name, 1
  while used[name] do n = n + 1; name = rec.name .. " " .. n end
  rec.name = name
  rec.own = own
  local okj, text = pcall(cjson.encode, rec)
  if not okj then plog.log("characters: can't encode: %s", tostring(text)); return nil, "Couldn't save that character, see " .. plog.where end
  local id = self.nextId
  if not writeFile(self:Path(id), text) then return nil, "Can't write to " .. self.dir end
  self.nextId = id + 1
  self.list[#self.list + 1] = {id = id, name = name, own = own}
  if not self:SaveIndex() then return nil, "Can't write to " .. self.dir end
  return self.list[#self.list]
end


-- off the list; the file stays
function Chars:Forget(id)
  local e, k = self:Entry(id)
  if not e then return end
  table.remove(self.list, k)
  self:SaveIndex()
  return e
end

------------------------------------------------------------------------------
-- the game's NPCs and monsters: one entry per model, sorted by name
------------------------------------------------------------------------------

M.TABLES = {npc = "NpcTableMgr", mob = "MonsterTableMgr"}
local catalogs = {}
local function named(v) return type(v) == "string" and v:match("%S") ~= nil end
function M.Catalog(kind)
  if catalogs[kind] then return catalogs[kind] end
  local byModel, order, failed = {}, {}, 0
  local ok, err = pcall(function()
    for tid, row in pairs(Z.TableMgr.GetTable(M.TABLES[kind]).GetDatas()) do
      local rok, mid, name = pcall(function() return row.ModelID, row.Name end)
      mid = rok and toInt(tonumber(mid)) or nil
      if not rok then failed = failed + 1
      elseif mid and mid > 0 then
        local e = byModel[mid]
        if not e then
          e = {kind = kind, tid = toInt(tonumber(tid)), modelId = mid}
          byModel[mid] = e
          order[#order + 1] = e
        end
        -- several rows can use one model: the first with a name names it
        if not e.name and named(name) then e.name, e.tid = name, toInt(tonumber(tid)) end
      end
    end
  end)
  if not ok then plog.log("characters: %s list: %s", kind, tostring(err)); return {} end
  -- no name in any row: one from a named model on the same prefab, else the
  -- model's own description (the designers' note, often Chinese)
  local mt
  pcall(function() mt = Z.TableMgr.GetTable("ModelTableMgr") end)
  local function model(mid)
    local r
    if mt then pcall(function() r = mt.GetRow(mid, true) end) end
    return r
  end
  local byPrefab = {}
  if mt then
    for _, e in ipairs(order) do
      if e.name then
        local r = model(e.modelId)
        local pf = r and toInt(tonumber(r.ModelPrefabID))
        if pf and not byPrefab[pf] then byPrefab[pf] = e.name end
      end
    end
  end
  local fromPrefab, fromDesc = 0, 0
  for _, e in ipairs(order) do
    if not e.name then
      local r = model(e.modelId)
      local pf, desc
      if r then pcall(function() pf, desc = toInt(tonumber(r.ModelPrefabID)), r.ModelDesc end) end
      if pf and byPrefab[pf] then e.name = byPrefab[pf]; fromPrefab = fromPrefab + 1
      elseif named(desc) then e.name, e.desc = desc, true; fromDesc = fromDesc + 1
      else e.name = "#" .. tostring(e.modelId) end
    end
    e.low = e.name:lower()
  end
  table.sort(order, function(a, b)
    if (a.desc or false) ~= (b.desc or false) then return not a.desc end
    if a.low ~= b.low then return a.low < b.low end
    return a.modelId < b.modelId
  end)
  plog.log("characters: %d %s models (%d named from the same prefab, %d by description, %d rows unreadable)",
    #order, kind, fromPrefab, fromDesc, failed)
  catalogs[kind] = order
  return order
end

-- entries whose name has every word of the query
function M.Filter(list, query)
  local words = {}
  for w in (query or ""):lower():gmatch("%S+") do words[#words + 1] = w end
  if #words == 0 then return list end
  local out = {}
  for _, e in ipairs(list) do
    local hit = true
    for _, w in ipairs(words) do
      if not e.low:find(w, 1, true) and tostring(e.modelId) ~= w then hit = false; break end
    end
    if hit then out[#out + 1] = e end
  end
  return out
end

------------------------------------------------------------------------------
-- spawning
------------------------------------------------------------------------------

local function v3(p) return Vector3.New(p.x, p.y, p.z) end
local function q4(q) return Quaternion.New(q.x, q.y, q.z, q.w) end
local function place(model, rec)
  model:SetAttrGoPosition(v3(rec.pos))
  model:SetAttrGoRotation(q4(rec.rot))
end
local function idle(model)
  pcall(function() model:SetLuaAnimBase(Z.AnimBaseData.Rent(Panda.ZAnim.EAnimBase.EIdle)) end)
end
local function refreshList()
  pcall(function() Z.EventMgr:Dispatch(Z.ConstValue.CameraMember.CameraMemberListUpdate) end)
end
local function recycle(model, photo)
  local ok, err = pcall(function()
    if photo then Z.ZAnimActionPlayMgr:RecyclePhotoModel(model) else Z.ModelManager:RecycleModelByLua(model) end
  end)
  if not ok then plog.log("characters: release failed: %s", tostring(err)) end
end

function Chars:Key(id)
  for n = 0, M.PER_CHAR - 1 do
    local key = M.KEY_BASE - id * M.PER_CHAR - n
    if not self.live[key] and data().MemberListData[key] == nil then return key end
  end
end

-- pos/rot in the world; key only to bring a particular one back
function Chars:Spawn(id, pos, rot, key)
  local saved, why = readJson(self:Path(id))
  if not saved or type(saved.look) ~= "table" or type(saved.look.attrs) ~= "table" or not tonumber(saved.modelId) then
    return nil, why and "That character's file is damaged" or "That character's file is missing"
  end
  if key and (self.live[key] or data().MemberListData[key] ~= nil) then key = nil end
  key = key or self:Key(id)
  if not key then return nil, "Too many copies of that character" end
  local e = self:Entry(id)
  return self:Start({key = key, id = id, saved = saved, pos = pos, rot = rot, name = e and e.name or tostring(saved.name)})
end

-- an NPC or monster from the game's tables: just its model, as the game
-- dresses it. info = {kind = "npc" | "mob", tid = table id, modelId, name}
function Chars:SpawnModel(info, pos, rot, key)
  if not tonumber(info.modelId) then return nil, "No model for " .. tostring(info.name) end
  if key and (self.live[key] or data().MemberListData[key] ~= nil) then key = nil end
  if not key then
    key = M.NPC_BASE
    while self.live[key] or data().MemberListData[key] ~= nil do key = key - 1 end
  end
  local saved = {modelId = toInt(info.modelId), name = info.name, look = {attrs = {}, floats = {}, extra = {}}}
  return self:Start({key = key, npc = {kind = info.kind, tid = info.tid, modelId = toInt(info.modelId), name = info.name},
    saved = saved, pos = pos, rot = rot, name = tostring(info.name)})
end

function Chars:Start(rec)
  local key, saved = rec.key, rec.saved
  self:Install()
  local ok, err = pcall(self.Generate, self, rec)
  if not ok then
    plog.log("characters: can't create %s (model %s): %s", rec.name, tostring(saved.modelId), tostring(err))
    return nil, "Couldn't create that character, see " .. plog.where
  end
  self.live[key] = rec
  return rec
end

-- Posing needs an ECS model. GenerateModelUI and the GenerateNormalModel...
-- functions make the other kind; GenerateModel takes the kind as an argument.
-- Ways to make one, tried in this order until one can be posed. Each returns
-- the model (or nil if it comes later) and true if it's a photo mode clone.
local makeFn, uiFn
M.WAYS = {
  {name = "ecs", make = function(rec, pre)
    if not makeFn then
      makeFn = tolua.getmethod(typeof('Panda.ZGame.ZModelManager'), 'GenerateModel', typeof('System.Int32'), typeof('System.Boolean'),
        typeof('Panda.ZGame.EModelCreator'), typeof('System.Action`1[Panda.ZGame.ZModel]'), typeof('Panda.ZGame.EModelLod'), typeof('System.Boolean'))
    end
    local ecs = System.Enum.ToObject(typeof('Panda.ZGame.EModelCreator'), 2)
    local lod0 = System.Enum.ToObject(typeof('Panda.ZGame.EModelLod'), 1)
    return makeFn:Call(Z.ModelManager, toInt(rec.saved.modelId), false, ecs, System.Action_Panda_ZGame_ZModel(pre), lod0, false)
  end},
  -- what photo mode does for other players; only a body of the same kind fits
  {name = "clone", make = function(rec, pre)
    if rec.npc then error("not a player character") end
    local ent = Z.EntityMgr.PlayerEnt
    if toInt(ent.Model:GetLuaAttr(Z.ModelAttr.EModelID).Value) ~= toInt(rec.saved.modelId) then error("your character has another body") end
    local model = Z.ZAnimActionPlayMgr:CloneModelForPhoto(ent)
    if model == nil then error("no clone") end
    rec.photo = model
    pre(model)
    return model
  end},
  {name = "ui", make = function(rec, pre, done, fail)
    if not uiFn then
      uiFn = tolua.getmethod(typeof('Panda.ZGame.ZModelManager'), 'GenerateModelUI', typeof('System.Int32'), typeof('System.Int32'),
        typeof('System.Boolean'), typeof('System.Action`1[Panda.ZGame.ZModel]'), typeof('System.Action`1[Panda.ZGame.ZModel]'),
        typeof('System.Action`1[System.Exception]'), typeof('System.Boolean'))
    end
    return uiFn:Call(Z.ModelManager, toInt(rec.saved.modelId), 0, false, System.Action_Panda_ZGame_ZModel(pre),
      System.Action_Panda_ZGame_ZModel(done), System.Action_System_Exception(fail), false)
  end},
}
-- UI models skip the normal animation set; ours needs it for idle and emotes
function M.UseAnims(model)
  pcall(function()
    if not ignoreFn then ignoreFn = tolua.getmethod(typeof('Panda.ZGame.EntityAttrExtensions')
, 'SetAttrIgnoreAnimTemplate', typeof(Panda.ZGame.ZModel), typeof('System.Boolean')) end
    ignoreFn:Call(model, false)
  end)
end
function M.Posable(model)
  local ok, r = pcall(function()
    local comp = tolua.getmethod(model:GetType(), 'get_ModelGoComp'):Call(model)
    return tolua.getmethod(comp:GetType(), 'get_EcsUID'):Call(comp) ~= nil
  end)
  return ok and r
end

function Chars:Generate(rec)
  rec.gen = (rec.gen or 0) + 1
  rec.model, rec.started, rec.loadedAt, rec.error, rec.attached = nil, nil, nil, nil, false
  local gen = rec.gen
  local function stale() return rec.dead or rec.gen ~= gen end
  local function pre(model)
    if model == nil then return end
    if stale() then return end
    rec.model = model
    local ok, err = pcall(function()
      M.UseAnims(model)
      place(model, rec)
      pcall(function() model:SetAttrGoLayer(Panda.Utility.ZLayerUtils.LAYER_CHARACTER) end)
      pcall(function()
        local L = Panda.ZGame.EShowLoadType
        model:SetLuaAttrModelShowLoadType(L.ENone, L.ENone, L.ENone, L.EAll)
      end)
      local failed, first = M.WriteLook(model, rec.saved.look)
      if failed > 0 then plog.log("characters: %s: %d parts not applied, first %s", rec.name, failed, tostring(first)) end
      idle(model)
    end)
    if not ok then plog.log("characters: %s: %s", rec.name, tostring(err)) end
  end
  local function done(model)
    if stale() and model ~= nil and rec.freed ~= model then recycle(model) end
  end
  local function fail(err)
    if not stale() then rec.error = tostring(err) end
  end
  rec.way = rec.way or M.firstWay or 1
  local last
  while M.WAYS[rec.way] do
    local way = M.WAYS[rec.way]
    local ok, model = pcall(way.make, rec, pre, done, fail)
    if ok then
      if rec.model == nil and model ~= nil then pre(model) end
      return
    end
    last = model
    plog.log("characters: %s: way '%s' doesn't work: %s", rec.name, way.name, tostring(model))
    if rec.model ~= nil then self:Discard(rec) end
    rec.way = rec.way + 1
  end
  error(last or "no way left to create it")
end

function Chars:Discard(rec)
  if rec.model ~= nil then rec.freed = rec.model; recycle(rec.model, rec.photo == rec.model); rec.model, rec.photo = nil, nil end
end

-- loaded: true when it can be posed (or nothing else is left to try), false
-- when it's being made again another way
function Chars:Check(rec)
  local kind = "?"
  pcall(function() kind = tostring(rec.model:GetType()) end)
  local way = M.WAYS[rec.way] or {}
  if M.Posable(rec.model) then
    M.firstWay = rec.way
    plog.log("characters: %s can be posed (way '%s', %s)", rec.name, tostring(way.name), kind)
    return true
  end
  local ecs = "?"
  pcall(function() ecs = tostring(Z.GameContext.UseECSModel) end)
  plog.log("characters: %s can't be posed (way '%s', %s, game uses ECS: %s)", rec.name, tostring(way.name), kind, ecs)
  if not M.WAYS[rec.way + 1] then return true end
  self:Discard(rec)
  rec.way = rec.way + 1
  self:Generate(rec)
  return false
end

local function social(rec)
  local s = rec.saved
  return {
    basicData = {charID = rec.key, name = rec.name, gender = toInt(s.gender) or 1, bodySize = toInt(s.bodySize) or 1,
      isNewbie = false, isBackflow = false},
    mentorType = 0,
  }
end

function Chars:Attach(rec)
  local d = data()
  -- loading may have put default clothes on: put the saved ones back
  local off = M.Missing(rec.model, rec.saved.look)
  if #off > 0 then
    M.WriteLook(rec.model, rec.saved.look)
    local still = M.Missing(rec.model, rec.saved.look)
    plog.log("characters: %s: %d parts changed while loading (%s), %d still differ", rec.name, #off, table.concat(off, ", "), #still)
  end
  local old = d.MemberListData[rec.key]
  local m = d:InitMemberData(rec.key, social(rec), false, rec.model)
  if old and old.lookAtData then m.lookAtData = old.lookAtData end
  local s = rec.saved
  pcall(function()
    local list = wears(s.fashion)
    if type(list) ~= "table" or #list == 0 then list = wears(s.look.attrs[tostring(Z.LocalAttr.EWearFashion)]) end
    if type(list) == "table" and #list > 0 then m.baseData.originalFashionData = Attr.deserialize_ZList_SingleWearData_impl(list) end
  end)
  m.baseData.originalFaceData = M.Face(s.face)
  m.baseData.editedFaceData = M.Face(s.faceEdited)
  place(rec.model, rec)
  d.MemberListData[rec.key] = m
  rec.attached = true
  refreshList()
end

-- returns a list of {rec, "ready" | error text}
function Chars:Tick(now)
  local out
  local function say(rec, what) out = out or {}; out[#out + 1] = {rec, what} end
  for _, rec in ipairs(self:Live()) do
    local key = rec.key
    if rec.attached then
      local m = data().MemberListData[key]
      if m == nil then
        -- removed with the game's own button: the model went with it
        rec.dead = true
        self.live[key] = nil
      elseif m.baseData.model == nil then
        -- the game's "refresh" button: make it again
        local ok, err = pcall(self.Generate, self, rec)
        if not ok then rec.dead = true; self.live[key] = nil; say(rec, tostring(err)) end
      else
        pcall(function()
          local p, r = rec.model:GetAttrGoPosition(), rec.model:GetAttrGoRotation()
          rec.pos = {x = p.x, y = p.y, z = p.z}
          rec.rot = {x = r.x, y = r.y, z = r.z, w = r.w}
        end)
      end
    else
      rec.started = rec.started or now
      local loaded = false
      pcall(function() loaded = rec.model ~= nil and rec.model.Loaded == true end)
      if loaded then rec.loadedAt = rec.loadedAt or now end
      if rec.loadedAt and now - rec.loadedAt >= M.SETTLE then
        local ok, err = pcall(self.Check, self, rec)
        local again = ok and err == false
        if ok and not again then ok, err = pcall(self.Attach, self, rec) end
        if again then -- wait for the new one
        elseif ok then say(rec, "ready")
        else plog.log("characters: %s can't join: %s", rec.name, tostring(err)); self:Drop(rec); say(rec, "failed") end
      elseif rec.error or (not rec.loadedAt and now - rec.started > M.LOAD_TIMEOUT) then
        plog.log("characters: %s didn't load: %s", rec.name, rec.error or "took too long")
        self:Drop(rec)
        say(rec, "failed")
      end
    end
  end
  return out
end

-- forget a spawned character and free its model (not the member list entry)
function Chars:Drop(rec)
  rec.dead = true
  self.live[rec.key] = nil
  local d = data().MemberListData[rec.key]
  if d and d.baseData then d.baseData.model = nil end
  if rec.model ~= nil then rec.freed = rec.model; recycle(rec.model, rec.photo == rec.model); rec.model, rec.photo = nil, nil end
end

function Chars:Remove(key)
  local rec = self.live[key]
  if not rec then return end
  self:Drop(rec)
  local d = data()
  if d.MemberListData[key] ~= nil then
    -- the game's own removal: list, selection, member panel
    local ok, err = pcall(function() Z.VMMgr.GetVM("camera_member"):RemoveMemberFromList(key) end)
    if not ok then
      plog.log("characters: remove: %s", tostring(err))
      d.MemberListData[key] = nil
      refreshList()
    end
  end
  return rec
end

function Chars:Clear()
  local keys = {}
  for k in pairs(self.live) do keys[#keys + 1] = k end
  for _, k in ipairs(keys) do self:Remove(k) end
end

-- spawned ones in a steady order
function Chars:Live()
  local out = {}
  for _, rec in pairs(self.live) do out[#out + 1] = rec end
  table.sort(out, function(a, b) return a.key > b.key end)
  return out
end

-- The game frees every member model as a clone of a player. Ours aren't: free
-- them the way they were made before it gets to them.
function Chars:Install()
  if self.hooked then return end
  local d = data()
  local me = self
  local undo = {}
  local function wrap(name, before)
    local raw, prev = rawget(d, name), d[name]
    if type(prev) ~= "function" then return end
    rawset(d, name, function(s, ...)
      pcall(before, ...)
      return prev(s, ...)
    end)
    undo[#undo + 1] = function() rawset(d, name, raw) end
  end
  wrap("ReleaseMemberModelByCharId", function(key)
    local rec = me.live[key]
    if not (rec and rec.attached) then return end
    local m = d.MemberListData[key]
    if m then m.baseData.model = nil end
    if rec.model ~= nil then rec.freed = rec.model; recycle(rec.model, rec.photo == rec.model); rec.model, rec.photo = nil, nil end
  end)
  wrap("ClearMemberModel", function()
    for _, rec in ipairs(me:Live()) do me:Drop(rec) end
  end)
  self.hooked = undo
end

function Chars:Uninstall()
  for _, f in ipairs(self.hooked or {}) do pcall(f) end
  self.hooked = nil
end

-- scene presets
function Chars:Serialize()
  local out = {}
  for _, rec in ipairs(self:Live()) do
    out[#out + 1] = {id = rec.id, key = rec.key, pos = rec.pos, rot = rec.rot, npc = rec.npc}
  end
  return out
end

function Chars:Deserialize(list)
  self:Clear()
  local missing, map = 0, {}   -- map: the key in the file -> the key now
  for _, c in ipairs(list) do
    local id, key = toInt(tonumber(c.id)), toInt(tonumber(c.key))
    local rec
    if type(c.npc) == "table" then
      rec = c.pos and c.rot and self:SpawnModel(c.npc, c.pos, c.rot, isint(key) and key <= M.NPC_BASE and key or nil)
    elseif isint(id) and c.pos and c.rot then
      rec = self:Spawn(id, c.pos, c.rot, isint(key) and key < M.KEY_BASE and key > M.NPC_BASE and key or nil)
    end
    if rec then if key then map[key] = rec.key end else missing = missing + 1 end
  end
  return missing, map
end

return M
