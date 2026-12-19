-- Corrective (HLP_*) bone constraints.
--
-- Recovered from two sources:
--  * C000.7z (1325 .ueanim clips, ~95k frames, full bone-space tracks): fixes the
--    model type, axes and the drivers' bind rotations. On clean clips every model
--    reproduces the baked helper to a median error of 0.001-0.08 deg (Hip: 0.3).
--    The misses are aim/additive layered clips (*AimShot*, FireBurner*, ...),
--    which weren't produced by the rig.
--  * F000.7z (263 .ueanim clips, ~25k frames): the C000 rig except Elbow = 0.5
--    (variant "f000"). Hip fits it cleanly as a 1/3 swing (median 0.007 deg), so
--    C000's Hip error came from some of its clips, not from the model.
--  * anim.7z (416 in-game emote clips, Humanoid muscles + baked HLP curves): the
--    game's own rig differs from C000/F000 in four weights (Butt, Hip,
--    ForeArm_Mid, Leg_Mid) and has no arm-Slide clamp. The default "game" variant
--    uses those, marked "game" below. Checked on the baked helper curves alone (no
--    muscles): Butt:Hip swing = 1.6 (0.8:0.5, vs 2.0 in C000/F000) and
--    ForeArm_Mid:Btm = 0.334-0.337.
-- Variants (M.variants): "game" (default), "ue" (C000), "f000"; pick one with
-- helperRig in config/default/poser.lua.
--
-- The game has no runtime driver for these bones; only the baked clips exist.
--
-- Notation (quaternions, local = child-in-parent, Unity space):
--   B         driver's bind local rotation (bind table below; identity if absent)
--   tw(q, a)  signed swing-twist twist angle of q about axis a
--   sw(q, a)  q with that twist removed
--   w * q     slerp(identity, q, w)
-- Models, as fitted (H0 = helper's bind):
--   counterTwist  H = H0 * AA(X, -w * tw(B^-1 * P, X))      P = helper's parent (=driver)
--   distalTwist   H = AA(X, w * tw(D * B^-1, X)) * H0       D = sibling distal joint
--   hinge         H = AA(Z, w * tw(D * B^-1, Z)) * H0
--   swing         H = (w * sw(D * B^-1, B*X)) * H0          twist of the driver ignored
--   orient        H = (w * (D * B^-1)) * H0
--   slide         scale = (cos(b/2), 1/cos(b/4), 1)          b = elbow/knee bend (0 = straight)
-- All axes (X = bone length, Z = hinge) are in the helper's parent frame. The
-- conversion from the UE export is a Z mirror: q_unity = (-x, -y, z, w).
--
-- ext/camera/hlp_solver.lua applies these relative to the captured pose
-- (helper = model(now) * model(captured)^-1 * captured helper), which is exact for
-- these models and keeps an untouched pose exactly as the game left it.

local M = {}

-- Driver bind local rotations {x,y,z,w}, left side (right side is mirrored:
-- (-x,-y,z,w) of the left value). Only the parts that affect a twist/swing
-- decomposition matter; drivers not listed use identity (Arm_J, Foot_J, and the
-- hinge drivers ForeArm_J / Leg_J, whose captured-relative hinge angle is exact).
M.bindL = {
  L_UpLeg_J    = {0, 0, 1, 0},                          -- 180 deg about Z
  L_Wrist_J    = {-0.2382, -0.0541, -0.2169, 0.9451},   -- X tilted ~26 deg off the forearm
  L_Clavicle_J = {0.0266, -0.7067, 0.0258, 0.7065},     -- ~90 deg about Y
}

local L = {
  -- arm
  { hlp = "HLP_L_Arm_Top",       parent = "L_Arm_J",      driver = "L_Arm_J",      mode = "counterTwist", w = 0.8  }, -- med err 0.001 deg
  { hlp = "HLP_L_Arm_Mid",       parent = "L_Arm_J",      driver = "L_Arm_J",      mode = "counterTwist", w = 0.5  }, -- 0.001
  { hlp = "HLP_L_Elbow",         parent = "L_Arm_J",      driver = "L_ForeArm_J",  mode = "hinge",        w = 0.4  }, -- 0.001
  { hlp = "HLP_L_ForeArm_Btm",   parent = "L_ForeArm_J",  driver = "L_Wrist_J",    driverChild = "L_Hand_J", mode = "distalTwist",  w = 1.0  }, -- 0.08
  { hlp = "HLP_L_ForeArm_Mid",   parent = "L_ForeArm_J",  driver = "L_Wrist_J",    driverChild = "L_Hand_J", mode = "distalTwist",  w = 1/3  }, -- game (C000: 0.5)
  { hlp = "HLP_L_Arm_Slide",     parent = "L_Arm_J",      driver = "L_ForeArm_J",  mode = "slide", tip = "L_Wrist_J" },   -- 0.00002
  { hlp = "HLP_L_ForeArm_Slide", parent = "L_ForeArm_J",  driver = "L_ForeArm_J",  mode = "slide", tip = "L_Wrist_J" },
  -- shoulder
  { hlp = "HLP_L_ShldrBlade",    parent = "L_Clavicle_J", driver = "L_Arm_J",      mode = "swing",        w = 0.5   }, -- 0.002
  { hlp = "HLP_L_CollarBone",    parent = "Spine3_J",     driver = "L_Clavicle_J", mode = "swing",        w = 0.743 }, -- 0.05
  -- hip / leg
  { hlp = "HLP_L_Butt",          parent = "Hip_J",        driver = "L_UpLeg_J",    mode = "swing",        w = 0.8   }, -- game (C000: 2/3, 0.03)
  { hlp = "HLP_L_Hip",           parent = "Hip_J",        driver = "L_UpLeg_J",    mode = "swing",        w = 0.5   }, -- game (C000: 1/3, 0.3)
  { hlp = "HLP_L_UpLeg_Top",     parent = "L_UpLeg_J",    driver = "L_UpLeg_J",    mode = "counterTwist", w = 1.0   }, -- 0.001
  { hlp = "HLP_L_UpLeg_Mid",     parent = "L_UpLeg_J",    driver = "L_UpLeg_J",    mode = "counterTwist", w = 0.5   }, -- 0.004
  { hlp = "HLP_L_Knee",          parent = "L_UpLeg_J",    driver = "L_Leg_J",      mode = "hinge",        w = 0.5   }, -- 0.001
  { hlp = "HLP_L_Leg_Mid",       parent = "L_Leg_J",      driver = "L_Foot_J",     mode = "distalTwist",  w = 0.5   }, -- game (C000: frozen)
  { hlp = "HLP_L_Leg_Btm",       parent = "L_Leg_J",      driver = "L_Foot_J",     mode = "orient",       w = 0.5   }, -- 0.005
  { hlp = "HLP_L_UpLeg_Slide",   parent = "L_UpLeg_J",    driver = "L_Leg_J",      mode = "slide", tip = "L_Foot_J" },
  { hlp = "HLP_L_Leg_Slide",     parent = "L_Leg_J",      driver = "L_Leg_J",      mode = "slide", tip = "L_Foot_J" },
}
-- Hip: in the UE rig an exact 1/3 swing (F000 median 0.007 deg); the game's 0.5
--   comes from the muscle fit, backed by the 1.6 Butt:Hip ratio above.
-- Forearm twist driver: in the C000 UE clips the hand turns on Wrist_J (Hand_J
--   has one static key), but in game the Humanoid emote clips animate Hand_J and
--   leave Wrist_J still. driverChild makes the driver Wrist_J * Hand_J, which is
--   right either way (the poser locks Wrist_J, see lockedBones).
--   driverChild: optional child of the driver whose local rotation is composed in.

local function mirrorName(v)
  return (v:gsub("^HLP_L_", "HLP_R_"):gsub("^L_", "R_"))
end
local function mirror(e)
  local r = {}
  for k, v in pairs(e) do r[k] = type(v) == "string" and mirrorName(v) or v end
  return r
end

-- Rig variants: overrides on top of the list above, keyed by the name without
-- the HLP_L_/HLP_R_ prefix. "game" is the list as written.
M.variants = {
  game = {},
  ue = {  -- C000.7z / F000.7z
    Butt        = { w = 2/3 },
    Hip         = { w = 1/3 },
    ForeArm_Mid = { w = 0.5 },
    Leg_Mid     = { w = 0 },
    Arm_Slide     = { minX = 0.68 },  -- scale.x stops at 0.68 (~95 deg bend)
    ForeArm_Slide = { minX = 0.68 },
  },
  f000 = {  -- F000.7z: the "ue" rig with a 0.5 elbow
    Butt        = { w = 2/3 },
    Hip         = { w = 1/3 },
    ForeArm_Mid = { w = 0.5 },
    Leg_Mid     = { w = 0 },
    Elbow       = { w = 0.5 },        -- exact in F000 (median 0.05 deg); C000 and game: 0.4
    Arm_Slide     = { minX = 0.68 },
    ForeArm_Slide = { minX = 0.68 },
    -- F000's Leg_Btm is one-sided: the left follows the foot fully, the right
    -- never moves (both exact, median 0.00 deg).
    L_Leg_Btm   = { w = 1 },
    R_Leg_Btm   = { w = 0 },
    -- Arm_Top/Mid fit F000 only roughly (~0.77/0.46, 0.4 deg median, 2 deg p90)
    -- and ShldrBlade to 0.2-1.3 deg, so they keep the C000 values.
  },
}

local function override(e, o)
  if not o then return e end
  local v = {}
  for k, x in pairs(e) do v[k] = x end
  for k, x in pairs(o) do v[k] = x end
  return v
end

-- Constraint list (both sides) for a variant; unknown names fall back to "game".
-- Override keys: "Name" for both sides, "L_Name" / "R_Name" for one side.
function M.Build(variant)
  local over = M.variants[variant or "game"] or M.variants.game
  local list = {}
  for _, e in ipairs(L) do
    local base = e.hlp:match("^HLP_L_(.+)$")
    local v = override(e, over[base])
    list[#list + 1] = override(v, over["L_" .. base])
    list[#list + 1] = override(mirror(v), over["R_" .. base])
  end
  return list
end

M.list = M.Build("game")

M.bind = {}
for name, q in pairs(M.bindL) do
  M.bind[name] = {x = q[1], y = q[2], z = q[3], w = q[4]}
  M.bind[mirrorName(name)] = {x = -q[1], y = -q[2], z = q[3], w = q[4]}
end

return M
