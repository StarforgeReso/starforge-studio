-- Records the monsters and bosses near your character next to a motion
-- recording (F9), and replays them on the timeline as copies of their models.
--
-- Recording only reads: each mob's placement and the bones its meshes use
-- (found in the game's mesh cache, checked against the mob's own model).
-- Bones hang on their parent among those; a bone whose parent has no known
-- name (a rig's top node) is kept relative to the model itself.
--
-- Playback makes a copy of each mob's model (by its model id, an ECS model
-- like the poser's spawned characters), stops its animation and sets its
-- bones every frame. The unknown parent of a top bone is measured once on the
-- copy: the top bone is set to nothing (no turn, no offset) for a few frames
-- and where it ends up is where its parent is.

local M = {}

local PoserRec = require 'ext.camera.poser_recorder'

------------------------------------------------------------------------------
-- math
------------------------------------------------------------------------------

local function qmul(a, b)
  return {
    w = a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z,
    x = a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
    y = a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
    z = a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w,
  }
end
local function qconj(q) return {x = -q.x, y = -q.y, z = -q.z, w = q.w} end
local function qnorm(q)
  local l = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
  if l < 1e-9 or l ~= l then return {x = 0, y = 0, z = 0, w = 1} end
  return {x = q.x/l, y = q.y/l, z = q.z/l, w = q.w/l}
end
local function qrot(q, v)
  local p = qmul(qmul(q, {x = v.x, y = v.y, z = v.z, w = 0}), qconj(q))
  return {x = p.x, y = p.y, z = p.z}
end
local function sub(a, b) return {x = a.x - b.x, y = a.y - b.y, z = a.z - b.z} end
local function add(a, b) return {x = a.x + b.x, y = a.y + b.y, z = a.z + b.z} end
local function div(a, s)
  local function d(v, c) if not c or math.abs(c) < 1e-6 then return v end return v / c end
  s = s or {}
  return {x = d(a.x, s.x), y = d(a.y, s.y), z = d(a.z, s.z)}
end
local function mul(a, s)
  s = s or {}
  return {x = a.x * (s.x or 1), y = a.y * (s.y or 1), z = a.z * (s.z or 1)}
end
local function lerp3(a, b, u) return {x = a.x + (b.x - a.x) * u, y = a.y + (b.y - a.y) * u, z = a.z + (b.z - a.z) * u} end
local function dist(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end
local function r4(v) return math.floor(v * 1e5 + 0.5) / 1e5 end
local function v3r(v) return {x = r4(v.x), y = r4(v.y), z = r4(v.z)} end
local function q4r(q) return {x = r4(q.x), y = r4(q.y), z = r4(q.z), w = r4(q.w)} end
M.qmul, M.qconj, M.qrot, M.qnorm = qmul, qconj, qrot, qnorm

------------------------------------------------------------------------------
-- a mob's skeleton
------------------------------------------------------------------------------

-- bones (names) and isParent(name, parent) -> bool, where it may mean "is an
-- ancestor": of the bones it accepts, the parent is the one below the others.
-- Returns names in an order where every parent comes before its children,
-- and parents as indices into it (nil: a top bone).
function M.Tree(cands, isParent)
  local parent = {}
  for _, n in ipairs(cands) do
    local matches = {}
    for _, p in ipairs(cands) do
      if p ~= n and isParent(n, p) then matches[#matches + 1] = p end
    end
    if #matches == 1 then parent[n] = matches[1]
    elseif #matches > 1 then
      local best, bestN = nil, -1
      for _, p in ipairs(matches) do
        local k = 0
        for _, q in ipairs(matches) do if q ~= p and isParent(p, q) then k = k + 1 end end
        if k > bestN then best, bestN = p, k end
      end
      parent[n] = best
    end
  end
  -- a loop (a broken answer) would never reach the top: cut it
  local depth = {}
  local function depthOf(n, seen)
    if depth[n] then return depth[n] end
    local p = parent[n]
    if not p then depth[n] = 0; return 0 end
    if seen[n] then parent[n] = nil; depth[n] = 0; return 0 end
    seen[n] = true
    local d = depthOf(p, seen) + 1
    depth[n] = d
    return d
  end
  for _, n in ipairs(cands) do depthOf(n, {}) end
  local order = {}
  for i, n in ipairs(cands) do order[i] = n end
  local pos = {}
  for i, n in ipairs(cands) do pos[n] = i end
  table.sort(order, function(a, b)
    if depth[a] ~= depth[b] then return depth[a] < depth[b] end
    return pos[a] < pos[b]
  end)
  local index = {}
  for i, n in ipairs(order) do index[n] = i end
  local parents = {}
  for i, n in ipairs(order) do parents[i] = parent[n] and index[parent[n]] or nil end
  return order, parents
end

-- the bones whose position is kept too: top bones and the ones right under
-- them (hips move about; the rest only turn)
function M.PosBones(parents, n)
  local set = {}
  for i = 1, n do
    local p = parents[i]
    if not p or not parents[p] then set[#set + 1] = i end
  end
  return set
end

-- names skipped: bones the poser itself adds, mount points and the like
local function skipped(n)
  return n:find("^Poser") ~= nil
end

-- names: every mesh bone name; has(name) -> on this model; isParent(n, p)
function M.Rig(names, has, isParent)
  local cands, seen = {}, {}
  for _, n in ipairs(names) do
    if type(n) == "string" and not seen[n] and not skipped(n) then
      seen[n] = true
      if has(n) then cands[#cands + 1] = n end
    end
  end
  if #cands == 0 then return nil, "none of the known bones is on this model" end
  local order, parents = M.Tree(cands, isParent)
  return {names = order, parents = parents, pos = M.PosBones(parents, #order)}
end

-- the skeleton from a model's object hierarchy: list of {name, parent}
-- (parent nil: hangs on the model itself), parents listed first. Only bones
-- the mob's own model has (has(name)) are kept; one whose parent isn't kept
-- becomes a top bone.
function M.RigFromTree(list, has)
  local names, parents, index = {}, {}, {}
  for _, e in ipairs(list) do
    local n = e.name
    if type(n) == "string" and not index[n] and not skipped(n) and has(n) then
      names[#names + 1] = n
      index[n] = #names
      parents[#names] = e.parent and index[e.parent] or nil
    end
  end
  if #names == 0 then return nil, "none of its objects is a bone of the model" end
  return {names = names, parents = parents, pos = M.PosBones(parents, #names), from = "objects"}
end

local function tops(rig)
  local k = 0
  for i = 1, #rig.names do if not rig.parents[i] then k = k + 1 end end
  return k
end
M.Tops = tops

------------------------------------------------------------------------------
-- recording
------------------------------------------------------------------------------

local MobRec = {}
MobRec.__index = MobRec
M.rigCache = {}

-- opts: io (the game side, made on first use if missing), radius, max, log
function M.New(opts)
  opts = opts or {}
  return setmetatable({
    io = opts.io, radius = opts.radius or 30, max = opts.max or 12, log = opts.log or function() end,
    mobs = {}, recording = false, copies = {},
  }, MobRec)
end

function MobRec:IO()
  if not self.io then self.io = M.UnityIO({log = self.log}) end
  return self.io
end

function MobRec:Begin()
  self:Release()
  self.mobs, self.live, self.byId = {}, {}, {}
  self.recording = true
  self.nextScan = nil
  self.rigs = self.rigs or M.rigCache  -- skeletons by model id, kept for the session
  self.failed = {}
  self.polls = 0
end

-- the skeleton of a mob's model, worked out once per model id
-- the skeleton of a mob's model, worked out once per model id. From the
-- model's object hierarchy (the live mob's, else a plain copy loaded for it:
-- nil, "pending" until it's there), else from the mesh cache's bone names.
local MIN_BONES = 3
function MobRec:RigFor(m)
  local io = self:IO()
  local key = tostring(m.modelId)
  local rig = self.rigs[key]
  if rig ~= nil then return rig or nil end
  local function has(n) return io.has(m.uid, n) end
  local function done(r, how)
    self.rigs[key] = r or false
    if r then
      self.log("mobs: model %s: %d bones (%d top) from %s: %s", key, #r.names, tops(r), how,
        table.concat(r.names, ", ", 1, math.min(#r.names, 40)))
    end
    return r
  end
  -- 1: the live mob's own objects
  self.plain = self.plain or {}
  if io.hierarchy and self.plain[key] == nil then
    local ok, list = pcall(io.hierarchy, m.model)
    if ok and list then
      local r = M.RigFromTree(list, has)
      if r and #r.names >= MIN_BONES then return done(r, "the mob's objects") end
      self.log("mobs: model %s: the mob's %d objects have %d of its bones", key, #list, r and #r.names or 0)
    elseif not ok then
      self.log("mobs: model %s: can't read the mob's objects: %s", key, tostring(list))
    end
  end
  -- 2: a plain (not ECS) copy of the model, loaded once, has the bones as objects
  local pl = self.plain[key]
  if io.spawnPlain and pl == nil then
    local ok, err = pcall(function()
      pl = {uid = m.uid, t0 = io.now()}
      pl.model = io.spawnPlain(m.modelId, function(mdl) if pl.model == nil then pl.model = mdl end end)
    end)
    if ok then
      self.plain[key] = pl
      self.log("mobs: model %s: loading a plain copy to read its bones", key)
      return nil, "pending"
    end
    self.plain[key] = false
    self.log("mobs: model %s: no plain copy: %s", key, tostring(err))
  elseif pl then
    local loaded = pl.model ~= nil and io.loadedPlain(pl.model)
    if not loaded and io.now() - pl.t0 < 10 then return nil, "pending" end
    self.plain[key] = false
    if loaded then
      local ok, list = pcall(io.hierarchy, pl.model)
      pcall(io.recycle, pl.model)
      if ok and list then
        local r = M.RigFromTree(list, has)
        if r and #r.names >= MIN_BONES then return done(r, "a plain copy's objects") end
        self.log("mobs: model %s: the plain copy's %d objects have %d of its bones", key, #list, r and #r.names or 0)
      else
        self.log("mobs: model %s: can't read the plain copy: %s", key, tostring(list))
      end
    else
      if pl.model ~= nil then pcall(io.recycle, pl.model) end
      self.log("mobs: model %s: the plain copy didn't load", key)
    end
  end
  -- 3: names from the mesh cache (character parts; a guess for mobs)
  local function build()
    return M.Rig(io.meshBoneNames(), has, function(n, p) return io.isParent(m.uid, n, p) end)
  end
  local ok, r, why = pcall(build)
  if ok and not r then
    io.forgetNames()
    ok, r, why = pcall(build)
  end
  if not ok then why, r = r, nil end
  if not r then self.log("mobs: model %s can't be recorded: %s", key, tostring(why)) end
  return done(r, "mesh bone names")
end

-- start following a mob seen near you
function MobRec:Track(m, t)
  local rig, why = self:RigFor(m)
  if not rig then return false, why end
  local io = self:IO()
  local binders = {}
  for i, n in ipairs(rig.names) do binders[i] = io.bind(m.uid, n) end
  local rec = {id = m.id, modelId = m.modelId, name = m.name, scale = m.scale, rig = rig, frames = {}, start = t, seen = t}
  self.mobs[#self.mobs + 1] = rec
  self.byId[m.id] = rec
  self.live[rec] = {m = m, binders = binders}
  self.log("mobs: recording %s (model %s, %d bones) from %.2f s", tostring(m.name), tostring(m.modelId), #rig.names, t)
  return true
end

-- one frame of a mob: top bones as placed on the model, the rest on their
-- parent; positions of the top bones and the ones right under them
function M.Capture(rig, binders, io, gp, gr)
  local n = #rig.names
  -- turns of all; positions (and scales) only where a position is kept
  local need = rig.need
  if not need then
    need = {}
    for _, i in ipairs(rig.pos) do
      need[i] = true
      if rig.parents[i] then need[rig.parents[i]] = true end
    end
    rig.need = need
  end
  local w = {}
  for i = 1, n do
    local b = binders[i]
    if b and io.bound(b) then
      if need[i] or not io.rot then w[i] = io.world(b) else w[i] = {rot = io.rot(b)} end
    end
  end
  if not w[1] then return nil end
  local gi = qconj(gr)
  local r = {}
  for i = 1, n do
    local p = rig.parents[i]
    local q
    if w[i] then
      if p then
        q = w[p] and qnorm(qmul(qconj(w[p].rot), w[i].rot)) or nil
      else
        q = qnorm(qmul(gi, w[i].rot))
      end
    end
    q = q or {x = 0, y = 0, z = 0, w = 1}
    local k = (i - 1) * 4
    r[k + 1], r[k + 2], r[k + 3], r[k + 4] = r4(q.x), r4(q.y), r4(q.z), r4(q.w)
  end
  local lp = {}
  for _, i in ipairs(rig.pos) do
    local p = rig.parents[i]
    if w[i] then
      if p then
        if w[p] then lp[tostring(i)] = v3r(div(qrot(qconj(w[p].rot), sub(w[i].pos, w[p].pos)), w[p].scale)) end
      else
        lp[tostring(i)] = v3r(qrot(gi, sub(w[i].pos, gp)))
      end
    end
  end
  return {r = r, lp = lp, gp = v3r(gp), gr = q4r(gr)}
end

-- every recorded frame (t: recording time, center: your character)
function MobRec:Sample(t, center)
  if not self.recording then return end
  local io = self:IO()
  self.polls = self.polls + 1
  if not self.nextScan or t >= self.nextScan then
    self.nextScan = t + 0.2
    local ok, list = pcall(io.mobs)
    if not ok then
      if not self.scanErr then self.scanErr = true; self.log("mobs: can't list mobs: %s", tostring(list)) end
      list = {}
    end
    local r2 = self.radius * self.radius
    -- one no longer listed was removed (killed, out of view): it ends there
    if ok then
      local here = {}
      for _, m in ipairs(list) do here[m.id] = true end
      -- a killed mob leaves the list but stays a while for its death
      -- animation (the game removes it later): keep recording it
      local dying = {}
      if io.dying and next(self.live) then
        local okd, set = pcall(io.dying)
        if okd and set then dying = set
        elseif not okd and not self.dyingErr then self.dyingErr = true; self.log("mobs: can't read dying mobs: %s", tostring(set)) end
      end
      for rec in pairs(self.live) do
        if dying[rec.id] and not here[rec.id] and not rec.dying then
          rec.dying = t
          self.log("mobs: %s dying at %.2f s, recording its death", tostring(rec.name), t)
        end
        if here[rec.id] or dying[rec.id] then
          rec.seen = t
        else
          -- frames since it was last listed may show it already removed
          self.live[rec] = nil
          while #rec.frames > 0 and rec.frames[#rec.frames].t > (rec.seen or rec.start) + 1e-6 do table.remove(rec.frames) end
          self.log("mobs: %s gone at %.2f s", tostring(rec.name), t)
        end
      end
    end
    for _, m in ipairs(list) do
      if not self.byId[m.id] and not self.failed[m.id] and #self.mobs < self.max then
        local okp, gp = pcall(io.pos, m)
        if okp and gp and center and (gp.x - center.x) ^ 2 + (gp.y - center.y) ^ 2 + (gp.z - center.z) ^ 2 <= r2 then
          local oki, info = pcall(io.info, m)
          if oki and info then
            for k, v in pairs(info) do m[k] = v end
            local okt, tracked, why = pcall(self.Track, self, m, t)
            -- "pending": its skeleton is still being read, tried again next scan
            if not (okt and tracked) and not (okt and why == "pending") then
              self.failed[m.id] = true
              if not okt then self.log("mobs: %s: %s", tostring(m.name or m.id), tostring(tracked)) end
            end
          elseif not oki then
            self.failed[m.id] = true
            self.log("mobs: can't read mob %s: %s", tostring(m.id), tostring(info))
          end
        end
      end
    end
  end
  for rec, L in pairs(self.live) do
    local ok, gp, gr = pcall(io.place, L.m)
    local frame
    if ok and gp then
      local okc, f = pcall(M.Capture, rec.rig, L.binders, io, gp, gr)
      if okc then frame = f elseif not self.capErr then self.capErr = true; self.log("mobs: capture: %s", tostring(f)) end
    end
    if frame then
      frame.t = t
      rec.frames[#rec.frames + 1] = frame
      L.misses = 0
    else
      -- gone (killed and removed, out of view): it ends there
      L.misses = (L.misses or 0) + 1
      if L.misses >= 3 then self.live[rec] = nil end
    end
  end
end

function MobRec:End()
  if not self.recording then return end
  self.recording = false
  self.live = {}
  for key, pl in pairs(self.plain or {}) do
    if pl and pl.model ~= nil then pcall(self.io.recycle, pl.model) end
    self.plain[key] = nil
  end
  local keep = {}
  for _, rec in ipairs(self.mobs) do
    if #rec.frames >= 2 then keep[#keep + 1] = rec end
  end
  self.mobs = keep
  self.log("mobs: recording ended, %d mobs (polls %d)", #keep, self.polls or 0)
end

function MobRec:Count() return #self.mobs end

------------------------------------------------------------------------------
-- playback
------------------------------------------------------------------------------

-- a recorded mob at time t: {rot = {[i] = q}, lp = {[i] = v}, gp, gr}
function M.SampleMob(rec, t)
  local f = rec.frames
  local n = #f
  if n == 0 then return nil end
  local i
  if t <= f[1].t then i = 1
  elseif t >= f[n].t then i = n
  else
    local lo, hi = 1, n
    while hi - lo > 1 do
      local mid = math.floor((lo + hi) / 2)
      if f[mid].t <= t then lo = mid else hi = mid end
    end
    i = lo
  end
  local a, b = f[i], f[math.min(i + 1, n)]
  local u = 0
  if b ~= a and b.t > a.t then u = math.max(0, math.min(1, (t - a.t) / (b.t - a.t))) end
  local p, nx = f[i - 1], f[i + 2]
  local tp, tn = p and p.t or a.t, nx and nx.t or b.t
  local out = {rot = {}, lp = {}}
  local count = #rec.rig.names
  for bi = 1, count do
    local k = (bi - 1) * 4
    local qa = {a.r[k + 1], a.r[k + 2], a.r[k + 3], a.r[k + 4]}
    local q = qa
    if u > 0 and b.r[k + 4] then
      local qb = {b.r[k + 1], b.r[k + 2], b.r[k + 3], b.r[k + 4]}
      local qp = p and p.r[k + 4] and {p.r[k + 1], p.r[k + 2], p.r[k + 3], p.r[k + 4]} or nil
      local qn = nx and nx.r[k + 4] and {nx.r[k + 1], nx.r[k + 2], nx.r[k + 3], nx.r[k + 4]} or nil
      q = PoserRec.qcubic(qp, qa, qb, qn, tp, a.t, b.t, tn, u)
    end
    if q[4] then out.rot[bi] = {x = q[1], y = q[2], z = q[3], w = q[4]} end
  end
  for key, pa in pairs(a.lp or {}) do
    local pb = (b.lp or {})[key] or pa
    out.lp[tonumber(key)] = lerp3(pa, pb, u)
  end
  if a.gp then
    local gb = b.gp or a.gp
    if u > 0 and dist(a.gp, gb) < 20 * math.max(b.t - a.t, 1 / 60) then
      local c = PoserRec.cubic
      out.gp = {x = c(p and p.gp and p.gp.x, a.gp.x, gb.x, nx and nx.gp and nx.gp.x, tp, a.t, b.t, tn, u),
        y = c(p and p.gp and p.gp.y, a.gp.y, gb.y, nx and nx.gp and nx.gp.y, tp, a.t, b.t, tn, u),
        z = c(p and p.gp and p.gp.z, a.gp.z, gb.z, nx and nx.gp and nx.gp.z, tp, a.t, b.t, tn, u)}
    else
      out.gp = lerp3(a.gp, gb, u)
    end
  end
  if a.gr then
    local gb = b.gr or a.gr
    local r = PoserRec.nlerp({a.gr.x, a.gr.y, a.gr.z, a.gr.w}, {gb.x, gb.y, gb.z, gb.w}, u)
    out.gr = {x = r[1], y = r[2], z = r[3], w = r[4]}
  end
  return out
end

-- the local turn/offset a top bone needs to end up at (rot, pos) on the
-- model, given where its unknown parent is on the model (cal)
function M.TopLocal(cal, rot, pos)
  local ci = qconj(cal.rot)
  local q = qnorm(qmul(ci, rot))
  local p = pos and div(qrot(ci, sub(pos, cal.pos)), cal.scale) or nil
  return q, p
end

-- where the unknown parent of a top bone is on the model, from the top
-- bone's world placement while it was set to nothing
function M.Calibrate(world, gp, gr)
  local gi = qconj(gr)
  return {rot = qnorm(qmul(gi, world.rot)), pos = qrot(gi, sub(world.pos, gp)), scale = world.scale}
end

local CAL_FRAMES = 3     -- frames the top bones are set to nothing before measuring
local STOP_EVERY = 1.0   -- s: the copy's animation is stopped again this often
local PARK = -5000       -- height a hidden copy waits at

function MobRec:Copy(rec)
  local c = self.copies[rec]
  if c then return c end
  local io = self:IO()
  c = {state = "loading", rec = rec}
  self.copies[rec] = c
  local ok, model = pcall(io.spawn, rec.modelId, function(m) if c.model == nil then c.model = m end end)
  if ok then
    if model ~= nil and c.model == nil then c.model = model end
  else
    c.state, c.why = "failed", tostring(model)
    self.log("mobs: can't make a copy of %s (model %s): %s", tostring(rec.name), tostring(rec.modelId), c.why)
  end
  return c
end

-- the copy is loaded: bind its bones and start measuring its top bones
function MobRec:Ready(c)
  local io = self:IO()
  local rig = c.rec.rig
  c.uid = io.uidOf(c.model)
  if not c.uid then return false end
  c.binders, c.hash, c.cal = {}, {}, {}
  local missing = 0
  for i, n in ipairs(rig.names) do
    c.hash[i] = io.hash(n)
    if not rig.parents[i] then c.binders[i] = io.bind(c.uid, n) end
    if not io.has(c.uid, n) then missing = missing + 1 end
  end
  if missing > 0 then self.log("mobs: copy of %s lacks %d of %d bones", tostring(c.rec.name), missing, #rig.names) end
  pcall(io.stop, c.uid)
  c.stoppedAt = io.now()
  if c.rec.scale then pcall(io.scale, c.model, c.rec.scale) end
  c.state, c.calN = "calibrating", 0
  self.log("mobs: copy of %s loaded (entity %s)", tostring(c.rec.name), tostring(c.uid))
  return true
end

local IDENT = {x = 0, y = 0, z = 0, w = 1}
local ZERO = {x = 0, y = 0, z = 0}

-- show recorded mob rec at time t on its copy (placed by place(p, q) if given)
function MobRec:Show(rec, t, place)
  local io = self:IO()
  local c = self:Copy(rec)
  if c.state == "failed" then return end
  if c.state == "loading" then
    if c.model == nil or not io.loaded(c.model) then return end
    local ok, r = pcall(self.Ready, self, c)
    if not ok then
      c.state, c.why = "failed", tostring(r)
      self.log("mobs: copy of %s: %s", tostring(rec.name), c.why)
      return
    end
    if not r then return end
  end
  local s = M.SampleMob(rec, t)
  if not s then return end
  local gp, gr = s.gp, s.gr
  if place and gp then gp, gr = place(gp, gr) end
  gr = gr or IDENT
  pcall(io.setPlace, c.model, gp, gr)
  c.parked = false
  local now = io.now()
  if now - (c.stoppedAt or 0) > STOP_EVERY then c.stoppedAt = now; pcall(io.stop, c.uid) end
  local rig = rec.rig
  if c.state == "calibrating" then
    c.calN = c.calN + 1
    local done = c.calN > CAL_FRAMES
    for i = 1, #rig.names do
      if not rig.parents[i] then
        if done then
          local b = c.binders[i]
          if b and io.bound(b) then
            local cgp, cgr = io.place(c.model)
            c.cal[i] = M.Calibrate(io.world(b), cgp or gp, cgr or gr)
          end
        else
          io.setRot(c.uid, c.hash[i], IDENT)
          io.setPos(c.uid, c.hash[i], ZERO)
        end
      end
    end
    if not done then return end
    local n = 0
    for _ in pairs(c.cal) do n = n + 1 end
    self.log("mobs: copy of %s: %d top bones measured", tostring(rec.name), n)
    c.state = "ready"
  end
  for i = 1, #rig.names do
    local q = s.rot[i]
    if q then
      if rig.parents[i] then
        io.setRot(c.uid, c.hash[i], q)
        local p = s.lp[i]
        if p then io.setPos(c.uid, c.hash[i], p) end
      else
        local cal = c.cal[i]
        if cal then
          local lq, lp = M.TopLocal(cal, q, s.lp[i])
          io.setRot(c.uid, c.hash[i], lq)
          if lp then io.setPos(c.uid, c.hash[i], lp) end
        end
      end
    end
  end
end

function MobRec:Park(c)
  if c.parked or c.model == nil then return end
  c.parked = true
  local io = self:IO()
  pcall(function()
    local gp = io.place(c.model)
    if gp then io.setPlace(c.model, {x = gp.x, y = PARK, z = gp.z}, nil) end
  end)
end

-- the take's mobs at take time tt (timeline playing or not), moved by place
function MobRec:Apply(tt, playing, place)
  if self.recording then return end
  for _, rec in ipairs(self.mobs) do
    local f = rec.frames
    if #f > 0 and tt >= f[1].t - 1e-3 and tt <= f[#f].t + 1e-3 then
      local ok, err = pcall(self.Show, self, rec, tt, place)
      if not ok and not self.showErr then self.showErr = true; self.log("mobs: playback: %s", tostring(err)) end
    else
      local c = self.copies[rec]
      if c then self:Park(c) end
    end
  end
end

function MobRec:Hide()
  for _, c in pairs(self.copies) do self:Park(c) end
end

function MobRec:Loading()
  for _, c in pairs(self.copies) do if c.state == "loading" then return true end end
  return false
end

-- the copies go back to the game
function MobRec:Release()
  local io = self.io
  for _, c in pairs(self.copies or {}) do
    if c.model ~= nil and io then pcall(io.recycle, c.model) end
  end
  self.copies = {}
end

function MobRec:Clear()
  self:Release()
  self.mobs = {}
  self.live = {}
  self.recording = false
end

function MobRec:Serialize()
  local out = {version = 1, mobs = {}}
  for _, rec in ipairs(self.mobs) do
    local parents = {}
    for i = 1, #rec.rig.names do parents[i] = rec.rig.parents[i] or 0 end
    out.mobs[#out.mobs + 1] = {modelId = rec.modelId, name = rec.name, scale = rec.scale, start = rec.start,
      bones = rec.rig.names, parents = parents, pos = rec.rig.pos, frames = rec.frames}  -- (rig.need is worked out again)
  end
  return out
end

-- returns how many mobs were read
function MobRec:Deserialize(data)
  self:Clear()
  if type(data) ~= "table" or type(data.mobs) ~= "table" then return 0 end
  for _, d in ipairs(data.mobs) do
    if type(d) == "table" and type(d.bones) == "table" and type(d.frames) == "table" and tonumber(d.modelId) then
      local parents = {}
      for i = 1, #d.bones do
        local p = type(d.parents) == "table" and tonumber(d.parents[i]) or 0
        parents[i] = (p and p > 0 and p < i) and p or nil
      end
      local pos = {}
      for _, i in ipairs(type(d.pos) == "table" and d.pos or {}) do if tonumber(i) then pos[#pos + 1] = tonumber(i) end end
      local frames = {}
      for _, f in ipairs(d.frames) do
        if type(f) == "table" and type(f.t) == "number" and type(f.r) == "table" then frames[#frames + 1] = f end
      end
      if #frames >= 2 then
        self.mobs[#self.mobs + 1] = {modelId = tonumber(d.modelId), name = d.name, scale = tonumber(d.scale), start = d.start,
          rig = {names = d.bones, parents = parents, pos = pos}, frames = frames}
      end
    end
  end
  return #self.mobs
end

------------------------------------------------------------------------------
-- the game side
------------------------------------------------------------------------------

function M.UnityIO(opts)
  opts = opts or {}
  local log = opts.log or function() end
  local R = require 'ext.utils.reflection'
  local U32, U16, F32, STR = typeof('System.UInt32'), typeof('System.UInt16'), typeof('System.Single'), typeof('System.String')
  local MgrT = typeof('ECSModel.ECSModelResourceManager')
  local hasT = tolua.getmethod(MgrT, 'HasTransform', U32, STR)
  local isPar = tolua.getmethod(MgrT, 'IsTransformParent', U32, STR, STR)
  local stopL = tolua.getmethod(MgrT, 'StopAnimatorLayer', U32, U16, F32)
  local setR = tolua.getmethod(MgrT, 'SetRotation', U32, typeof('Unity.Mathematics.quaternion'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
  local setP = tolua.getmethod(MgrT, 'SetPosition', U32, typeof('Unity.Mathematics.float3'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
  local hashM = tolua.getmethod(typeof('ECSModel.FixedStringExtensions'), 'CalculateHash128', STR)
  local qctor = tolua.getconstructor(typeof('Unity.Mathematics.quaternion'), F32, F32, F32, F32)
  local fctor = tolua.getconstructor(typeof('Unity.Mathematics.float3'), F32, F32, F32)
  local BinderT = typeof('ECSModel.BoneTransformBinder')
  local tryBind = tolua.getmethod(MgrT, 'TryBindTransform', U32, STR, BinderT:MakeByRefType())
  local bPos, bRot, bScale, bBound = R.GetPublicMethod(BinderT, 'get_Position'), R.GetPublicMethod(BinderT, 'get_Rotation'),
    R.GetPublicMethod(BinderT, 'get_Scale'), R.GetPublicMethod(BinderT, 'get_IsBound')
  local empty = tolua.toarray({}, typeof(System.Object))
  local GetEnumerator = R.GetPublicMethod(typeof('System.Collections.IEnumerable'), 'GetEnumerator')
  local MoveNext = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'MoveNext')
  local Current = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'get_Current')
  local function field(obj, name)
    return R.GetNonPublicField(obj:GetType(), name):GetValue(obj)
  end
  -- a Dictionary's entries as key, value
  local function each(dict, fn, limit)
    local e = GetEnumerator:Invoke(dict, empty)
    local n = 0
    while MoveNext:Invoke(e, empty) and n < (limit or 5000) do
      n = n + 1
      local kv = Current:Invoke(e, empty)
      local k, v
      for _, get in ipairs({function() return kv.Key, kv.Value end, function() return kv.key, kv.value end,
          function() local T = kv:GetType(); return tolua.getmethod(T, 'get_Key'):Call(kv), tolua.getmethod(T, 'get_Value'):Call(kv) end}) do
        local ok, a, b = pcall(get)
        if ok and b ~= nil then k, v = a, b; break end
      end
      if v ~= nil then fn(k, v) end
    end
  end
  local function v3(p) return {x = p.x, y = p.y, z = p.z} end
  local function q4(q) return {x = q.x, y = q.y, z = q.z, w = q.w} end

  local io = {}
  function io.now() return UnityEngine.Time.realtimeSinceStartup end

  -- the monsters and bosses the game has loaded around you
  local mgrT
  function io.mobs()
    local mgr = Z.EntityMgr
    mgrT = mgrT or mgr:GetType()
    local out, seen = {}, {}
    for _, name in ipairs({'monsterDict_', 'bossDict_'}) do
      local ok, dict = pcall(function() return R.GetNonPublicField(mgrT, name):GetValue(mgr) end)
      if ok and dict ~= nil then
        each(dict, function(uuid, ent)
          local id = tostring(uuid)
          if not seen[id] then
            seen[id] = true
            out[#out + 1] = {id = id, uuid = uuid, ent = ent}
          end
        end)
      elseif not io.dictWarned then
        io.dictWarned = true
        log("mobs: can't read the game's %s: %s", name, tostring(dict))
      end
    end
    return out
  end
  -- ids of the mobs the game is about to remove (killed: death animation)
  function io.dying()
    local mgr = Z.EntityMgr
    mgrT = mgrT or mgr:GetType()
    local dict = R.GetNonPublicField(mgrT, 'delayRemoveEntityDict_'):GetValue(mgr)
    local set = {}
    if dict ~= nil then each(dict, function(uuid) set[tostring(uuid)] = true end) end
    return set
  end
  local function model(m)
    if m.model ~= nil then return m.model end
    local ok, mdl = pcall(function() return m.ent.Model end)
    if not ok or mdl == nil then ok, mdl = pcall(function() return tolua.getmethod(m.ent:GetType(), 'get_Model'):Call(m.ent) end) end
    if ok and mdl ~= nil then m.model = mdl end
    return m.model
  end
  function io.uidOf(mdl)
    local comp = tolua.getmethod(mdl:GetType(), 'get_ModelGoComp'):Call(mdl)
    return tolua.getmethod(comp:GetType(), 'get_EcsUID'):Call(comp)
  end
  function io.pos(m)
    local mdl = model(m)
    if mdl == nil then return nil end
    return v3(mdl:GetAttrGoPosition())
  end
  -- a mob (from io.mobs) or a model: its placement
  function io.place(m)
    local mdl = m
    if type(m) == "table" then
      mdl = model(m)
      if mdl == nil then return nil end
    end
    return v3(mdl:GetAttrGoPosition()), q4(mdl:GetAttrGoRotation())
  end
  local scaleGet, scaleSet
  local function name(m)
    local n
    pcall(function()
      local v = m.ent:GetLuaAttr(Z.PbAttrEnum("AttrName")).Value
      if v ~= nil and tostring(v) ~= "" then n = tostring(v) end
    end)
    if n then return n end
    pcall(function()
      local id = m.ent:GetLuaAttr(Z.PbAttrEnum("AttrId")).Value
      local row = Z.TableMgr.GetTable("MonsterTableMgr").GetRow(math.floor(tonumber(id)))
      if row and row.Name and tostring(row.Name) ~= "" then n = tostring(row.Name) end
    end)
    return n
  end
  function io.info(m)
    local mdl = model(m)
    if mdl == nil then return nil end
    if mdl.Loaded ~= true then return nil end
    local uid = io.uidOf(mdl)
    if uid == nil then return nil end
    local modelId = math.floor(tonumber(mdl:GetLuaAttr(Z.ModelAttr.EModelID).Value))
    local scale
    pcall(function()
      scaleGet = scaleGet or tolua.getmethod(typeof('Panda.ZGame.EntityAttrExtensions'), 'GetAttrGoScale', typeof('Panda.ZGame.ZModel'))
      scale = tonumber(scaleGet:Call(mdl))
    end)
    return {uid = uid, modelId = modelId, scale = scale, name = name(m) or ("Mob " .. tostring(modelId))}
  end

  -- every loaded mesh's bone names (the game's mesh cache), kept until a
  -- model has none of them
  local names
  function io.forgetNames() names = nil end
  function io.meshBoneNames()
    if names then return names end
    local list, seen = {}, {}
    local MeshMgrT = typeof('Panda.ZGame.ZModelMeshMgr')
    local base = tolua.getmethod(typeof('System.Type'), 'get_BaseType'):Call(MeshMgrT)
    local mgr = tolua.getmethod(base, 'get_Instance'):Call()
    assert(mgr, "mesh cache not found")
    each(field(mgr, 'modelMeshDict_'), function(_, data)
      local cfgs = tolua.getmethod(data:GetType(), 'get_ModelBonesConfig'):Call(data)
      if not cfgs then return end
      for i = 0, cfgs.Length - 1 do
        local c = cfgs[i]
        local bl = c and tolua.getfield(c:GetType(), 'Bones'):Get(c)
        if bl then
          local LT = bl:GetType()
          local count = tolua.getmethod(LT, 'get_Count'):Call(bl)
          local item = tolua.getmethod(LT, 'get_Item', typeof('System.Int32'))
          for k = 0, count - 1 do
            local n = item:Call(bl, k)
            if type(n) == "string" and not seen[n] then seen[n] = true; list[#list + 1] = n end
          end
        end
      end
    end, 4000)
    names = list
    log("mobs: %d bone names in the mesh cache", #list)
    return list
  end

  function io.has(uid, n) return hasT:Call(uid, n) == true end
  function io.isParent(uid, n, p) return isPar:Call(uid, n, p) == true end
  function io.bind(uid, n)
    local b = tolua.createinstance(BinderT)
    local ok, r, out = pcall(tryBind.Call, tryBind, uid, n, b)
    if ok and out ~= nil and type(out) ~= "boolean" then b = out end
    return b
  end
  function io.bound(b) return b ~= nil and bBound:Invoke(b, empty) == true end
  function io.world(b)
    local p, r, s = bPos:Invoke(b, empty), bRot:Invoke(b, empty), bScale:Invoke(b, empty)
    return {pos = v3(p), rot = qnorm(q4(r)), scale = s and v3(s) or nil}
  end
  function io.rot(b) return qnorm(q4(bRot:Invoke(b, empty))) end
  function io.hash(n) return hashM:Call(n) end
  function io.setRot(uid, h, q) setR:Call(uid, qctor:Call(q.x, q.y, q.z, q.w), h) end
  function io.setPos(uid, h, p) setP:Call(uid, fctor:Call(p.x, p.y, p.z), h) end
  function io.stop(uid)
    for l = 0, 7 do pcall(stopL.Call, stopL, uid, l, 0) end
  end

  -- a model's object hierarchy: {name, parent} (parent nil: on the model's
  -- root object), parents first. The model's root object itself is left out.
  local function rootGo(mdl)
    local comp = tolua.getmethod(mdl:GetType(), 'get_ModelGoComp'):Call(mdl)
    local go
    pcall(function()
      local mgo = tolua.getmethod(comp:GetType(), 'get_ModelGameObject'):Call(comp)
      go = mgo and tolua.getmethod(mgo:GetType(), 'get_Go'):Call(mgo)
    end)
    if go == nil then pcall(function() go = tolua.getmethod(comp:GetType(), 'get_UGo'):Call(comp) end) end
    return go
  end
  function io.hierarchy(mdl)
    local go = rootGo(mdl)
    if go == nil then return nil end
    local root = go.transform
    local list = {}
    local queue = {{t = root, name = nil}}
    local qi = 1
    while queue[qi] and #list < 3000 do
      local e = queue[qi]
      qi = qi + 1
      local n = e.t.childCount
      for i = 0, n - 1 do
        local c = e.t:GetChild(i)
        local cn = c.name
        list[#list + 1] = {name = cn, parent = e.name}
        queue[#queue + 1] = {t = c, name = cn}
      end
    end
    return list
  end
  -- a plain (not ECS) model, only to read its bones
  local uiFn
  function io.spawnPlain(modelId, pre)
    if not uiFn then
      uiFn = tolua.getmethod(typeof('Panda.ZGame.ZModelManager'), 'GenerateModelUI', typeof('System.Int32'), typeof('System.Int32'),
        typeof('System.Boolean'), typeof('System.Action`1[Panda.ZGame.ZModel]'), typeof('System.Action`1[Panda.ZGame.ZModel]'),
        typeof('System.Action`1[System.Exception]'), typeof('System.Boolean'))
    end
    local function keep(mdl)
      if mdl == nil then return end
      -- out of sight
      pcall(function() mdl:SetAttrGoPosition(Vector3.New(0, -5000, 0)) end)
      pre(mdl)
    end
    return uiFn:Call(Z.ModelManager, modelId, 0, false, System.Action_Panda_ZGame_ZModel(keep),
      System.Action_Panda_ZGame_ZModel(keep), System.Action_System_Exception(function(e) log("mobs: plain copy: %s", tostring(e)) end), false)
  end
  function io.loadedPlain(mdl)
    local ok, r = pcall(function() return mdl.Loaded == true end)
    return ok and r
  end

  -- copies for playback: an ECS model like the poser's spawned characters
  local makeFn
  function io.spawn(modelId, pre)
    if not makeFn then
      makeFn = tolua.getmethod(typeof('Panda.ZGame.ZModelManager'), 'GenerateModel', typeof('System.Int32'), typeof('System.Boolean'),
        typeof('Panda.ZGame.EModelCreator'), typeof('System.Action`1[Panda.ZGame.ZModel]'), typeof('Panda.ZGame.EModelLod'), typeof('System.Boolean'))
    end
    local ecs = System.Enum.ToObject(typeof('Panda.ZGame.EModelCreator'), 2)
    local lod0 = System.Enum.ToObject(typeof('Panda.ZGame.EModelLod'), 1)
    local function setup(mdl)
      if mdl == nil then return end
      pcall(function() mdl:SetAttrGoLayer(Panda.Utility.ZLayerUtils.LAYER_CHARACTER) end)
      pcall(function()
        local L = Panda.ZGame.EShowLoadType
        mdl:SetLuaAttrModelShowLoadType(L.ENone, L.ENone, L.ENone, L.EAll)
      end)
      pre(mdl)
    end
    return makeFn:Call(Z.ModelManager, modelId, false, ecs, System.Action_Panda_ZGame_ZModel(setup), lod0, false)
  end
  function io.loaded(mdl)
    local ok, r = pcall(function() return mdl.Loaded == true and io.uidOf(mdl) ~= nil end)
    return ok and r
  end
  function io.setPlace(mdl, p, q)
    if p then mdl:SetAttrGoPosition(Vector3.New(p.x, p.y, p.z)) end
    if q then mdl:SetAttrGoRotation(Quaternion.New(q.x, q.y, q.z, q.w)) end
  end
  function io.scale(mdl, s)
    scaleSet = scaleSet or tolua.getmethod(typeof('Panda.ZGame.EntityAttrExtensions'), 'SetAttrGoScale', typeof('Panda.ZGame.ZModel'), F32)
    scaleSet:Call(mdl, s)
  end
  function io.recycle(mdl) Z.ModelManager:RecycleModelByLua(mdl) end
  return io
end

return M
