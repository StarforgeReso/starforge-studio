-- Extra bones: posing the bones outside the body skeleton - hair, skirts,
-- capes, ribbons (the outfit's own bones). Off until switched on in the Face
-- window's Extra tab.
--
-- The bones are found by name (the outfit meshes' bone lists, and the hair's
-- own lists) on the hair and body model entities, each under a known parent.
-- A posed bone keeps the local turn it was given, written every frame. The
-- game's bone physics of a part is off while any of its bones is posed (the
-- bone test showed bones down a chain only stay put with it off) and back on
-- once none is.

local M = {}

local Face = require 'ext.camera.poser_face'
local qmul, qconj, qnorm = Face.qmul, Face.qconj, Face.qnorm
M.BUDGET = 4000   -- game calls per Setup step (spread over frames)

local function copyQ(q) return {x = q.x, y = q.y, z = q.z, w = q.w} end

-- the game's helper bones only follow the body
function M.Helper(n)
  return n:find("__offset", 1, true) ~= nil or n:find("^CRT_") ~= nil or n:find("^HLP_") ~= nil
end

-- parent of n among cands, with isParent(n, p) meaning "is an ancestor" or
-- "is the parent": the matching one below all the others
function M.ParentOf(n, cands, isParent)
  local matches = {}
  for _, p in ipairs(cands) do
    if p ~= n and isParent(n, p) then matches[#matches + 1] = p end
  end
  if #matches <= 1 then return matches[1] end
  local best, bestN = nil, -1
  for _, p in ipairs(matches) do
    local k = 0
    for _, q in ipairs(matches) do if q ~= p and isParent(p, q) then k = k + 1 end end
    if k > bestN then best, bestN = p, k end
  end
  return best
end

local X = {}
X.__index = X

-- io: parts() -> {{label, uid, body, physics(on)}}, names(part) -> bone names
-- to look for on it, has(uid, n), isParent(uid, n, p), bind(n, uid),
-- bound(b), world(b), hash(n), setRot(uid, hash, q)
-- opts: log, bodySet (the body skeleton's names)
function M.New(io, opts)
  opts = opts or {}
  return setmetatable({io = io, log = opts.log or function() end, bodySet = opts.bodySet or {},
    status = "new", bones = {}, byName = {}, set = {}, orig = {}, parts = {}, frames = 0}, X)
end

-- finds the bones (call every frame until it says "ready" or "failed")
function X:Setup()
  if self.status == "ready" or self.status == "failed" then return self.status end
  if self.status ~= "binding" then
    if not self.co then
      self.status = "finding"
      self.co = coroutine.create(function() self:Find() end)
    end
    local ok, err = coroutine.resume(self.co)
    if not ok then
      self.status, self.why = "failed", tostring(err)
      self.log("extra bones: %s", self.why)
      return self.status
    elseif coroutine.status(self.co) == "dead" then
      self.status = "binding"
    end
  end
  if self.status == "binding" then
    self.frames = self.frames + 1
    local missing = 0
    for _, b in ipairs(self.bones) do
      if not (self.io.bound(b.binder) and self.io.bound(b.pbinder)) then missing = missing + 1 end
    end
    if missing > 0 and self.frames < 60 then return self.status end
    -- the ones that never bound can't be shown or measured
    local keep = {}
    for _, b in ipairs(self.bones) do
      if self.io.bound(b.binder) and self.io.bound(b.pbinder) then
        keep[#keep + 1] = b
        self.orig[b.name] = self:Local(b)
      else
        self.byName[b.name] = nil
      end
    end
    if missing > 0 then self.log("extra bones: %d didn't bind", #self.bones - #keep) end
    self.bones = keep
    self.status = "ready"
    self.log("extra bones: %d ready (%s)", #keep, self:Summary())
  end
  return self.status
end

function X:Summary()
  local n = {}
  for _, b in ipairs(self.bones) do n[b.part.label] = (n[b.part.label] or 0) + 1 end
  local out = {}
  for _, p in ipairs(self.parts) do if n[p.label] then out[#out + 1] = string.format("%s %d", p.label, n[p.label]) end end
  return #out > 0 and table.concat(out, ", ") or "none"
end

function X:Find()
  local io = self.io
  local calls = 0
  local function spend()
    calls = calls + 1
    if calls % M.BUDGET == 0 then coroutine.yield() end
  end
  local seenUid = {}
  for _, part in ipairs(io.parts()) do
    if part.label ~= "face" and part.uid ~= nil and not seenUid[part.uid] then
      seenUid[part.uid] = true
      self.parts[#self.parts + 1] = part
      local list, seen = {}, {}
      for _, n in ipairs(io.names(part)) do
        if type(n) == "string" and not seen[n] and not self.bodySet[n] and not M.Helper(n) and not self.byName[n] then
          seen[n] = true
          spend()
          if io.has(part.uid, n) then list[#list + 1] = n end
        end
      end
      table.sort(list)
      -- parents: among the part's bones, or a body bone it hangs on
      local cands = {}
      for _, n in ipairs(list) do cands[#cands + 1] = n end
      for n in pairs(self.bodySet) do
        spend()
        if io.has(part.uid, n) then cands[#cands + 1] = n end
      end
      local found = 0
      for _, n in ipairs(list) do
        local p = M.ParentOf(n, cands, function(a, b) spend(); return io.isParent(part.uid, a, b) end)
        if p then
          local b = {name = n, parent = p, part = part, uid = part.uid, hash = io.hash(n),
            binder = io.bind(n, part.uid), pbinder = io.bind(p, part.uid)}
          self.bones[#self.bones + 1] = b
          self.byName[n] = b
          found = found + 1
        end
      end
      self.log("extra bones: %s (entity %s): %d bones, %d with a known parent", part.label, tostring(part.uid), #list, found)
      if #list > 0 then self.log("extra bones:   %s", table.concat(list, " ", 1, math.min(#list, 40))) end
    end
  end
  self:Order()
end

-- listed part by part, each chain from its top down
function X:Order()
  local kids, isBone = {}, {}
  for _, b in ipairs(self.bones) do isBone[b.name] = true end
  for _, b in ipairs(self.bones) do
    if isBone[b.parent] then
      kids[b.parent] = kids[b.parent] or {}
      table.insert(kids[b.parent], b)
    end
  end
  local out = {}
  local function walk(b, depth)
    b.depth = depth
    out[#out + 1] = b
    for _, c in ipairs(kids[b.name] or {}) do walk(c, depth + 1) end
  end
  for _, p in ipairs(self.parts) do
    for _, b in ipairs(self.bones) do
      if b.part == p and not isBone[b.parent] then walk(b, 0) end
    end
  end
  self.bones = out
end

-- a bone's local turn as shown now
function X:Local(b)
  local io = self.io
  return qnorm(qmul(qconj(io.world(b.pbinder).rot), io.world(b.binder).rot))
end

function X:World(name)
  local b = self.byName[name]
  if not (b and self.io.bound(b.binder)) then return nil end
  return self.io.world(b.binder)
end

-- the bone's turn (local): set, else as the game shows it
function X:Get(name)
  local q = self.set[name]
  if q then return q end
  local b = self.byName[name]
  return b and self:Local(b) or nil
end

function X:Set(name, q)
  local b = self.byName[name]
  if not b then return false end
  self.set[name] = qnorm(q)
  self:Physics()
  return true
end

-- a turn in the world (the gizmo's rings)
function X:SetWorld(name, qw)
  local b = self.byName[name]
  if not b then return false end
  local pw = self.io.world(b.pbinder).rot
  return self:Set(name, qmul(qconj(pw), qw))
end

function X:Reset(name)
  self.set[name] = nil
  self:Physics()
end

function X:ResetAll()
  self.set = {}
  self:Physics()
end

function X:Posed(name) return self.set[name] ~= nil end
function X:Count()
  local n = 0
  for _ in pairs(self.set) do n = n + 1 end
  return n
end

-- physics: all the model's dynamic bones off while any extra bone is posed
-- (a part's bones can be moved by another part's dynamic bone object), else
-- each part's own switch
function X:Physics(again)
  if self.io.dynamics then
    local off = next(self.set) ~= nil
    if self.dynOff ~= off or (again and off) then
      local ok, err = pcall(self.io.dynamics, not off)
      if ok then
        if self.dynOff ~= off then self.log("extra bones: dynamic bones %s", off and "off while posed" or "back on") end
        self.dynOff = off
      elseif not self.dynWarned then
        self.dynWarned = true
        self.log("extra bones: dynamic bones: %s", tostring(err))
      end
    end
    return
  end
  local want = {}
  for name in pairs(self.set) do
    local b = self.byName[name]
    if b then want[b.part] = true end
  end
  for _, p in ipairs(self.parts) do
    local off = want[p] == true
    if p.off ~= off and p.physics then
      local ok, err = pcall(p.physics, not off)
      if ok then
        p.off = off
        self.log("extra bones: %s physics %s", p.label, off and "off while posed" or "back on")
      elseif not p.warned then
        p.warned = true
        self.log("extra bones: %s physics: %s", p.label, tostring(err))
      end
    end
  end
end

-- every frame
function X:Apply()
  if self.status ~= "ready" then return end
  local io = self.io
  -- the game turns them back on by itself: again every second while posed
  self.tick = (self.tick or 0) + 1
  if self.tick % 60 == 0 and self.dynOff then self:Physics(true) end
  for name, q in pairs(self.set) do
    local b = self.byName[name]
    if b then io.setRot(b.uid, b.hash, q) end
  end
end

-- for keys and pose files: the posed bones by name
function X:Snapshot()
  local rot = {}
  for name, q in pairs(self.set) do rot[name] = copyQ(q) end
  return rot
end

-- a key's / file's bones (any names; the ones of this character are used).
-- Bones the key doesn't have go back to the game.
function X:SetFromKey(rot, all)
  local any = false
  local new = {}
  for name, q in pairs(rot or {}) do
    if self.byName[name] and type(q) == "table" then new[name] = qnorm(q); any = true end
  end
  if any or all then self.set = new; self:Physics() end
  return any
end

-- undo
function X:Snap() return self:Snapshot() end
function X:Restore(s)
  if not s then return end
  self.set = {}
  for n, q in pairs(s) do self.set[n] = copyQ(q) end
  self:Physics()
end

-- the game gets everything back
function X:Release()
  self.set = {}
  self:Physics()
end

------------------------------------------------------------------------------
-- game side
------------------------------------------------------------------------------

-- io: poser_face's UnityIO with poser_extra's parts(); adds names(part)
function M.AddNames(io, model, log)
  local R = require 'ext.utils.reflection'
  local function listNames(cfg, out)
    if cfg == nil then return end
    local bl = tolua.getfield(cfg:GetType(), 'Bones'):Get(cfg)
    if bl == nil then return end
    local LT = bl:GetType()
    local count = tolua.getmethod(LT, 'get_Count'):Call(bl)
    local item = tolua.getmethod(LT, 'get_Item', typeof('System.Int32'))
    for k = 0, count - 1 do
      local n = item:Call(bl, k)
      if type(n) == "string" then out[#out + 1] = n end
    end
  end
  local function arr(a, out)
    if a == nil then return end
    for i = 0, a.Length - 1 do pcall(listNames, a[i], out) end
  end
  -- the hair's own bone lists (not in the mesh cache the body's come from)
  function io.hairNames()
    local out = {}
    local hc = tolua.getmethod(model:GetType(), 'get_HairComp'):Call(model)
    local HT = typeof('Panda.ZGame.HairCompBase')
    local ok, err = pcall(function() arr(R.GetNonPublicField(HT, 'coverBoneConfigCache_'):GetValue(hc), out) end)
    if not ok then log("extra bones: hair bone lists: %s", tostring(err)) end
    pcall(function()
      local data = R.GetNonPublicField(HT, 'cacheHairMeshData_'):GetValue(hc)
      if data ~= nil then arr(tolua.getmethod(data:GetType(), 'get_ModelBonesConfig'):Call(data), out) end
    end)
    log("extra bones: %d names in the hair's bone lists", #out)
    return out
  end
  -- names in an object's tree (the skeleton's objects, when it has them)
  local function treeNames(go, out)
    if go == nil then return 0 end
    local before = #out
    local queue, qi = {go.transform}, 1
    while queue[qi] and #out - before < 3000 do
      local t = queue[qi]
      qi = qi + 1
      for i = 0, t.childCount - 1 do
        local c = t:GetChild(i)
        out[#out + 1] = c.name
        queue[#queue + 1] = c
      end
    end
    return #out - before
  end
  local function goOf(obj)
    if obj == nil then return nil end
    local T = obj:GetType()
    if T == typeof('UnityEngine.GameObject') then return obj end
    for _, m in ipairs({'get_Go', 'get_UGo', 'get_gameObject', 'get_GameObject'}) do
      local ok, go = pcall(function() return tolua.getmethod(T, m):Call(obj) end)
      if ok and go ~= nil then return go end
    end
  end
  -- the hair's own object, then the model's, read as trees
  function io.hairTreeNames()
    local out = {}
    local hc = tolua.getmethod(model:GetType(), 'get_HairComp'):Call(model)
    local ok, err = pcall(function()
      local obj = tolua.getmethod(hc:GetType(), 'get_HairGameObject'):Call(hc)
      log("extra bones: hair object tree: %d names", treeNames(goOf(obj), out))
    end)
    if not ok then log("extra bones: hair object: %s", tostring(err)) end
    return out
  end
  function io.modelTreeNames()
    local out = {}
    local ok, err = pcall(function()
      local comp = tolua.getmethod(model:GetType(), 'get_ModelGoComp'):Call(model)
      local go
      pcall(function()
        local mgo = tolua.getmethod(comp:GetType(), 'get_ModelGameObject'):Call(comp)
        go = goOf(mgo)
      end)
      if go == nil then pcall(function() go = tolua.getmethod(comp:GetType(), 'get_UGo'):Call(comp) end) end
      log("extra bones: model object tree: %d names", treeNames(go, out))
    end)
    if not ok then log("extra bones: model object: %s", tostring(err)) end
    return out
  end
  -- the model's dynamic bones: each one (body, hair, headwear, tail, back,
  -- free) is an object of its own with its own physics switch, and the game
  -- turns them back on by itself (detail level changes, refreshes)
  local empty = tolua.toarray({}, typeof(System.Object))
  local function dynComp()
    return tolua.getmethod(model:GetType(), 'get_DynamicBoneComp'):Call(model)
  end
  local function dynUids()
    local comp = dynComp()
    local uids, seen = {}, {}
    local function add(obj)
      if obj == nil then return end
      local ok, uid = pcall(function() return tolua.getmethod(obj:GetType(), 'get_ECSUid'):Call(obj) end)
      if ok and uid ~= nil and uid ~= 0 and not seen[uid] then seen[uid] = true; uids[#uids + 1] = uid end
    end
    pcall(function()
      local dict = R.GetNonPublicField(comp:GetType(), 'dynamicboneDict_'):GetValue(comp)
      local GetEnumerator = R.GetPublicMethod(typeof('System.Collections.IEnumerable'), 'GetEnumerator')
      local MoveNext = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'MoveNext')
      local Current = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'get_Current')
      local e = GetEnumerator:Invoke(dict, empty)
      local n = 0
      while MoveNext:Invoke(e, empty) and n < 64 do
        n = n + 1
        local kv = Current:Invoke(e, empty)
        local ok, v = pcall(function() return kv.Value end)
        if not (ok and v ~= nil) then
          ok, v = pcall(function() return tolua.getmethod(kv:GetType(), 'get_Value'):Call(kv) end)
        end
        if ok then add(v) end
      end
    end)
    if #uids == 0 then
      for t = 0, 6 do
        pcall(function()
          local ok, obj = comp:TryGetDynamicBone(t, 0, nil)
          if ok then add(obj) end
        end)
      end
    end
    return uids
  end
  local switch, ecsSwitch
  local told
  function io.dynamics(on)
    if not switch then
      switch = tolua.getmethod(typeof('ECSModel.ECSModelResourceManager'), 'SetSwitchEnable', typeof('System.UInt32'),
        typeof('ECSModel.ECSModelSwitchData+ESwitch'), typeof('System.Boolean'))
      ecsSwitch = System.Enum.ToObject(typeof('ECSModel.ECSModelSwitchData+ESwitch'), 2)
    end
    local uids = dynUids()
    local seen = {}
    for _, u in ipairs(uids) do seen[u] = true end
    for _, p in ipairs(io.parts()) do
      if p.uid ~= nil and not seen[p.uid] then seen[p.uid] = true; uids[#uids + 1] = p.uid end
    end
    local comp = dynComp()
    if on then
      for _, u in ipairs(uids) do pcall(switch.Call, switch, u, ecsSwitch, true) end
      pcall(function() tolua.getmethod(comp:GetType(), 'Refresh'):Call(comp) end)  -- the game's own choice again
    else
      pcall(function() tolua.getmethod(comp:GetType(), 'SetDynamicBoneEnableForce', typeof('System.Boolean')):Call(comp, false) end)
      for _, u in ipairs(uids) do pcall(switch.Call, switch, u, ecsSwitch, false) end
    end
    if not told then
      told = true
      local s = {}
      for _, u in ipairs(uids) do s[#s + 1] = tostring(u) end
      log("extra bones: dynamic bones on entities %s", table.concat(s, " "))
    end
    return #uids
  end
  local mesh, tree
  function io.names(part)
    mesh = mesh or io.meshBoneNames()
    if not tree then
      local ok, t = pcall(io.modelTreeNames)
      tree = ok and t or {}
    end
    local out = {}
    if part.label == "hair" then
      for _, f in ipairs({io.hairNames, io.hairTreeNames}) do
        local ok, list = pcall(f)
        if ok then for _, n in ipairs(list) do out[#out + 1] = n end
        else log("extra bones: hair names: %s", tostring(list)) end
      end
    end
    for _, n in ipairs(tree) do out[#out + 1] = n end
    for _, n in ipairs(mesh) do out[#out + 1] = n end
    return out
  end
  return io
end

return M
