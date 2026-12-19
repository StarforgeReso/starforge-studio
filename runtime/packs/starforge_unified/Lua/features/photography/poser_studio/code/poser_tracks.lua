-- Multi-character timelines: one track per character.
--
-- A take is one recording (skeleton + weapons + effects) of your character.
-- A track belongs to one character and holds a row of clips, each a piece of
-- a take (clipIn..clipOut, in take seconds), played one after the other from
-- the track's start. Every clip plays where it was recorded; the track's
-- placement (Place here / Assign) moves all of them together. A clip set to
-- join carries on from where the one before it ended instead (position and
-- facing), for stitching takes recorded in different spots.
-- A clip can crossfade in from the one before it (blend, seconds).
-- A track can also hold pose keys (poses made by hand, interpolated per key);
-- they play where no clip covers the time. On top of both go its animation
-- layers (additive or override, with a weight): fixes keyed over clips.
-- Times are scene (recording) seconds, the clock speed keys use, so slow motion
-- stretches every track alike. Bones are stored by name: a track works on any
-- character with the same skeleton.
--
-- Pure math and data, testable offline.

local M = {}

local function qmul(a, b)
  return {
    w = a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z,
    x = a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
    y = a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
    z = a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w,
  }
end
local function qnorm(q)
  local l = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
  if l < 1e-9 or l ~= l then return {x = 0, y = 0, z = 0, w = 1} end
  return {x = q.x/l, y = q.y/l, z = q.z/l, w = q.w/l}
end
local function nlerp(a, b, u)
  local bx, by, bz, bw = b.x, b.y, b.z, b.w
  if a.x*bx + a.y*by + a.z*bz + a.w*bw < 0 then bx, by, bz, bw = -bx, -by, -bz, -bw end
  return qnorm({x = a.x + (bx - a.x) * u, y = a.y + (by - a.y) * u, z = a.z + (bz - a.z) * u, w = a.w + (bw - a.w) * u})
end
local function lerp3(a, b, u)
  return {x = a.x + (b.x - a.x) * u, y = a.y + (b.y - a.y) * u, z = a.z + (b.z - a.z) * u}
end
local function yawQ(deg)
  local h = math.rad(deg) / 2
  return {x = 0, y = math.sin(h), z = 0, w = math.cos(h)}
end
local function rotY(v, deg)
  local r = math.rad(deg)
  local c, s = math.cos(r), math.sin(r)
  return {x = v.x * c + v.z * s, y = v.y, z = -v.x * s + v.z * c}
end
M.nlerp, M.yawQ = nlerp, yawQ

-- heading (degrees about up) of a rotation
function M.yawOf(q)
  local fx = 2 * (q.x * q.z + q.w * q.y)
  local fz = 1 - 2 * (q.x * q.x + q.y * q.y)
  return math.deg((math.atan2 or math.atan)(fx, fz))
end

------------------------------------------------------------------------------
-- placement: a clip's anchor point is moved to pos and turned by yaw
------------------------------------------------------------------------------

function M.Place(place, p, q)
  if not place then return p, q end
  local a = place.anchor
  local d = rotY({x = p.x - a.x, y = p.y - a.y, z = p.z - a.z}, place.yaw or 0)
  local np = {x = place.pos.x + d.x, y = place.pos.y + d.y, z = place.pos.z + d.z}
  local nq = q and qnorm(qmul(yawQ(place.yaw or 0), q)) or nil
  return np, nq
end

-- placement that puts a recorded moment (anchorPos, anchorRot) at (pos, rot)
function M.PlaceAt(anchorPos, anchorRot, pos, rot)
  return {
    anchor = {x = anchorPos.x, y = anchorPos.y, z = anchorPos.z},
    pos = {x = pos.x, y = pos.y, z = pos.z},
    yaw = M.yawOf(rot) - M.yawOf(anchorRot),
  }
end

-- move a placement by the rigid move d (which maps one point and heading to
-- another): whatever place put somewhere now goes where d sends it
function M.Compose(d, place)
  place = place or {anchor = {x = 0, y = 0, z = 0}, pos = {x = 0, y = 0, z = 0}, yaw = 0}
  local pos = M.Place(d, place.pos)
  return {anchor = place.anchor, pos = pos, yaw = (place.yaw or 0) + (d.yaw or 0)}
end

------------------------------------------------------------------------------
-- tracks and clips
------------------------------------------------------------------------------

local nextId = 0
function M.NewTrack(opts)
  opts = opts or {}
  nextId = nextId + 1
  return {
    id = nextId,
    name = opts.name,
    who = opts.who,            -- {key = member key, self = true for you}
    start = opts.start or 0,   -- scene time the first clip starts at
    place = opts.place,        -- where the first clip plays (nil: where it was recorded)
    clips = opts.clips or {},
    keys = {},                 -- pose keys
    layers = {},               -- animation layers, bottom first
    layer = 0,                 -- the layer + Key works on (0: the pose keys)
    mute = false,
  }
end

function M.NewClip(take, opts)
  opts = opts or {}
  return {take = take, clipIn = opts.clipIn, clipOut = opts.clipOut, blend = opts.blend}
end

-- crossfade lengths (seconds) a clip can blend in from the one before over
M.BLENDS = {0, 0.1, 0.25, 0.5, 1}
function M.NextBlend(b)
  for i, v in ipairs(M.BLENDS) do
    if math.abs(v - (b or 0)) < 1e-3 then return M.BLENDS[i % #M.BLENDS + 1] end
  end
  return 0
end
-- how far into a crossfade r is (0..1, eased), or nil outside one; the
-- clip before carries on past its end (or holds its last frame) meanwhile
function M.BlendAt(layout, e, r)
  local b = e.clip.blend
  if not (b and b > 0 and e.i > 1 and layout[e.i - 1]) then return nil end
  local u = (r - e.s0) / math.min(b, e.s1 - e.s0 + 1e-6)
  if u < 0 or u >= 1 then return nil end
  return u * u * (3 - 2 * u)
end

-- the part of the take a clip plays
function M.Clip(clip, duration)
  local a = clip.clipIn or 0
  local b = clip.clipOut or duration or 0
  return a, math.max(a, b)
end

-- where every clip plays: {{clip, i, s0, s1, a, b}} (scene start/stop, take in/out)
-- dur(take) -> take length in seconds
function M.Layout(track, dur)
  local out = {}
  local s = track.start or 0
  for i, c in ipairs(track.clips) do
    local a, b = M.Clip(c, dur(c.take))
    out[i] = {clip = c, i = i, s0 = s, s1 = s + (b - a), a = a, b = b}
    s = s + (b - a)
  end
  return out
end

-- the clip entry and take time at scene time r. Before the first clip: its
-- first frame; after the last: its last frame. inside = r is within a clip.
function M.Locate(layout, r)
  local n = #layout
  if n == 0 then return nil end
  if r <= layout[1].s0 then return layout[1], layout[1].a, false end
  for _, e in ipairs(layout) do
    if r <= e.s1 then return e, e.a + (r - e.s0), true end
  end
  return layout[n], layout[n].b, false
end

-- placements per clip entry: the track's, or for a joining clip, carrying on
-- from where the one before ended. sample(take, t) -> {gp, gr} or nil.
function M.Chain(track, layout, sample)
  local prevEnd
  for i, e in ipairs(layout) do
    if i == 1 or not e.clip.join then
      e.place = track.place
    else
      local f0 = sample(e.clip.take, e.a)
      if prevEnd and f0 and f0.gp and f0.gr then
        e.place = M.PlaceAt(f0.gp, f0.gr, prevEnd.gp, prevEnd.gr)
      else
        e.place = nil
      end
    end
    local f1 = sample(e.clip.take, e.b)
    if f1 and f1.gp and f1.gr then
      local gp, gr = M.Place(e.place, f1.gp, f1.gr)
      prevEnd = {gp = gp, gr = gr}
    else
      prevEnd = nil
    end
  end
  return layout
end

-- the track's span in scene time: clips, pose keys and layer keys
function M.Span(track, layout)
  local a, b
  if layout and #layout > 0 then a, b = layout[1].s0, layout[#layout].s1 end
  local function keys(k)
    if #k == 0 then return end
    a = a and math.min(a, k[1].r) or k[1].r
    b = b and math.max(b, k[#k].r) or k[#k].r
  end
  keys(track.keys)
  for _, L in ipairs(track.layers or {}) do keys(L.keys) end
  return a, b
end

-- the keys + Key and the key buttons work on, and their layer (nil: pose keys)
function M.EditKeys(track)
  local L = track.layer and track.layer > 0 and track.layers and track.layers[track.layer]
  if L then return L.keys, L end
  return track.keys, nil
end

-- split the clip under r in two (returns the index of the second half)
function M.Split(track, layout, r, minLen)
  local e, t, inside = M.Locate(layout, r)
  minLen = minLen or 1 / 60
  if not (e and inside) or t - e.a < minLen or e.b - t < minLen then return nil end
  local c = e.clip
  -- the second half carries on from the first, as it did before the split
  local second = {take = c.take, clipIn = t, clipOut = c.clipOut, join = c.join}
  if c.take == second.take then second.join = c.join end
  c.clipOut = t
  table.insert(track.clips, e.i + 1, second)
  return e.i + 1
end

------------------------------------------------------------------------------
-- pose keys {r, rot = {[bone] = q}, lp = {[bone] = vec}, gp, gr, hold}
------------------------------------------------------------------------------

local function sortKeys(keys) table.sort(keys, function(a, b) return a.r < b.r end) end

function M.PoseSet(keys, r, pose, tol)
  pose.r = r
  for i, k in ipairs(keys) do
    if math.abs(k.r - r) <= (tol or 1e-4) then
      pose.hold, pose.interp, pose.tan = k.hold, k.interp, k.tan
      keys[i] = pose
      return pose, false
    end
  end
  keys[#keys + 1] = pose
  sortKeys(keys)
  return pose, true
end

function M.PoseRemove(keys, r, tol)
  for i, k in ipairs(keys) do
    if math.abs(k.r - r) <= (tol or 1e-4) then table.remove(keys, i); return true end
  end
  return false
end

------------------------------------------------------------------------------
-- interpolation, per key (like the tangent types of animation editors):
--   auto    smooth curve through the keys: motion carries on through a key
--           instead of stopping there; clamped, so it never overshoots a key
--           (a pose that is a turning point stops there, like auto-clamped
--           tangents); the first and last keys ease
--   ease    the motion slows into this key and out of it (flat tangents)
--   linear  straight to the next key at constant speed
--   step    holds until the next key, then cuts to it
-- Each channel (every bone's rotation, positions, placement) gets its own
-- curve; rotations are curved in quaternion space and normalized.
------------------------------------------------------------------------------

M.INTERPS = {"auto", "ease", "linear", "step"}
M.INTERP_LABEL = {auto = "Auto", ease = "Ease", linear = "Linear", step = "Step"}

function M.InterpOf(k)
  if k.hold then return "step" end
  return M.INTERP_LABEL[k.interp] and k.interp or "auto"
end

function M.SetInterp(k, mode)
  k.hold = nil
  k.tan = nil  -- a mode picked again: its own curve, no hand-set handles
  k.interp = (mode ~= "auto" and M.INTERP_LABEL[mode]) and mode or nil
end

function M.NextInterp(mode)
  for i, m in ipairs(M.INTERPS) do
    if m == mode then return M.INTERPS[i % #M.INTERPS + 1] end
  end
  return "auto"
end

local C3, C4 = {"x", "y", "z"}, {"x", "y", "z", "w"}
local function qdot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w end
-- q on the same side as ref (q and -q are the same rotation)
local function align(ref, q)
  if qdot(ref, q) < 0 then return {x = -q.x, y = -q.y, z = -q.z, w = -q.w} end
  return q
end

-- slope (value per second) of component c at key j; v[j] are the values
local function tangent(keys, v, j, c)
  local k = keys[j]
  local mode = M.InterpOf(k)
  if mode == "ease" then return 0 end
  local x = v[j][c]
  local pk = keys[j - 1]
  local p = pk and M.InterpOf(pk) ~= "step" and v[j - 1] or nil  -- after a cut: starts fresh
  if mode == "linear" then
    -- coming in straight: the slope of the segment into it
    if p then return (x - p[c]) / math.max(k.r - pk.r, 1e-6) end
    return 0
  end
  local n = mode ~= "step" and v[j + 1] or nil
  if not (p and n) then return 0 end
  local tp, tn = pk.r, keys[j + 1].r
  local d1 = (x - p[c]) / math.max(k.r - tp, 1e-6)
  local d2 = (n[c] - x) / math.max(tn - k.r, 1e-6)
  if d1 * d2 <= 0 then return 0 end  -- a turning point: stop there, no overshoot
  local s = (n[c] - p[c]) / math.max(tn - tp, 1e-6)
  local lim = 3 * math.min(math.abs(d1), math.abs(d2))  -- keeps the curve monotonic
  if math.abs(s) > lim then s = s > 0 and lim or -lim end
  return s
end

-- one channel between keys i and i+1 at u (0..1 of the segment's time);
-- get(key) -> {x,y,z} or quaternion, or nil where the key doesn't have it
function M.Channel(keys, i, u, get, isQuat)
  local a, b = get(keys[i]), get(keys[i + 1])
  if not (a and b) then return a or b end
  local mode = M.InterpOf(keys[i])
  if mode == "step" then return a end
  if isQuat then b = align(a, b) end
  local comps = isQuat and C4 or C3
  local out = {}
  if mode == "linear" then
    for _, c in ipairs(comps) do out[c] = a[c] + (b[c] - a[c]) * u end
  else
    local v = {[i] = a, [i + 1] = b}
    local p = keys[i - 1] and get(keys[i - 1])
    local n = keys[i + 2] and get(keys[i + 2])
    v[i - 1] = p and isQuat and align(a, p) or p
    v[i + 2] = n and isQuat and align(b, n) or n
    local h = keys[i + 1].r - keys[i].r
    local u2, u3 = u * u, u * u * u
    local h00, h10, h01, h11 = 2 * u3 - 3 * u2 + 1, u3 - 2 * u2 + u, -2 * u3 + 3 * u2, u3 - u2
    for _, c in ipairs(comps) do
      local m0, m1 = tangent(keys, v, i, c), tangent(keys, v, i + 1, c)
      out[c] = h00 * a[c] + h10 * h * m0 + h01 * b[c] + h11 * h * m1
    end
  end
  return isQuat and qnorm(out) or out
end

------------------------------------------------------------------------------
-- hand-set tangents (graph handles): key.tan[bone][axis] = {i = in, o = out},
-- slopes in degrees per second of the bone's X/Y/Z angles (Unity euler);
-- bone "@gr" is the character's facing. A bone with handles on either end of
-- a segment is curved in X/Y/Z there, like an animation editor's F-curves.
------------------------------------------------------------------------------

M.GR = "@gr"
local AXES3 = {"x", "y", "z"}
local atan2 = math.atan2 or math.atan

-- Unity euler (degrees, -180..180) of a quaternion: Z, then X, then Y
function M.toEuler(q)
  local sx = math.max(-1, math.min(1, 2 * (q.w * q.x - q.y * q.z)))
  return {x = math.deg(math.asin(sx)),
    y = math.deg(atan2(2 * (q.w * q.y + q.x * q.z), 1 - 2 * (q.x * q.x + q.y * q.y))),
    z = math.deg(atan2(2 * (q.w * q.z + q.x * q.y), 1 - 2 * (q.x * q.x + q.z * q.z)))}
end

local function axisQ(ax, deg)
  local h = math.rad(deg) / 2
  local s_ = math.sin(h)
  return {x = ax == "x" and s_ or 0, y = ax == "y" and s_ or 0, z = ax == "z" and s_ or 0, w = math.cos(h)}
end
function M.fromEuler(e)
  return qnorm(qmul(qmul(axisQ("y", e.y), axisQ("x", e.x)), axisQ("z", e.z)))
end

local function near360(v, ref) return v + 360 * math.floor((ref - v) / 360 + 0.5) end

-- the hand-set slope of key k, bone name, axis, side ("i"/"o"), or nil
function M.TanOf(k, name, ax, side)
  local t = k.tan and k.tan[name] and k.tan[name][ax]
  return t and t[side]
end

function M.SetTan(k, name, ax, inS, outS)
  k.tan = k.tan or {}
  k.tan[name] = k.tan[name] or {}
  k.tan[name][ax] = {i = inS, o = outS}
  if M.InterpOf(k) == "step" or M.InterpOf(k) == "linear" then k.interp = nil; k.hold = nil end
end

local function hasTan(k, name) return k.tan ~= nil and k.tan[name] ~= nil end

-- a rotation channel between keys i and i+1, curved in X/Y/Z with the
-- hand-set handles (and the usual slopes where there are none)
function M.EulerChannel(keys, i, u, get, name)
  local a, b = get(keys[i]), get(keys[i + 1])
  if not (a and b) then return a or b end
  if M.InterpOf(keys[i]) == "step" and not hasTan(keys[i], name) then return a end
  local e = {}
  e[i] = M.toEuler(a)
  local function after(j, ref)
    local q = keys[j] and get(keys[j])
    if not q then return nil end
    local x = M.toEuler(q)
    return {x = near360(x.x, ref.x), y = near360(x.y, ref.y), z = near360(x.z, ref.z)}
  end
  e[i + 1] = after(i + 1, e[i])
  e[i - 1] = after(i - 1, e[i])
  e[i + 2] = after(i + 2, e[i + 1])
  local h = keys[i + 1].r - keys[i].r
  local u2, u3 = u * u, u * u * u
  local h00, h10, h01, h11 = 2 * u3 - 3 * u2 + 1, u3 - 2 * u2 + u, -2 * u3 + 3 * u2, u3 - u2
  local out = {}
  for _, ax in ipairs(AXES3) do
    local m0 = M.TanOf(keys[i], name, ax, "o")
    local m1 = M.TanOf(keys[i + 1], name, ax, "i")
    if m0 == nil then
      m0 = M.InterpOf(keys[i]) == "linear" and (e[i + 1][ax] - e[i][ax]) / math.max(h, 1e-6) or tangent(keys, e, i, ax)
    end
    if m1 == nil then m1 = tangent(keys, e, i + 1, ax) end
    out[ax] = h00 * e[i][ax] + h10 * h * m0 + h01 * e[i + 1][ax] + h11 * h * m1
  end
  return M.fromEuler(out)
end

-- the pose at scene time r, from the keys around it
function M.PoseSample(keys, r)
  local n = #keys
  if n == 0 then return nil end
  if n == 1 or r <= keys[1].r then return keys[1] end
  if r >= keys[n].r then return keys[n] end
  local i = 1
  while i < n - 1 and keys[i + 1].r <= r do i = i + 1 end
  local a, b = keys[i], keys[i + 1]
  if M.InterpOf(a) == "step" then return a end
  local span = b.r - a.r
  local u = span > 0 and (r - a.r) / span or 1
  local out = {rot = {}, lp = {}}
  local names = {}
  for name in pairs(a.rot) do names[name] = true end
  for name in pairs(b.rot) do names[name] = true end
  for name in pairs(names) do
    local get = function(k) return k.rot[name] end
    if hasTan(a, name) or hasTan(b, name) then out.rot[name] = M.EulerChannel(keys, i, u, get, name)
    else out.rot[name] = M.Channel(keys, i, u, get, true) end
  end
  names = {}
  for name in pairs(a.lp or {}) do names[name] = true end
  for name in pairs(b.lp or {}) do names[name] = true end
  for name in pairs(names) do
    out.lp[name] = M.Channel(keys, i, u, function(k) return (k.lp or {})[name] end, false)
  end
  out.gp = M.Channel(keys, i, u, function(k) return k.gp end, false)
  local getGr = function(k) return k.gr end
  if hasTan(a, M.GR) or hasTan(b, M.GR) then out.gr = M.EulerChannel(keys, i, u, getGr, M.GR)
  else out.gr = M.Channel(keys, i, u, getGr, true) end
  return out
end

------------------------------------------------------------------------------
-- animation layers, on top of a track's clips and pose keys (bottom first):
--   add       additive: each key holds the change it makes to what is below
--             (bone turns, moves); weight scales it
--   override  each key holds the pose itself; weight blends from what is
--             below to it
-- A layer only holds the bones that were changed while keying it, so a layer
-- can fix an arm over a recorded clip and leave the rest alone. Keys work as
-- pose keys do (interpolation per key).
------------------------------------------------------------------------------

M.LAYER_MODE_LABEL = {add = "Additive", override = "Override"}
local IDQ = {x = 0, y = 0, z = 0, w = 1}
local function qinv(q) return {x = -q.x, y = -q.y, z = -q.z, w = q.w} end
local function copy3(v) return v and {x = v.x, y = v.y, z = v.z} end
local function copyQ(q) return q and {x = q.x, y = q.y, z = q.z, w = q.w} end
local function sub3(a, b) return {x = a.x - b.x, y = a.y - b.y, z = a.z - b.z} end
local function add3(a, b, w) return {x = a.x + b.x * w, y = a.y + b.y * w, z = a.z + b.z * w} end
local function changedQ(a, b) return 1 - math.abs(qdot(a, b)) > 2e-7 end  -- ~0.07 degrees
local function changed3(a, b) return math.abs(a.x - b.x) + math.abs(a.y - b.y) + math.abs(a.z - b.z) > 1e-4 end

function M.NewLayer(opts)
  opts = opts or {}
  return {name = opts.name, mode = opts.mode == "override" and "override" or "add",
    weight = opts.weight or 1, mute = opts.mute == true, keys = opts.keys or {}}
end

-- a pose that can be changed without touching the keys it came from
function M.CopyPose(p)
  if not p then return nil end
  local o = {rot = {}, lp = {}, gp = copy3(p.gp), gr = copyQ(p.gr), wpn = p.wpn}
  for name, q in pairs(p.rot or {}) do o.rot[name] = copyQ(q) end
  for name, v in pairs(p.lp or {}) do o.lp[name] = copy3(v) end
  return o
end

-- from pose a to pose b by u (clip crossfades)
function M.Blend(a, b, u)
  local o = {rot = {}, lp = {}, wpn = u < 0.5 and a.wpn or b.wpn}
  for name, q in pairs(a.rot) do local qb = b.rot[name]; o.rot[name] = qb and nlerp(q, qb, u) or q end
  for name, q in pairs(b.rot) do if not o.rot[name] then o.rot[name] = q end end
  for name, v in pairs(a.lp or {}) do local vb = (b.lp or {})[name]; o.lp[name] = vb and lerp3(v, vb, u) or v end
  for name, v in pairs(b.lp or {}) do if not o.lp[name] then o.lp[name] = v end end
  if a.gp and b.gp then o.gp = lerp3(a.gp, b.gp, u) else o.gp = b.gp or a.gp end
  if a.gr and b.gr then o.gr = nlerp(a.gr, b.gr, u) else o.gr = b.gr or a.gr end
  return o
end

-- put a layer on pose (bones by name) at scene time r; changes pose
function M.ApplyLayer(pose, layer, r)
  local w = math.max(0, math.min(1, layer.weight or 1))
  if layer.mute or w <= 0 or #layer.keys == 0 then return pose end
  local s = M.PoseSample(layer.keys, r)
  if layer.mode == "override" then
    for name, q in pairs(s.rot) do local b = pose.rot[name]; pose.rot[name] = b and nlerp(b, q, w) or q end
    for name, v in pairs(s.lp or {}) do local b = pose.lp[name]; pose.lp[name] = b and lerp3(b, v, w) or v end
    if s.gp then pose.gp = pose.gp and lerp3(pose.gp, s.gp, w) or s.gp end
    if s.gr then pose.gr = pose.gr and nlerp(pose.gr, s.gr, w) or s.gr end
  else
    for name, d in pairs(s.rot) do
      local b = pose.rot[name]
      if b then pose.rot[name] = qnorm(qmul(b, w < 1 and nlerp(IDQ, d, w) or d)) end
    end
    for name, d in pairs(s.lp or {}) do local b = pose.lp[name]; if b then pose.lp[name] = add3(b, d, w) end end
    if s.gp and pose.gp then pose.gp = add3(pose.gp, s.gp, w) end
    if s.gr and pose.gr then pose.gr = qnorm(qmul(w < 1 and nlerp(IDQ, s.gr, w) or s.gr, pose.gr)) end
  end
  return pose
end

-- what a layer key holds for value v (a pose's) over base (what's below)
local function layerValue(mode, kind, v, base)
  if mode == "override" then return kind == "q" and copyQ(v) or copy3(v) end
  if kind == "q" then return qnorm(qmul(qinv(base), v)) end
  if kind == "gr" then return qnorm(qmul(v, qinv(base))) end
  return sub3(v, base)
end
-- and back: the value it gives over base
local function layerResult(mode, kind, d, base)
  if mode == "override" then return kind == "q" and copyQ(d) or kind == "gr" and copyQ(d) or copy3(d) end
  if kind == "q" then return qnorm(qmul(base, d)) end
  if kind == "gr" then return qnorm(qmul(d, base)) end
  return add3(base, d, 1)
end

-- the channels a layer holds: {rot = {[name] = true}, lp = {...}, gp, gr}
function M.LayerChannels(layer)
  local ch = {rot = {}, lp = {}}
  for _, k in ipairs(layer.keys) do
    for name in pairs(k.rot) do ch.rot[name] = true end
    for name in pairs(k.lp or {}) do ch.lp[name] = true end
    if k.gp then ch.gp = true end
    if k.gr then ch.gr = true end
  end
  return ch
end

-- key layer at r so the character shows pose there (at full weight).
-- below(r) -> the pose under the layer at r (bones by name). Holds the
-- channels pose changes from below, plus the ones the layer already has;
-- channels new to the layer are added to its other keys as "no change".
-- Returns the key, whether it was added, and how many bones it holds.
function M.LayerKey(layer, r, pose, below, tol)
  local base = below(r)
  if not base then return nil end
  local mode = layer.mode
  local ch = M.LayerChannels(layer)
  local key = {rot = {}, lp = {}}
  local nb = 0
  for name, q in pairs(pose.rot) do
    local b = base.rot[name]
    if b and (ch.rot[name] or changedQ(b, q)) then key.rot[name] = layerValue(mode, "q", q, b); nb = nb + 1 end
  end
  for name, v in pairs(pose.lp or {}) do
    local b = base.lp and base.lp[name]
    if b and (ch.lp[name] or changed3(b, v)) then key.lp[name] = layerValue(mode, "v", v, b) end
  end
  if pose.gp and base.gp and (ch.gp or changed3(base.gp, pose.gp)) then key.gp = layerValue(mode, "v", pose.gp, base.gp) end
  if pose.gr and base.gr and (ch.gr or changedQ(base.gr, pose.gr)) then key.gr = layerValue(mode, "gr", pose.gr, base.gr) end
  tol = tol or 1e-4
  for _, k in ipairs(layer.keys) do
    if math.abs(k.r - r) > tol then
      local kb
      local function at() kb = kb or below(k.r) or base; return kb end
      local function none(kind, have) return mode == "add" and (kind == "q" or kind == "gr") and copyQ(IDQ)
        or mode == "add" and {x = 0, y = 0, z = 0} or (kind == "v" and copy3(have) or copyQ(have)) end
      for name in pairs(key.rot) do
        if not k.rot[name] then k.rot[name] = none("q", mode == "override" and at().rot[name]) end
      end
      k.lp = k.lp or {}
      for name in pairs(key.lp) do
        if not k.lp[name] then k.lp[name] = none("v", mode == "override" and at().lp[name]) end
      end
      if key.gp and not k.gp then k.gp = none("v", mode == "override" and at().gp) end
      if key.gr and not k.gr then k.gr = none("gr", mode == "override" and at().gr) end
    end
  end
  local k, added = M.PoseSet(layer.keys, r, key, tol)
  return k, added, nb
end

-- switch a layer between add and override, keeping what it shows at its keys
function M.SetLayerMode(layer, mode, below)
  if layer.mode == mode then return end
  for _, k in ipairs(layer.keys) do
    local base = below(k.r)
    if base then
      local function conv(kind, d, b)
        if not (d and b) then return d end
        return layerValue(mode, kind, layerResult(layer.mode, kind, d, b), b)
      end
      for name, d in pairs(k.rot) do k.rot[name] = conv("q", d, base.rot[name]) end
      for name, d in pairs(k.lp or {}) do k.lp[name] = conv("v", d, base.lp and base.lp[name]) end
      k.gp = conv("v", k.gp, base.gp)
      k.gr = conv("gr", k.gr, base.gr)
    end
  end
  layer.mode = mode
end

------------------------------------------------------------------------------
-- undo snapshots: plain data copied and compared
------------------------------------------------------------------------------

function M.Copy(v)
  if type(v) ~= "table" then return v end
  local o = {}
  for k, x in pairs(v) do o[k] = M.Copy(x) end
  return o
end

function M.Same(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, x in pairs(a) do if not M.Same(x, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

------------------------------------------------------------------------------
-- graph view helpers
------------------------------------------------------------------------------

-- angles (degrees) without the jumps at +-180, so a turn reads as a curve
function M.Unwrap(v)
  for j = 2, #v do
    while v[j] - v[j - 1] > 180 do v[j] = v[j] - 360 end
    while v[j] - v[j - 1] < -180 do v[j] = v[j] + 360 end
  end
  return v
end

-- lo, hi of some value lists, padded so the curves don't touch the edges
function M.GraphRange(lists)
  local lo, hi
  for _, v in ipairs(lists) do
    for _, x in ipairs(v) do
      if x == x then lo = lo and math.min(lo, x) or x; hi = hi and math.max(hi, x) or x end
    end
  end
  if not lo then return -1, 1 end
  if hi - lo < 1e-6 then return lo - 1, hi + 1 end
  local pad = (hi - lo) * 0.06
  return lo - pad, hi + pad
end

------------------------------------------------------------------------------
-- files
------------------------------------------------------------------------------

local function isVec(v) return type(v) == "table" and type(v.x) == "number" and type(v.y) == "number" and type(v.z) == "number" end
local function isQuat(q) return isVec(q) and type(q.w) == "number" end
local function isPlace(pl) return type(pl) == "table" and isVec(pl.anchor) and isVec(pl.pos) and type(pl.yaw) == "number" end

function M.Serialize(track)
  local clips = {}
  for i, c in ipairs(track.clips) do clips[i] = {take = c.take, clipIn = c.clipIn, clipOut = c.clipOut, join = c.join, blend = c.blend} end
  local layers = {}
  for i, L in ipairs(track.layers or {}) do
    layers[i] = {name = L.name, mode = L.mode, weight = L.weight, mute = L.mute or nil, keys = L.keys}
  end
  -- keyVer 2: keys without an interpolation are auto (before: ease)
  return {name = track.name, who = track.who, start = track.start, place = track.place,
    mute = track.mute or nil, clips = clips, keys = track.keys, keyVer = 2,
    layers = #layers > 0 and layers or nil, layer = (track.layer or 0) > 0 and track.layer or nil}
end

local function readKeys(list, older)
  local keys = {}
  for _, k in ipairs(type(list) == "table" and list or {}) do
    if type(k) == "table" and type(k.r) == "number" and type(k.rot) == "table" then
      local rot, lp = {}, {}
      for name, q in pairs(k.rot) do if isQuat(q) then rot[name] = q end end
      for name, v in pairs(type(k.lp) == "table" and k.lp or {}) do if isVec(v) then lp[name] = v end end
      keys[#keys + 1] = {r = k.r, rot = rot, lp = lp, gp = isVec(k.gp) and k.gp or nil,
        gr = isQuat(k.gr) and k.gr or nil}
      if type(k.tan) == "table" then
        local tan = {}
        for name, axes in pairs(k.tan) do
          if type(axes) == "table" then
            for _, ax in ipairs(AXES3) do
              local t = axes[ax]
              if type(t) == "table" and (type(t.i) == "number" or type(t.o) == "number") then
                tan[name] = tan[name] or {}
                tan[name][ax] = {i = type(t.i) == "number" and t.i or nil, o = type(t.o) == "number" and t.o or nil}
              end
            end
          end
        end
        if next(tan) then keys[#keys].tan = tan end
      end
      if k.hold == true then keys[#keys].interp = "step"
      elseif M.INTERP_LABEL[k.interp] and k.interp ~= "auto" then keys[#keys].interp = k.interp
      elseif older then keys[#keys].interp = "ease" end  -- how they played before
    end
  end
  sortKeys(keys)
  return keys
end

local function readClip(c, ntakes)
  if type(c) ~= "table" or type(c.take) ~= "number" or c.take < 1 or c.take > (ntakes or 0) then return nil end
  local clip = {take = math.floor(c.take)}
  if type(c.clipIn) == "number" and c.clipIn > 0 then clip.clipIn = c.clipIn end
  if type(c.clipOut) == "number" and c.clipOut > (clip.clipIn or 0) then clip.clipOut = c.clipOut end
  if c.join == true then clip.join = true end
  if type(c.blend) == "number" and c.blend > 0 then clip.blend = c.blend end
  return clip
end

-- nil if it's not a usable track. Reads the earlier one-take-per-track
-- format too (kind = "take" / "pose").
function M.Deserialize(d, ntakes)
  if type(d) ~= "table" then return nil end
  local t = M.NewTrack({name = type(d.name) == "string" and d.name or nil})
  if type(d.who) == "table" then t.who = {self = d.who.self == true or nil, key = d.who.key} end
  t.mute = d.mute == true
  if isPlace(d.place) then t.place = d.place end
  if d.kind == "take" then
    local c = readClip(d, ntakes)
    if not c then return nil end
    t.clips = {c}
    t.start = type(d.offset) == "number" and d.offset or 0
  elseif d.kind == "pose" then
    t.keys = readKeys(d.keys, true)
  elseif d.kind == nil then
    t.start = type(d.start) == "number" and d.start or 0
    for _, c in ipairs(type(d.clips) == "table" and d.clips or {}) do
      local clip = readClip(c, ntakes)
      if clip then t.clips[#t.clips + 1] = clip end
    end
    t.keys = readKeys(d.keys, d.keyVer ~= 2)
    for _, L in ipairs(type(d.layers) == "table" and d.layers or {}) do
      if type(L) == "table" then
        t.layers[#t.layers + 1] = M.NewLayer({name = type(L.name) == "string" and L.name or nil, mode = L.mode,
          weight = type(L.weight) == "number" and math.max(0, math.min(1, L.weight)) or 1, mute = L.mute,
          keys = readKeys(L.keys)})
      end
    end
    if type(d.layer) == "number" and t.layers[d.layer] then t.layer = d.layer end
  else
    return nil
  end
  return t
end

return M
