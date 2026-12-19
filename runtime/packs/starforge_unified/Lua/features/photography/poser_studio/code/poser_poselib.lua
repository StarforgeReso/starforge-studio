-- Pose library: PoseStudio's saved poses (.json) and Unity humanoid clips
-- (.anim, text format) on the game's skeleton.
--
-- The game has no HumanPoseHandler (Unity's own "muscles -> bones"), so this
-- does that step itself: the port of PoseStudio's mecanim crate, with the
-- game's T-pose. T-pose and twist settings were found by matching the game's
-- emote clips (anim.7z, muscles) with the same emotes as bone rotations
-- (F000.7z): the hands then agree to ~0.2 deg on clips that are the same take.
--
-- Two kinds of pose:
--   muscles  name -> value, plus the body's position and rotation
--   deltas   bone -> its turn from the T-pose, in the character's frame
--            (+x the character's right, +y up, +z forward)

local M = {}

------------------------------------------------------------------------------
-- maths
------------------------------------------------------------------------------

local sqrt, abs, tan, rad, sin, cos = math.sqrt, math.abs, math.tan, math.rad, math.sin, math.cos
local atan2 = math.atan2 or math.atan
local function v3(x, y, z) return {x = x, y = y, z = z} end
local function add(a, b) return v3(a.x + b.x, a.y + b.y, a.z + b.z) end
local function sub(a, b) return v3(a.x - b.x, a.y - b.y, a.z - b.z) end
local function mulS(a, s) return v3(a.x * s, a.y * s, a.z * s) end
local function neg(a) return v3(-a.x, -a.y, -a.z) end
local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function cross(a, b) return v3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) end
local function unit(a)
  local l = sqrt(dot(a, a))
  if l < 1e-12 then return v3(0, 0, 0) end
  return mulS(a, 1 / l)
end
local function q4(x, y, z, w) return {x = x, y = y, z = z, w = w} end
local function qm(a, b)
  return q4(a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y, a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w, a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z)
end
local function qc(q) return q4(-q.x, -q.y, -q.z, q.w) end
local function qn(q)
  local l = sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
  if not (l > 1e-9 and l < math.huge) then return q4(0, 0, 0, 1) end
  return q4(q.x / l, q.y / l, q.z / l, q.w / l)
end
local function qr(q, v)
  local u = v3(q.x, q.y, q.z)
  local t = mulS(cross(u, v), 2)
  return add(add(v, mulS(t, q.w)), cross(u, t))
end
local function aa(axis, angle)
  local a = unit(axis)
  local s = sin(angle * 0.5)
  return q4(a.x * s, a.y * s, a.z * s, cos(angle * 0.5))
end
local function rv(x, y, z)  -- rotation vector, degrees
  return aa(v3(x, y, z), rad(sqrt(x * x + y * y + z * z)))
end
local function gibbs(v) return qn(q4(v.x, v.y, v.z, 1)) end
local function qpow(q, s)
  if q.w < 0 then q = q4(-q.x, -q.y, -q.z, -q.w) end
  local l = sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
  if l < 1e-12 then return q4(0, 0, 0, 1) end
  return aa(v3(q.x, q.y, q.z), 2 * atan2(l, q.w) * s)
end
local IDENT = q4(0, 0, 0, 1)
local X, Y, Z = v3(1, 0, 0), v3(0, 1, 0), v3(0, 0, 1)
-- the rotation that takes the x, y, z axes to these
local function fromAxes(a, b, c)
  local t = a.x + b.y + c.z
  local q
  if t > 0 then
    local s = sqrt(t + 1) * 2
    q = q4((b.z - c.y) / s, (c.x - a.z) / s, (a.y - b.x) / s, 0.25 * s)
  elseif a.x > b.y and a.x > c.z then
    local s = sqrt(1 + a.x - b.y - c.z) * 2
    q = q4(0.25 * s, (b.x + a.y) / s, (c.x + a.z) / s, (b.z - c.y) / s)
  elseif b.y > c.z then
    local s = sqrt(1 + b.y - a.x - c.z) * 2
    q = q4((b.x + a.y) / s, 0.25 * s, (c.y + b.z) / s, (c.x - a.z) / s)
  else
    local s = sqrt(1 + c.z - a.x - b.y) * 2
    q = q4((c.x + a.z) / s, (c.y + b.z) / s, 0.25 * s, (a.y - b.x) / s)
  end
  return qn(q)
end
M.math = {qm = qm, qc = qc, qr = qr, qn = qn, fromAxes = fromAxes}

------------------------------------------------------------------------------
-- tables (Unity's HumanTrait)
------------------------------------------------------------------------------

-- human bones are numbered as in Unity (0 hips ... 54 upper chest); no eyes or jaw here
M.BONES = {[0] = "Hips", "LeftUpperLeg", "RightUpperLeg", "LeftLowerLeg", "RightLowerLeg", "LeftFoot", "RightFoot", "Spine", "Chest",
  "Neck", "Head", "LeftShoulder", "RightShoulder", "LeftUpperArm", "RightUpperArm", "LeftLowerArm", "RightLowerArm",
  "LeftHand", "RightHand", "LeftToes", "RightToes", "LeftEye", "RightEye", "Jaw", [54] = "UpperChest"}
M.NODE = {[0] = "Hip_J", "L_UpLeg_J", "R_UpLeg_J", "L_Leg_J", "R_Leg_J", "L_Foot_J", "R_Foot_J", "Spine1_J", "Spine2_J",
  "Neck_J", "Head_J", "L_Clavicle_J", "R_Clavicle_J", "L_Arm_J", "R_Arm_J", "L_ForeArm_J", "R_ForeArm_J",
  "L_Hand_J", "R_Hand_J", "L_Toe_J", "R_Toe_J", [54] = "Spine3_J"}

-- {name, min, max, bone, axis} (degrees; axis 0 twist, 1 side, 2 front)
local MUS = {}
local function mus(n, mn, mx, b, d) MUS[#MUS + 1] = {name = n, min = rad(mn), max = rad(mx), bone = b, dof = d} end
for _, t in ipairs({{"Spine", 40, 7}, {"Chest", 40, 8}, {"UpperChest", 20, 54}}) do
  mus(t[1] .. " Front-Back", -t[2], t[2], t[3], 2)
  mus(t[1] .. " Left-Right", -t[2], t[2], t[3], 1)
  mus(t[1] .. " Twist Left-Right", -t[2], t[2], t[3], 0)
end
for _, t in ipairs({{"Neck", 9}, {"Head", 10}}) do
  mus(t[1] .. " Nod Down-Up", -40, 40, t[2], 2)
  mus(t[1] .. " Tilt Left-Right", -40, 40, t[2], 1)
  mus(t[1] .. " Turn Left-Right", -40, 40, t[2], 0)
end
for k, s in ipairs({"Left", "Right"}) do
  local o = k - 1
  mus(s .. " Upper Leg Front-Back", -90, 50, 1 + o, 2)
  mus(s .. " Upper Leg In-Out", -60, 60, 1 + o, 1)
  mus(s .. " Upper Leg Twist In-Out", -60, 60, 1 + o, 0)
  mus(s .. " Lower Leg Stretch", -80, 80, 3 + o, 2)
  mus(s .. " Lower Leg Twist In-Out", -90, 90, 3 + o, 0)
  mus(s .. " Foot Up-Down", -50, 50, 5 + o, 2)
  mus(s .. " Foot Twist In-Out", -30, 30, 5 + o, 1)
  mus(s .. " Toes Up-Down", -50, 50, 19 + o, 2)
  mus(s .. " Shoulder Down-Up", -15, 30, 11 + o, 2)
  mus(s .. " Shoulder Front-Back", -15, 15, 11 + o, 1)
  mus(s .. " Arm Down-Up", -60, 100, 13 + o, 2)
  mus(s .. " Arm Front-Back", -100, 100, 13 + o, 1)
  mus(s .. " Arm Twist In-Out", -90, 90, 13 + o, 0)
  mus(s .. " Forearm Stretch", -80, 80, 15 + o, 2)
  mus(s .. " Forearm Twist In-Out", -90, 90, 15 + o, 0)
  mus(s .. " Hand Down-Up", -80, 80, 17 + o, 2)
  mus(s .. " Hand In-Out", -40, 40, 17 + o, 1)
  local b = k == 1 and 24 or 39
  mus(s .. " Thumb 1 Stretched", -20, 20, b, 2)
  mus(s .. " Thumb Spread", -25, 25, b, 1)
  mus(s .. " Thumb 2 Stretched", -40, 35, b + 1, 2)
  mus(s .. " Thumb 3 Stretched", -40, 35, b + 2, 2)
  for f, t in ipairs({{"Index", 20}, {"Middle", 7.5}, {"Ring", 7.5}, {"Little", 20}}) do
    local n, fb = t[1], b + f * 3
    mus(s .. " " .. n .. " 1 Stretched", -50, 50, fb, 2)
    mus(s .. " " .. n .. " Spread", -t[2], t[2], fb, 1)
    mus(s .. " " .. n .. " 2 Stretched", -45, 45, fb + 1, 2)
    mus(s .. " " .. n .. " 3 Stretched", -45, 45, fb + 2, 2)
  end
end
for k, s in ipairs({"Left", "Right"}) do
  for f, t in ipairs({{"Thumb", "Thumb"}, {"Index", "Index"}, {"Middle", "Middle"}, {"Ring", "Ring"}, {"Little", "Pinky"}}) do
    for j, seg in ipairs({"Proximal", "Intermediate", "Distal"}) do
      local i = 24 + (k - 1) * 15 + (f - 1) * 3 + j - 1
      M.BONES[i] = s .. " " .. t[1] .. " " .. seg
      M.NODE[i] = (k == 1 and "L_" or "R_") .. t[2] .. j .. "_J"
    end
  end
end
-- any spelling of a bone name -> number
local BONE = {}
for i, n in pairs(M.BONES) do BONE[(n:gsub(" ", ""))] = i end
local MUSCLE, ATTR = {}, {}
for _, m in ipairs(MUS) do
  MUSCLE[m.name] = m
  ATTR[m.name] = m.name
  -- in clips only the fingers are written differently ("LeftHand.Index.1 Stretched")
  local s, f, r = m.name:match("^(%a+) (%a+) (.*)$")
  if f == "Thumb" or f == "Index" or f == "Middle" or f == "Ring" or f == "Little" then ATTR[s .. "Hand." .. f .. "." .. r] = m.name end
end

-- where muscle value 0 is, in degrees from the T-pose (left side and centre)
local CENTER = {[1] = {0, 0, -30.0054}, [3] = {0, 0, -79.9933}, [13] = {0, -30.0054, -40.0031}, [15] = {0, 0, -79.9933},
  [24] = {-9.3351, -8.8634, 15.4558}, [25] = {0, -0.2355, -22.5883}, [26] = {0, -0.2355, -22.5883},
  [27] = {-0.6289, 8.9363, -33.4441}, [28] = {0, 0, -36.5258}, [29] = {0, 0, -36.5258},
  [30] = {0.2221, 4.6412, -33.3904}, [31] = {0, 0, -36.5215}, [32] = {0, 0, -36.5215},
  [33] = {-0.8554, 4.3102, -33.42}, [34] = {0, 0, -36.5223}, [35] = {0, 0, -36.5223},
  [36] = {-1.6019, 8.669, -33.4756}, [37] = {0, 0, -36.5251}, [38] = {0, 0, -36.5251}}
local COM = {UpperLeg = 180, LowerLeg = 140, Foot = 56, Toes = 4, Spine = 105, Chest = 145, Neck = 130, Shoulder = 125,
  Head = 90, UpperArm = 32.5, LowerArm = 27.5, Hand = 25}
-- twist kept by the bone itself (the rest goes to the next one): the game's rig
local KEEP = {[1] = 1, [2] = 1, [3] = 0, [4] = 0, [13] = 1, [14] = 1, [15] = 0, [16] = 0}
local TWIST_CHILD = {[1] = 3, [2] = 4, [3] = 5, [4] = 6, [13] = 15, [14] = 16, [15] = 17, [16] = 18}
local AXIS_CHILD = {[1] = 3, [2] = 4, [3] = 5, [4] = 6, [5] = 19, [6] = 20, [7] = 8, [8] = 54, [54] = 9, [9] = 10,
  [11] = 13, [12] = 14, [13] = 15, [14] = 16, [15] = 17, [16] = 18}
for i = 24, 53 do if (i - 24) % 3 < 2 then AXIS_CHILD[i] = i + 1 end end

-- The game's T-pose: local rotations, left side (the right one is the mirror
-- (-x,-y,z,w)). A bone not listed stands straight on its parent.
local RESTL = {UpLeg_J = rv(0, 0, 180), Toe_J = rv(0, 0, -90), Clavicle_J = rv(12.09, -89.91, 10.9), Arm_J = rv(-15.19, -1.69, 0.4),
  ForeArm_J = rv(-3.51, -0.47, 0.4), Wrist_J = rv(-85.2, -0.37, 0.08),
  Thumb1_J = rv(57.67, -42.11, 14.92), Thumb2_J = rv(0, 0, -4.37), Thumb3_J = rv(0, 0, -0.9)}
function M.Rest(name)
  local s, n = name:match("^([LR])_(.*)$")
  local q = n and RESTL[n]
  if not q then return IDENT end
  if s == "R" then return q4(-q.x, -q.y, q.z, q.w) end
  return q
end

------------------------------------------------------------------------------
-- the skeleton in T-pose
------------------------------------------------------------------------------

local function side(i)
  if i == 2 or i == 4 or i == 6 or i == 12 or i == 14 or i == 16 or i == 18 or i == 20 then return i - 1, true end
  if i >= 39 and i <= 53 then return i - 15, true end
  return i, false
end
local function mirror(v) return v3(-v.x, v.y, v.z) end
local function perp(r, x) return unit(sub(r, mulS(x, dot(r, x)))) end

-- axes {twist, side, front} of a left or centre bone in the T-pose
local function leftFrame(i, d, pd, root, hand)
  local x, y, z
  if i == 7 or i == 8 or i == 54 or i == 9 then x = d; z = perp(neg(X), x); y = cross(z, x)
  elseif i == 10 then x = Y; z = perp(neg(X), x); y = cross(z, x)
  elseif i == 1 then x = d; z = perp(X, x); y = cross(z, x)
  elseif i == 3 then x = d; z = perp(neg(X), x); y = cross(z, x)
  elseif i == 5 or i == 19 then x, y, z = neg(Y), neg(Z), X
  elseif i == 11 then x = neg(d); z = perp(neg(Z), x); y = cross(z, x)
  elseif i == 13 then x = d; z = perp(neg(Z), x); y = cross(x, z)
  elseif i == 15 then x = d; z = perp(neg(Y), x); y = cross(z, x)
  elseif i == 17 then x = pd; y = perp(neg(Y), x); z = cross(y, x)
  elseif i >= 24 and i <= 38 then
    d = d or pd
    local f = math.floor((i - 24) / 3)
    if f == 0 then x = neg(d); z = perp(neg(hand[2]), neg(root or d)); y = cross(z, x)
    else x = mulS(d, f <= 2 and 1 or -1); z = perp(hand[3], x); y = cross(z, x) end
  end
  return x and {x, y, z}
end
local CANON_DIR = {[1] = neg(Y), [3] = neg(Y), [13] = neg(X), [15] = neg(X)}

-- nodes: list of {name=, parent=name}, parents first; offset[name]: position in
-- the parent's frame. Returns the rig, or nil and why it doesn't fit.
function M.Rig(nodes, offset)
  local rig = {nodes = {}, parent = {}, offset = offset, gr = {}, gt = {}, human = {}, humanOf = {}}
  local has = {}
  for _, n in ipairs(nodes) do has[n.name] = true; rig.parent[n.name] = n.parent end
  for i, n in pairs(M.NODE) do
    if not (has[n] and offset[n]) then return nil, "no bone " .. n end
    rig.human[i], rig.humanOf[n] = n, i
  end
  -- the bones on the way from the hips to the human ones
  local need = {}
  for _, n in pairs(M.NODE) do
    local p = n
    while p and p ~= "Hip_J" do need[p] = true; p = rig.parent[p] end
    if not p then return nil, n .. " isn't under the hips" end
  end
  for _, n in ipairs(nodes) do
    if need[n.name] then rig.nodes[#rig.nodes + 1] = n.name end
  end
  -- which way the hips bone faces, from what hangs on it
  local up = unit(offset.Spine1_J)
  local right = perp(sub(offset.R_UpLeg_J, offset.L_UpLeg_J), up)
  local fwd = cross(right, up)
  rig.hipRest = qc(fromAxes(right, up, fwd))
  local function len(n) return offset[n] and sqrt(dot(offset[n], offset[n])) or 0 end
  local sole = len("L_Sole_J")
  if sole < 0.02 then sole = len("L_Leg_J") * 0.23 end
  local h = len("L_Leg_J") + len("L_Foot_J") + sole
  rig.gr.Hip_J, rig.gt.Hip_J = rig.hipRest, v3(0, h, 0)
  for _, n in ipairs(rig.nodes) do
    local p = rig.parent[n]
    rig.gr[n] = qn(qm(rig.gr[p], M.Rest(n)))
    rig.gt[n] = add(rig.gt[p], qr(rig.gr[p], offset[n]))
  end
  local g = rig.gt
  if g.L_Hand_J.x > -0.1 * h or g.R_Hand_J.x < 0.1 * h or g.L_Leg_J.y > h or g.L_Toe_J.z < g.L_Foot_J.z or g.Head_J.y < h then
    return nil, "this skeleton isn't built like the player's"
  end
  -- mass centre height: what positions in muscle poses are measured in
  rig.scale = 0
  for i, n in pairs(rig.human) do
    local w = COM[((M.BONES[i]):gsub("^Left", ""):gsub("^Right", ""))]
    if w then rig.scale = rig.scale + w / 1650 * g[n].y end
  end
  return rig
end

-- the parent bone's T-pose of a human bone; the wrist counts as part of the hand
local function humanParent(rig, n)
  local p = rig.parent[n]
  local local_ = M.Rest(n)
  if n == "L_Hand_J" or n == "R_Hand_J" then local_ = qm(M.Rest(p), local_); p = rig.parent[p] end
  return p, local_
end

-- muscle axes and the pose at muscle 0, per human bone
function M.Frames(rig)
  if rig.frames then return rig.frames end
  local out = {}
  local g = rig.gt
  for i, n in pairs(rig.human) do
    if i ~= 0 then
      local li, right = side(i)
      local m = right and mirror or function(v) return v end
      local p, lr = humanParent(rig, n)
      local c = AXIS_CHILD[i]
      local d = c and m(unit(sub(g[rig.human[c]], g[n])))
      local pd = m(unit(sub(g[n], g[p])))
      local root, hand
      if i >= 24 and i <= 53 then
        local k = i - (i - 24) % 3
        root = m(unit(sub(g[rig.human[k + 1]], g[rig.human[k]])))
        local h = rig.human[i < 39 and 17 or 18]
        local hp = humanParent(rig, h)
        hand = leftFrame(17, nil, m(unit(sub(g[h], g[hp]))))
      end
      local ax = leftFrame(li, d, pd, root, hand)
      local function put(f)
        if not right then return f end
        return {neg(mirror(f[1])), neg(mirror(f[2])), neg(mirror(f[3]))}
      end
      if ax then
        ax = put(ax)
        local dx = ax
        if CANON_DIR[li] then dx = put(leftFrame(li, CANON_DIR[li], CANON_DIR[li])) end
        local ce = CENTER[li] or {0, 0, 0}
        local D = qm(gibbs(add(mulS(dx[2], tan(rad(ce[2]) / 2)), mulS(dx[3], tan(rad(ce[3]) / 2)))), aa(dx[1], rad(ce[1])))
        local pr = rig.gr[p]
        local f = {lr0 = qn(qm(qm(qm(qc(pr), D), pr), lr)), axes = {}}
        for k = 1, 3 do f.axes[k] = qr(qc(pr), qr(D, ax[k])) end
        out[i] = f
      end
    end
  end
  rig.frames = out
  return out
end

------------------------------------------------------------------------------
-- solving: pose -> where each human bone points, in the character's frame
------------------------------------------------------------------------------

local function turn(v, m) return abs(v) * (v >= 0 and m.max or m.min) end

-- muscles -> local rotation per human bone
function M.SolveMuscles(rig, values)
  local frames = M.Frames(rig)
  local ang, tw = {}, {}
  for _, m in ipairs(MUS) do
    local v = tonumber(values[m.name]) or 0
    if v ~= v then v = 0 end
    local a = turn(v, m)
    local t = ang[m.bone] or {[0] = 0, 0, 0}
    ang[m.bone] = t
    if m.dof == 0 and KEEP[m.bone] then
      t[0] = t[0] + a * KEEP[m.bone]
      tw[m.bone] = a * (1 - KEEP[m.bone])
    else
      t[m.dof] = t[m.dof] + a
    end
  end
  local out = {}
  for i, f in pairs(frames) do
    local a = ang[i] or {[0] = 0, 0, 0}
    local q = qm(gibbs(add(mulS(f.axes[2], tan(a[1] / 2)), mulS(f.axes[3], tan(a[2] / 2)))), aa(f.axes[1], a[0]))
    for s, c in pairs(TWIST_CHILD) do
      if c == i and tw[s] and frames[s] then q = qm(aa(qr(qc(frames[s].lr0), frames[s].axes[1]), tw[s]), q) end
    end
    out[i] = qn(qm(q, f.lr0))
  end
  return out
end

-- body rotation model: how far the hips are from the body's average
local W_SPINE, W_CHEST, W_YAW = 0.682, 0.421, 0.566
local function hipOffset(rig, loc, pos)
  local fr = M.Frames(rig)
  -- spine/chest locals as seen from the T-pose hips (their frames are in the hips bone's axes)
  local H = rig.hipRest
  local function inHips(q) return qm(qm(H, q), qc(H)) end
  local function swing(i)
    local d = qm(loc[i], qc(fr[i].lr0))
    local u = fr[i].axes[1]
    local t = d.x * u.x + d.y * u.y + d.z * u.z
    return qm(d, qc(qn(q4(u.x * t, u.y * t, u.z * t, d.w))))
  end
  local a = qpow(inHips(swing(7)), W_SPINE)
  local cs = inHips(qm(qm(loc[7], swing(8)), qc(loc[7])))
  local s = qm(a, qpow(cs, W_CHEST))
  local axis = unit(sub(pos.R_Clavicle_J, pos.L_Clavicle_J))
  local up = qr(s, Y)
  local function proj(v) return unit(sub(v, mulS(up, dot(v, up)))) end
  local a0, a1 = proj(qr(s, rig.axis0)), proj(axis)
  local yaw = atan2(dot(cross(a0, a1), up), math.max(-1, dot(a0, a1)))
  return qn(qm(aa(up, W_YAW * yaw), s))
end

-- world turn (from the T-pose frame) and position of every node, hips at the origin
local function chain(rig, loc, hipRot)
  local r, p = {Hip_J = qm(hipRot or IDENT, rig.hipRest)}, {Hip_J = v3(0, 0, 0)}
  for _, n in ipairs(rig.nodes) do
    local pn = rig.parent[n]
    local i = rig.humanOf[n]
    local base = pn
    local l = M.Rest(n)
    if i and loc[i] then
      l = loc[i]
      if n == "L_Hand_J" or n == "R_Hand_J" then base = rig.parent[pn] end
    end
    r[n] = qn(qm(r[base], l))
    p[n] = add(p[pn], qr(r[pn], rig.offset[n]))
  end
  return r, p
end

-- data: {kind, muscles, bodyT, bodyQ | bones, hips}. Returns rot[node] (world
-- rotation in the character's frame) and the hips position.
function M.Solve(rig, data)
  if type(data) ~= "table" then return nil, "no pose in this file" end
  if data.kind == "muscles" or (data.kind == nil and data.muscles) then
    local loc = M.SolveMuscles(rig, data.muscles or {})
    if not rig.axis0 then
      local _, p0 = chain(rig, M.SolveMuscles(rig, {}))
      rig.axis0 = unit(sub(p0.R_Clavicle_J, p0.L_Clavicle_J))
    end
    local _, pos = chain(rig, loc)
    local bq = data.bodyQ or {0, 0, 0, 1}
    local bt = data.bodyT or {0, 1, 0}
    local body = qn(q4(bq[1] or 0, bq[2] or 0, bq[3] or 0, bq[4] or 1))
    local hip = qn(qm(body, qc(hipOffset(rig, loc, pos))))
    local com = v3(0, 0, 0)
    for i, n in pairs(rig.human) do
      local w = COM[((M.BONES[i]):gsub("^Left", ""):gsub("^Right", ""))]
      if w then com = add(com, mulS(pos[n], w / 1650)) end
    end
    -- over the character's spot: clips carry travel, a library pose shouldn't
    local t = v3(0, (bt[2] or 1) * rig.scale, 0)
    local rot = chain(rig, loc, hip)
    return rot, sub(t, qr(hip, com))
  elseif data.kind == "deltas" or data.bones then
    local want = {}
    for name, q in pairs(data.bones or {}) do
      local i = BONE[(tostring(name):gsub(" ", ""))]
      local n = i and rig.human[i]
      if n and type(q) == "table" and #q == 4 then
        want[n] = qn(qm(qn(q4(q[1], q[2], q[3], q[4])), rig.gr[n]))
      end
    end
    if next(want) == nil then return nil, "no bones in this pose" end
    local rot = {Hip_J = want.Hip_J or rig.hipRest}
    for _, n in ipairs(rig.nodes) do
      rot[n] = want[n] or qn(qm(rot[rig.parent[n]], M.Rest(n)))
    end
    local o = data.hips or {0, 0, 0}
    return rot, add(rig.gt.Hip_J, mulS(v3(o[1] or 0, o[2] or 0, o[3] or 0), rig.scale))
  end
  return nil, "not a pose"
end

------------------------------------------------------------------------------
-- .anim clips (Unity's text format)
------------------------------------------------------------------------------

local function segment(a, b, t)
  local m0, m1 = a.outSlope, b.inSlope
  if m0 ~= m0 or m1 ~= m1 or abs(m0) == math.huge or abs(m1) == math.huge then return a.value end
  local dt = b.time - a.time
  if dt <= 0 then return a.value end
  local u = (t - a.time) / dt
  local u2, u3 = u * u, u * u * u
  return (2 * u3 - 3 * u2 + 1) * a.value + (u3 - 2 * u2 + u) * m0 * dt + (-2 * u3 + 3 * u2) * b.value + (u3 - u2) * m1 * dt
end
local function eval(keys, t)
  local n = #keys
  if t <= keys[1].time then return keys[1].value end
  if t >= keys[n].time then return keys[n].value end
  for k = 1, n - 1 do
    if t < keys[k + 1].time then return segment(keys[k], keys[k + 1], t) end
  end
  return keys[n].value
end
local function num(s)
  local v = tonumber(s)
  if v then return v end
  if s:find("^%-") then return -math.huge end
  return math.huge  -- "Infinity", the infinity sign
end

-- text -> {length, curves = {attribute = keys}}; nil and why otherwise
function M.ParseAnim(text)
  if text:sub(1, 5) ~= "%YAML" then return nil, "not a text clip (Unity: Asset Serialization, Force Text)" end
  local clip = {length = 0, curves = {}}
  local function read(section)
    local keys, key, inside, class, attr, path = nil, nil, false, nil, nil, nil
    local found = false
    local function flush()
      if keys and #keys > 0 and attr and (path or "") == "" and class == 95 then
        local name = ATTR[attr] or (attr:find("^Root[TQ]%.") and attr)
        if name then
          table.sort(keys, function(a, b) return a.time < b.time end)
          clip.curves[name] = keys
          found = true
        end
      end
      keys, key, attr, path, class = nil, nil, nil, nil, nil
    end
    for line in text:gmatch("[^\r\n]+") do
      local top = line:match("^  (m_[%w_]+):")
      if top then
        if inside then flush() end
        inside = top == section
      elseif inside then
        local k, v = line:match("^%s*%-?%s*([%w_]+):%s*(.-)%s*$")
        if line:find("^  %- ") then flush(); keys = {} end
        if k == "time" then key = {time = num(v), value = 0, inSlope = 0, outSlope = 0}; if keys then keys[#keys + 1] = key end
        elseif key and (k == "value" or k == "inSlope" or k == "outSlope") and v ~= "" and not v:find("{") then key[k] = num(v)
        elseif k == "attribute" then attr = v:gsub("^['\"]", ""):gsub("['\"]$", "")
        elseif k == "path" then path = v
        elseif k == "classID" then class = tonumber(v) end
      end
    end
    if inside then flush() end
    return found
  end
  if not read("m_FloatCurves") then read("m_EditorCurves") end
  if next(clip.curves) == nil then return nil, "not a humanoid clip" end
  for _, keys in pairs(clip.curves) do clip.length = math.max(clip.length, keys[#keys].time) end
  return clip
end

-- the pose at time t of a clip
function M.ClipPose(clip, t)
  local d = {kind = "muscles", muscles = {}, bodyT = {0, 1, 0}, bodyQ = {0, 0, 0, 1}}
  local T, R = {x = 1, y = 2, z = 3}, {x = 1, y = 2, z = 3, w = 4}
  for name, keys in pairs(clip.curves) do
    local v = eval(keys, t or 0)
    local which, c = name:match("^Root([TQ])%.(%w)$")
    if which == "T" and T[c] then d.bodyT[T[c]] = v
    elseif which == "Q" and R[c] then d.bodyQ[R[c]] = v
    elseif not which then d.muscles[name] = v end
  end
  return d
end

-- a file's text -> pose data, name
function M.Read(text, ext, decode)
  if text:sub(1, 3) == "\239\187\191" then text = text:sub(4) end  -- byte order mark
  if ext == "anim" then
    local clip, err = M.ParseAnim(text)
    if not clip then return nil, err end
    return M.ClipPose(clip, 0)
  end
  local ok, d = pcall(decode, text)
  if not ok or type(d) ~= "table" then return nil, "not a pose file" end
  local data = d.data
  if type(data) ~= "table" then return nil, "not a PoseStudio pose" end
  for k, v in pairs(data) do if type(v) == "userdata" then data[k] = nil end end  -- JSON null
  return data
end

------------------------------------------------------------------------------
-- files
------------------------------------------------------------------------------

-- roots: folders; io: {dirs(path) -> names, files(path) -> names}. Every
-- folder with poses becomes a category.
M.MAX_FILES, M.MAX_DEPTH = 5000, 8
function M.Scan(roots, io)
  local cats, count = {}, 0
  local function lower(a, b) return a:lower() < b:lower() end
  local function walk(path, label, depth)
    local items = {}
    local files = io.files(path) or {}
    table.sort(files, lower)
    for _, f in ipairs(files) do
      local base, ext = f:match("^(.*)%.(%w+)$")
      ext = ext and ext:lower()
      if base and base ~= "" and f:sub(1, 1) ~= "." and (ext == "json" or ext == "anim") and count < M.MAX_FILES then
        count = count + 1
        items[#items + 1] = {pose = true, particle = true, id = count, name = base, path = path .. "/" .. f, ext = ext,
          hint = "Use " .. base .. (ext == "anim" and "  <color=#8a8a8a>(first frame of the clip)</color>" or "")}
      end
    end
    if #items > 0 then cats[#cats + 1] = {name = label, items = items} end
    if depth >= M.MAX_DEPTH then return end
    local dirs = io.dirs(path) or {}
    table.sort(dirs, lower)
    for _, d in ipairs(dirs) do
      if d:sub(1, 1) ~= "." then walk(path .. "/" .. d, label .. " / " .. d, depth + 1) end
    end
  end
  for _, r in ipairs(roots) do walk(r.path, r.name, 1) end
  return cats, count
end

return M
