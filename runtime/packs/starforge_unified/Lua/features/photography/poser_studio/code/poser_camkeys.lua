-- Camera keys for the timeline, MMD style.
--
-- A key is an orbit camera: a target point, a distance from it, the camera's
-- angles (pitch, yaw, tilt in degrees, Unity euler) and a field of view. The
-- camera sits `dist` behind the target along its view direction. Each of the
-- six channels (target X, Y, Z, rotation, distance, FOV) gets its own timing
-- curve on every segment: a cubic Bezier from (0,0) to (1,1) with two control
-- points, like MMD's interpolation curves. Interpolating the target, distance
-- and angles separately is what gives orbiting, swooping camera moves.
--
-- Segment paths (key.interp, on the key that starts the segment):
--   spline  smooth path through all keys (time-aware Catmull-Rom), timed by
--           the curves; default
--   linear  straight from key to key, timed by the curves
--   hold    stay on the key until the next one (a cut)
-- Two keys at most one frame apart are a cut too, like in MMD.
--
-- A key can follow a bone: it stores its target as an offset from that bone,
-- and the bone's live position is added when sampling.
--
-- Pure math: no Unity calls, so it can be tested offline.

local M = {}

M.FPS = 30
-- rot: pitch and yaw; tilt: the dutch angle (falls back to rot's curve)
M.CHANNELS = {"x", "y", "z", "rot", "tilt", "dist", "fov"}
M.CHANNEL_LABEL = {x = "X", y = "Y", z = "Z", rot = "Rotation", tilt = "Tilt", dist = "Distance", fov = "FOV"}
M.PATHS = {"spline", "linear", "hold"}
M.PATH_LABEL = {spline = "Spline", linear = "Linear", hold = "Cut"}

-- control points {x1, y1, x2, y2}, each 0..1
M.LINEAR = {0.25, 0.25, 0.75, 0.75}
M.PRESETS = {
  {id = "linear",  label = "Linear",   c = {0.25, 0.25, 0.75, 0.75}},
  {id = "ease",    label = "Ease",     c = {0.42, 0, 0.58, 1}},
  {id = "easein",  label = "Ease in",  c = {0.42, 0, 1, 1}},
  {id = "easeout", label = "Ease out", c = {0, 0, 0.58, 1}},
  {id = "sharp",   label = "Sharp",    c = {0.85, 0, 0.15, 1}},
  {id = "snap",    label = "Snap",     c = {0, 0.85, 0.15, 1}},
}

local function clamp01(v) return math.max(0, math.min(1, v)) end

function M.snap(t, fps)
  fps = fps or M.FPS
  return math.max(0, math.floor(t * fps + 0.5) / fps)
end

function M.frameOf(t, fps)
  return math.floor(t * (fps or M.FPS) + 0.5)
end

function M.copyCurve(c)
  c = c or M.LINEAR
  return {clamp01(c[1]), clamp01(c[2]), clamp01(c[3]), clamp01(c[4])}
end

local function isLinear(c)
  return c == nil or (math.abs(c[1] - c[2]) < 1e-4 and math.abs(c[3] - c[4]) < 1e-4)
end
M.isLinear = isLinear

-- y of the curve at x = u (0..1): find the curve parameter whose x is u,
-- then read its y. x(s) is monotonic since the control x's are within 0..1.
local function bez(a, b, s)
  local r = 1 - s
  return 3 * r * r * s * a + 3 * r * s * s * b + s * s * s
end
local function bezD(a, b, s)
  local r = 1 - s
  return 3 * r * r * a + 6 * r * s * (b - a) + 3 * s * s * (1 - b)
end
function M.bezier(c, u)
  u = clamp01(u)
  if isLinear(c) then return u end
  local x1, y1, x2, y2 = c[1], c[2], c[3], c[4]
  local s = u
  for _ = 1, 8 do
    local d = bezD(x1, x2, s)
    if math.abs(d) < 1e-6 then break end
    local ns = s - (bez(x1, x2, s) - u) / d
    if ns < 0 or ns > 1 then break end
    s = ns
  end
  if math.abs(bez(x1, x2, s) - u) > 1e-4 then
    local lo, hi = 0, 1
    for _ = 1, 40 do
      s = (lo + hi) / 2
      if bez(x1, x2, s) < u then lo = s else hi = s end
    end
  end
  return bez(y1, y2, s)
end

-- point on the curve at parameter s (for drawing it)
function M.curvePoint(c, s)
  c = c or M.LINEAR
  return bez(c[1], c[3], s), bez(c[2], c[4], s)
end

function M.sameCurve(a, b)
  a, b = a or M.LINEAR, b or M.LINEAR
  if isLinear(a) and isLinear(b) then return true end
  for n = 1, 4 do if math.abs(a[n] - b[n]) > 1e-3 then return false end end
  return true
end

-- Unity euler (degrees; x pitch, y yaw, z tilt) of a quaternion {x,y,z,w},
-- same convention as Quaternion.eulerAngles (Z, then X, then Y)
local atan2 = math.atan2 or math.atan
function M.toEuler(q)
  local sx = 2 * (q.w * q.x - q.y * q.z)
  sx = math.max(-1, math.min(1, sx))
  local pitch = math.deg(math.asin(sx))
  local yaw = math.deg(atan2(2 * (q.w * q.y + q.x * q.z), 1 - 2 * (q.x * q.x + q.y * q.y)))
  local roll = math.deg(atan2(2 * (q.w * q.z + q.x * q.y), 1 - 2 * (q.x * q.x + q.z * q.z)))
  return {x = pitch, y = yaw, z = roll}
end

-- view direction of Unity euler angles (tilt doesn't change it)
function M.forward(e)
  local p, y = math.rad(e.x), math.rad(e.y)
  return {x = math.cos(p) * math.sin(y), y = -math.sin(p), z = math.cos(p) * math.cos(y)}
end

local function v3(v) return {x = v.x, y = v.y, z = v.z} end

-- camera position of a key-like {target, dist, ang}
function M.position(target, dist, ang)
  local f = M.forward(ang)
  return {x = target.x - f.x * dist, y = target.y - f.y * dist, z = target.z - f.z * dist}
end

-- new key from the camera as it is: position, euler angles, fov (nil = leave
-- the game's), and the distance to the point it looks at
function M.FromCamera(t, pos, ang, fov, dist)
  dist = math.max(0.05, dist or 3)
  local f = M.forward(ang)
  return {
    t = t,
    target = {x = pos.x + f.x * dist, y = pos.y + f.y * dist, z = pos.z + f.z * dist},
    dist = dist,
    ang = {x = ang.x, y = ang.y, z = ang.z},
    fov = fov,
  }
end

-- move the target along the view ray to a new distance: the camera doesn't move
function M.SetDistance(k, dist, followPos)
  dist = math.max(0.05, dist)
  local pos = M.position(M.worldTarget(k, followPos), k.dist, k.ang)
  local f = M.forward(k.ang)
  local tgt = {x = pos.x + f.x * dist, y = pos.y + f.y * dist, z = pos.z + f.z * dist}
  k.dist = dist
  M.SetWorldTarget(k, tgt, followPos)
end

-- world target of a key; followPos is the followed bone's position, if any
function M.worldTarget(k, followPos)
  if k.follow and k.offset and followPos then
    return {x = followPos.x + k.offset.x, y = followPos.y + k.offset.y, z = followPos.z + k.offset.z}
  end
  return k.target
end

function M.SetWorldTarget(k, tgt, followPos)
  k.target = v3(tgt)
  if k.follow and followPos then
    k.offset = {x = tgt.x - followPos.x, y = tgt.y - followPos.y, z = tgt.z - followPos.z}
  end
end

-- follow = {key = member key, bone = bone name}, or nil to stop following
function M.SetFollow(k, follow, followPos)
  local tgt = M.worldTarget(k, k.follow and followPos or nil)
  k.follow = follow
  k.offset = nil
  if follow and followPos then
    k.offset = {x = tgt.x - followPos.x, y = tgt.y - followPos.y, z = tgt.z - followPos.z}
  end
  k.target = v3(tgt)
end

-- older timelines: {t, pos, rot = quaternion, interp = spline|linear|ease|hold}
function M.Migrate(k)
  if type(k) ~= "table" or type(k.t) ~= "number" then return nil end
  if type(k.target) == "table" and type(k.ang) == "table" and type(k.dist) == "number" then
    if k.interp ~= nil and not M.PATH_LABEL[k.interp] then k.interp = nil end
    if type(k.curves) ~= "table" then k.curves = nil end
    return k
  end
  if type(k.pos) ~= "table" or type(k.rot) ~= "table" then return nil end
  local nk = M.FromCamera(k.t, k.pos, M.toEuler(k.rot), nil, 3)
  if k.interp == "linear" or k.interp == "hold" then nk.interp = k.interp end
  if k.interp == "ease" then
    nk.interp = "linear"
    nk.curves = {}
    for _, ch in ipairs(M.CHANNELS) do nk.curves[ch] = {1 / 3, 0, 2 / 3, 1} end
  end
  return nk
end

function M.Sort(keys)
  table.sort(keys, function(a, b) return a.t < b.t end)
end

function M.pathOf(k)
  local m = k.interp
  if m == nil or m == "smooth" or not M.PATH_LABEL[m] then return "spline" end
  return m
end

function M.curveOf(k, ch)
  local c = k.curves
  if ch == "tilt" and c and not c.tilt then return c.rot or M.LINEAR end  -- older keys
  return (c and c[ch]) or M.LINEAR
end

function M.SetCurve(k, ch, c)
  k.curves = k.curves or {}
  if ch == "all" then
    for _, name in ipairs(M.CHANNELS) do k.curves[name] = M.copyCurve(c) end
  else
    k.curves[ch] = M.copyCurve(c)
  end
  local any = false
  for _, name in ipairs(M.CHANNELS) do if not isLinear(k.curves[name]) then any = true end end
  if not any then k.curves = nil end
end

-- a segment is a cut: held, or the next key at most one frame later
local function isCut(keys, i, fps)
  local a, b = keys[i], keys[i + 1]
  if not (a and b) then return true end
  return M.pathOf(a) == "hold" or (b.t - a.t) <= 1 / (fps or M.FPS) + 1e-4
end
M.isCut = isCut

-- index of the key whose segment contains t
function M.SegmentAt(keys, t)
  local seg
  for i, k in ipairs(keys) do
    if k.t <= t + 1e-6 then seg = i end
  end
  return seg or (#keys > 0 and 1 or nil)
end

-- per-key channel values: target, dist, angles (unwrapped against the key
-- before, so they turn the short way), fov (gaps filled from neighbours)
local function arrays(keys, resolve)
  local n = #keys
  local V = {x = {}, y = {}, z = {}, dist = {}, ax = {}, ay = {}, az = {}, fov = {}}
  local prev
  for i, k in ipairs(keys) do
    local fp = k.follow and resolve and resolve(k.follow) or nil
    local tg = M.worldTarget(k, fp)
    V.x[i], V.y[i], V.z[i] = tg.x, tg.y, tg.z
    V.dist[i] = k.dist
    local e = {k.ang.x, k.ang.y, k.ang.z}
    if prev then
      for c = 1, 3 do
        while e[c] - prev[c] > 180 do e[c] = e[c] - 360 end
        while e[c] - prev[c] < -180 do e[c] = e[c] + 360 end
      end
    end
    V.ax[i], V.ay[i], V.az[i] = e[1], e[2], e[3]
    prev = e
    V.fov[i] = k.fov
    -- the camera's own position (fly path)
    local cp = M.position(tg, k.dist, {x = e[1], y = e[2], z = e[3]})
    V.px = V.px or {}; V.py = V.py or {}; V.pz = V.pz or {}
    V.px[i], V.py[i], V.pz[i] = cp.x, cp.y, cp.z
  end
  local hasFov = false
  for i = 1, n do if V.fov[i] then hasFov = true end end
  if hasFov then
    local last
    for i = 1, n do if V.fov[i] then last = V.fov[i] elseif last then V.fov[i] = last end end
    for i = n, 1, -1 do if V.fov[i] then last = V.fov[i] else V.fov[i] = last end end
  else
    V.fov = nil
  end
  return V
end

-- tangent (per second) at key i; a cut on either side ends the spline there
local function slope(vals, keys, i, fps)
  local n = #keys
  local a, b = i, i
  if i > 1 and not isCut(keys, i - 1, fps) then a = i - 1 end
  if i < n and not isCut(keys, i, fps) then b = i + 1 end
  local dt = keys[b].t - keys[a].t
  if a == b or dt <= 1e-6 then return 0 end
  local m = (vals[b] - vals[a]) / dt
  if a < i and b > i then
    -- never swing past a key and back (that reads as a bounce at the key):
    -- a turning point stops there, and the slope stays within what the
    -- segments on both sides can take
    local d1 = (vals[i] - vals[a]) / math.max(keys[i].t - keys[a].t, 1e-6)
    local d2 = (vals[b] - vals[i]) / math.max(keys[b].t - keys[i].t, 1e-6)
    if d1 * d2 <= 0 then return 0 end
    local lim = 3 * math.min(math.abs(d1), math.abs(d2))
    if math.abs(m) > lim then m = m > 0 and lim or -lim end
  end
  return m
end

local function hermite(p0, m0, p1, m1, u, span)
  local u2, u3 = u * u, u * u * u
  return (2 * u3 - 3 * u2 + 1) * p0 + (u3 - 2 * u2 + u) * span * m0
       + (-2 * u3 + 3 * u2) * p1 + (u3 - u2) * span * m1
end

local function keyState(V, i)
  return {
    target = {x = V.x[i], y = V.y[i], z = V.z[i]},
    dist = V.dist[i],
    ang = {x = V.ax[i], y = V.ay[i], z = V.az[i]},
    fov = V.fov and V.fov[i] or nil,
  }
end

local function finish(s)
  s.pos = M.position(s.target, s.dist, s.ang)
  return s
end

-- camera at time t: {pos, ang = euler, fov (nil: don't touch), target, dist, seg}
-- opts: fps, resolve(follow) -> bone world position or nil, orbit = true to
-- move around the keys' look-at points, false to always fly along the
-- camera's path. By default a segment orbits when its two keys look at about
-- the same point (circling a subject) or one follows a bone, and flies
-- otherwise (so focus distances that differ between keys don't swing it).
function M.Sample(keys, t, opts)
  opts = opts or {}
  local fps = opts.fps or M.FPS
  local n = #keys
  if n == 0 then return nil end
  local V = arrays(keys, opts.resolve)
  if n == 1 or t <= keys[1].t then local s = keyState(V, 1); s.seg = 1; return finish(s) end
  if t >= keys[n].t then local s = keyState(V, n); s.seg = n; return finish(s) end
  local i = 1
  while i < n - 1 and keys[i + 1].t <= t do i = i + 1 end
  local a, b = keys[i], keys[i + 1]
  if isCut(keys, i, fps) then local s = keyState(V, i); s.seg = i; return finish(s) end
  local span = b.t - a.t
  local u = (t - a.t) / span
  local spline = M.pathOf(a) == "spline"
  local function chan(name, vals)
    local w = M.bezier(M.curveOf(a, name), u)
    if spline then
      return hermite(vals[i], slope(vals, keys, i, fps), vals[i + 1], slope(vals, keys, i + 1, fps), w, span)
    end
    return vals[i] + (vals[i + 1] - vals[i]) * w
  end
  local s = {
    dist = math.max(0.01, chan("dist", V.dist)),
    ang = {x = chan("rot", V.ax), y = chan("rot", V.ay), z = chan("tilt", V.az)},
    fov = V.fov and chan("fov", V.fov) or nil,
    seg = i, u = u,
  }
  if s.fov then s.fov = math.max(1, math.min(170, s.fov)) end
  -- orbit when both keys look at about the same point (circling a subject),
  -- or follow a bone; else fly
  local gx, gy, gz = V.x[i + 1] - V.x[i], V.y[i + 1] - V.y[i], V.z[i + 1] - V.z[i]
  local same = math.sqrt(gx * gx + gy * gy + gz * gz) <= math.max(0.3, 0.2 * math.min(V.dist[i], V.dist[i + 1]))
  if a.follow or b.follow or opts.orbit or (same and opts.orbit ~= false) then
    -- orbit: around a point (one that follows a bone moves with it)
    s.target = {x = chan("x", V.x), y = chan("y", V.y), z = chan("z", V.z)}
    return finish(s)
  end
  -- fly: the camera's own position runs along the path, so its speed only
  -- changes as the keys' timing says (how far each key looks doesn't swing it)
  s.pos = {x = chan("x", V.px), y = chan("y", V.py), z = chan("z", V.pz)}
  local f = M.forward(s.ang)
  s.target = {x = s.pos.x + f.x * s.dist, y = s.pos.y + f.y * s.dist, z = s.pos.z + f.z * s.dist}
  return s
end

-- key within `tol` seconds of t (nearest)
function M.KeyNear(keys, t, tol)
  local best, bd
  for i, k in ipairs(keys) do
    local d = math.abs(k.t - t)
    if d <= tol and (not bd or d < bd) then best, bd = i, d end
  end
  return best
end

local function deepCopy(v)
  if type(v) ~= "table" then return v end
  local o = {}
  for k, x in pairs(v) do o[k] = deepCopy(x) end
  return o
end
M.copy = deepCopy

return M
