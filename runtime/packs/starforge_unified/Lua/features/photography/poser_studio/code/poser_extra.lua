-- Test: can bones outside the body (hair, skirt, tail...) be posed?
-- Lists them, then bends one bone of each part for a moment, with the game's
-- physics on and off, and logs whether it stayed. Everything is put back.
local M = {}
M.BUDGET = 300      -- game calls per frame while listing
M.FRAMES = 20       -- frames per step
M.ANGLE = 40        -- degrees
M.TRY = 4          -- bones per part
M.OK = 5            -- degrees off that still count as staying
M.TYPES = {[0] = "body", "hair", "headwear", "headwear 2", "tail", "back", "other"}

local Face = require 'ext.camera.poser_face'
local qmul, qconj = Face.qmul, Face.qconj

local function angle(a, b)
  local d = math.abs(a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w)
  return math.deg(2 * math.acos(math.min(1, d)))
end
M.Angle = angle

local Test = {}
Test.__index = Test

-- io: meshBoneNames, parts() -> {{label, uid, physics(on) or nil, physicsWas}},
-- has(uid, name), isParent(uid, name, parent), bind(name, uid), bound(b), world(b), hash(name), setRot(uid, hash, q)
function M.New(io, opts)
  local t = setmetatable({io = io, log = opts.log, bodySet = opts.bodySet or {}, undo = {}, results = {}}, Test)
  t.co = coroutine.create(function() t:Run() end)
  return t
end

function Test:Undo()
  for i = #self.undo, 1, -1 do
    local ok, err = pcall(self.undo[i])
    if not ok then self.log("bone test: can't put back: %s", tostring(err)) end
  end
  self.undo = {}
end

function Test:Wait(n, each)
  for _ = 1, n do
    if each then each() end
    coroutine.yield()
  end
end

-- nil while running; then "done" or "failed", text
function Test:Tick()
  if self.over then return self.over, self.text end
  local ok, err = coroutine.resume(self.co)
  if not ok then
    self:Undo()
    self.log("bone test: %s", tostring(err))
    self.over, self.text = "failed", "Bone test failed, see " .. require('ext.camera.poser_log').where
  elseif coroutine.status(self.co) == "dead" then
    self:Undo()
    self.over, self.text = "done", "Bone test: " .. table.concat(self.results, ", ")
  end
  return self.over, self.text
end

function Test:Cancel()
  if self.over then return end
  self:Undo()
  self.over, self.text = "failed", "Bone test stopped"
end

function Test:Run()
  local io = self.io
  local calls = 0
  local function spend()
    calls = calls + 1
    if calls % M.BUDGET == 0 then coroutine.yield() end
  end
  local names = io.meshBoneNames()
  table.sort(names)
  local parts = io.parts()
  self.log("bone test: %d bone names in the loaded models, %d parts", #names, #parts)
  local tested = {}
  for _, part in ipairs(parts) do
    local list = {}
    for _, n in ipairs(names) do
      spend()
      if not self.bodySet[n] and io.has(part.uid, n) then list[#list + 1] = n end
    end
    self.log("bone test: %s (entity %s, %s): %d extra bones", part.label, tostring(part.uid),
      part.physics and "has a physics switch" or "no physics switch", #list)
    for i = 1, #list, 12 do self.log("bone test:   %s", table.concat(list, " ", i, math.min(i + 11, #list))) end
    if part.label == "face" then
      self.log("bone test: face: only listed")
    elseif #list == 0 then
      self.results[#self.results + 1] = part.label .. " no bones"
    elseif tested[part.uid] then
      self.log("bone test: %s is the same entity as %s", part.label, tested[part.uid])
    else
      tested[part.uid] = part.label
      self:Part(part, list, spend)
    end
  end
  if #self.results == 0 then self.results[1] = "no parts found" end
end

-- helper bones that only follow the body
function M.Helper(n) return n:find("__offset", 1, true) ~= nil or n:find("^CRT_") ~= nil or n:find("^HLP_") ~= nil end

-- up to M.TRY bones with a known parent, spread over the part
function Test:Pick(part, list, spend)
  local io = self.io
  local parentOf, kids = {}, {}
  local from = {}
  for _, n in ipairs(list) do from[#from + 1] = n end
  if part.body then
    for n in pairs(self.bodySet) do from[#from + 1] = n end
  elseif #from < 400 then
    for n in pairs(self.bodySet) do
      spend()
      if io.has(part.uid, n) then from[#from + 1] = n end
    end
  end
  local n = math.min(#list, 120)
  for i = 1, n do
    for _, p in ipairs(from) do
      if p ~= list[i] then
        spend()
        if io.isParent(part.uid, list[i], p) then
          parentOf[list[i]] = p
          kids[p] = (kids[p] or 0) + 1
          break
        end
      end
    end
  end
  local good = {}
  for i = 1, n do
    local b = list[i]
    if parentOf[b] and not M.Helper(b) then good[#good + 1] = {name = b, parent = parentOf[b], kids = kids[b] or 0} end
  end
  local out = {}
  for k = 1, math.min(M.TRY, #good) do
    out[k] = good[1 + math.floor((k - 1) * #good / math.min(M.TRY, #good))]
  end
  return out
end

function Test:Part(part, list, spend)
  local io = self.io
  local count = {}
  local picks = self:Pick(part, list, spend)
  for _, pick in ipairs(picks) do
    local r = self:Bone(part, pick)
    count[r] = (count[r] or 0) + 1
  end
  if #picks == 0 then
    self.log("bone test: %s: no bone with a known parent", part.label)
    self.results[#self.results + 1] = part.label .. " unclear"
    return
  end
  local said = {}
  for _, r in ipairs({"both", "off", "on", "no", "unread"}) do
    if count[r] then said[#said + 1] = string.format("%d %s", count[r], M.SAY[r]) end
  end
  self.results[#self.results + 1] = part.label .. ": " .. table.concat(said, " + ")
end
M.SAY = {both = "stay", off = "stay with physics off", on = "stay only with physics on", no = "don't stay", unread = "can't be read"}

function Test:Bone(part, pick)
  local io = self.io
  local b, p = io.bind(pick.name, part.uid), io.bind(pick.parent, part.uid)
  for _ = 1, 120 do
    if io.bound(b) and io.bound(p) then break end
    coroutine.yield()
  end
  if not (io.bound(b) and io.bound(p)) then
    self.log("bone test: %s: %s or %s can't be read", part.label, pick.name, pick.parent)
    return "unread"
  end
  local function loc() return qmul(qconj(io.world(p).rot), io.world(b).rot) end
  local hash = io.hash(pick.name)
  local function write(q) io.setRot(part.uid, hash, q) end
  local function spread(n)
    local first, most = loc(), 0
    self:Wait(n, function() most = math.max(most, angle(first, loc())) end)
    return first, most
  end
  local rest, sway = spread(M.FRAMES)
  local undoRot = function() write(rest) end
  self.undo[#self.undo + 1] = undoRot
  local h = math.rad(M.ANGLE) / 2
  local target = qmul(rest, {x = math.sin(h), y = 0, z = 0, w = math.cos(h)})
  local function try(what)
    self:Wait(M.FRAMES, function() write(target) end)
    local last, worst = 0, 0
    self:Wait(M.FRAMES, function()
      last = angle(loc(), target)
      worst = math.max(worst, last)
      write(target)
    end)
    local _, after = nil, 0
    self:Wait(M.FRAMES, function() after = math.max(after, angle(loc(), target)) end)
    self.log("bone test: %s: %s: %s bent %d degrees (on %s): up to %.1f off while held, up to %.1f off when let go",
      part.label, what, pick.name, M.ANGLE, pick.parent, worst, after)
    return worst <= M.OK
  end
  self.log("bone test: %s: %s swings %.1f degrees by itself", part.label, pick.name, sway)
  local on = try("physics on")
  write(rest)
  local off
  if part.physics then
    self.undo[#self.undo + 1] = function() part.physics(part.physicsWas ~= false) end
    part.physics(false)
    self:Wait(M.FRAMES)
    off = try("physics off")
  end
  self:Undo()
  self:Wait(M.FRAMES)
  self.log("bone test: %s: put back, now %.1f degrees from the start", part.label, angle(loc(), rest))
  return on and off and "both" or off and "off" or on and "on" or "no"
end

------------------------------------------------------------------------------
-- game side
------------------------------------------------------------------------------

-- io: the one of poser_face (UnityIO); adds parts()
function M.AddParts(io, model, log)
  local R = require 'ext.utils.reflection'
  local I32 = typeof('System.Int32')
  local setDyn, ecsSwitch
  local function switch(uid, on)
    if not setDyn then
      setDyn = tolua.getmethod(typeof('ECSModel.ECSModelResourceManager'), 'SetSwitchEnable', typeof('System.UInt32'),
        typeof('ECSModel.ECSModelSwitchData+ESwitch'), typeof('System.Boolean'))
      ecsSwitch = System.Enum.ToObject(typeof('ECSModel.ECSModelSwitchData+ESwitch'), 2)
    end
    setDyn:Call(uid, ecsSwitch, on)
  end
  function io.parts()
    local out = {}
    local uids = io.uids()
    local body, head = uids[1], uids[2]
    local seen = {}
    local function refresh()
      local comp = tolua.getmethod(model:GetType(), 'get_DynamicBoneComp'):Call(model)
      tolua.getmethod(comp:GetType(), 'Refresh'):Call(comp)
    end
    local function add(label, uid)
      if uid == nil or seen[uid] then return end
      seen[uid] = true
      out[#out + 1] = {label = label, uid = uid, body = uid == body, physicsWas = true, physics = function(on)
        switch(uid, on)
        if on then pcall(refresh) end   -- the game's own choice again
      end}
    end
    local ok, err
    ok, err = pcall(function()
      local hc = tolua.getmethod(model:GetType(), 'get_HairComp'):Call(model)
      local obj = tolua.getmethod(hc:GetType(), 'get_HairGameObject'):Call(hc)
      add("hair", tolua.getmethod(obj:GetType(), 'get_ECSUid'):Call(obj))
    end)
    if not ok then log("bone test: no hair object: %s", tostring(err)) end
    add("body", body)
    add("face", head)
    for _, p in ipairs(out) do if p.uid == head and head ~= body then p.label = "face" end end
    return out
  end
  return io
end

return M
