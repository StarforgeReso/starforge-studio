-- Speed ramps for timeline replays.
--
-- Speed keys {r = recording seconds, speed = 1 normal, 0.25 slow motion, 2
-- fast} are pinned to moments of the recording (a skill hit stays the moment
-- you keyed, whatever the speeds before it), and set how fast the recording
-- (character, weapons, effects) plays there. Between two keys the speed eases
-- smoothly from one to the other; before the first key and after the last it
-- stays at that key's speed. Timeline time is the recording time divided by
-- the speed along the way, so slow parts take longer on the timeline. Camera
-- keys don't use this: they stay in timeline time.
--
-- Pure math, testable offline.

local M = {}

M.MIN, M.MAX = 0.02, 8

local function smooth(u) return u * u * (3 - 2 * u) end

function M.Sort(keys)
  table.sort(keys, function(a, b) return a.r < b.r end)
end

-- playback speed at recording time r
function M.Speed(keys, r)
  local n = #keys
  if n == 0 then return 1 end
  if r <= keys[1].r then return keys[1].speed end
  if r >= keys[n].r then return keys[n].speed end
  for i = 1, n - 1 do
    local a, b = keys[i], keys[i + 1]
    if r < b.r then
      local span = b.r - a.r
      local u = span > 0 and (r - a.r) / span or 1
      return a.speed + (b.speed - a.speed) * smooth(u)
    end
  end
  return keys[n].speed
end

-- timeline seconds spent between recording times r0 and r1 of segment i
-- (Simpson's rule on 1 / speed; the speed is smooth inside a segment)
local STEPS = 24
local function segTime(keys, i, r0, r1)
  if r1 <= r0 then return 0 end
  local h = (r1 - r0) / STEPS
  local sum = 0
  for k = 0, STEPS do
    local w = (k == 0 or k == STEPS) and 1 or (k % 2 == 1 and 4 or 2)
    sum = sum + w / M.Speed(keys, r0 + k * h)
  end
  return sum * h / 3
end

-- timeline time at which the recording reaches recording time r
function M.TimeFor(keys, r)
  local n = #keys
  if n == 0 then return r end
  if r <= keys[1].r then return r / keys[1].speed end
  local acc = keys[1].r / keys[1].speed
  for i = 1, n - 1 do
    local a, b = keys[i], keys[i + 1]
    if r < b.r then return acc + segTime(keys, i, a.r, r) end
    acc = acc + segTime(keys, i, a.r, b.r)
  end
  return acc + (r - keys[n].r) / keys[n].speed
end

-- recording time reached at timeline time t
function M.RecTime(keys, t)
  local n = #keys
  if n == 0 then return t end
  if t <= 0 then return 0 end
  local acc = keys[1].r / keys[1].speed
  if t <= acc then return t * keys[1].speed end
  for i = 1, n - 1 do
    local a, b = keys[i], keys[i + 1]
    local seg = segTime(keys, i, a.r, b.r)
    if t <= acc + seg then
      local lo, hi = a.r, b.r
      for _ = 1, 40 do
        local mid = (lo + hi) / 2
        if acc + segTime(keys, i, a.r, mid) < t then lo = mid else hi = mid end
      end
      return (lo + hi) / 2
    end
    acc = acc + seg
  end
  return keys[n].r + (t - acc) * keys[n].speed
end

-- key whose timeline position is within tol seconds of t
function M.KeyNear(keys, t, tol)
  local best, bd
  for i, k in ipairs(keys) do
    local d = math.abs(M.TimeFor(keys, k.r) - t)
    if d <= tol and (not bd or d < bd) then best, bd = i, d end
  end
  return best
end

-- set (or add) the speed key at recording time r; returns the key
function M.Set(keys, r, speed, tolR)
  speed = math.max(M.MIN, math.min(M.MAX, speed))
  for _, k in ipairs(keys) do
    if math.abs(k.r - r) <= (tolR or 1e-4) then k.speed = speed; return k end
  end
  local k = {r = r, speed = speed}
  keys[#keys + 1] = k
  M.Sort(keys)
  return k
end

-- keys from a file ({t = ...} from the first version: read as recording time)
function M.Clean(list)
  local out = {}
  for _, k in ipairs(type(list) == "table" and list or {}) do
    local r = type(k) == "table" and (k.r or k.t)
    if type(r) == "number" and type(k.speed) == "number" and k.speed > 0 then
      out[#out + 1] = {r = math.max(0, r), speed = math.max(M.MIN, math.min(M.MAX, k.speed))}
    end
  end
  M.Sort(out)
  return out
end

return M
