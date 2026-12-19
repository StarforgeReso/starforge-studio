-- Motion recorder: samples a character's placement and full skeleton (every
-- bone's local rotation, plus the hips/root local positions) at a fixed rate,
-- so walking, combat skills, emotes - anything the game animates - can be
-- played back or scrubbed in photo mode through the poser.
--
-- The recorder only reads (ECS bone binders and the model's position); it
-- never sends anything to the game or server.

local M = {}

local function nlerp(a, b, u)
  -- shortest-path normalized lerp of two quaternions given as 4 numbers
  local ax, ay, az, aw = a[1], a[2], a[3], a[4]
  local bx, by, bz, bw = b[1], b[2], b[3], b[4]
  if ax * bx + ay * by + az * bz + aw * bw < 0 then bx, by, bz, bw = -bx, -by, -bz, -bw end
  local x, y, z, w = ax + (bx - ax) * u, ay + (by - ay) * u, az + (bz - az) * u, aw + (bw - aw) * u
  local l = math.sqrt(x * x + y * y + z * z + w * w)
  if l < 1e-9 then return {0, 0, 0, 1} end
  return {x / l, y / l, z / l, w / l}
end
M.nlerp = nlerp

local function qmul(a, b)
  return {
    w = a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z,
    x = a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
    y = a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
    z = a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w,
  }
end
local function qconj(q) return {x = -q.x, y = -q.y, z = -q.z, w = q.w} end
local function qrot(q, v)
  local p = qmul(qmul(q, {x = v.x, y = v.y, z = v.z, w = 0}), qconj(q))
  return {x = p.x, y = p.y, z = p.z}
end
local function qnorm(q)
  local l = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
  if l < 1e-9 or l ~= l then return {x = 0, y = 0, z = 0, w = 1} end
  return {x = q.x/l, y = q.y/l, z = q.z/l, w = q.w/l}
end
local function lerp3(a, b, u)
  return {x = a.x + (b.x - a.x) * u, y = a.y + (b.y - a.y) * u, z = a.z + (b.z - a.z) * u}
end

local Recorder = {}
Recorder.__index = Recorder

-- names: bone names in pack order; parents: index -> parent index;
-- posBones: indices whose local position is recorded too (hips, root)
-- io: {bound(b), pos(b), rot(b), scale(b)} reading a bone binder
function M.New(names, parents, posBones, io, opts)
  opts = opts or {}
  return setmetatable({
    names = names, parents = parents, posBones = posBones, io = io,
    fps = opts.fps or 30, maxSeconds = opts.maxSeconds or 180,
    smooth = opts.smooth ~= false,  -- playback curves through 4 frames (else straight between 2)
    frames = {}, recording = false,
  }, Recorder)
end

-- source: {model = ZModel, binders = {...}} (binders in pack order)
function Recorder:Start(source, now)
  self.frames = {}
  self.source = source
  self.recording = true
  self.t0 = now
  self.lastSample = nil
  self.skipped = 0
  self.static = 0     -- frames identical to the one before (nothing animated)
  self.rebinds = 0
end

-- the character's model/skeleton changed while recording: read the new one
function Recorder:SetSource(source)
  self.source = source
  self.rebinds = (self.rebinds or 0) + 1
end

local function sameFrame(a, b)
  if not (a and b) then return false end
  local ra, rb = a.r, b.r
  for k = 1, #ra do
    if math.abs(ra[k] - rb[k]) > 1e-6 then return false end
  end
  return true
end

function Recorder:Stop()
  self.recording = false
  self.source = nil
end

function Recorder:Duration()
  local n = #self.frames
  return n > 0 and self.frames[n].t or 0
end

-- read one frame from the source; nil if the skeleton isn't bound
function Recorder:Capture(t)
  local src, io = self.source, self.io
  local b = src.binders
  local n = #self.names
  if not (b[1] and io.bound(b[1])) then return nil end
  local wr, wp = {}, {}
  for i = 1, n do
    if b[i] and io.bound(b[i]) then
      wr[i] = qnorm(io.rot(b[i]))
      wp[i] = io.pos(b[i])
    end
  end
  local r = {}
  for i = 2, n do
    local p = self.parents[i]
    local q
    if wr[i] and p and wr[p] then q = qnorm(qmul(qconj(wr[p]), wr[i])) else q = {x = 0, y = 0, z = 0, w = 1} end
    local k = (i - 2) * 4
    r[k + 1], r[k + 2], r[k + 3], r[k + 4] = q.x, q.y, q.z, q.w
  end
  local lp = {}
  for _, i in ipairs(self.posBones) do
    local p = self.parents[i]
    if wp[i] and p and wp[p] and wr[p] then
      local d = qrot(qconj(wr[p]), {x = wp[i].x - wp[p].x, y = wp[i].y - wp[p].y, z = wp[i].z - wp[p].z})
      local s = io.scale(b[p]) or {x = 1, y = 1, z = 1}
      local function div(a, c) if math.abs(c) < 1e-6 then return a end return a / c end
      lp[tostring(i)] = {x = div(d.x, s.x), y = div(d.y, s.y), z = div(d.z, s.z)}
    end
  end
  local frame = {t = t, r = r, lp = lp}
  pcall(function()
    local gp, gr = src.model:GetAttrGoPosition(), src.model:GetAttrGoRotation()
    frame.gp = {x = gp.x, y = gp.y, z = gp.z}
    frame.gr = {x = gr.x, y = gr.y, z = gr.z, w = gr.w}
  end)
  return frame
end

-- call every frame; returns false when recording stopped by itself
function Recorder:Tick(now)
  if not self.recording then return true end
  local t = now - self.t0
  if t > self.maxSeconds then self:Stop(); return false end
  if self.lastSample and now - self.lastSample < 1 / self.fps - 1e-4 then return true end
  local ok, frame = pcall(self.Capture, self, t)
  if ok and frame then
    if sameFrame(frame, self.frames[#self.frames]) then self.static = self.static + 1 end
    self.frames[#self.frames + 1] = frame
    self.lastSample = now
  else
    self.skipped = self.skipped + 1
    if not ok then self.lastError = frame end
  end
  return true
end

-- frame index at or before t
function Recorder:Find(t)
  local f = self.frames
  local lo, hi = 1, #f
  if hi == 0 then return nil end
  if t <= f[1].t then return 1 end
  if t >= f[hi].t then return hi end
  while hi - lo > 1 do
    local mid = math.floor((lo + hi) / 2)
    if f[mid].t <= t then lo = mid else hi = mid end
  end
  return lo
end

-- Playback between recorded frames. Smooth (default): a cubic curve through
-- the four frames around t (time-aware Catmull-Rom: the slope at each frame
-- comes from its neighbours and the real time between them, since frames
-- arrive at the game's frame rate), so slow motion flows through every frame
-- instead of moving in straight pieces. A jump between two frames (a
-- teleport, a skeleton swap) stays a straight blend and isn't curved across.
local JUMP_SPEED = 20  -- m/s: faster than this between two frames is a jump
local JUMP_DOT = 0.5   -- quaternion dot: a turn of more than 120 degrees in one frame

local function cubic(y0, y1, y2, y3, t0, t1, t2, t3, u)
  local h = t2 - t1
  local s = (y2 - y1) / h
  local m1 = y0 and (y2 - y0) / math.max(t2 - t0, 1e-6) or s
  local m2 = y3 and (y3 - y1) / math.max(t3 - t1, 1e-6) or s
  local u2, u3 = u * u, u * u * u
  return (2 * u3 - 3 * u2 + 1) * y1 + (u3 - 2 * u2 + u) * h * m1 + (-2 * u3 + 3 * u2) * y2 + (u3 - u2) * h * m2
end
M.cubic = cubic

local function qd(a, b) return a[1] * b[1] + a[2] * b[2] + a[3] * b[3] + a[4] * b[4] end
local function flip(q) return {-q[1], -q[2], -q[3], -q[4]} end
local function side(ref, q) if qd(ref, q) < 0 then return flip(q) end return q end

-- quaternions (4 numbers) qp, qa, qb, qn at times tp, ta, tb, tn (qp/qn may be nil)
local function qcubic(qp, qa, qb, qn, tp, ta, tb, tn, u)
  qb = side(qa, qb)
  if qd(qa, qb) < JUMP_DOT then return nlerp(qa, qb, u) end
  if qp then qp = side(qa, qp); if qd(qp, qa) < JUMP_DOT then qp = nil end end
  if qn then qn = side(qb, qn); if qd(qb, qn) < JUMP_DOT then qn = nil end end
  local o = {}
  for c = 1, 4 do o[c] = cubic(qp and qp[c], qa[c], qb[c], qn and qn[c], tp, ta, tb, tn, u) end
  local l = math.sqrt(o[1] * o[1] + o[2] * o[2] + o[3] * o[3] + o[4] * o[4])
  if l < 1e-9 then return nlerp(qa, qb, u) end
  return {o[1] / l, o[2] / l, o[3] / l, o[4] / l}
end
M.qcubic = qcubic

local function dist(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2) end
-- points {x,y,z}; a jump between two of them breaks the curve there
local function vcubic(vp, va, vb, vn, tp, ta, tb, tn, u)
  if dist(va, vb) > JUMP_SPEED * math.max(tb - ta, 1 / 60) then return lerp3(va, vb, u) end
  if vp and dist(vp, va) > JUMP_SPEED * math.max(ta - tp, 1 / 60) then vp = nil end
  if vn and dist(vb, vn) > JUMP_SPEED * math.max(tn - tb, 1 / 60) then vn = nil end
  return {x = cubic(vp and vp.x, va.x, vb.x, vn and vn.x, tp, ta, tb, tn, u),
    y = cubic(vp and vp.y, va.y, vb.y, vn and vn.y, tp, ta, tb, tn, u),
    z = cubic(vp and vp.z, va.z, vb.z, vn and vn.z, tp, ta, tb, tn, u)}
end

-- pose at time t, interpolated: {rot = {[i] = {x,y,z,w}}, lp = {[i] = vec}, gp, gr}
function Recorder:Sample(t)
  local i = self:Find(t)
  if not i then return nil end
  local f = self.frames
  local a = f[i]
  local b = f[math.min(i + 1, #f)]
  local u = 0
  if b ~= a and b.t > a.t then u = math.max(0, math.min(1, (t - a.t) / (b.t - a.t))) end
  local curve = self.smooth ~= false and u > 0 and b ~= a
  local p = curve and f[i - 1] or nil
  local nx = curve and f[i + 2] or nil
  local tp, tn = p and p.t or a.t, nx and nx.t or b.t
  local out = {rot = {}, lp = {}}
  local n = #self.names
  for bi = 2, n do
    local k = (bi - 2) * 4
    local qa = {a.r[k + 1], a.r[k + 2], a.r[k + 3], a.r[k + 4]}
    local q = qa
    if u > 0 then
      local qb = {b.r[k + 1], b.r[k + 2], b.r[k + 3], b.r[k + 4]}
      if curve then
        local qp = p and p.r[k + 4] and {p.r[k + 1], p.r[k + 2], p.r[k + 3], p.r[k + 4]} or nil
        local qn = nx and nx.r[k + 4] and {nx.r[k + 1], nx.r[k + 2], nx.r[k + 3], nx.r[k + 4]} or nil
        q = qcubic(qp, qa, qb, qn, tp, a.t, b.t, tn, u)
      else
        q = nlerp(qa, qb, u)
      end
    end
    out.rot[bi] = {x = q[1], y = q[2], z = q[3], w = q[4]}
  end
  for key, pa in pairs(a.lp) do
    local pb = b.lp[key] or pa
    if curve and u > 0 then
      out.lp[tonumber(key)] = vcubic(p and p.lp[key], pa, pb, nx and nx.lp[key], tp, a.t, b.t, tn, u)
    else
      out.lp[tonumber(key)] = lerp3(pa, pb, u)
    end
  end
  if a.gp then
    if b.gp and curve then out.gp = vcubic(p and p.gp, a.gp, b.gp, nx and nx.gp, tp, a.t, b.t, tn, u)
    else out.gp = b.gp and lerp3(a.gp, b.gp, u) or a.gp end
  end
  if a.gr then
    local q = a.gr
    if b.gr and u > 0 then
      local ga, gb = {a.gr.x, a.gr.y, a.gr.z, a.gr.w}, {b.gr.x, b.gr.y, b.gr.z, b.gr.w}
      local r
      if curve then
        r = qcubic(p and p.gr and {p.gr.x, p.gr.y, p.gr.z, p.gr.w}, ga, gb,
          nx and nx.gr and {nx.gr.x, nx.gr.y, nx.gr.z, nx.gr.w}, tp, a.t, b.t, tn, u)
      else
        r = nlerp(ga, gb, u)
      end
      q = {x = r[1], y = r[2], z = r[3], w = r[4]}
    end
    out.gr = q
  end
  -- weapons: blend between the two frames when they hang from the same bone
  if a.wpn then
    local wb = {}
    for _, w in ipairs(b.wpn or {}) do wb[w.slot] = w end
    out.wpn = {}
    for _, w in ipairs(a.wpn) do
      local o = w
      local n = wb[w.slot]
      if u > 0 and n and n.bone == w.bone and n.mount == w.mount and w.rel and n.rel then
        local r = nlerp({w.rel.rot.x, w.rel.rot.y, w.rel.rot.z, w.rel.rot.w}, {n.rel.rot.x, n.rel.rot.y, n.rel.rot.z, n.rel.rot.w}, u)
        o = {slot = w.slot, mount = w.mount, bone = w.bone, shown = w.shown,
          rel = {pos = lerp3(w.rel.pos, n.rel.pos, u), rot = {x = r[1], y = r[2], z = r[3], w = r[4]}}}
      end
      out.wpn[#out.wpn + 1] = o
    end
  end
  return out
end

-- files store bone names, so a recording survives skeleton list changes
function Recorder:Serialize()
  return {version = 1, fps = self.fps, bones = self.names, frames = self.frames}
end

function Recorder:Deserialize(data)
  if type(data) ~= "table" or type(data.frames) ~= "table" or type(data.bones) ~= "table" then
    return false, "not a recording"
  end
  local index = {}
  for i, n in ipairs(self.names) do index[n] = i end
  -- map file bone k -> our bone index
  local map, matched = {}, 0
  for k, n in ipairs(data.bones) do
    if index[n] then map[k] = index[n]; matched = matched + 1 end
  end
  if matched == 0 then return false, "no matching bones" end
  local n = #self.names
  local frames = {}
  for _, f in ipairs(data.frames) do
    if type(f) == "table" and type(f.t) == "number" and type(f.r) == "table" then
      local r = {}
      for bi = 2, n do
        local k = (bi - 2) * 4
        r[k + 1], r[k + 2], r[k + 3], r[k + 4] = 0, 0, 0, 1
      end
      for k = 2, #data.bones do
        local bi = map[k]
        local src = (k - 2) * 4
        if bi and bi >= 2 and type(f.r[src + 4]) == "number" then
          local dst = (bi - 2) * 4
          r[dst + 1], r[dst + 2], r[dst + 3], r[dst + 4] = f.r[src + 1], f.r[src + 2], f.r[src + 3], f.r[src + 4]
        end
      end
      local lp = {}
      for key, v in pairs(type(f.lp) == "table" and f.lp or {}) do
        local bi = map[tonumber(key)]
        if bi and type(v) == "table" then lp[tostring(bi)] = v end
      end
      frames[#frames + 1] = {t = f.t, r = r, lp = lp, gp = f.gp, gr = f.gr, wpn = type(f.wpn) == "table" and f.wpn or nil}
    end
  end
  self.frames = frames
  self.recording = false
  return true
end

return M
