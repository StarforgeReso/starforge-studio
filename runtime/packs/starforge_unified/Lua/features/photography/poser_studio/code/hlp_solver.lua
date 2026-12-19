-- Drives the HLP_* corrective bones from the posed skeleton using the
-- constraints in ext.camera.hlp_constraints.
--
-- Everything is relative to the captured pose: in the captured (animated) pose the
-- helpers already hold the values the rig baked, so each helper is recomputed as
-- its captured rotation plus the constraint applied to its driver's change since
-- capture. Slide scales use the absolute elbow/knee bend.
--
-- Rotations are plain tables {x,y,z,w}; local rotations are child-in-parent
-- (world_child = world_parent * local).

local C = require 'ext.camera.hlp_constraints'
local atan2 = math.atan2 or math.atan

local function mul(a, b)
  return {
    w = a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z,
    x = a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
    y = a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
    z = a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w,
  }
end
local function conj(q) return {x = -q.x, y = -q.y, z = -q.z, w = q.w} end
local function norm(q)
  local l = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
  if l < 1e-9 or l ~= l then return {x = 0, y = 0, z = 0, w = 1} end
  return {x = q.x/l, y = q.y/l, z = q.z/l, w = q.w/l}
end
local function rotate(q, v)
  local p = mul(mul(q, {x = v.x, y = v.y, z = v.z, w = 0}), conj(q))
  return {x = p.x, y = p.y, z = p.z}
end
local function vnorm(v)
  local l = math.sqrt(v.x*v.x + v.y*v.y + v.z*v.z)
  if l < 1e-9 then return nil end
  return {x = v.x/l, y = v.y/l, z = v.z/l}
end
local function axisAngle(a, rad)
  local s = math.sin(rad * 0.5)
  return {x = a.x*s, y = a.y*s, z = a.z*s, w = math.cos(rad * 0.5)}
end
local function pos(q) if q.w < 0 then return {x = -q.x, y = -q.y, z = -q.z, w = -q.w} end return q end

-- signed twist angle (radians) of q about unit axis a
local function twistAngle(q, a)
  q = pos(q)
  local p = q.x*a.x + q.y*a.y + q.z*a.z
  return 2 * atan2(p, q.w)
end
-- q with its twist about a removed (q = swing * twist)
local function swing(q, a)
  return norm(mul(q, conj(axisAngle(a, twistAngle(q, a)))))
end
-- slerp(identity, q, w)
local function scaleRot(q, w)
  q = pos(norm(q))
  local s = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z)
  if s < 1e-9 then return {x = 0, y = 0, z = 0, w = 1} end
  local ang = 2 * atan2(s, q.w)
  return axisAngle({x = q.x/s, y = q.y/s, z = q.z/s}, ang * w)
end

local X = {x = 1, y = 0, z = 0}
local Z = {x = 0, y = 0, z = 1}
local IDENT = {x = 0, y = 0, z = 0, w = 1}

local Solver = {}
Solver.__index = Solver

-- bones: index -> {name, parent}; boneIndex: name -> index
-- variant: rig variant from hlp_constraints.variants ("game" by default)
function Solver.New(bones, boneIndex, variant)
  local self = setmetatable({list = {}, isHelper = {}}, Solver)
  for _, e in ipairs(C.Build(variant)) do
    local h, d, p = boneIndex[e.hlp], boneIndex[e.driver], boneIndex[e.parent]
    local tip = e.tip and boneIndex[e.tip]
    local dc = e.driverChild and boneIndex[e.driverChild]
    if dc and bones[dc].parent ~= d then dc = nil end
    if h and d and p and bones[h].parent == p and (not e.tip or tip) then
      local B = C.bind[e.driver] or IDENT
      table.insert(self.list, {e = e, h = h, d = d, dc = dc, p = p, tip = tip, B = B, Binv = conj(B), Baxis = rotate(B, X)})
      self.isHelper[h] = true
    end
  end
  return self
end

-- Twist of the helper's parent about its own X since capture (in-game the
-- segment itself may carry twist; the rig's distal helpers assume it doesn't).
local function segTwist(st, p)
  return twistAngle(mul(conj(st.orig[p]), st.rot[p]), X)
end

-- Each model below is evaluated for the current driver rotation q and for the
-- captured one qc; the helper gets the difference on top of its captured value.
-- That equals the fitted model whenever the captured helper matched the rig.

-- Returns rotations {[i] = q} and scales {[i] = {x,y,z}} for every helper.
function Solver:Solve(st)
  local rots, scales = {}, {}
  for _, c in ipairs(self.list) do
    local e, h, d, p = c.e, c.h, c.d, c.p
    if st.skip[h] or st.skip[d] or st.skip[p] or (c.tip and st.skip[c.tip]) or (c.dc and st.skip[c.dc]) then goto continue end
    local Hc, q, qc, w = st.orig[h], st.rot[d], st.orig[d], e.w
    if c.dc then
      -- driver = driver * its child (the hand turns on either bone)
      q, qc = mul(q, st.rot[c.dc]), mul(qc, st.orig[c.dc])
    end
    local mode = e.mode
    if mode == "counterTwist" then
      -- H = H0 * AA(X, -w * tw(B^-1 * P, X)), driver = the helper's parent
      local t = twistAngle(mul(c.Binv, q), X) - twistAngle(mul(c.Binv, qc), X)
      rots[h] = norm(mul(Hc, axisAngle(X, -w * t)))
    elseif mode == "distalTwist" then
      -- H = AA(X, w * tw(D * B^-1, X)) * H0, minus (1-w) of any segment twist
      local td = twistAngle(mul(q, c.Binv), X) - twistAngle(mul(qc, c.Binv), X)
      local ts = segTwist(st, p)
      rots[h] = norm(mul(axisAngle(X, w * (td + ts) - ts), Hc))
    elseif mode == "hinge" then
      -- H = AA(Z, w * tw(D * B^-1, Z)) * H0
      local t = twistAngle(mul(q, c.Binv), Z) - twistAngle(mul(qc, c.Binv), Z)
      rots[h] = norm(mul(axisAngle(Z, w * t), Hc))
    elseif mode == "swing" then
      -- H = (w * sw(D * B^-1, B*X)) * H0
      local s = scaleRot(swing(mul(q, c.Binv), c.Baxis), w)
      local sc = scaleRot(swing(mul(qc, c.Binv), c.Baxis), w)
      rots[h] = norm(mul(mul(s, conj(sc)), Hc))
    elseif mode == "orient" then
      -- H = (w * (D * B^-1)) * H0, minus (1-w) of any segment twist
      local o = scaleRot(mul(q, c.Binv), w)
      local oc = scaleRot(mul(qc, c.Binv), w)
      local ts = segTwist(st, p)
      rots[h] = norm(mul(axisAngle(X, -(1 - w) * ts), mul(mul(o, conj(oc)), Hc)))
    elseif mode == "slide" then
      -- bend = angle between upper segment (parent -> joint) and lower (joint -> tip),
      -- both in the joint's parent frame; scale = (cos(b/2), 1/cos(b/4), 1)
      local u = vnorm(st.offset[d])
      local v = vnorm(rotate(q, st.offset[c.tip]))
      if u and v then
        local b = math.acos(math.max(-1, math.min(1, u.x*v.x + u.y*v.y + u.z*v.z)))
        scales[h] = {x = math.max(math.cos(b * 0.5), e.minX or 0), y = 1 / math.cos(b * 0.25), z = 1}
      end
    end
    ::continue::
  end
  return rots, scales
end

Solver._test = {twistAngle = twistAngle, swing = swing, scaleRot = scaleRot, axisAngle = axisAngle, mul = mul, rotate = rotate}
return Solver
