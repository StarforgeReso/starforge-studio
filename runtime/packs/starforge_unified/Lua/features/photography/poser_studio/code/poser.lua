-- In-game poser for photo mode.
--
-- Press F6 in photo mode, then drag the joint points on the selected character:
--   drag a point            move that joint (rotates the bone above it)
--   drag a hand/foot point  two-bone IK: the whole arm/leg follows
--   drag the hip point      move the hips
--   drag the root point     move the whole body (pink point at the feet; rings turn it)
--   drag a gizmo arrow      move root / hips / hand / foot along one axis
--   click empty space       deselect;  click another character: pose them
--   N / "+ Light" button    spawn a light at the character; drag its point or arrows
--   free look target        with head/eyes free look on, its point moves the look target
--   Ctrl + drag a point     rotate that bone freely
--   Shift + drag a point    twist that bone around its own length
-- Keybinds are in config/default/poser.lua; the HUD lists them too.
--
-- How it works: when posing starts the current pose is read from the ECS
-- skeleton (BoneTransformBinder), the game's animator layers and IK are
-- stopped, and from then on every bone's local rotation is written back each
-- frame with ECSModelResourceManager.SetRotation. Joint positions for the
-- points and for dragging are computed from those rotations (forward
-- kinematics), so they never lag behind the edits.

local R = require 'ext.utils.reflection'
local unload = require 'ext.utils.unload'
local keyboard = require 'ext.utils.keyboard'
local mouse = require 'ext.utils.mouse'
local cfg = require('ext.utils.config')('poser')
local BoneTransform = require 'ext.camera.bone_transform'
local boneTransformManager = require 'ext.camera.bone_transform_manager'
local ikHelper = require 'ext.camera.ik_helper'
local cjson = require 'cjson'
local plog = require 'ext.camera.poser_log'
local PoserFx = require 'ext.camera.poser_fx'
local PoserProps = require 'ext.camera.poser_props'
local PoserRec = require 'ext.camera.poser_recorder'
local PoserFxRec = require 'ext.camera.poser_fxrec'
local CamKeys = require 'ext.camera.poser_camkeys'
local PoserWeapons = require 'ext.camera.poser_weapons'
local TimeWarp = require 'ext.camera.poser_timewarp'
local Tracks = require 'ext.camera.poser_tracks'
local PoserActions = require 'ext.camera.poser_actions'
local HlpSolver = require 'ext.camera.hlp_solver'
local lookUtils = require 'ext.camera.look_utils'
local pcmOk, playerCustomMove = pcall(require, 'ext.camera.player_custom_move')
if not pcmOk then playerCustomMove = nil end

-- Restricted build: the bundler resolves `--@if RESTRICTED` / `--@if not
-- RESTRICTED` blocks at build time (see tools/bundle/bundle.js preprocess), so
-- the restricted variant physically omits outfit editing, saves only your
-- own character (spawning is unrestricted), and adds the friend-only posing
-- restriction (furniture is in both: pieces are local only
-- and don't collide). The full build keeps the features and omits the
-- restriction. No runtime flag and
-- no new module-level local (poser.lua's main chunk is at the 200-local limit).

local KeyCode = keyboard.KeyCode
-- Built-in keys: used for anything the config doesn't set (an older
-- config/default/poser.lua or an override that replaces the whole keys table).
local DEFAULT_KEYS = {
  toggle = "F6", save = "F7", load = "F8",
  prevBone = "LeftBracket", nextBone = "RightBracket", parentBone = "Comma", childBone = "Period", siblingBone = "Slash",
  rotXPos = "I", rotXNeg = "K", rotYPos = "L", rotYNeg = "J", rotZPos = "O", rotZNeg = "U",
  resetBone = "Backspace", toggleSpace = "Semicolon", mirror = "Backslash", toggleMarkers = "Quote",
  toggleIK = "Equals", toggleGizmo = "G", undo = "Z", duplicate = "D", toggleHelp = "F10", toggleWeapon = "V",
  moveForward = "W", moveBack = "S", moveLeft = "A", moveRight = "D", moveUp = "E", moveDown = "Q", turnLeft = "Z", turnRight = "X",
  addLight = "N", deleteLight = "Delete", lightBrighter = "PageUp", lightDimmer = "PageDown",
  lightType = "T", lightColor = "C", toggleFx = "Y", toggleFurniture = "B", toggleTimeline = "M",
  togglePoses = "P", toggleChars = "K", record = "F9",
}
cfg.keys = cfg.keys or {}
local missingKeys = {}
for action, keyName in pairs(DEFAULT_KEYS) do
  if cfg.keys[action] == nil then
    cfg.keys[action] = keyName
    table.insert(missingKeys, action)
  end
end
if #missingKeys > 0 then
  table.sort(missingKeys)
  plog.log("config has no key for %s, using the built-in keys (config/default/poser.lua in the game folder may be out of date)", table.concat(missingKeys, ", "))
end
local K = {}
for action, keyName in pairs(cfg.keys) do
  K[action] = KeyCode[keyName] or error("poser config: unknown key '" .. tostring(keyName) .. "' for " .. action)
end
local keyLabels = {
  LeftBracket = "[", RightBracket = "]", Comma = ",", Period = ".", Slash = "/",
  Semicolon = ";", Quote = "'", Backslash = "\\", Equals = "=", Minus = "-", Backspace = "Bksp",
  PageUp = "PgUp", PageDown = "PgDn", Delete = "Del",
}
local function keyLabel(action)
  local n = cfg.keys[action]
  return keyLabels[n] or n or "?"
end

------------------------------------------------------------------------------
-- reflection
------------------------------------------------------------------------------

local BinderT = typeof('ECSModel.BoneTransformBinder')
local Binder_get_Position = R.GetPublicMethod(BinderT, 'get_Position')
local Binder_get_Rotation = R.GetPublicMethod(BinderT, 'get_Rotation')
local Binder_get_Scale = R.GetPublicMethod(BinderT, 'get_Scale')
local Binder_get_IsBound = R.GetPublicMethod(BinderT, 'get_IsBound')
local MgrT = typeof('ECSModel.ECSModelResourceManager')
local Mgr_SetRotation = tolua.getmethod(MgrT, 'SetRotation', typeof('System.UInt32'), typeof('Unity.Mathematics.quaternion'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
local Mgr_SetPosition = tolua.getmethod(MgrT, 'SetPosition', typeof('System.UInt32'), typeof('Unity.Mathematics.float3'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
local Mgr_SetScale = tolua.getmethod(MgrT, 'SetScale', typeof('System.UInt32'), typeof('Unity.Mathematics.float3'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
local CalculateHash128 = tolua.getmethod(typeof('ECSModel.FixedStringExtensions'), 'CalculateHash128', typeof(System.String))
local quaternion_ctor = tolua.getconstructor(typeof('Unity.Mathematics.quaternion'), typeof('System.Single'), typeof('System.Single'), typeof('System.Single'), typeof('System.Single'))
local float3_ctor = tolua.getconstructor(typeof('Unity.Mathematics.float3'), typeof('System.Single'), typeof('System.Single'), typeof('System.Single'))
local emptyArray = tolua.toarray({}, typeof(System.Object))
local ModelHelper_LocalPosToWorld = tolua.getmethod(typeof('Panda.ZGame.ZModelHelper'), 'LocalPosToWorld', typeof('Panda.ZGame.ZModel'), typeof(UnityEngine.Vector3):MakeByRefType())

local function getModelEcsUID(model)
  local comp = tolua.getmethod(model:GetType(), 'get_ModelGoComp'):Call(model)
  return tolua.getmethod(comp:GetType(), 'get_EcsUID'):Call(comp)
end

-- Game side of the weapon follower (poser_weapons.lua): the character's weapon
-- models (WeaponModelComp), their mount data (ModelParentData) and the mount
-- points of the skeleton. Built on first use; nil if this build lacks a piece.
local weaponIOCache
local function weaponIO()
  if weaponIOCache ~= nil then return weaponIOCache or nil end
  local ok, io = pcall(function()
    local ZModelT = typeof('Panda.ZGame.ZModel')
    local ExtT = typeof('Panda.ZGame.EntityAttrExtensions')
    local PDT = typeof('Panda.ZGame.ModelParentData')
    local getParent = tolua.getmethod(ExtT, 'GetAttrGoParent', ZModelT)
    local setParent = tolua.getmethod(ExtT, 'SetAttrGoParent', ZModelT, PDT:MakeByRefType())
    local f = {}
    for _, n in ipairs({"ModelUuid", "TransName", "LocalPos", "LocalRot", "LocalScale"}) do f[n] = tolua.getfield(PDT, n) end
    local compList = R.GetNonPublicField(ZModelT, 'compList_')
    local GetEnumerator = R.GetPublicMethod(typeof('System.Collections.IEnumerable'), 'GetEnumerator')
    local MoveNext = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'MoveNext')
    local Current = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'get_Current')
    local Object_GetType = tolua.getmethod(typeof('System.Object'), 'GetType')
    -- the bridge has no .Name on a System.Type: use its getter, else the
    -- full name from tostring ("Panda.ZGame.WeaponModelComp")
    local Type_get_Name
    pcall(function() Type_get_Name = tolua.getmethod(typeof('System.Reflection.MemberInfo'), 'get_Name') end)
    local function typeName(t)
      local ok, n = false, nil
      if Type_get_Name then ok, n = pcall(function() return Type_get_Name:Call(t) end) end
      if ok and type(n) == "string" and n ~= "" then return n end
      return (tostring(t):match("([%w_`]+)$"))
    end
    local weaponFields  -- {main, sub} on WeaponModelComp, found from the first one
    local getWeaponMount  -- WeaponModelComp.getWeaponMount(mountToHand, main) -> ModelParentData
    local compOf = setmetatable({}, {__mode = "k"})
    local mountBinders = setmetatable({}, {__mode = "k"})

    local function weaponComp(model)
      if compOf[model] then return compOf[model] end
      local en = GetEnumerator:Invoke(compList:GetValue(model), emptyArray)
      while MoveNext:Invoke(en, emptyArray) do
        local c = Current:Invoke(en, emptyArray)
        if c ~= nil then
          local t = Object_GetType:Call(c)
          if typeName(t) == "WeaponModelComp" then
            if not weaponFields then
              weaponFields = {R.GetNonPublicField(t, 'mainWeaponModel_'), R.GetNonPublicField(t, 'subWeaponModel_')}
              pcall(function() getWeaponMount = R.GetNonPublicMethod(t, 'getWeaponMount') end)
            end
            compOf[model] = c
            return c
          end
        end
      end
    end

    local function v3(v) return v and {x = v.x, y = v.y, z = v.z} or nil end
    local function parse(pd)
        if pd == nil then return nil end
        local uuid = f.ModelUuid:Get(pd)
        uuid = tonumber(tostring(uuid)) or 0
        return {
          uuid = uuid, name = tostring(f.TransName:Get(pd) or ""), pos = v3(f.LocalPos:Get(pd)),
          rot = v3(f.LocalRot:Get(pd)), scale = f.LocalScale:Get(pd), raw = pd,
        }
    end
    -- is the character's weapon drawn (mounted to the hand)?
    local function mountToHand(char)
      local awc = tolua.getmethod(char:GetType(), 'get_AnimWeaponComp'):Call(char)
      return tolua.getmethod(awc:GetType(), 'get_IsMountToHand'):Call(awc) == true
    end
    local invisibleAttr = Z.ModelAttr.EModelRenderInvisible
    return {
      weapons = function(model)
        local c = weaponComp(model)
        local out = {}
        if not c then return out end
        for n, fld in ipairs(weaponFields) do
          local ok, w = pcall(function() return fld:GetValue(c) end)
          if ok and w ~= nil then out[#out + 1] = {model = w, main = n == 1} end
        end
        return out
      end,
      -- the mount the game wants for this weapon now (drawn: hand, stowed: back)
      target = function(char, main)
        local c = weaponComp(char)
        if not (c and getWeaponMount) then return nil end
        local args = tolua.toarray({mountToHand(char), main == true}, typeof(System.Object))
        return parse(getWeaponMount:Invoke(c, args))
      end,
      parent = function(model) return parse(getParent:Call(model)) end,
      shown = function(model)
        local v = model:GetLuaAttr(invisibleAttr).Value
        if v == nil then return nil end
        return not v
      end,
      setShown = function(model, shown) model:SetLuaAttr(invisibleAttr, not shown) end,
      detach = function(model, pd)
        local wp, wr = model:GetAttrGoPosition(), model:GetAttrGoRotation()
        setParent:Call(model, tolua.createinstance(PDT))
        if wp then model:SetAttrGoPosition(wp) end
        if wr then model:SetAttrGoRotation(wr) end
      end,
      restore = function(model, pd)
        setParent:Call(model, pd.raw)
      end,
      mount = function(char, name)
        -- one binder per character and mount point (recordings read them every frame)
        local per = mountBinders[char]
        if not per then per = {}; mountBinders[char] = per end
        local binder = per[name]
        if binder == nil then
          local comp = tolua.getmethod(char:GetType(), 'get_ModelGoComp'):Call(char)
          local bind = R.GetNonPublicMethod(comp:GetType(), 'OnBindTransform')
          binder = tolua.createinstance(BinderT)
          local args = tolua.toarray({name, binder}, typeof(System.Object))
          bind:Invoke(comp, args)
          binder = args[1] or binder  -- the binder is a struct passed by ref
          per[name] = binder
        end
        if not Binder_get_IsBound:Invoke(binder, emptyArray) then per[name] = nil; return nil end
        local p = Binder_get_Position:Invoke(binder, emptyArray)
        local r = Binder_get_Rotation:Invoke(binder, emptyArray)
        return {pos = {x = p.x, y = p.y, z = p.z}, rot = {x = r.x, y = r.y, z = r.z, w = r.w}}
      end,
      place = function(model, pos, rot)
        model:SetAttrGoPosition(Vector3.New(pos.x, pos.y, pos.z))
        model:SetAttrGoRotation(Quaternion.New(rot.x, rot.y, rot.z, rot.w))
      end,
      log = function(...) plog.log(...) end,
    }
  end)
  if not ok then
    plog.log("weapons: can't follow the pose in this build: %s", tostring(io))
    weaponIOCache = false
    return nil
  end
  weaponIOCache = io
  return io
end

------------------------------------------------------------------------------
-- math (plain tables {x,y,z[,w]})
------------------------------------------------------------------------------

local V = {}
function V.add(a, b) return {x = a.x + b.x, y = a.y + b.y, z = a.z + b.z} end
function V.sub(a, b) return {x = a.x - b.x, y = a.y - b.y, z = a.z - b.z} end
function V.scale(a, s) return {x = a.x * s, y = a.y * s, z = a.z * s} end
function V.dot(a, b) return a.x*b.x + a.y*b.y + a.z*b.z end
function V.cross(a, b) return {x = a.y*b.z - a.z*b.y, y = a.z*b.x - a.x*b.z, z = a.x*b.y - a.y*b.x} end
function V.len(a) return math.sqrt(V.dot(a, a)) end
function V.norm(a)
  local l = V.len(a)
  if l < 1e-9 then return {x = 0, y = 0, z = 0}, 0 end
  return V.scale(a, 1 / l), l
end

local Q = {}
local IDENT = {x = 0, y = 0, z = 0, w = 1}
function Q.mul(a, b)
  return {
    w = a.w*b.w - a.x*b.x - a.y*b.y - a.z*b.z,
    x = a.w*b.x + a.x*b.w + a.y*b.z - a.z*b.y,
    y = a.w*b.y - a.x*b.z + a.y*b.w + a.z*b.x,
    z = a.w*b.z + a.x*b.y - a.y*b.x + a.z*b.w,
  }
end
function Q.conj(q) return {x = -q.x, y = -q.y, z = -q.z, w = q.w} end
function Q.norm(q)
  local l = math.sqrt(q.x*q.x + q.y*q.y + q.z*q.z + q.w*q.w)
  if l < 1e-8 or l ~= l then return {x = 0, y = 0, z = 0, w = 1} end
  return {x = q.x/l, y = q.y/l, z = q.z/l, w = q.w/l}
end
function Q.copy(q) return {x = q.x, y = q.y, z = q.z, w = q.w} end
function Q.axisAngle(ax, ay, az, deg)
  local l = math.sqrt(ax*ax + ay*ay + az*az)
  if l < 1e-9 then return Q.copy(IDENT) end
  local h = math.rad(deg) * 0.5
  local s = math.sin(h) / l
  return {x = ax*s, y = ay*s, z = az*s, w = math.cos(h)}
end
function Q.axisAngleV(axis, deg) return Q.axisAngle(axis.x, axis.y, axis.z, deg) end
function Q.rotate(q, v)
  local p = Q.mul(Q.mul(q, {x = v.x, y = v.y, z = v.z, w = 0}), Q.conj(q))
  return {x = p.x, y = p.y, z = p.z}
end
-- shortest rotation taking direction u to direction v
function Q.fromTo(u, v)
  u, v = V.norm(u), V.norm(v)
  local d = V.dot(u, v)
  if d < -0.999999 then
    local axis = V.cross({x = 1, y = 0, z = 0}, u)
    if V.len(axis) < 1e-6 then axis = V.cross({x = 0, y = 1, z = 0}, u) end
    return Q.axisAngleV(axis, 180)
  end
  local c = V.cross(u, v)
  return Q.norm({x = c.x, y = c.y, z = c.z, w = 1 + d})
end
-- mirror a rotation across the plane with unit normal n
function Q.mirror(q, n)
  local d = q.x*n.x + q.y*n.y + q.z*n.z
  return {x = 2*d*n.x - q.x, y = 2*d*n.y - q.y, z = 2*d*n.z - q.z, w = q.w}
end
function Q.euler(q)
  local ok, e = pcall(function() return Quaternion.New(q.x, q.y, q.z, q.w).eulerAngles end)
  if not ok or e == nil then return {x = 0, y = 0, z = 0} end
  local function wrap(a) a = a % 360; if a > 180 then a = a - 360 end; return a end
  return {x = wrap(e.x), y = wrap(e.y), z = wrap(e.z)}
end

-- inverse of Q.euler (Unity's order: Z, then X, then Y)
function Q.fromEuler(e)
  return Q.norm(Q.mul(Q.mul(Q.axisAngle(0, 1, 0, e.y), Q.axisAngle(1, 0, 0, e.x)), Q.axisAngle(0, 0, 1, e.z)))
end

local function vec(v) return {x = v.x, y = v.y, z = v.z} end
local function quat(q) return {x = q.x, y = q.y, z = q.z, w = q.w} end
local function acosc(x) return math.acos(math.max(-1, math.min(1, x))) end

------------------------------------------------------------------------------
-- skeleton
------------------------------------------------------------------------------

local bones = {}      -- index -> {name, parent, children, hash, poseable, finger}
local boneIndex = {}  -- name -> index
for i, info in ipairs(BoneTransform.GetPackInfo()) do
  bones[i] = {name = info.name, parentName = info.parent, children = {}}
  boneIndex[info.name] = i
end
for i, b in ipairs(bones) do
  if b.parentName then
    b.parent = boneIndex[b.parentName]
    table.insert(bones[b.parent].children, i)
  end
  b.hash = CalculateHash128:Call(b.name)
  local n = b.name
  -- Rot_J is the character's root (the "root" point at the feet): move/turn the whole body
  b.poseable = not (n == "Root_J" or n:find("^HLP_") or n:find("__offset") or n:find("Pectoral"))
  b.finger = (n:find("Thumb") or n:find("Index") or n:find("Middle") or n:find("Ring") or n:find("Pinky") or n:find("FingerBase")) ~= nil
end
-- Bones the game's animation never writes: not posed and never written by the
-- poser. In game the hand is animated on Hand_J and Wrist_J is static (the
-- emote clips are Humanoid; the UE source clips are the other way round). An
-- older config locked Hand_J, which left posed hands stuck after photo mode.
local lockedBones = cfg.lockedBones or {"L_Wrist_J", "R_Wrist_J"}
if #lockedBones == 2 and lockedBones[1] == "L_Hand_J" and lockedBones[2] == "R_Hand_J" then
  plog.log("config locks L_Hand_J/R_Hand_J (old default); using L_Wrist_J/R_Wrist_J instead")
  lockedBones = {"L_Wrist_J", "R_Wrist_J"}
end
for _, name in ipairs(lockedBones) do
  local i = boneIndex[name]
  if i then bones[i].locked = true; bones[i].poseable = false end
end

local function poseableParent(i)
  local p = bones[i].parent
  while p and not bones[p].poseable do p = bones[p].parent end
  return p
end
for i, b in ipairs(bones) do b.pparent = poseableParent(i) end

-- [ / ] cycle: every poseable bone except fingers (reach those via child/sibling)
local cycle = {}
for i, b in ipairs(bones) do
  if b.poseable and not b.finger then table.insert(cycle, i) end
end
local function mirrorIndex(i)
  local n = bones[i].name
  if n:sub(1, 2) == "L_" then return boneIndex["R_" .. n:sub(3)] end
  if n:sub(1, 2) == "R_" then return boneIndex["L_" .. n:sub(3)] end
end
local HIP = boneIndex["Hip_J"]
local ROOT = boneIndex["Rot_J"]

-- corrective HLP_* bones follow the posed skeleton (ext.camera.hlp_constraints)
local hlpSolver = cfg.helperConstraints ~= false and HlpSolver.New(bones, boneIndex, cfg.helperRig) or nil

-- two-bone IK chains: dragging the end point moves the whole limb
local ikChains = {}
for _, s in ipairs({"L", "R"}) do
  -- the end is the posed hand/foot; for the arm that's Hand_J, under the locked Wrist_J
  for _, names in ipairs({{"_Arm_J", "_ForeArm_J", "_Hand_J", "_Wrist_J"}, {"_UpLeg_J", "_Leg_J", "_Foot_J"}}) do
    local a, b, c = boneIndex[s .. names[1]], boneIndex[s .. names[2]], boneIndex[s .. names[3]]
    if c and not bones[c].poseable and names[4] then c = boneIndex[s .. names[4]] end  -- Hand_J locked instead
    if a and b and c and bones[b].parent == a and bones[c].pparent == b and bones[c].poseable then
      ikChains[c] = {a = a, b = b, c = c}
    end
  end
end

------------------------------------------------------------------------------
-- pose state for one character
------------------------------------------------------------------------------

local PoseState = {}
PoseState.__index = PoseState

function PoseState.New(key, model, transform)
  return setmetatable({
    key = key, model = model, transform = transform,
    ecsUid = getModelEcsUID(model),
    ready = false,
    waitFrames = 0,
    skip = {},                    -- bones that never bound on this model
    orig = {}, rot = {},          -- local rotations (captured / current)
    offset = {},                  -- bone position in parent's rotated frame (for FK)
    origPos = {}, pos = {},       -- local positions for restorePositions bones
    parentScale = {},
    qcache = {}, pcache = {},     -- boxed Unity.Mathematics values, rebuilt on change
    scale = {}, scache = {},      -- HLP slide scales (written once helpers have been solved)
    helpersDirty = false,         -- a driver changed: re-solve the HLP_* bones before writing
    undo = {},
    pins = {},                    -- IK pins: chain end -> {pos, rot} (world) it's held at
    bendAxis = {},                -- IK: last good bend axis per chain, in the lower bone's frame
  }, PoseState)
end

function PoseState:Binder(i) return self.transform.binders[i] end
function PoseState:WorldRot(i) return quat(Binder_get_Rotation:Invoke(self:Binder(i), emptyArray)) end
function PoseState:WorldPos(i) return vec(Binder_get_Position:Invoke(self:Binder(i), emptyArray)) end
function PoseState:WorldScale(i) return vec(Binder_get_Scale:Invoke(self:Binder(i), emptyArray)) end

function PoseState:TryCapture()
  -- wait until every bone is bound; after ~1s go ahead and skip missing ones
  self.waitFrames = self.waitFrames + 1
  local allBound = true
  if not Binder_get_IsBound:Invoke(self:Binder(1), emptyArray) then
    -- no human skeleton (a monster, an animal): after a while it's posed
    -- through its own bones only (extra bones), every joint left alone
    if self.waitFrames < 90 then return false end
    self.generic = true
    for i = 1, #bones do self.skip[i] = true end
    plog.log("posing: %s has no human skeleton, its own bones are posed as extra bones", tostring(self.key))
  end
  for i = 1, self.generic and 0 or #bones do
    if not Binder_get_IsBound:Invoke(self:Binder(i), emptyArray) then
      if i == 1 or self.waitFrames < 60 then return false end
      self.skip[i] = true
      allBound = false
    end
  end
  if not allBound then plog.log("some bones did not bind, they will be left alone") end

  local wr, wp = {}, {}
  for i = 1, #bones do
    if self.generic then wr[i], wp[i] = Q.copy(IDENT), {x = 0, y = 0, z = 0}
    else
      wr[i] = Q.norm(self:WorldRot(i))
      wp[i] = self:WorldPos(i)
    end
  end
  for i = 2, #bones do
    local p = bones[i].parent
    if self.skip[i] or self.skip[p] then
      self.orig[i] = Q.copy(IDENT)
      self.offset[i] = {x = 0, y = 0, z = 0}
    else
      self.orig[i] = Q.norm(Q.mul(Q.conj(wr[p]), wr[i]))
      self.offset[i] = Q.rotate(Q.conj(wr[p]), V.sub(wp[i], wp[p]))
    end
    self.rot[i] = Q.copy(self.orig[i])
  end
  for _, name in ipairs(cfg.restorePositions or {}) do
    local i = boneIndex[name]
    if i and bones[i].parent and not self.skip[i] and not self.skip[bones[i].parent] then
      local s = self:WorldScale(bones[i].parent)
      local d = self.offset[i]
      local function div(a, b) if math.abs(b) < 1e-6 then return a end return a / b end
      local lp = {x = div(d.x, s.x), y = div(d.y, s.y), z = div(d.z, s.z)}
      if math.abs(lp.x) + math.abs(lp.y) + math.abs(lp.z) < 10 then  -- sanity
        self.origPos[i] = lp
        self.pos[i] = vec(lp)
        self.origOffset = self.origOffset or {}
        self.origOffset[i] = vec(d)
        self.parentScale[i] = s
      end
    end
  end

  self.origGoPos, self.origGoRot = self:GetGoPos(), self:GetGoRot()
  -- local scales of the slide helpers (we change them), to put back on release
  self.origScale = {}
  if hlpSolver then
    for _, c in ipairs(hlpSolver.list) do
      local h = c.h
      if c.e.mode == "slide" and not self.skip[h] and not self.skip[bones[h].parent] then
        pcall(function()
          local s, ps = self:WorldScale(h), self:WorldScale(bones[h].parent)
          local function div(a, b) if math.abs(b) < 1e-6 then return a end return a / b end
          self.origScale[h] = {x = div(s.x, ps.x), y = div(s.y, ps.y), z = div(s.z, ps.z)}
        end)
      end
    end
  end

  self:Freeze()
  self.ready = true
  -- held weapons: take them over before the pose changes anything
  if cfg.weaponsFollow ~= false then
    local io = weaponIO()
    if io then
      self.weapons = PoserWeapons.New(io)
      local ok, err = pcall(self.weapons.Capture, self.weapons, self.model, self:WorldByName())
      if not ok then plog.log("weapons: %s", tostring(err)); self.weapons = nil end
    end
  end
  self:Apply()
  return true
end

local FREEZE_INTERVAL = 1.0  -- seconds between safety re-stops while nothing is edited
local function clock() return (Time and Time.realtimeSinceStartup) or os.clock() end

-- Stop the game's animation and IK, the same way cli_socket does before applying
-- a pose. Repeated after edits and periodically, in case something restarted
-- them (playing an action from the photo menu, the action slider, other hooks).
-- Is the game's IK (foot planting etc.) on for this character? Left on while
-- posing or replaying, it pulls the feet to the ground and stretches the legs.
function PoseState:IKEnabled()
  local ok, closed = pcall(function() return self.model:GetLuaAttr(Z.ModelAttr.EModelAnimIKClose).Value end)
  if not ok then return nil end
  return not closed
end

-- has the character been moved/turned off the spot where it was captured?
function PoseState:Moved()
  local p, r = self:GetGoPos(), self:GetGoRot()
  local op, orr = self.origGoPos, self.origGoRot
  if not (p and op) then return false end
  local d = math.sqrt((p.x - op.x) ^ 2 + (p.y - op.y) ^ 2 + (p.z - op.z) ^ 2)
  if d > 0.01 then return true end
  if r and orr and math.abs(r.x * orr.x + r.y * orr.y + r.z * orr.z + r.w * orr.w) < 0.99995 then return true end
  return false
end

function PoseState:Freeze()
  ikHelper.SetIKEnabled(self.model, false)
  self.transform:StopGameAnim()
  self.lastFreeze = clock()
  self.edited = false
end

function PoseState:Touch(i)
  self.qcache[i] = nil
  self.pcache[i] = nil
  self.edited = true
  if hlpSolver and not hlpSolver.isHelper[i] then self.helpersDirty = true end
end

function PoseState:SolveHelpers()
  self.helpersDirty = false
  local ok, rots, scales = pcall(hlpSolver.Solve, hlpSolver, self)
  if not ok then plog.log("helper bones: %s", tostring(rots)); return end
  for i, q in pairs(rots) do
    self.rot[i] = q
    self.qcache[i] = nil
  end
  for i, s in pairs(scales) do
    self.scale[i] = s
    self.scache[i] = nil
  end
end

function PoseState:Apply()
  if not self.ready then return end
  -- every frame: the game can switch IK back on (e.g. when the character is
  -- moved by a replay); between refreezes that would stretch the legs
  if self:IKEnabled() then
    pcall(ikHelper.SetIKEnabled, self.model, false)
    if not self.ikWarned then
      self.ikWarned = true
      plog.log("IK was switched back on for %s while posed; turned it off again", tostring(self.name))
    end
  end
  if self.edited or clock() - (self.lastFreeze or 0) >= FREEZE_INTERVAL then
    self:Freeze()
  end
  if self.helpersDirty then self:SolveHelpers() end
  for i = 2, #bones do
    if self.skip[i] or bones[i].locked then goto continue end
    local q = self.qcache[i]
    if q == nil then
      local r = self.rot[i]
      q = quaternion_ctor:Call(r.x, r.y, r.z, r.w)
      self.qcache[i] = q
    end
    Mgr_SetRotation:Call(self.ecsUid, q, bones[i].hash)
    ::continue::
  end
  for i, p in pairs(self.pos) do
    local f = self.pcache[i]
    if f == nil then
      f = float3_ctor:Call(p.x, p.y, p.z)
      self.pcache[i] = f
    end
    Mgr_SetPosition:Call(self.ecsUid, f, bones[i].hash)
  end
  for i, s in pairs(self.scale) do
    local f = self.scache[i]
    if f == nil then
      f = float3_ctor:Call(s.x, s.y, s.z)
      self.scache[i] = f
    end
    Mgr_SetScale:Call(self.ecsUid, f, bones[i].hash)
  end
  if self.face then
    local ok, err = pcall(self.face.Apply, self.face)
    if not ok and not self.faceErr then self.faceErr = true; plog.log("face: %s", tostring(err)) end
  end
  if self.xb then
    local ok, err = pcall(self.xb.Apply, self.xb)
    if not ok and not self.xbErr then self.xbErr = true; plog.log("extra bones: %s", tostring(err)) end
  end
  local wf = self.weapons
  if wf then
    local t = clock()
    if t >= (self.weaponCheckAt or 0) then
      self.weaponCheckAt = t + 0.5
      pcall(wf.Refresh, wf)
    end
    if next(wf.held) ~= nil then
      local ok, err = pcall(function() wf:Apply(self:WorldByName(), self.weaponReplay) end)
      if not ok and not self.weaponErr then self.weaponErr = true; plog.log("weapons: %s", tostring(err)) end
    end
  end
end

-- posed skeleton as name -> {pos, rot} (for the weapon follower)
function PoseState:WorldByName()
  local wr, wp = self:FK()
  return function(name)
    local i = boneIndex[name]
    if i and wr[i] and wp[i] then return {pos = wp[i], rot = wr[i]} end
  end
end

-- Forward kinematics from our local rotations (Root_J comes from the live skeleton).
function PoseState:FK(source)
  source = source or self.rot
  local wr = {[1] = Q.norm(self:WorldRot(1))}
  local wp = {[1] = self:WorldPos(1)}
  for i = 2, #bones do
    local p = bones[i].parent
    wr[i] = Q.mul(wr[p], source[i])
    wp[i] = V.add(wp[p], Q.rotate(wr[p], self.offset[i]))
  end
  return wr, wp
end

-- The character's placement (its GameObject), as the game's own move/turn code
-- sets it. The root point moves this rather than the Rot_J bone, which the game
-- doesn't expect to be moved.
function PoseState:GetGoPos()
  local ok, p = pcall(function() return self.model:GetAttrGoPosition() end)
  return ok and p and vec(p) or nil
end
function PoseState:GetGoRot()
  local ok, q = pcall(function() return self.model:GetAttrGoRotation() end)
  return ok and q and Q.norm(quat(q)) or nil
end
function PoseState:SetGoPos(p)
  self.model:SetAttrGoPosition(Vector3.New(p.x, p.y, p.z))
end
function PoseState:SetGoRot(q)
  q = Q.norm(q)
  self.model:SetAttrGoRotation(Quaternion.New(q.x, q.y, q.z, q.w))
end

-- every undo step (pose or timeline) gets the next number, so one Ctrl+Z
-- undoes whichever came last
PoseState.undoSeq = 0
function PoseState.NextSeq()
  PoseState.undoSeq = PoseState.undoSeq + 1
  return PoseState.undoSeq
end

function PoseState:Snap()
  local snap = {rot = {}, pos = {}, offset = {}, goPos = self:GetGoPos(), goRot = self:GetGoRot()}
  for i, r in pairs(self.rot) do snap.rot[i] = Q.copy(r) end
  for i, p in pairs(self.pos) do snap.pos[i] = vec(p); snap.offset[i] = vec(self.offset[i]) end
  if self.face and self.face.status == "ready" then snap.face = self.face:Snap() end
  if self.xb and self.xb.status == "ready" then snap.xb = self.xb:Snap() end
  return snap
end

function PoseState:PushUndo()
  local snap = self:Snap()
  snap.seq = PoseState.NextSeq()
  table.insert(self.undo, snap)
  if #self.undo > (cfg.undoLimit or 100) then table.remove(self.undo, 1) end
  self.redo = {}
end

function PoseState:Restore(snap)
  for i, r in pairs(snap.rot) do self.rot[i] = r; self:Touch(i) end
  for i, p in pairs(snap.pos) do self.pos[i] = p; self.offset[i] = snap.offset[i]; self:Touch(i) end
  if snap.goPos then pcall(self.SetGoPos, self, snap.goPos) end
  if snap.goRot then pcall(self.SetGoRot, self, snap.goRot) end
  if snap.face and self.face then self.face:Restore(snap.face) end
  if self.xb then self.xb:Restore(snap.xb or {}) end
end

-- step back (or forward again: redo); the current pose goes on the other list
function PoseState:Undo(redo)
  local from = redo and (self.redo or {}) or self.undo
  local snap = table.remove(from)
  if not snap then return false end
  local cur = self:Snap()
  cur.seq = snap.seq
  self.redo = self.redo or {}
  table.insert(redo and self.undo or self.redo, cur)
  self:Restore(snap)
  return true
end

function PoseState:RotateLocal(i, ax, ay, az, deg)
  self.rot[i] = Q.norm(Q.mul(self.rot[i], Q.axisAngle(ax, ay, az, deg)))
  self:Touch(i)
end

-- apply a world-space rotation qw to bone i (pivoting at the bone)
function PoseState:RotateWorldQ(i, qw, wr)
  wr = wr or self:FK()
  local pw = wr[bones[i].parent]
  self.rot[i] = Q.norm(Q.mul(Q.mul(Q.mul(Q.conj(pw), qw), pw), self.rot[i]))
  self:Touch(i)
end

function PoseState:RotateWorld(i, axis, deg, wr)
  self:RotateWorldQ(i, Q.axisAngleV(axis, deg), wr)
end

function PoseState:MoveWorld(i, d)
  if not self.pos[i] then return false end
  local wr = self:FK()
  local l = Q.rotate(Q.conj(wr[bones[i].parent]), d)
  local s = self.parentScale[i]
  local function div(a, b) if math.abs(b) < 1e-6 then return a end return a / b end
  local p = self.pos[i]
  self.pos[i] = {x = p.x + div(l.x, s.x), y = p.y + div(l.y, s.y), z = p.z + div(l.z, s.z)}
  self.offset[i] = V.add(self.offset[i], l)
  self:Touch(i)
  return true
end

-- Rotate the poseable ancestor of bone i so that bone i's joint points at target.
function PoseState:AimParentAt(i, target)
  local a = bones[i].pparent
  if not a then return end
  local _, wp = self:FK()
  local from, to = V.sub(wp[i], wp[a]), V.sub(target, wp[a])
  if V.len(from) < 1e-4 or V.len(to) < 1e-4 then return end
  self:RotateWorldQ(a, Q.fromTo(from, to))
end

-- Two-bone IK: put the chain's end joint at target, keeping the end bone's
-- world orientation (so a planted foot stays flat).
function PoseState:SolveIK(chain, target, camFwd)
  local a, b, c = chain.a, chain.b, chain.c
  local wr, wp = self:FK()
  local endWorld = wr[c]
  local A, B, C = wp[a], wp[b], wp[c]
  local lab, lcb = V.len(V.sub(B, A)), V.len(V.sub(C, B))
  if lab < 1e-4 or lcb < 1e-4 then return end
  local lat = math.max(0.01, math.min(V.len(V.sub(target, A)), (lab + lcb) * 0.9999))

  -- bend axis: from the current elbow/knee, or the last good one if the limb is straight
  local axis, l = V.norm(V.cross(V.sub(C, A), V.sub(B, A)))
  if l > 1e-5 * lab * lcb then
    self.bendAxis[c] = Q.rotate(Q.conj(wr[b]), axis)
  elseif self.bendAxis[c] then
    axis = V.norm(Q.rotate(wr[b], self.bendAxis[c]))
  else
    axis = V.norm(V.cross(V.sub(C, A), camFwd))
  end

  local ac_ab_0 = acosc(V.dot(V.norm(V.sub(C, A)), V.norm(V.sub(B, A))))
  local ba_bc_0 = acosc(V.dot(V.norm(V.sub(A, B)), V.norm(V.sub(C, B))))
  local ac_ab_1 = acosc((lcb*lcb - lab*lab - lat*lat) / (-2*lab*lat))
  local ba_bc_1 = acosc((lat*lat - lab*lab - lcb*lcb) / (-2*lab*lcb))

  -- 1) bend: open/close the elbow/knee to get the right reach
  self:RotateWorld(a, axis, math.deg(ac_ab_1 - ac_ab_0), wr)
  wr = self:FK()
  self:RotateWorld(b, axis, math.deg(ba_bc_1 - ba_bc_0), wr)
  -- 2) swing: turn the whole limb toward the target
  local _, wp2 = self:FK()
  self:RotateWorldQ(a, Q.fromTo(V.sub(wp2[c], A), V.sub(target, A)))
  -- 3) keep the hand/foot orientation
  wr = self:FK()
  self.rot[c] = Q.norm(Q.mul(Q.conj(wr[bones[c].parent]), endWorld))
  self:Touch(c)
end

-- the IK chain whose middle (knee / elbow) or any bone is i
function PoseState.ChainOf(i, midOnly)
  for _, ch in pairs(ikChains) do
    if ch.b == i or (not midOnly and (ch.a == i or ch.c == i)) then return ch end
  end
end

-- knee / elbow drag: swing the limb around the line from its root to its end
-- (hip-foot, shoulder-hand) so the joint goes toward target; the hand/foot
-- stays where it is, turned as it was (a pole target)
function PoseState:SwingPole(chain, target)
  local a, b, c = chain.a, chain.b, chain.c
  local wr, wp = self:FK()
  local endWorld = wr[c]
  local A = wp[a]
  local axis, l = V.norm(V.sub(wp[c], A))
  if l < 1e-4 then return end
  local function flat(v)
    local d = V.sub(v, A)
    return V.sub(d, V.scale(axis, V.dot(d, axis)))
  end
  local u, w = flat(wp[b]), flat(target)
  if V.len(u) < 1e-5 or V.len(w) < 1e-5 then return end
  local ang = math.deg((math.atan2 or math.atan)(V.dot(V.cross(u, w), axis), V.dot(u, w)))
  if math.abs(ang) < 1e-4 then return end
  self:RotateWorld(a, axis, ang, wr)
  wr = self:FK()
  self.rot[c] = Q.norm(Q.mul(Q.conj(wr[bones[c].parent]), endWorld))
  self:Touch(c)
end

-- pin a hand/foot where it is now (or unpin it)
function PoseState:SetPin(c, on)
  self.pins = self.pins or {}
  if not on then self.pins[c] = nil; return end
  local wr, wp = self:FK()
  self.pins[c] = {pos = vec(wp[c]), rot = Q.copy(wr[c])}
end

-- after an edit: put pinned hands/feet back where they're pinned; a pinned
-- end that was itself moved takes its pin along
function PoseState:EnforcePins(edited, camFwd)
  self.pins = self.pins or {}
  for c, pin in pairs(self.pins) do
    local chain = ikChains[c]
    if not chain then
      self.pins[c] = nil
    elseif edited == c then
      self:SetPin(c, true)
    else
      local wr, wp = self:FK()
      local q = wr[c]
      local dot = q.x * pin.rot.x + q.y * pin.rot.y + q.z * pin.rot.z + q.w * pin.rot.w
      if V.len(V.sub(wp[c], pin.pos)) > 1e-4 or 1 - math.abs(dot) > 1e-7 then
        self:SolveIK(chain, pin.pos, camFwd or {x = 0, y = 0, z = 1})
        wr = self:FK()
        self.rot[c] = Q.norm(Q.mul(Q.conj(wr[bones[c].parent]), pin.rot))
        self:Touch(c)
      end
    end
  end
end

function PoseState:ResetBone(i)
  if i == ROOT then
    -- the root point stands for the character's placement
    if self.origGoPos then pcall(self.SetGoPos, self, self.origGoPos) end
    if self.origGoRot then pcall(self.SetGoRot, self, self.origGoRot) end
  end
  self.rot[i] = Q.copy(self.orig[i]); self:Touch(i)
  if self.origPos[i] then
    self.pos[i] = vec(self.origPos[i])
    self.offset[i] = vec(self.origOffset[i])
  end
end

function PoseState:ResetAll()
  for i = 2, #bones do self:ResetBone(i) end
end

-- Copy the changes made to bone i and everything under it onto the mirrored
-- limb, reflected across the character's left/right plane. Works on changes
-- relative to the captured pose, so it's exact when posing started from a
-- symmetric pose (e.g. standing idle).
function PoseState:MirrorFrom(i)
  if not mirrorIndex(i) then return false end
  local okRot, charRot = pcall(function() return self.model:GetAttrGoRotation() end)
  local n = Q.rotate(okRot and quat(charRot) or IDENT, {x = 1, y = 0, z = 0})

  local subtree, stack = {}, {i}
  while #stack > 0 do
    local j = table.remove(stack)
    table.insert(subtree, j)
    for _, c in ipairs(bones[j].children) do table.insert(stack, c) end
  end
  table.sort(subtree)  -- parents before children

  local wOrig = self:FK(self.orig)
  local wCur = self:FK()
  for _, j in ipairs(subtree) do
    local m = mirrorIndex(j)
    if m and not bones[m].locked then
      local delta = Q.mul(wCur[j], Q.conj(wOrig[j]))
      local target = Q.mul(Q.mirror(delta, n), wOrig[m])
      local wNow = self:FK()  -- parents of m may have just changed
      self.rot[m] = Q.norm(Q.mul(Q.conj(wNow[bones[m].parent]), target))
      self:Touch(m)
    end
  end
  return true
end

function PoseState:Serialize()
  local out = {version = 1, rotations = {}, positions = {}}
  for i = 2, #bones do
    local r = self.rot[i]
    out.rotations[bones[i].name] = {r.x, r.y, r.z, r.w}
  end
  for i, p in pairs(self.pos) do
    out.positions[bones[i].name] = {p.x, p.y, p.z}
  end
  return out
end

function PoseState:Deserialize(data)
  local rotations = {}
  for k, v in pairs(data.rotations or {}) do rotations[k] = v end
  -- Files from before the Wrist_J/Hand_J swap keep the hand pose on Wrist_J:
  -- fold it into Hand_J (the wrist stays at its captured rotation).
  for _, side in ipairs({"L_", "R_"}) do
    local wi, hi = boneIndex[side .. "Wrist_J"], boneIndex[side .. "Hand_J"]
    local w, h = rotations[side .. "Wrist_J"], rotations[side .. "Hand_J"]
    if wi and hi and w and h and bones[wi].locked and not bones[hi].locked then
      local fw = Q.norm({x = w[1], y = w[2], z = w[3], w = w[4]})
      local fh = Q.norm({x = h[1], y = h[2], z = h[3], w = h[4]})
      local q = Q.norm(Q.mul(Q.conj(self.orig[wi]), Q.mul(fw, fh)))
      rotations[side .. "Hand_J"] = {q.x, q.y, q.z, q.w}
    end
  end
  for name, r in pairs(rotations) do
    local i = boneIndex[name]
    if i and i > 1 and not bones[i].locked then self.rot[i] = Q.norm({x = r[1], y = r[2], z = r[3], w = r[4]}); self:Touch(i) end
  end
  for name, p in pairs(data.positions or {}) do
    local i = boneIndex[name]
    if i and self.pos[i] then
      local np = {x = p[1], y = p[2], z = p[3]}
      local s, o = self.parentScale[i], self.pos[i]
      -- keep the FK offset in sync with the new local position
      self.offset[i] = V.add(self.offset[i], {x = (np.x - o.x) * s.x, y = (np.y - o.y) * s.y, z = (np.z - o.z) * s.z})
      self.pos[i] = np
      self:Touch(i)
    end
  end
end

-- Put back the pose as it was captured. The animation rewrites the bones it
-- drives anyway; this matters for the ones it never writes, which would
-- otherwise keep the posed rotation after photo mode.
function PoseState:RestoreCaptured()
  if not self.ready then return end
  for i = 2, #bones do
    local r = self.orig[i]
    if r and not self.skip[i] then
      pcall(function() Mgr_SetRotation:Call(self.ecsUid, quaternion_ctor:Call(r.x, r.y, r.z, r.w), bones[i].hash) end)
    end
  end
  for i, p in pairs(self.origPos) do
    pcall(function() Mgr_SetPosition:Call(self.ecsUid, float3_ctor:Call(p.x, p.y, p.z), bones[i].hash) end)
  end
  for i, sc in pairs(self.origScale or {}) do
    pcall(function() Mgr_SetScale:Call(self.ecsUid, float3_ctor:Call(sc.x, sc.y, sc.z), bones[i].hash) end)
  end
end

-- noReplay: the game is about to play something itself (an emote was picked)
-- leavingPhotoMode: always give IK back (normal gameplay needs it)
function PoseState:Release(noReplay, leavingPhotoMode)
  if self.weapons then pcall(self.weapons.Release, self.weapons); self.weapons = nil end
  if self.face then pcall(self.face.Release, self.face); self.face = nil end
  if self.xb then pcall(self.xb.Release, self.xb); self.xb = nil end
  pcall(self.RestoreCaptured, self)
  if leavingPhotoMode or not self:Moved() then
    pcall(ikHelper.SetIKEnabled, self.model, true)
  else
    -- moved by the root handle or a replay: IK would pull the feet back to
    -- the ground and stretch the legs, so it stays off in photo mode
    plog.log("%s was moved while posed: IK stays off", tostring(self.name))
  end
  if noReplay then return end
  -- Restart the paused action so the character isn't left frozen.
  pcall(function()
    local actionId = math.floor(self.model:GetLuaAttrActionInfoActionId())
    if actionId ~= 0 then
      local t = self.model:GetLuaAttrActionInfoPassedTime()
      Z.ZAnimActionPlayMgr:PlayAction(self.model, actionId, false, 0, t, true, 0, false, true, 0, 0)
    end
  end)
end

------------------------------------------------------------------------------
-- HUD (uGUI overlay canvas)
------------------------------------------------------------------------------

local propCache = {}
local function setProp(obj, typeName, name, value)
  local key = typeName .. "." .. name
  local p = propCache[key]
  if not p then
    p = tolua.getproperty(typeof(typeName), name)
    propCache[key] = p
  end
  p:Set(obj, value, nil)
end
local function enum(typeName, v) return System.Enum.ToObject(typeof(typeName), v) end

local function loadFont(size)
  local font
  for _, name in ipairs({"Arial.ttf", "LegacyRuntime.ttf"}) do
    local ok, f = pcall(function()
      local m = tolua.getmethod(typeof('UnityEngine.Resources'), 'GetBuiltinResource', typeof(System.Type), typeof('System.String'))
      return m:Call(typeof('UnityEngine.Font'), name)
    end)
    if ok and f then font = f; break end
  end
  if not font then
    local ok, f = pcall(function()
      local m = tolua.getmethod(typeof('UnityEngine.Font'), 'CreateDynamicFontFromOSFont', typeof('System.String'), typeof('System.Int32'))
      return m:Call("Arial", size)
    end)
    if ok and f then font = f end
  end
  if font then
    -- Pre-warm printable ASCII glyphs across common Poser HUD sizes & bold so the atlas is sized upfront
    pcall(function()
      local req = tolua.getmethod(typeof('UnityEngine.Font'), 'RequestCharactersInTexture', typeof('System.String'), typeof('System.Int32'), typeof('UnityEngine.FontStyle'))
      if req then
        local chars = " !\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"
        local base = tonumber(size) or 17
        for _, sz in ipairs({base - 5, base - 3, base - 2, base - 1, base, base + 1}) do
          if sz >= 8 then
            pcall(req.Call, req, font, chars, sz, enum('UnityEngine.FontStyle', 0))
            pcall(req.Call, req, font, chars, sz, enum('UnityEngine.FontStyle', 1))
          end
        end
      end
    end)
  end
  return font
end

local Hud = {}
Hud.__index = Hud

function Hud.New()
  local self = setmetatable({markers = {}, ok = false}, Hud)
  local ok, err = xpcall(self.Build, debug.traceback, self)
  if not ok then
    plog.log("HUD unavailable, falling back to tips:\n%s", tostring(err))
    self:Destroy()
  end
  return self
end

function Hud:MakeText(name, size, anchor, pivot, alignment, raycast)
  local go = UnityEngine.GameObject.New(name)
  go.transform:SetParent(self.root.transform, false)
  local text = go:AddComponent(typeof('UnityEngine.UI.Text'))
  setProp(text, 'UnityEngine.UI.Text', 'font', self.font)
  setProp(text, 'UnityEngine.UI.Text', 'fontSize', size)
  setProp(text, 'UnityEngine.UI.Text', 'supportRichText', true)
  setProp(text, 'UnityEngine.UI.Text', 'alignment', enum('UnityEngine.TextAnchor', alignment))
  setProp(text, 'UnityEngine.UI.Text', 'horizontalOverflow', enum('UnityEngine.HorizontalWrapMode', 1))
  setProp(text, 'UnityEngine.UI.Text', 'verticalOverflow', enum('UnityEngine.VerticalWrapMode', 1))
  -- joint points catch clicks so the game's camera drag underneath doesn't start
  setProp(text, 'UnityEngine.UI.Graphic', 'raycastTarget', raycast and true or false)
  setProp(text, 'UnityEngine.UI.Graphic', 'color', Color.New(1, 1, 1, 1))
  local outline = go:AddComponent(typeof('UnityEngine.UI.Outline'))
  setProp(outline, 'UnityEngine.UI.Shadow', 'effectColor', Color.New(0, 0, 0, 0.9))
  local rt = go:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(anchor[1], anchor[2]))
  setProp(rt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(anchor[1], anchor[2]))
  setProp(rt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(pivot[1], pivot[2]))
  local box = raycast and (2 * (cfg.pickRadius or 18)) or 10
  setProp(rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(box, box))
  return {go = go, text = text, rt = rt}
end

function Hud:Build()
  self.font = loadFont(cfg.hud.fontSize) or error("no font")
  self.root = UnityEngine.GameObject.New("ExtPoserHud")
  UnityEngine.Object.DontDestroyOnLoad(self.root)
  local canvas = self.root:AddComponent(typeof('UnityEngine.Canvas'))
  setProp(canvas, 'UnityEngine.Canvas', 'renderMode', enum('UnityEngine.RenderMode', 0)) -- ScreenSpaceOverlay
  setProp(canvas, 'UnityEngine.Canvas', 'sortingOrder', 32000)
  pcall(function() self.root:AddComponent(typeof('UnityEngine.UI.GraphicRaycaster')) end)

  local h = cfg.hud
  local align = (h.anchorX >= 0.5) and 2 or 0  -- UpperRight / UpperLeft
  self.panel = self:MakeText("Panel", h.fontSize, {h.anchorX, h.anchorY}, {h.anchorX >= 0.5 and 1 or 0, 1}, align, false)
  setProp(self.panel.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(h.anchorX >= 0.5 and -h.x or h.x, h.y))

  -- lines between the joint points, under the gizmo and the points
  self.lineRoot = UnityEngine.GameObject.New("BoneLines")
  self.lineRoot.transform:SetParent(self.root.transform, false)
  self.boneLines = {}
  self:BuildGizmo()

  -- clickable buttons, bottom-left
  self.buttons = {}
  local bx = h.buttonX or 24
  for _, def in ipairs({{id = "fx", label = "Effects"}, {id = "furniture", label = "Furniture"}, {id = "timeline", label = "Timeline"}, {id = "bones", label = "Bones"}, {id = "addLight", label = "+ Light"}, {id = "particles", label = "+ Particles"}, {id = "delLight", label = "Delete"}, {id = "wallpaper", label = "Wallpaper"}, {id = "pin", label = "Pin"}, {id = "face", label = "Face"}, {id = "chars", label = "Characters"}, {id = "poselib", label = "Poses"}}) do
    local w, hh = 110, 32
    local by = h.buttonY or 24
    -- translucent backing, created first so it draws under the label
    local bg = UnityEngine.GameObject.New("BtnBg_" .. def.id)
    bg.transform:SetParent(self.root.transform, false)
    local img = bg:AddComponent(typeof('UnityEngine.UI.Image'))
    setProp(img, 'UnityEngine.UI.Graphic', 'raycastTarget', true)  -- swallow the click
    setProp(img, 'UnityEngine.UI.Graphic', 'color', Color.New(0, 0, 0, 0.55))
    local brt = bg:GetComponent(typeof('UnityEngine.RectTransform'))
    setProp(brt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0, 0))
    setProp(brt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0, 0))
    setProp(brt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0, 0))
    setProp(brt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(w, hh))
    setProp(brt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(bx, by))
    local btn = self:MakeText("Btn_" .. def.id, h.fontSize + 1, {0, 0}, {0, 0}, 4, true)
    setProp(btn.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(w, hh))
    setProp(btn.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(bx, by))
    btn.bg = bg
    setProp(btn.text, 'UnityEngine.UI.Text', 'text', def.label)
    btn.id, btn.label = def.id, def.label
    btn.x0, btn.y0, btn.x1, btn.y1 = bx, by, bx + w, by + hh
    btn.visible = true
    table.insert(self.buttons, btn)
    bx = bx + w + 8
    ::continue::
  end
  self.objMarkers = {}
  self:BuildLightPanel()
  self:BuildParticlePanel()
  self:BuildFxPanel()
  -- the picker panel: furniture, but also the particle, pose, character and
  -- wallpaper lists, so the restricted build needs it too (its furniture
  -- button, ToggleFurniture and spawning are what's stripped there)
  self:BuildFurniturePanel()
  self:BuildTimelinePanel()
  self:BuildCurvePanel()
  self:BuildGraphPanel()
  self:BuildTracksPanel()
  self:BuildActionPanel()
  self:BuildBonePanel()
  self:BuildFacePanel()

  for i, b in ipairs(bones) do
    if b.poseable then
      local m = self:MakeText("M_" .. b.name, h.markerSize, {0, 0}, {0.5, 0.5}, 4, true) -- MiddleCenter
      m.go:SetActive(false)
      m.visible = false
      self.markers[i] = m
    end
  end
  self.ok = true
end

------------------------------------------------------------------------------
-- rotation gizmo: rings drawn as short UI line segments (plain Images)
------------------------------------------------------------------------------

local GIZMO_RINGS = {
  {name = "X", axis = {x = 1, y = 0, z = 0}, color = {1.0, 0.33, 0.33}},
  {name = "Y", axis = {x = 0, y = 1, z = 0}, color = {0.40, 0.90, 0.40}},
  {name = "Z", axis = {x = 0, y = 0, z = 1}, color = {0.35, 0.60, 1.0}},
  {name = "View", view = true, color = {0.92, 0.92, 0.92}},
}

-- move arrows (root, hips, and hand/foot IK targets), drawn outside the rings
local GIZMO_ARROWS = {
  {name = "X", axis = {x = 1, y = 0, z = 0}, color = {1.0, 0.33, 0.33}},
  {name = "Y", axis = {x = 0, y = 1, z = 0}, color = {0.40, 0.90, 0.40}},
  {name = "Z", axis = {x = 0, y = 0, z = 1}, color = {0.35, 0.60, 1.0}},
}

function Hud:MakeSegment(name, thick, parent)
  local go = UnityEngine.GameObject.New(name)
  go.transform:SetParent((parent or self.gizmoRoot).transform, false)
  local img = go:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(img, 'UnityEngine.UI.Graphic', 'raycastTarget', false)
  local rt = go:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0, 0))
  setProp(rt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0, 0))
  setProp(rt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0.5, 0.5))
  setProp(rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(1, thick))
  go:SetActive(false)
  return {go = go, img = img, visible = false}
end

function Hud:BuildGizmo()
  local g = cfg.gizmo or {}
  local n = g.segments or 36
  local thick = g.thickness or 3
  self.gizmoRoot = UnityEngine.GameObject.New("Gizmo")
  self.gizmoRoot.transform:SetParent(self.root.transform, false)
  self.rings = {}
  for r, def in ipairs(GIZMO_RINGS) do
    local ring = {def = def, segs = {}}
    for k = 1, n do ring.segs[k] = self:MakeSegment("G" .. def.name .. k, thick) end
    self.rings[r] = ring
  end
  -- arrows: shaft + two head strokes
  self.arrows = {}
  for a, def in ipairs(GIZMO_ARROWS) do
    local arrow = {def = def, segs = {}}
    for k = 1, 3 do arrow.segs[k] = self:MakeSegment("A" .. def.name .. k, thick + 1) end
    self.arrows[a] = arrow
  end
end

-- place a segment between screen points a and b; returns nothing
local atan2 = math.atan2 or math.atan
local function placeSegment(seg, a, b, widthScale)
  local dx, dy = b.x - a.x, b.y - a.y
  local len = math.sqrt(dx * dx + dy * dy)
  local t = seg.go.transform
  t.position = Vector3.New((a.x + b.x) * 0.5, (a.y + b.y) * 0.5, 0)
  t.localScale = Vector3.New(len + 1, widthScale or 1, 1)  -- +1px so segments overlap
  t.localEulerAngles = Vector3.New(0, 0, math.deg(atan2(dy, dx)))
end
local function showSegment(seg, v)
  if v ~= seg.visible then seg.go:SetActive(v); seg.visible = v end
end

function Hud:RefreshText(rootGo)
  local target = rootGo or self.root
  if not (self.ok and target) then return end
  pcall(function()
    local arr = target:GetComponentsInChildren(typeof('UnityEngine.UI.Text'), false)
    if not arr then return end
    local mChanged = tolua.getmethod(typeof('UnityEngine.UI.Text'), 'FontTextureChanged')
    local mDirty = tolua.getmethod(typeof('UnityEngine.UI.Graphic'), 'SetAllDirty')
    for k = 0, arr.Length - 1 do
      local t = arr[k]
      if t then
        if mChanged then pcall(mChanged.Call, mChanged, t) end
        if mDirty then pcall(mDirty.Call, mDirty, t) end
      end
    end
  end)
end

function Hud:SetVisible(v)
  if self.ok then
    self.root:SetActive(v)
    if v then self:RefreshText(self.root) end
  end
end

function Hud:SetText(s)
  if self.ok then setProp(self.panel.text, 'UnityEngine.UI.Text', 'text', s) end
end

-- Garbled letters: all the HUD's text is drawn from one font texture. When the
-- game's text needs letters that don't fit, Unity repacks that texture, and
-- text that isn't redrawn then still points at the old places. Unity's own
-- redraw hook (Font.textureRebuilt) can't be reached from here, so the
-- texture's update counter is watched instead: when it changes, every text of
-- the HUD (hidden panels too) redraws.
function Hud:WatchFont()
  if not (self.ok and self.font and self.root) then return end
  local W = self.fontWatch
  if W == false then return end
  if not W then
    local ok, w = pcall(function()
      return {
        material = tolua.getproperty(typeof('UnityEngine.Font'), 'material'),
        tex = tolua.getproperty(typeof('UnityEngine.Material'), 'mainTexture'),
        count = tolua.getproperty(typeof('UnityEngine.Texture'), 'updateCount'),
        redraw = tolua.getmethod(typeof('UnityEngine.UI.Text'), 'FontTextureChanged'),
      }
    end)
    if not ok then plog.log("HUD: can't watch the font texture: %s", tostring(w)); self.fontWatch = false; return end
    W = w
    self.fontWatch = W
  end
  local ok, n = pcall(function()
    local tex = W.tex:Get(W.material:Get(self.font, nil), nil)
    return tostring(tex) .. "#" .. tostring(W.count:Get(tex, nil)) .. "#" .. tostring(tex.width) .. "x" .. tostring(tex.height)
  end)
  if not ok then return end
  if W.last == nil then W.last = n; return end
  if n == W.last then return end
  W.last = n
  local okr, err = pcall(function()
    local arr = self.root:GetComponentsInChildren(typeof('UnityEngine.UI.Text'), true)
    local mDirty = tolua.getmethod(typeof('UnityEngine.UI.Graphic'), 'SetAllDirty')
    for k = 0, arr.Length - 1 do
      pcall(function() W.redraw:Call(arr[k]) end)
      if mDirty then pcall(mDirty.Call, mDirty, arr[k]) end
    end
    W.redraws = (W.redraws or 0) + 1
  end)
  if not okr and not W.warned then W.warned = true; plog.log("HUD: can't redraw text: %s", tostring(err)) end
end

function Hud:Destroy()
  if self.root then pcall(UnityEngine.Object.Destroy, self.root) end
  self.root = nil
  self.ok = false
end

------------------------------------------------------------------------------
-- camera input blocking while dragging
------------------------------------------------------------------------------

local camMasks = {"Rotation", "RotationX", "RotationY", "Zoom"}
local savedCamRot, savedCamZoom
local function setCameraInputBlocked(blocked)
  for _, name in ipairs(camMasks) do
    pcall(function()
      Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask[name], blocked, Panda.ZGame.EIgnoreMaskSource.EPayWebView)
    end)
  end
  -- free camera (ext.camera.free_camera) gets rotation through these globals
  if blocked then
    savedCamRot = GetGlobal('OnCamRotation')
    savedCamZoom = GetGlobal('OnCamZoom')
    DeclareGlobal('OnCamRotation', function() end)
    DeclareGlobal('OnCamZoom', function() end)
  elseif savedCamRot ~= nil then
    DeclareGlobal('OnCamRotation', savedCamRot)
    DeclareGlobal('OnCamZoom', savedCamZoom)
    savedCamRot, savedCamZoom = nil, nil
  end
end

------------------------------------------------------------------------------
-- scene objects the gizmo can move: spawned lights, the free-look target
------------------------------------------------------------------------------

local LIGHT_TYPES = {point = 2, spot = 0}  -- UnityEngine.LightType
local LIGHT_COLORS = {
  {name = "white", c = {1, 1, 1}},
  {name = "warm",  c = {1, 0.8, 0.58}},
  {name = "cool",  c = {0.68, 0.8, 1}},
  {name = "red",   c = {1, 0.32, 0.28}},
  {name = "green", c = {0.4, 1, 0.45}},
  {name = "blue",  c = {0.32, 0.48, 1}},
  {name = "pink",  c = {1, 0.48, 0.85}},
}
local function hexColor(c)
  return string.format("%02x%02x%02x", math.floor(c[1] * 255), math.floor(c[2] * 255), math.floor(c[3] * 255))
end

local PoserLight = {}
PoserLight.__index = PoserLight
local lightCount = 0

-- The game's renderer ignores plain Unity lights: a light only shows up when it
-- has the pipeline's MultiLight component, which registers it with
-- MultiLightManager in OnEnable (Bokura.Rendering, ZRenderPipeline.dll).
pcall(tolua.loadassembly, 'ZRenderPipeline')
local MultiLightT, MultiLightField, MultiLight_MarkDirty
do
  local ok, err = pcall(function()
    MultiLightT = typeof('Bokura.Rendering.MultiLight')
    local fields = {}
    MultiLightField = function(name)
      fields[name] = fields[name] or tolua.getfield(MultiLightT, name)
      return fields[name]
    end
    MultiLight_MarkDirty = tolua.getmethod(MultiLightT, 'MarkDirty')
  end)
  if not ok or MultiLightT == nil then
    plog.log("MultiLight not found, spawned lights won't render: %s", tostring(err))
    MultiLightT = nil
  end
end
local MULTILIGHT_LAYER_EVERYTHING = 13  -- MultiLightLayer: CommonScene | CutScene | VirtualScene

function PoserLight.New(pos, rot)
  lightCount = lightCount + 1
  local lc = cfg.light or {}
  local self = setmetatable({
    name = "Light " .. lightCount, isLight = true,
    pos = vec(pos), rot = Q.norm(rot),
    kind = lc.type or "point", intensity = lc.intensity or 3, range = lc.range or 4,
    spotAngle = lc.spotAngle or 50, colorIndex = 1,
    color = {LIGHT_COLORS[1].c[1], LIGHT_COLORS[1].c[2], LIGHT_COLORS[1].c[3]}, colorName = LIGHT_COLORS[1].name,
    shadows = (lc.shadows == false or lc.shadows == "off") and "off" or (lc.shadows == "hard" and "hard" or "soft"),
    -- "game": through the game's light system (MultiLight), like the scene's
    -- lights; "lamp": the house lamps' light (VolumeLightObject, set up like
    -- Lantern Nappo's), which lights characters differently
    style = lc.style == "lamp" and "lamp" or "game",
  }, PoserLight)
  self:Build()
  return self
end

-- (re)makes the GameObject for the style
function PoserLight:Build()
  self.multi, self.vlo, self.copied = nil, nil, nil
  -- a lamp light is a copy of a furniture lamp's light object (its mesh and
  -- renderer included: the lamp code draws with them)
  if self.style == "lamp" and self:BuildFromLamp() then return self:Built() end
  self.go = UnityEngine.GameObject.New("PoserLight" .. lightCount)
  -- set everything up while inactive: MultiLight reads the Light in Awake and
  -- registers in OnEnable, both of which run on SetActive(true)
  self.go:SetActive(false)
  self.light = self.go:AddComponent(typeof('UnityEngine.Light'))
  self:ApplyTransform()
  if self.style ~= "lamp" then self:AttachMultiLight() else self:AttachVolumeLight() end
  self:ApplyProps()
  self.go:SetActive(true)
  self:RegisterLamp(true)
  self:Built()
end

-- A copy of a furniture lamp's light object, kept for the session (survives
-- scene changes, inactive so it doesn't light anything): made from the first
-- furniture lamp found in the scene
function PoserLight.LampTemplate(from)
  local tpl = PoserLight._tpl
  if tpl and (pcall(function() local _ = tpl.go.transform end)) then return tpl end
  PoserLight._tpl = nil
  local T = PoserLight._vloT
  if T == nil then pcall(function() T = typeof('VolumeLightObject') end); PoserLight._vloT = T or false end
  if not T then return nil end
  local src = from
  if not src then pcall(function()
    local arr = tolua.getmethod(typeof('UnityEngine.Object'), 'FindObjectsOfType', typeof('System.Type')):Call(T)
    for k = 0, arr.Length - 1 do
      local go = arr[k].gameObject
      if not tostring(go.name):find("^PoserLight") and not tostring(go.name):find("^PoserLamp") then src = go; break end
    end
  end) end
  if not src then return nil end
  -- what it's made of goes in a file, so lamp lights can be built later without one
  pcall(function() require('ext.camera.poser_lamp').Record(src) end)
  local ok, err = pcall(function()
    local holder = UnityEngine.GameObject.New("PoserLampTemplates")
    holder:SetActive(false)
    UnityEngine.Object.DontDestroyOnLoad(holder)
    local inst = tolua.getmethod(typeof('UnityEngine.Object'), 'Instantiate', typeof('UnityEngine.Object'), typeof('UnityEngine.Transform'))
    local go = inst:Call(src, holder.transform)
    go.name = "PoserLampTemplate"
    tpl = {holder = holder, go = go, inst = inst, from = tostring(src.name)}
    local parts = {}
    pcall(function()
      local cs = go:GetComponentsInChildren(typeof('UnityEngine.Component'), true)
      for k = 0, cs.Length - 1 do parts[#parts + 1] = tostring(cs[k]:GetType():ToString()) end
    end)
    plog.log("lamp lights: copying the light of a furniture lamp (%s: %s)", tpl.from, table.concat(parts, ", "))
  end)
  if not ok then plog.log("lamp lights: can't copy a furniture lamp's light: %s", tostring(err)); return nil end
  PoserLight._tpl = tpl
  return tpl
end

function PoserLight:BuildFromLamp()
  local tpl = PoserLight.LampTemplate()
  if not tpl then return self:BuildFromRecord() end
  local ok, err = pcall(function()
    -- made under the inactive holder, set up, then moved out (that starts it)
    local go = tpl.inst:Call(tpl.go, tpl.holder.transform)
    go.name = "PoserLamp" .. lightCount
    self.go = go
    self.light = go:GetComponent(typeof('UnityEngine.Light'))
    self.vlo = go:GetComponent(PoserLight._vloT)
    if self.light == nil then error("the copy has no Light") end
    pcall(function() tolua.getfield(PoserLight._vloT, 'UpdateRealtimeShadow'):Set(self.vlo, true) end)
    self:ApplyProps()
    go.transform:SetParent(nil, false)
    self:ApplyTransform()
  end)
  if not ok then
    plog.log("lamp lights: copying failed: %s", tostring(err))
    if self.go then pcall(UnityEngine.Object.Destroy, self.go) end
    self.go, self.light, self.vlo = nil, nil, nil
    return false
  end
  self.copied = true
  self:RegisterLamp(true)
  return true
end

-- The lamp's material only exists while a lamp of that kind is loaded, so
-- while there are lamp lights a Lantern Nappo is kept spawned out of sight
-- (no collision, nothing drawn, its own light off): lamp lights are copies of
-- its light. A lamp light made before it has loaded waits, and is made again
-- once it has.
PoserLight.LANTERN = {name = "Lantern Nappo (hidden, for lamp lights)", id = 11010494, modelId = 5499}
function PoserLight.TickLamps(lights, t)
  local want, waiting
  for _, l in ipairs(lights or {}) do
    if l.style == "lamp" then
      want = want or l
      if not l.copied then waiting = true end
    end
  end
  local H = PoserLight._hidden
  if H and not H.prop:Alive() then H = nil; PoserLight._hidden = nil end
  if not want then
    -- none left: the hidden lantern goes after a while
    if H then
      H.idle = H.idle or t
      if t - H.idle > 20 then
        pcall(H.prop.Destroy, H.prop)
        PoserLight._hidden = nil
        plog.log("lamp lights: none left, hidden lantern removed")
      end
    end
    return
  end
  if not H then
    local p = want.pos
    local prop = PoserProps.Spawn(PoserLight.LANTERN, {x = p.x, y = p.y - 60, z = p.z}, {x = 0, y = 0, z = 0, w = 1})
    if not prop then return end
    H = {prop = prop, at = t}
    PoserLight._hidden = H
    plog.log("lamp lights: hidden lantern spawned (its light is what lamp lights copy)")
  end
  H.idle = nil
  pcall(H.prop.Tick, H.prop, t)
  if not H.ready then
    local go = H.prop:GameObject()
    local vlo
    if go then pcall(function()
      local arr = go:GetComponentsInChildren(PoserLight._vloT or typeof('VolumeLightObject'), true)
      if arr.Length > 0 then vlo = arr[0] end
    end) end
    if not vlo then
      if t - H.at > 15 and not H.warned then H.warned = true; plog.log("lamp lights: the hidden lantern hasn't loaded after 15 s") end
      return
    end
    H.ready = true
    local lightGo = vlo.gameObject
    -- the hidden lantern's light is the one to copy, while it lasts
    if PoserLight._tpl then pcall(UnityEngine.Object.Destroy, PoserLight._tpl.holder) end
    PoserLight._tpl = nil
    PoserLight.LampTemplate(lightGo)
    pcall(function() lightGo:SetActive(false) end)
    pcall(function()
      local rs = go:GetComponentsInChildren(typeof('UnityEngine.Renderer'), true)
      for k = 0, rs.Length - 1 do setProp(rs[k], 'UnityEngine.Renderer', 'enabled', false) end
    end)
    plog.log("lamp lights: hidden lantern loaded after %.1f s", t - H.at)
  end
  if waiting and PoserLight._tpl then
    for _, l in ipairs(lights) do
      if l.style == "lamp" and not l.copied then
        local old = l.go
        l:RegisterLamp(false)
        l:Build()
        pcall(UnityEngine.Object.Destroy, old)
      end
    end
  end
end

-- no furniture lamp around: built from what was recorded from one earlier
-- (poser_lamp: Unity's sphere, the lamp's material, its light settings)
function PoserLight:BuildFromRecord()
  local Lamp = require('ext.camera.poser_lamp')
  local go, why = Lamp.Build("PoserLamp" .. lightCount)
  if not go then
    if not PoserLight._noTplLogged then
      PoserLight._noTplLogged = true
      plog.log("lamp lights: no furniture lamp in the scene to copy, and can't build one: %s", tostring(why))
    end
    return false
  end
  local ok, err = pcall(function()
    self.go = go
    self.light = go:GetComponent(typeof('UnityEngine.Light'))
    self.vlo = go:GetComponent(PoserLight._vloT or typeof('VolumeLightObject'))
    pcall(function() tolua.getfield(typeof('VolumeLightObject'), 'UpdateRealtimeShadow'):Set(self.vlo, true) end)
    self:ApplyTransform()
    self:ApplyProps()
    go:SetActive(true)
  end)
  if not ok then
    plog.log("lamp lights: building one failed: %s", tostring(err))
    pcall(UnityEngine.Object.Destroy, go)
    self.go, self.light, self.vlo = nil, nil, nil
    return false
  end
  if not PoserLight._builtLogged then
    PoserLight._builtLogged = true
    plog.log("lamp lights: %s built (no furniture lamp in the scene) from %s, with %s", self.name,
      Lamp.data and Lamp.FILE_NAME or "Lantern Nappo's settings", tostring(Lamp.how))
  end
  self.copied = true
  self:RegisterLamp(true)
  return true
end

function PoserLight:Built()
  -- how it's set up, once per style, next to the furniture lamps' (poser_props)
  PoserLight._logged = PoserLight._logged or {}
  if not PoserLight._logged[self.style] then
    PoserLight._logged[self.style] = true
    pcall(function()
      for _, line in ipairs(PoserProps.LightInfo(self.go)) do plog.log("poser light (%s): %s", self.style, line) end
    end)
  end
end

-- the house lamps' light component, set up like Lantern Nappo's: essential,
-- falloff 4, 64 m, shadow strength 0.6 (shadows updated as it moves)
function PoserLight:AttachVolumeLight()
  local T = PoserLight._vloT
  if T == nil then
    local ok, t = pcall(typeof, 'VolumeLightObject')
    T = ok and t or false
    PoserLight._vloT = T
    if not T then plog.log("lamp lights: VolumeLightObject not found: %s", tostring(t)) end
  end
  if not T then return end
  local ok, v = pcall(function() return self.go:AddComponent(T) end)
  if not ok or v == nil then plog.log("can't add VolumeLightObject to %s: %s", self.name, tostring(v)); return end
  self.vlo = v
  local function set(name, value)
    local fok, ferr = pcall(function() tolua.getfield(T, name):Set(v, value) end)
    if not fok then plog.log("VolumeLightObject.%s: %s", name, tostring(ferr)) end
  end
  -- shadow map size: Lantern Nappo's (not shown in the editor)
  set('Resolution', 256)
  set('IsEssential', true)
  set('IsBakeLight', false)
  set('FalloffExponent', 4)
  set('MaxDistance', 64)
  set('UpdateRealtimeShadow', true)
  set('drawLightSwitch', true)
end

-- The renderer draws only the lamps on VolumeLightMgr's lists (the house
-- puts furniture lamps there); a lamp light goes on them, and comes off
-- before it's destroyed so the renderer never holds a dead one
function PoserLight:RegisterLamp(on)
  if not self.vlo then return end
  if (self.registered or false) == on then return end
  local ok, err = pcall(function()
    local MT = typeof('Bokura.Rendering.VolumeLightMgr')
    local mgr = tolua.getproperty(MT, 'Instance'):Get(nil, nil)
    if mgr == nil then error("no VolumeLightMgr") end
    local T = PoserLight._vloT
    -- a lamp that put itself on the list when it started is left to do so
    if on then
      local okc, has = pcall(function() return tolua.getfield(MT, 'DeferredLights'):Get(mgr):Contains(self.vlo) end)
      if okc and has then self.selfListed = true; return end
    elseif self.selfListed then
      return
    end
    if on then
      tolua.getmethod(MT, 'AddRenderingLighting', T):Call(mgr, self.vlo)
      if self.shadows ~= "off" then
        tolua.getmethod(MT, 'AddRenderingShadow', T):Call(mgr, self.vlo)
        self.shadowReg = true
      end
    else
      if self.shadowReg then tolua.getmethod(MT, 'RemRenderingShadow', T):Call(mgr, self.vlo) end
      tolua.getmethod(MT, 'RemRenderingLighting', T):Call(mgr, self.vlo)
      self.shadowReg = nil
    end
  end)
  if ok then self.registered = on or nil
  elseif not PoserLight._regWarned then
    PoserLight._regWarned = true
    plog.log("lamp lights: can't %s the renderer's lamp list: %s", on and "join" or "leave", tostring(err))
  end
  if ok and not PoserLight._regLogged then
    PoserLight._regLogged = true
    plog.log("lamp lights: %s on the renderer's lamp list", self.name)
  end
end

-- switching style makes the light again (MultiLight changes the Light when it
-- starts, so it isn't just switched off)
function PoserLight:SetStyle(style)
  style = style == "lamp" and "lamp" or "game"
  if style == self.style then return end
  local old = self.go
  self:RegisterLamp(false)
  plog.log("%s: style %s -> %s", self.name, tostring(self.style), style)
  self.style = style
  self:Build()
  pcall(UnityEngine.Object.Destroy, old)
end

function PoserLight:AttachMultiLight()
  if not MultiLightT then return end
  local ok, ml = pcall(function() return self.go:AddComponent(MultiLightT) end)
  if not ok or ml == nil then plog.log("can't add MultiLight to %s: %s", self.name, tostring(ml)); return end
  self.multi = ml
  local function set(name, value)
    local fok, ferr = pcall(function() MultiLightField(name):Set(ml, value()) end)
    if not fok then plog.log("MultiLight.%s: %s", name, tostring(ferr)) end
  end
  set('lightLayer', function() return enum('Bokura.Rendering.MultiLightLayer', MULTILIGHT_LAYER_EVERYTHING) end)
  set('type', function() return enum('Bokura.Rendering.MultiLight+LightType', 0) end)  -- Common
  set('isGridLow', function() return true end)  -- "important" light: kept at low quality settings
  set('maxDistance', function() return 256 end)
end

function PoserLight:MarkDirty()
  if self.multi then pcall(MultiLight_MarkDirty.Call, MultiLight_MarkDirty, self.multi) end
end

-- the GameObject goes away with a scene change
function PoserLight:Alive()
  return (pcall(function() local _ = self.go.transform end))
end
local LIGHT_SHADOWS = {off = 0, hard = 1, soft = 2}  -- UnityEngine.LightShadows
function PoserLight:Color() return self.color end
function PoserLight:SetPreset(index)
  self.colorIndex = index
  local c = LIGHT_COLORS[index].c
  self.color = {c[1], c[2], c[3]}
  self.colorName = LIGHT_COLORS[index].name
end
-- copy settings (not position) from another light
function PoserLight:CopyFrom(o)
  self.kind, self.intensity, self.range, self.spotAngle = o.kind, o.intensity, o.range, o.spotAngle
  self.colorIndex, self.colorName, self.shadows = o.colorIndex, o.colorName, o.shadows
  self.color = {o.color[1], o.color[2], o.color[3]}
  if o.style and o.style ~= self.style then self:SetStyle(o.style) else self:ApplyProps() end
end
function PoserLight:ApplyProps()
  local c = self:Color()
  pcall(setProp, self.light, 'UnityEngine.Light', 'shadows', enum('UnityEngine.LightShadows', LIGHT_SHADOWS[self.shadows] or 2))
  if self.multi then
    pcall(function() MultiLightField('isCastShadow'):Set(self.multi, self.shadows ~= "off") end)
  end
  setProp(self.light, 'UnityEngine.Light', 'type', enum('UnityEngine.LightType', LIGHT_TYPES[self.kind] or 2))
  setProp(self.light, 'UnityEngine.Light', 'intensity', self.intensity)
  setProp(self.light, 'UnityEngine.Light', 'range', self.range)
  setProp(self.light, 'UnityEngine.Light', 'spotAngle', self.spotAngle)
  setProp(self.light, 'UnityEngine.Light', 'color', Color.New(c[1], c[2], c[3], 1))
  if self.vlo then
    local T = PoserLight._vloT
    pcall(function() tolua.getfield(T, 'Type'):Set(self.vlo, enum('VolumeLightObject+VolumeLightType', self.kind == "spot" and 1 or 0)) end)
    pcall(function() tolua.getfield(T, 'ShadowStrength'):Set(self.vlo, self.shadows == "off" and 0 or 0.6) end)
    pcall(function() tolua.getmethod(T, 'UpdateLightInfos'):Call(self.vlo) end)
    if self.registered and (self.shadowReg or false) ~= (self.shadows ~= "off") then
      self:RegisterLamp(false)
      self:RegisterLamp(true)
    end
  end
  self:MarkDirty()
end
function PoserLight:ApplyTransform()
  local t = self.go.transform
  t.position = Vector3.New(self.pos.x, self.pos.y, self.pos.z)
  t.rotation = Quaternion.New(self.rot.x, self.rot.y, self.rot.z, self.rot.w)
  self:MarkDirty()
end
function PoserLight:GetPos() return vec(self.pos) end
function PoserLight:GetRot() return Q.copy(self.rot) end
function PoserLight:SetPos(p) self.pos = vec(p); self:ApplyTransform() end
function PoserLight:SetRot(q) self.rot = Q.norm(q); self:ApplyTransform() end
function PoserLight:Rotatable() return self.kind == "spot" end
function PoserLight:Destroy() self:RegisterLamp(false); pcall(UnityEngine.Object.Destroy, self.go) end
function PoserLight:MarkerLabel(selected)
  local c = hexColor(self:Color())
  if selected then return "<color=#ffd54a><size=34>●</size></color>" end
  return "<color=#" .. c .. "><size=28>●</size></color>"
end
function PoserLight:Describe()
  return string.format("%s  %s  <color=#%s>%s</color>   brightness %.2f   range %.1f m",
    self.kind, self.kind == "spot" and string.format("%d°", self.spotAngle) or "",
    hexColor(self:Color()), self.colorName, self.intensity, self.range)
end

-- the character's placement, edited through the root point
local AvatarRoot = {}
AvatarRoot.__index = AvatarRoot
function AvatarRoot.New(st) return setmetatable({st = st, name = "Root", isAvatar = true}, AvatarRoot) end
function AvatarRoot:Alive() return self.st.ready and self.st:GetGoPos() ~= nil end
function AvatarRoot:GetPos() return self.st:GetGoPos() end
function AvatarRoot:GetRot() return self.st:GetGoRot() or Q.copy(IDENT) end
function AvatarRoot:SetPos(p) self.st:SetGoPos(p) end
function AvatarRoot:SetRot(q) self.st:SetGoRot(q) end
function AvatarRoot:Rotatable() return true end

-- head/eyes free-look target of ext.camera.player_custom_move (its cube)
local LookTarget = {name = "Look target", isLook = true}
function LookTarget:Member()
  local pcm = playerCustomMove
  if not (pcm and (pcm.mode == "head" or pcm.mode == "eyes")) then return end
  local m = Z.DataMgr.Get("camerasys_member_data").MemberListData[pcm.targetUid]
  if m and m.baseData and m.baseData.model and m.lookAtData then return m, pcm.mode == "head" end
end
function LookTarget:Alive() return self:Member() ~= nil end
function LookTarget:GetPos()
  local m, isHead = self:Member()
  local lp = lookUtils.GetHeadOrEyesCurPos(m, isHead)
  return vec(ModelHelper_LocalPosToWorld:Call(m.baseData.model, lp))
end
function LookTarget:GetRot() return Q.copy(IDENT) end
function LookTarget:SetPos(p)
  local m, isHead = self:Member()
  if not m then return end
  local w = Vector3.New(p.x, p.y, p.z)
  local lp = Z.ModelHelper.LuaWorldPosToLocal(m.baseData.model, w)
  lookUtils.UpdateHeadOrEyesCurPos(m, lp, w, isHead)
  pcall(function() playerCustomMove.pointVisObject.transform.position = w end)
end
function LookTarget:Rotatable() return false end
function LookTarget:MarkerLabel(selected)
  if selected then return "<color=#ffd54a><size=32>♦</size></color>" end
  return "<color=#7af0ff><size=26>♦</size></color>"
end
function LookTarget:Describe()
  local _, isHead = self:Member()
  return (isHead and "head" or "eyes") .. " look-at point"
end

------------------------------------------------------------------------------
-- light properties panel: bottom-right, shown while a light is selected.
-- Plain Images/Texts; the poser hit-tests it itself (like the joint points).
------------------------------------------------------------------------------

local PANEL_W, ROW_H, PAD, LABEL_W = 310, 26, 10, 86

local function setRect(rt, x, y, w, h)
  setProp(rt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0, 0))
  setProp(rt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0, 0))
  setProp(rt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0, 0))
  setProp(rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(w, h))
  setProp(rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(x, y))
end

local function setColor(graphic, c, a)
  setProp(graphic, 'UnityEngine.UI.Graphic', 'color', Color.New(c[1], c[2], c[3], a or c[4] or 1))
end

function Hud:NewImage(parent, name, x, y, w, h, color)
  local go = UnityEngine.GameObject.New(name)
  go.transform:SetParent(parent.transform, false)
  local img = go:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(img, 'UnityEngine.UI.Graphic', 'raycastTarget', false)
  setColor(img, color)
  local rt = go:GetComponent(typeof('UnityEngine.RectTransform'))
  setRect(rt, x, y, w, h)
  return {go = go, img = img, rt = rt}
end

-- align: UnityEngine.TextAnchor (3 MiddleLeft, 4 MiddleCenter, 5 MiddleRight)
function Hud:NewLabel(parent, name, x, y, w, h, size, align, text)
  local go = UnityEngine.GameObject.New(name)
  go.transform:SetParent(parent.transform, false)
  local t = go:AddComponent(typeof('UnityEngine.UI.Text'))
  setProp(t, 'UnityEngine.UI.Text', 'font', self.font)
  setProp(t, 'UnityEngine.UI.Text', 'fontSize', size)
  setProp(t, 'UnityEngine.UI.Text', 'supportRichText', true)
  setProp(t, 'UnityEngine.UI.Text', 'alignment', enum('UnityEngine.TextAnchor', align))
  setProp(t, 'UnityEngine.UI.Text', 'horizontalOverflow', enum('UnityEngine.HorizontalWrapMode', 1))
  setProp(t, 'UnityEngine.UI.Graphic', 'raycastTarget', false)
  setProp(t, 'UnityEngine.UI.Graphic', 'color', Color.New(1, 1, 1, 1))
  setProp(t, 'UnityEngine.UI.Text', 'text', text or "")
  local rt = go:GetComponent(typeof('UnityEngine.RectTransform'))
  setRect(rt, x, y, w, h)
  return {go = go, text = t, rt = rt}
end

local CELL_OFF, CELL_ON, CELL_HOVER = {0.2, 0.2, 0.24}, {0.95, 0.78, 0.3}, {0.32, 0.32, 0.38}

-- a settings panel for the selected object; fill(cells, slider, label) adds rows
function Hud:BuildObjPanel(field, rowsN, fill)
  local fs = cfg.hud.fontSize or 17
  local H = rowsN * ROW_H + 2 * PAD
  local P = {w = PANEL_W, h = H, widgets = {}, visible = false}
  self[field] = P

  local root = UnityEngine.GameObject.New(field)
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)  -- keeps clicks off the game UI below
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(PANEL_W, H))
  P.margin = {x = cfg.hud.lightPanelX or 24, y = cfg.hud.lightPanelY or 24}
  setProp(rrt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(-P.margin.x, P.margin.y))
  P.root = root
  root:SetActive(false)

  local x0, inner = PAD, PANEL_W - 2 * PAD
  local function rowY(k) return H - PAD - k * ROW_H end  -- bottom of row k, 1 = top

  P.title = self:NewLabel(root, "Title", x0, rowY(1), inner, ROW_H, fs + 1, 3, "")

  local function cells(k, id, kind, label, options, colors)
    if label then self:NewLabel(root, id .. "L", x0, rowY(k), LABEL_W, ROW_H, fs - 1, 3, label) end
    local lx = label and LABEL_W or 0
    local cw = (inner - lx) / #options
    local w = {kind = kind, id = id, cells = {}}
    for n, opt in ipairs(options) do
      local cx, cy = x0 + lx + (n - 1) * cw, rowY(k) + 2
      local cell = {value = opt.value, x0 = cx + 1, y0 = cy, x1 = cx + cw - 1, y1 = cy + ROW_H - 4}
      cell.bg = self:NewImage(root, id .. n, cell.x0, cell.y0, cw - 2, ROW_H - 4, colors and colors[n] or CELL_OFF)
      if opt.label then
        cell.label = self:NewLabel(root, id .. n .. "T", cell.x0, cell.y0, cw - 2, ROW_H - 4, fs - 2, 4, opt.label)
      end
      w.cells[n] = cell
    end
    table.insert(P.widgets, w)
    return w
  end

  local function slider(k, id, label, min, max, log, fmtv, fill)
    self:NewLabel(root, id .. "L", x0, rowY(k), LABEL_W, ROW_H, fs - 1, 3, label)
    local bx, bw = x0 + LABEL_W, inner - LABEL_W - 60
    local by, bh = rowY(k) + 8, ROW_H - 16
    local w = {
      kind = "slider", id = id, min = min, max = max, log = log, fmt = fmtv,
      bx = bx, bw = bw, bh = bh,
      x0 = bx - 6, y0 = rowY(k), x1 = bx + bw + 6, y1 = rowY(k) + ROW_H,
    }
    w.bar = self:NewImage(root, id .. "Bar", bx, by, bw, bh, {0.22, 0.22, 0.26})
    w.fill = self:NewImage(root, id .. "Fill", bx, by, bw * 0.5, bh, fill or CELL_ON)
    w.knob = self:NewImage(root, id .. "Knob", bx + bw * 0.5 - 3, by - 4, 6, bh + 8, {1, 1, 1})
    w.val = self:NewLabel(root, id .. "V", bx + bw + 6, rowY(k), 54, ROW_H, fs - 2, 5, "")
    table.insert(P.widgets, w)
    return w
  end

  fill(cells, slider, function(k, text)
    return self:NewLabel(root, "Info" .. k, x0, rowY(k), inner, ROW_H, fs - 2, 3, text)
  end)
end

function Hud:BuildLightPanel()
  self:BuildObjPanel("lightPanel", 12, function(cells, slider)
    cells(2, "kind", "choice", "Type", {{value = "point", label = "Point"}, {value = "spot", label = "Spot"}})
    -- Game: the game's light system; Lamp: like furniture lamps
    cells(3, "style", "choice", "Style", {{value = "game", label = "Game"}, {value = "lamp", label = "Lamp"}})
    slider(4, "intensity", "Brightness", 0.02, 50, true, "%.2f")
    slider(5, "range", "Range", 0.25, 40, true, "%.1f m")
    slider(6, "spotAngle", "Cone", 5, 170, false, "%d°")
    cells(7, "shadows", "choice", "Shadows", {{value = "off", label = "Off"}, {value = "hard", label = "Hard"}, {value = "soft", label = "Soft"}})
    local swOpts, swCols = {}, {}
    for n, c in ipairs(LIGHT_COLORS) do swOpts[n] = {value = n}; swCols[n] = c.c end
    cells(8, "preset", "swatch", "Colour", swOpts, swCols)
    slider(9, "r", "Red", 0, 1, false, "%.2f", {1, 0.35, 0.35})
    slider(10, "g", "Green", 0, 1, false, "%.2f", {0.4, 0.9, 0.4})
    slider(11, "b", "Blue", 0, 1, false, "%.2f", {0.4, 0.55, 1})
    cells(12, "action", "button", nil, {{value = "duplicate", label = "Duplicate"}, {value = "delete", label = "Delete"}})
  end)
end

Hud.ON_OFF = {{value = "on", label = "On"}, {value = "off", label = "Off"}}
function Hud:BuildParticlePanel()
  self:BuildObjPanel("particlePanel", 8, function(cells, slider, label)
    self.particlePanel.info = label(2, "")
    slider(3, "size", "Size", 0.05, 20, true, "%.2f")
    slider(4, "speed", "Speed", 0.05, 5, true, "%.2f")
    slider(5, "amount", "Amount", 0.05, 10, true, "%.2f")
    cells(6, "freeze", "choice", "Freeze", Hud.ON_OFF)
    cells(7, "loop", "choice", "Repeat", Hud.ON_OFF)
    cells(8, "action", "button", nil, {{value = "again", label = "Again"}, {value = "duplicate", label = "Duplicate"}, {value = "delete", label = "Delete"}})
  end)
end

-- slider value <-> 0..1
local function sliderT(w, v)
  local t
  if w.log then t = (math.log(math.max(v, 1e-6)) - math.log(w.min)) / (math.log(w.max) - math.log(w.min))
  else t = (v - w.min) / (w.max - w.min) end
  return math.max(0, math.min(1, t))
end
local function sliderV(w, t)
  t = math.max(0, math.min(1, t))
  if w.log then return math.exp(math.log(w.min) + t * (math.log(w.max) - math.log(w.min))) end
  return w.min + t * (w.max - w.min)
end

local COLOR_CH = {r = 1, g = 2, b = 3}
local function lightValue(l, id)
  if COLOR_CH[id] then return l.color[COLOR_CH[id]] end
  if id == "preset" then return l.colorName == LIGHT_COLORS[l.colorIndex].name and l.colorIndex or nil end
  return l[id]
end
local function setLightValue(l, id, v)
  if COLOR_CH[id] then
    l.color[COLOR_CH[id]] = v
    l.colorName = "custom"
  elseif id == "preset" then
    l:SetPreset(v)
  elseif id == "style" then
    l:SetStyle(v)
    return
  elseif id == "spotAngle" then
    l.spotAngle = math.floor(v + 0.5)
  else
    l[id] = v
  end
  l:ApplyProps()
end

------------------------------------------------------------------------------
-- bones window: pick a bone from a list and set its X/Y/Z rotation (bone
-- axes, from the captured pose); drag the title bar to move it
------------------------------------------------------------------------------

local BW = {W = 430, COLS = 4, AXES = {"x", "y", "z"},
  AXIS_COLORS = {x = {1, 0.35, 0.35}, y = {0.4, 0.9, 0.4}, z = {0.4, 0.55, 1}}}
BW.NAMES = {Rot_J = "Root (body)", Hip_J = "Hips", UpLeg_J = "Thigh", Leg_J = "Shin", Arm_J = "Upper arm",
  ForeArm_J = "Forearm", FingerBase_J = "Palm", Rear_J = "Rear"}
function BW.Label(i)
  local n = bones[i].name
  if BW.NAMES[n] then return BW.NAMES[n] end
  local core = n:gsub("^[LR]_", "")
  if BW.NAMES[core] then return BW.NAMES[core] end
  return (core:gsub("_J$", ""):gsub("(%a)(%d)$", "%1 %2"))
end
-- tabs {name, list of bone indices}; BW.groupOf[bone] = tab
function BW.Groups()
  local g = {{name = "Body", list = {}}, {name = "Left", list = {}}, {name = "Right", list = {}},
    {name = "L hand", list = {}}, {name = "R hand", list = {}}}
  BW.groupOf = {}
  for i, b in ipairs(bones) do
    if b.poseable then
      local side = b.name:match("^([LR])_")
      local k = 1
      if side then k = (b.finger and 4 or 2) + (side == "R" and 1 or 0) end
      table.insert(g[k].list, i)
      BW.groupOf[i] = k
    end
  end
  return g
end
function BW.Paint(c, state)
  if c.state == state then return end
  c.state = state
  setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or CELL_OFF)
  if c.label then
    setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color', state == "on" and Color.New(0.08, 0.08, 0.08, 1) or Color.New(1, 1, 1, 1))
  end
end
function BW.SetText(lbl, s)
  if lbl.last ~= s then lbl.last = s; setProp(lbl.text, 'UnityEngine.UI.Text', 'text', s) end
end
function BW.Screen()
  local ok, sw = pcall(function() return UnityEngine.Screen.width end)
  local hok, sh = pcall(function() return UnityEngine.Screen.height end)
  return (ok and type(sw) == "number") and sw or 1920, (hok and type(sh) == "number") and sh or 1080
end

function Hud:BuildBonePanel()
  local fs = cfg.hud.fontSize or 17
  local groups = BW.Groups()
  local gridRows = 1
  for _, g in ipairs(groups) do gridRows = math.max(gridRows, math.ceil(#g.list / BW.COLS)) end
  local nRows = 2 + gridRows + 1 + #BW.AXES + 1  -- title, tabs, grid, bone name, sliders, buttons
  local W, H = BW.W, nRows * ROW_H + 2 * PAD
  local P = {w = W, h = H, widgets = {}, visible = false, groups = groups}
  self.bonePanel = P

  local root = UnityEngine.GameObject.New("BonePanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)  -- keeps clicks off the game UI below
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(W, H))
  P.root, P.rt = root, rrt
  root:SetActive(false)

  local x0, inner = PAD, W - 2 * PAD
  local function rowY(k) return H - PAD - k * ROW_H end  -- bottom of row k, 1 = top
  local function cells(k, id, kind, opts, x, width)
    x, width = x or x0, width or inner
    local w = {kind = kind, id = id, cells = {}}
    local cw = width / #opts
    for n, opt in ipairs(opts) do
      local cx, cy = x + (n - 1) * cw, rowY(k) + 2
      local c = {value = opt.value, x0 = cx + 1, y0 = cy, x1 = cx + cw - 1, y1 = cy + ROW_H - 4}
      c.bg = self:NewImage(root, id .. n, c.x0, c.y0, cw - 2, ROW_H - 4, CELL_OFF)
      c.label = self:NewLabel(root, id .. n .. "T", c.x0, c.y0, cw - 2, ROW_H - 4, fs - 3, 4, opt.label or "")
      w.cells[n] = c
    end
    table.insert(P.widgets, w)
    return w
  end

  -- title bar: drag to move
  local barY = rowY(1)
  self:NewImage(root, "Bar", 0, barY, W, H - barY, {0.17, 0.17, 0.22})
  table.insert(P.widgets, {kind = "bar", x0 = 0, y0 = barY, x1 = W - 34, y1 = H})
  P.title = self:NewLabel(root, "Title", x0, barY, inner - 34, ROW_H, fs, 3, "")
  cells(1, "close", "close", {{value = "close", label = "✕"}}, W - PAD - 30, 30)

  local tabOpts = {}
  for k, g in ipairs(groups) do tabOpts[k] = {value = k, label = g.name} end
  cells(2, "tab", "tab", tabOpts)
  for r = 1, gridRows do
    local opts = {}
    for c = 1, BW.COLS do opts[c] = {value = (r - 1) * BW.COLS + c} end
    local w = cells(2 + r, "bone" .. r, "bone", opts)
  end
  P.boneLabel = self:NewLabel(root, "BoneName", x0, rowY(3 + gridRows), inner, ROW_H, fs - 1, 3, "")

  for n, axis in ipairs(BW.AXES) do
    local k = 3 + gridRows + n
    local id = "rot" .. axis
    self:NewLabel(root, id .. "L", x0, rowY(k), 24, ROW_H, fs, 3, "<b>" .. axis:upper() .. "</b>")
    local bx, bw = x0 + 26, inner - 26 - 62
    local by, bh = rowY(k) + 8, ROW_H - 16
    local w = {kind = "rot", axis = axis, min = -180, max = 180, bx = bx, bw = bw, bh = bh,
      x0 = bx - 6, y0 = rowY(k), x1 = bx + bw + 6, y1 = rowY(k) + ROW_H}
    w.bar = self:NewImage(root, id .. "Bar", bx, by, bw, bh, {0.22, 0.22, 0.26})
    self:NewImage(root, id .. "Mid", bx + bw / 2 - 1, by - 2, 2, bh + 4, {0.6, 0.6, 0.6})
    w.fill = self:NewImage(root, id .. "Fill", bx + bw / 2, by, 1, bh, BW.AXIS_COLORS[axis])
    w.knob = self:NewImage(root, id .. "Knob", bx + bw / 2 - 3, by - 4, 6, bh + 8, {1, 1, 1})
    w.val = self:NewLabel(root, id .. "V", bx + bw + 6, rowY(k), 56, ROW_H, fs - 2, 5, "")
    table.insert(P.widgets, w)
  end
  cells(nRows, "act", "act", {{value = "reset", label = "Reset bone"}, {value = "zero", label = "Zero X/Y/Z"},
    {value = "mirror", label = "Mirror"}, {value = "undo", label = "Undo"}, {value = "extra", label = "Extra: off"}})
end

------------------------------------------------------------------------------
-- face window (poser_face.lua): expression sliders per region, face bones
------------------------------------------------------------------------------

BW.F = {W = 700, ROWS = 8, LABEL = 190, BONE_ROWS = 5, RANGE = 45,
  TABS = {{"brows", "Brows"}, {"eyes", "Eyes"}, {"mouth", "Mouth"}, {"adjeyes", "Eyes +"}, {"adjmouth", "Mouth +"}, {"adjmore", "More"}, {"bones", "Bones"}, {"groups", "Groups"}}}

function Hud:BuildFacePanel()
  local fs = cfg.hud.fontSize or 17
  local F = BW.F
  local nRows = 3 + F.ROWS
  local W, H = F.W, nRows * ROW_H + 2 * PAD
  local P = {w = W, h = H, widgets = {}, visible = false}
  self.facePanel = P
  local root = UnityEngine.GameObject.New("FacePanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.88})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(W, H))
  P.root, P.rt = root, rrt
  root:SetActive(false)
  local x0, inner = PAD, W - 2 * PAD
  local function rowY(k) return H - PAD - k * ROW_H end
  local function cells(k, id, kind, opts, x, width)
    x, width = x or x0, width or inner
    local w = {kind = kind, id = id, cells = {}}
    local cw = width / #opts
    for n, opt in ipairs(opts) do
      local cx, cy = x + (n - 1) * cw, rowY(k) + 2
      local c = {value = opt.value, x0 = cx + 1, y0 = cy, x1 = cx + cw - 1, y1 = cy + ROW_H - 4}
      c.bg = self:NewImage(root, id .. n, c.x0, c.y0, cw - 2, ROW_H - 4, CELL_OFF)
      c.label = self:NewLabel(root, id .. n .. "T", c.x0, c.y0, cw - 2, ROW_H - 4, fs - 3, 4, opt.label or "")
      w.cells[n] = c
    end
    table.insert(P.widgets, w)
    return w
  end
  local barY = rowY(1)
  self:NewImage(root, "Bar", 0, barY, W, H - barY, {0.17, 0.17, 0.22})
  table.insert(P.widgets, {kind = "fbar", x0 = 0, y0 = barY, x1 = W - 34, y1 = H})
  P.title = self:NewLabel(root, "Title", x0, barY, inner - 34, ROW_H, fs - 1, 3, "")
  cells(1, "fclose", "fclose", {{value = "close", label = "✕"}}, W - PAD - 30, 30)
  local tabs = {}
  for n, t in ipairs(F.TABS) do tabs[n] = {value = t[1], label = t[2]} end
  P.tabs = cells(2, "ftab", "ftab", tabs)
  P.acts = cells(3, "fact", "fact", {{value = "hold", label = "Hold face"}, {value = "learn", label = "Learn"},
    {value = "neutral", label = "Neutral"}, {value = "game", label = "Game version"}, {value = "groups", label = "Groups: off"}, {value = "page-", label = "<"}, {value = "page+", label = ">"}})
  P.rows = {}
  for r = 1, F.ROWS do
    local k = 3 + r
    local w = {kind = "frow", row = r, y0 = rowY(k), y1 = rowY(k) + ROW_H, x0 = x0, x1 = x0 + inner}
    w.pickBg = self:NewImage(root, "FPick" .. r, x0, rowY(k) + 2, F.LABEL - 4, ROW_H - 4, CELL_OFF)
    w.label = self:NewLabel(root, "FLab" .. r, x0 + 4, rowY(k), F.LABEL - 8, ROW_H, fs - 3, 3, "")
    local bx, bw = x0 + F.LABEL, inner - F.LABEL - 58
    local by, bh = rowY(k) + 8, ROW_H - 16
    w.bx, w.bw, w.bh, w.by = bx, bw, bh, by
    w.bar = self:NewImage(root, "FBar" .. r, bx, by, bw, bh, {0.22, 0.22, 0.26})
    w.mid = self:NewImage(root, "FMid" .. r, bx + bw / 2 - 1, by - 2, 2, bh + 4, {0.6, 0.6, 0.6})
    w.fill = self:NewImage(root, "FFill" .. r, bx, by, 1, bh, CELL_ON)
    w.knob = self:NewImage(root, "FKnob" .. r, bx, by - 4, 6, bh + 8, {1, 1, 1})
    w.val = self:NewLabel(root, "FVal" .. r, bx + bw + 6, rowY(k), 52, ROW_H, fs - 2, 5, "")
    P.rows[r] = w
    table.insert(P.widgets, w)
  end
end

------------------------------------------------------------------------------
-- lighting effects panel (GI, reflections, AO, character light), above the
-- light panel; values live in ext.camera.poser_fx
------------------------------------------------------------------------------

local FX_W, FX_LABEL_W, FX_TAB_ROWS = 420, 128, 3
-- the effects' tabs, then time of day and weather (poser_env)
local FXT = {tabs = {}, cols = 3, rows = 4, Env = require 'ext.camera.poser_env', Audio = require 'ext.camera.poser_audio',
  Face = require 'ext.camera.poser_face', Particles = require 'ext.camera.poser_particles'}
for _, name in ipairs(PoserFx.TABS) do FXT.tabs[#FXT.tabs + 1] = name end
FXT.tabs[#FXT.tabs + 1] = "Weather"
FXT.tabs[#FXT.tabs + 1] = "Rain & sky"
FXT.CH_COLORS = {{1, 0.35, 0.35}, {0.4, 0.9, 0.4}, {0.4, 0.55, 1}}

function Hud:BuildFxPanel()
  local fs = cfg.hud.fontSize or 17
  local ROW_H = cfg.hud.fxRowHeight or 22  -- tighter than the other panels: lots of rows
  -- tallest tab decides the height
  local tabRows = {}
  for _, def in ipairs(PoserFx.EFFECTS) do
    tabRows[def.tab] = (tabRows[def.tab] or 0) + 1 + #PoserFx.Rows(def)
  end
  tabRows.Weather = 6 + FXT.rows
  tabRows["Rain & sky"] = 1 + #FXT.Env.EDIT
  local maxRows = 0
  for _, n in pairs(tabRows) do maxRows = math.max(maxRows, n) end
  local H = (1 + FX_TAB_ROWS + maxRows) * ROW_H + 2 * PAD
  local P = {w = FX_W, h = H, widgets = {}, tabs = {}, visible = false}
  self.fxPanel = P

  local root = UnityEngine.GameObject.New("FxPanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(FX_W, H))
  local lp = self.lightPanel
  P.margin = {
    x = cfg.hud.fxPanelX or 24,
    y = cfg.hud.fxPanelY or ((lp and (lp.margin.y + lp.h) or 24) + 12),
  }
  setProp(rrt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(-P.margin.x, P.margin.y))
  P.root = root
  root:SetActive(false)

  local x0, inner = PAD, FX_W - 2 * PAD
  local function rowY(k) return H - PAD - k * ROW_H end
  local function cellAt(parent, name, x, y, w, h, text, size)
    local c = {x0 = x, y0 = y, x1 = x + w, y1 = y + h}
    c.bg = self:NewImage(parent, name, x, y, w, h, CELL_OFF)
    c.label = self:NewLabel(parent, name .. "T", x, y, w, h, size or (fs - 3), 4, text)
    return c
  end

  -- title + Save / Load / Reset
  self:NewLabel(root, "Title", x0, rowY(1), inner - 200, ROW_H, fs + 1, 3, "<b>Scene & effects</b>")
  local btns = {kind = "fxbtn", cells = {}}
  local bw = 64
  for n, b in ipairs({{"save", "Save"}, {"load", "Load"}, {"reset", "Reset"}}) do
    local c = cellAt(root, "Btn" .. b[1], x0 + inner - (4 - n) * (bw + 4) + 4, rowY(1) + 2, bw, ROW_H - 4, b[2])
    c.value = b[1]
    btns.cells[n] = c
  end
  table.insert(P.widgets, btns)

  -- tabs, two rows
  local tabs = {kind = "fxtab", cells = {}}
  local perRow = math.ceil(#FXT.tabs / FX_TAB_ROWS)
  local tw = inner / perRow
  for n, name in ipairs(FXT.tabs) do
    local r, col = math.floor((n - 1) / perRow), (n - 1) % perRow
    local c = cellAt(root, "Tab" .. name, x0 + col * tw + 1, rowY(2 + r) + 2, tw - 2, ROW_H - 4, name, fs - 2)
    c.value = name
    tabs.cells[n] = c
  end
  table.insert(P.widgets, tabs)

  -- one container per tab, shown one at a time
  local nextRow = {}
  for _, name in ipairs(FXT.tabs) do
    P.tabs[name] = self:NewImage(root, "Page" .. name, 0, 0, FX_W, H, {0, 0, 0, 0})
    nextRow[name] = 2 + FX_TAB_ROWS
  end
  for _, def in ipairs(PoserFx.EFFECTS) do
    local page = P.tabs[def.tab].go
    local k = nextRow[def.tab] + 1
    -- header: name + Game / [Off /] Custom
    local head = {kind = "fxmode", tab = def.tab, effect = def.id, cells = {}}
    self:NewLabel(page, def.id .. "H", x0, rowY(k), FX_LABEL_W + 50, ROW_H, fs - 1, 3, "<b>" .. def.label .. "</b>")
    local modes = def.off and {{"game", "Game"}, {"off", "Off"}, {"custom", "Custom"}} or {{"game", "Game"}, {"custom", "Custom"}}
    local mx = x0 + FX_LABEL_W + 50
    local mw = (inner - FX_LABEL_W - 50) / 3
    local start = mx + (3 - #modes) * mw
    for n, m in ipairs(modes) do
      local c = cellAt(page, def.id .. m[1], start + (n - 1) * mw + 1, rowY(k) + 2, mw - 2, ROW_H - 4, m[2])
      c.value = m[1]
      head.cells[n] = c
    end
    table.insert(P.widgets, head)
    for _, row in ipairs(PoserFx.Rows(def)) do
      k = k + 1
      self:NewLabel(page, def.id .. row.f .. (row.sub or "") .. "L", x0 + 10, rowY(k), FX_LABEL_W - 10, ROW_H, fs - 2, 3, row.label)
      local bx, bwid = x0 + FX_LABEL_W, inner - FX_LABEL_W - 58
      local by, bh = rowY(k) + 6, ROW_H - 12
      local function slider(sx, sw, sub, fill)
        local w = {
          kind = "fxslider", tab = def.tab, effect = def.id, field = row.f, rowKind = row.kind, sub = sub,
          bx = sx, bw = sw, bh = bh,
          x0 = sx - 3, y0 = rowY(k), x1 = sx + sw + 3, y1 = rowY(k) + ROW_H,
        }
        local name = def.id .. row.f .. tostring(sub or "")
        w.bar = self:NewImage(page, name .. "Bar", sx, by, sw, bh, {0.22, 0.22, 0.26})
        w.fill = self:NewImage(page, name .. "Fill", sx, by, sw * 0.5, bh, fill or CELL_ON)
        w.fillColor = fill or CELL_ON
        w.knob = self:NewImage(page, name .. "Knob", sx + sw * 0.5 - 2, by - 4, 4, bh + 8, {1, 1, 1})
        table.insert(P.widgets, w)
        return w
      end
      if row.kind == "color" then
        local sw = (bwid - 8) / 3
        local first
        for ch = 1, 3 do
          local w = slider(bx + (ch - 1) * (sw + 4), sw, ch, FXT.CH_COLORS[ch])
          first = first or w
        end
        first.swatch = self:NewImage(page, def.id .. row.f .. "Sw", bx + bwid + 10, rowY(k) + 4, 44, ROW_H - 8, {1, 1, 1})
      else
        local w = slider(bx, bwid, row.sub)
        w.val = self:NewLabel(page, def.id .. row.f .. tostring(row.sub or "") .. "V", bx + bwid + 4, rowY(k), 54, ROW_H, fs - 3, 5, "")
      end
    end
    nextRow[def.tab] = k
  end
  self:BuildEnvPage(P, P.tabs.Weather.go, 2 + FX_TAB_ROWS, rowY, cellAt, ROW_H, fs)
  self:BuildLookPage(P, P.tabs["Rain & sky"].go, 2 + FX_TAB_ROWS, rowY, cellAt, ROW_H, fs)
end

-- Weather tab: time of day (Game / Custom, slider, keys) and the scene's
-- weather presets (Game / Custom, a grid of names, keys)
function Hud:BuildEnvPage(P, page, k, rowY, cellAt, ROW_H, fs)
  local x0, inner = PAD, FX_W - 2 * PAD
  local function header(ch, label)
    k = k + 1
    self:NewLabel(page, "Env" .. ch .. "H", x0, rowY(k), FX_LABEL_W + 50, ROW_H, fs - 1, 3, "<b>" .. label .. "</b>")
    local w = {kind = "envmode", tab = "Weather", channel = ch, cells = {}}
    local mw = (inner - FX_LABEL_W - 50) / 3
    for n, m in ipairs({{"game", "Game"}, {"custom", "Custom"}}) do
      local c = cellAt(page, "Env" .. ch .. m[1], x0 + FX_LABEL_W + 50 + n * mw + 1, rowY(k) + 2, mw - 2, ROW_H - 4, m[2])
      c.value = m[1]
      w.cells[n] = c
    end
    table.insert(P.widgets, w)
  end
  local function keys(ch)
    k = k + 1
    local w = {kind = "envkey", tab = "Weather", channel = ch, cells = {}}
    w.count = self:NewLabel(page, "Env" .. ch .. "N", x0 + 10, rowY(k), FX_LABEL_W - 10, ROW_H, fs - 3, 3, "")
    local bw = (inner - FX_LABEL_W) / 4
    for n, b in ipairs({{"prev", "< Key"}, {"add", "+ Key"}, {"del", "- Key"}, {"next", "Key >"}}) do
      local c = cellAt(page, "Env" .. ch .. b[1], x0 + FX_LABEL_W + (n - 1) * bw + 1, rowY(k) + 2, bw - 2, ROW_H - 4, b[2])
      c.value = b[1]
      w.cells[n] = c
    end
    table.insert(P.widgets, w)
  end

  header("time", "Time of day")
  k = k + 1
  self:NewLabel(page, "EnvTimeL", x0 + 10, rowY(k), FX_LABEL_W - 10, ROW_H, fs - 2, 3, "Time")
  local bx, bwid = x0 + FX_LABEL_W, inner - FX_LABEL_W - 58
  local by, bh = rowY(k) + 6, ROW_H - 12
  local s = {kind = "envslider", tab = "Weather", channel = "time", bx = bx, bw = bwid, bh = bh,
    x0 = bx - 3, y0 = rowY(k), x1 = bx + bwid + 3, y1 = rowY(k) + ROW_H}
  s.bar = self:NewImage(page, "EnvTimeBar", bx, by, bwid, bh, {0.22, 0.22, 0.26})
  s.fill = self:NewImage(page, "EnvTimeFill", bx, by, bwid * 0.5, bh, CELL_ON)
  s.knob = self:NewImage(page, "EnvTimeKnob", bx + bwid * 0.5 - 2, by - 4, 4, bh + 8, {1, 1, 1})
  s.val = self:NewLabel(page, "EnvTimeV", bx + bwid + 4, rowY(k), 54, ROW_H, fs - 3, 5, "")
  table.insert(P.widgets, s)
  keys("time")

  header("weather", "Weather")
  local grid = {kind = "envweather", tab = "Weather", cells = {}}
  local cw = inner / FXT.cols
  for r = 1, FXT.rows do
    k = k + 1
    for col = 1, FXT.cols do
      local n = (r - 1) * FXT.cols + col
      local c = cellAt(page, "EnvW" .. n, x0 + (col - 1) * cw + 1, rowY(k) + 2, cw - 2, ROW_H - 4, "", fs - 4)
      c.value = n - 1
      grid.cells[n] = c
    end
  end
  table.insert(P.widgets, grid)
  -- looks: save the shown weather to a file, load one (any map's), remove
  k = k + 1
  local lw = {kind = "envlook", tab = "Weather", cells = {}}
  local lbw = inner / 3
  for n, b in ipairs({{"save", "Save look"}, {"load", "Load look"}, {"remove", "Remove look"}}) do
    local c = cellAt(page, "EnvLook" .. b[1], x0 + (n - 1) * lbw + 1, rowY(k) + 2, lbw - 2, ROW_H - 4, b[2])
    c.value = b[1]
    lw.cells[n] = c
  end
  table.insert(P.widgets, lw)
  keys("weather")
end

-- Rain & sky tab: edit the shown weather's values (FXT.Env.EDIT). Editing a
-- map preset makes a look ("Custom") of it; the map's own stays as it is.
local LOOK_TAB = "Rain & sky"
function Hud:BuildLookPage(P, page, k, rowY, cellAt, ROW_H, fs)
  local x0, inner = PAD, FX_W - 2 * PAD
  k = k + 1
  local title = {kind = "looktitle", tab = LOOK_TAB, cells = {}}
  title.label = self:NewLabel(page, "LookTitle", x0, rowY(k), inner, ROW_H, fs - 2, 3, "")
  table.insert(P.widgets, title)
  for i, row in ipairs(FXT.Env.EDIT) do
    k = k + 1
    if row.head then
      self:NewLabel(page, "LookH" .. i, x0, rowY(k), FX_LABEL_W + 50, ROW_H, fs - 1, 3, "<b>" .. row.head .. "</b>")
      if row.toggle then
        local w = {kind = "looktoggle", tab = LOOK_TAB, field = row.toggle, cells = {}}
        local mw = (inner - FX_LABEL_W - 50) / 3
        for n, m in ipairs({{false, "Off"}, {true, "On"}}) do
          local c = cellAt(page, "LookT" .. i .. n, x0 + FX_LABEL_W + 50 + n * mw + 1, rowY(k) + 2, mw - 2, ROW_H - 4, m[2])
          c.value = m[1]
          w.cells[n] = c
        end
        table.insert(P.widgets, w)
      end
    else
      self:NewLabel(page, "LookL" .. i, x0 + 10, rowY(k), FX_LABEL_W - 10, ROW_H, fs - 2, 3, row.label)
      local bx, bwid = x0 + FX_LABEL_W, inner - FX_LABEL_W - 58
      local by, bh = rowY(k) + 6, ROW_H - 12
      local isColor = FXT.Env.FIELD[row.f].kind == "c"
      local function slider(sx, sw, sub, fill)
        local w = {kind = "lookslider", tab = LOOK_TAB, field = row.f, row = row, sub = sub, bx = sx, bw = sw, bh = bh,
          x0 = sx - 3, y0 = rowY(k), x1 = sx + sw + 3, y1 = rowY(k) + ROW_H, cells = {}}
        local name = "Look" .. i .. tostring(sub or "")
        w.bar = self:NewImage(page, name .. "Bar", sx, by, sw, bh, {0.22, 0.22, 0.26})
        w.fill = self:NewImage(page, name .. "Fill", sx, by, sw * 0.5, bh, fill or CELL_ON)
        w.fillColor = fill or CELL_ON
        w.knob = self:NewImage(page, name .. "Knob", sx + sw * 0.5 - 2, by - 4, 4, bh + 8, {1, 1, 1})
        table.insert(P.widgets, w)
        return w
      end
      if isColor then
        local sw = (bwid - 8) / 3
        local first
        for ch = 1, 3 do
          local w = slider(bx + (ch - 1) * (sw + 4), sw, ch, FXT.CH_COLORS[ch])
          first = first or w
        end
        first.swatch = self:NewImage(page, "Look" .. i .. "Sw", bx + bwid + 10, rowY(k) + 4, 44, ROW_H - 8, {1, 1, 1})
      else
        local w = slider(bx, bwid)
        w.val = self:NewLabel(page, "Look" .. i .. "V", bx + bwid + 4, rowY(k), 54, ROW_H, fs - 3, 5, "")
      end
    end
  end
end

------------------------------------------------------------------------------
-- furniture catalog panel (same place as the effects panel; one at a time)
------------------------------------------------------------------------------

local FURN_COLS, FURN_GRID_ROWS = 4, 3
local FURN_ROWS = FURN_COLS * FURN_GRID_ROWS  -- items per page
local FURN_CELL_W, FURN_ICON, FURN_NAME_H = 86, 66, 30
local FURN_W = FURN_COLS * FURN_CELL_W + 2 * PAD
local FURN_CELL_H = FURN_ICON + FURN_NAME_H + 6

-- Icons use the game's raw image (ZRawImage), like its own item and home UI;
-- SetImage takes the bare icon name. Created from code it misses the Init()
-- the game's UI binder normally calls ([NoToLua], so through reflection).
local ZRawImageT, ZRawImage_Init
pcall(function()
  ZRawImageT = typeof('Panda.ZUi.ZRawImage')
  if ZRawImageT then ZRawImage_Init = tolua.getmethod(ZRawImageT, 'Init') end
end)

local function makeIcon(parent, name, x, y, w, h)
  if not ZRawImageT then return nil end
  local ok, res = pcall(function()
    local go = UnityEngine.GameObject.New(name)
    go.transform:SetParent(parent.transform, false)
    local img = go:AddComponent(ZRawImageT)
    setProp(img, 'UnityEngine.UI.Graphic', 'raycastTarget', false)
    local rt = go:GetComponent(typeof('UnityEngine.RectTransform'))
    setRect(rt, x, y, w, h)
    if ZRawImage_Init then pcall(function() ZRawImage_Init:Call(img) end) end
    return {go = go, img = img}
  end)
  if ok then return res end
  plog.log("furniture: can't create icon image: %s", tostring(res))
end

function Hud:BuildFurniturePanel()
  local fs = cfg.hud.fontSize or 17
  -- title, category, hovered name, grid, paging
  local H = 4 * ROW_H + FURN_GRID_ROWS * FURN_CELL_H + 2 * PAD
  local P = {w = FURN_W, h = H, widgets = {}, visible = false}
  self.furnPanel = P

  local root = UnityEngine.GameObject.New("FurniturePanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(1, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(FURN_W, H))
  local lp = self.lightPanel
  P.margin = {
    x = cfg.hud.furniturePanelX or cfg.hud.fxPanelX or 24,
    y = cfg.hud.furniturePanelY or cfg.hud.fxPanelY or ((lp and (lp.margin.y + lp.h) or 24) + 12),
  }
  setProp(rrt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(-P.margin.x, P.margin.y))
  P.root = root
  root:SetActive(false)

  local x0, inner = PAD, FURN_W - 2 * PAD
  local top = H - PAD
  local function cell(name, x, y, w, h, text, size)
    local c = {x0 = x, y0 = y, x1 = x + w, y1 = y + h}
    c.bg = self:NewImage(root, name, x, y, w, h, CELL_OFF)
    c.label = self:NewLabel(root, name .. "T", x + 4, y, w - 8, h, size or (fs - 2), 4, text or "")
    return c
  end

  P.titleLabel = self:NewLabel(root, "Title", x0, top - ROW_H, inner, ROW_H, fs + 1, 3,
    "<b>Furniture</b>   <color=#9a9a9a><size=" .. (fs - 3) .. ">local only: nobody else sees it</size></color>")

  -- category: < name >
  local cat = {kind = "furncat", cells = {}}
  local cy = top - 2 * ROW_H + 2
  cat.cells[1] = cell("CatPrev", x0, cy, 32, ROW_H - 4, "<")
  cat.cells[1].value = -1
  cat.cells[2] = cell("CatNext", x0 + inner - 32, cy, 32, ROW_H - 4, ">")
  cat.cells[2].value = 1
  table.insert(P.widgets, cat)
  P.catLabel = self:NewLabel(root, "Cat", x0 + 36, top - 2 * ROW_H, inner - 72, ROW_H, fs - 1, 4, "")
  -- full name of the item under the mouse
  P.hoverLabel = self:NewLabel(root, "Hover", x0, top - 3 * ROW_H, inner, ROW_H, fs - 2, 4, "")

  -- icon grid
  local items = {kind = "furnitem", cells = {}}
  local gridTop = top - 3 * ROW_H - 4
  for n = 1, FURN_ROWS do
    local col, row = (n - 1) % FURN_COLS, math.floor((n - 1) / FURN_COLS)
    local x, y = x0 + col * FURN_CELL_W + 2, gridTop - (row + 1) * FURN_CELL_H
    local c = {value = n, x0 = x, y0 = y, x1 = x + FURN_CELL_W - 4, y1 = y + FURN_CELL_H - 4}
    c.bg = self:NewImage(root, "Item" .. n, x, y, FURN_CELL_W - 4, FURN_CELL_H - 4, CELL_OFF)
    c.icon = makeIcon(root, "Icon" .. n, x + (FURN_CELL_W - 4 - FURN_ICON) / 2, y + FURN_NAME_H + 2, FURN_ICON, FURN_ICON)
    if c.icon then c.icon.go:SetActive(false) end
    c.label = self:NewLabel(root, "Item" .. n .. "T", x + 2, y + 1, FURN_CELL_W - 8, FURN_NAME_H, fs - 5, 4, "")
    pcall(setProp, c.label.text, 'UnityEngine.UI.Text', 'horizontalOverflow', enum('UnityEngine.HorizontalWrapMode', 0))  -- wrap
    pcall(setProp, c.label.text, 'UnityEngine.UI.Text', 'verticalOverflow', enum('UnityEngine.VerticalWrapMode', 0))  -- truncate
    items.cells[n] = c
  end
  table.insert(P.widgets, items)

  -- paging: < page n/m >
  local page = {kind = "furnpage", cells = {}}
  local py = PAD + 2
  page.cells[1] = cell("PagePrev", x0, py, 80, ROW_H - 4, "< Prev")
  page.cells[1].value = -1
  page.cells[2] = cell("PageNext", x0 + inner - 80, py, 80, ROW_H - 4, "Next >")
  page.cells[2].value = 1
  table.insert(P.widgets, page)
  P.pageLabel = self:NewLabel(root, "Page", x0 + 84, PAD, inner - 168, ROW_H, fs - 2, 4, "")
end

-- screen-space bottom-left of a right-anchored panel
local function panelOrigin(P)
  local ok, sw = pcall(function() return UnityEngine.Screen.width end)
  if not ok or type(sw) ~= "number" then sw = 1920 end
  if P.top then
    local hok, sh = pcall(function() return UnityEngine.Screen.height end)
    if not hok or type(sh) ~= "number" then sh = 1080 end
    return (sw - P.w) / 2, sh - P.margin.y - P.h
  end
  if P.centered then return (sw - P.w) / 2, P.margin.y end
  return sw - P.margin.x - P.w, P.margin.y
end

------------------------------------------------------------------------------
-- timeline panel: recording playback + camera dolly keys (bottom centre)
------------------------------------------------------------------------------

local TL_W, TL_TICKS, TL_SPEED_TICKS = 1000, 64, 32
local TLX = {LANES = 6, POSE_TICKS = 48, SEGS = 64}
-- track colours (lanes on the timeline, the Tracks panel)
TLX.COLORS = {
  {0.35, 0.75, 0.45}, {0.45, 0.6, 1}, {1, 0.6, 0.3}, {0.85, 0.45, 0.9}, {0.4, 0.85, 0.85}, {0.95, 0.85, 0.35},
}
TLX.AUDIO_COLOR = {0.55, 0.55, 0.6}
local TL_BUTTONS = {
  {"play", "Play"}, {"start", "|< Start"}, {"prevkey", "< Key"}, {"addkey", "+ Key"}, {"delkey", "- Key"},
  {"nextkey", "Key >"}, {"interp", "Spline"}, {"curves", "Curves"}, {"tracks", "Tracks"}, {"cam", "Camera"}, {"char", "Character"}, {"fxs", "Effects"}, {"slowmo", "Speed 1x"}, {"speed", "1x"}, {"rec", "Rec"},
}

function Hud:BuildTimelinePanel()
  local fs = cfg.hud.fontSize or 17
  local H = 3 * ROW_H + 2 * PAD + 10
  local P = {w = TL_W, h = H, widgets = {}, visible = false, centered = true}
  self.tlPanel = P
  local root = UnityEngine.GameObject.New("TimelinePanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(TL_W, H))
  P.margin = {x = 0, y = cfg.hud.timelineY or 70}
  setProp(rrt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(0, P.margin.y))
  P.root = root
  root:SetActive(false)

  local x0, inner = PAD, TL_W - 2 * PAD
  local function rowY(k) return H - PAD - k * ROW_H end
  local function cellAt(name, x, y, w, h, text)
    local c = {x0 = x, y0 = y, x1 = x + w, y1 = y + h}
    c.bg = self:NewImage(root, name, x, y, w, h, CELL_OFF)
    c.label = self:NewLabel(root, name .. "T", x, y, w, h, fs - 3, 4, text)
    return c
  end

  P.title = self:NewLabel(root, "Title", x0, rowY(1), inner - 600, ROW_H, fs - 1, 3, "")
  local files = {kind = "tlbtn", cells = {}}
  for n, b in ipairs({{"new", "New"}, {"save", "Save"}, {"load", "Load"}, {"clearkeys", "Clear keys"}, {"graph", "Graph"},
      {"autokey", "Auto key"}, {"keypose", "Key pose"}}) do
    local w = (n == 4 or n >= 6) and (n == 4 and 100 or 92) or 70
    local x = x0 + inner - (n == 1 and 322 or n == 2 and 248 or n == 3 and 174 or n == 4 and 100 or n == 5 and 400 or n == 6 and 496 or 592)
    local c = cellAt("File" .. b[1], x, rowY(1) + 2, w, ROW_H - 4, b[2])
    c.value = b[1]
    files.cells[n] = c
    if b[1] == "graph" then P.graphCell = c end
    if b[1] == "autokey" then P.autoCell = c end
  end
  table.insert(P.widgets, files)

  -- scrub bar
  local by = rowY(2) - 4
  local bar = {kind = "tlbar", x0 = x0, y0 = by, x1 = x0 + inner, y1 = by + ROW_H + 4, cells = {}}
  bar.bg = self:NewImage(root, "Bar", x0, by + 6, inner, ROW_H - 8, {0.18, 0.18, 0.22})
  -- one thin lane per track (where its take or pose keys are)
  bar.laneH = math.floor((ROW_H - 8) / TLX.LANES)
  bar.segs = {}
  for k = 1, TLX.SEGS do
    local sg = self:NewImage(root, "Seg" .. k, x0, by + 6, 1, bar.laneH, {1, 1, 1})
    sg.go:SetActive(false)
    bar.segs[k] = sg
  end
  bar.poseTicks = {}
  for k = 1, TLX.POSE_TICKS do
    local t = self:NewImage(root, "PoseTick" .. k, x0, by + ROW_H - 2, 5, 6, {0.95, 0.5, 0.95})
    t.go:SetActive(false)
    bar.poseTicks[k] = t
  end
  bar.ticks = {}
  for k = 1, TL_TICKS do
    local t = self:NewImage(root, "Tick" .. k, x0, by + 2, 3, ROW_H, {1, 0.83, 0.3})
    t.go:SetActive(false)
    bar.ticks[k] = t
  end
  bar.speedTicks = {}
  for k = 1, TL_SPEED_TICKS do
    local t = self:NewImage(root, "SpeedTick" .. k, x0, by, 5, 8, {0.45, 0.9, 0.55})
    t.go:SetActive(false)
    bar.speedTicks[k] = t
  end
  bar.head = self:NewImage(root, "Head", x0, by, 3, ROW_H + 4, {1, 1, 1})
  P.bar = bar
  table.insert(P.widgets, bar)

  -- transport / key / toggle buttons
  local btns = {kind = "tlbtn", cells = {}}
  local cw = inner / #TL_BUTTONS
  for n, b in ipairs(TL_BUTTONS) do
    local c = cellAt("Btn" .. b[1], x0 + (n - 1) * cw + 1, rowY(3) - 6, cw - 2, ROW_H - 4, b[2])
    c.value = b[1]
    btns.cells[n] = c
  end
  P.buttons = btns
  table.insert(P.widgets, btns)
end

------------------------------------------------------------------------------
-- camera curve panel: above the timeline. The timing curve of the segment
-- under the playhead (drag its two handles), per channel, plus the path,
-- frame stepping, copy/paste, field of view, target distance and follow.
------------------------------------------------------------------------------

local CV_G, CV_DOTS, CV_STEM = 150, 32, 7
local CV_ROWS = {
  {{"chan:all", "All"}, {"chan:x", "X"}, {"chan:y", "Y"}, {"chan:z", "Z"}, {"chan:rot", "Rotation"}, {"chan:tilt", "Tilt"}, {"chan:dist", "Distance"}, {"chan:fov", "FOV"}},
  {},  -- presets, filled below
  {{"path:spline", "Spline"}, {"path:linear", "Linear"}, {"path:hold", "Cut"}, {"frameprev", "< Frame"}, {"framenext", "Frame >"}, {"copykey", "Copy key"}, {"pastekey", "Paste key"}},
  {{"=fov", "FOV"}, {"fov:-5", "-5"}, {"fov:-1", "-1"}, {"fov:1", "+1"}, {"fov:5", "+5"}, {"fovreset", "Game FOV"}},
  {{"=tilt", "Tilt"}, {"tilt:-5", "-5"}, {"tilt:-1", "-1"}, {"tilt:1", "+1"}, {"tilt:5", "+5"}, {"tiltreset", "Level"}},
  {{"=speed", "Speed"}, {"spd:0.1", "0.1x"}, {"spd:0.25", "0.25x"}, {"spd:0.5", "0.5x"}, {"spd:1", "1x"}, {"spd:2", "2x"}, {"spddel", "Del speed"}},
  {{"=dist", "Distance"}, {"near", "Nearer"}, {"far", "Farther"}, {"focus", "Focus on point"}, {"follow", "Follow point"}},
}
for _, pr in ipairs(CamKeys.PRESETS) do table.insert(CV_ROWS[2], {"preset:" .. pr.id, pr.label}) end
table.insert(CV_ROWS[2], {"copycurve", "Copy"})
table.insert(CV_ROWS[2], {"pastecurve", "Paste"})
local CV_LABEL_BG = {0.1, 0.1, 0.12}

function Hud:BuildCurvePanel()
  local fs = cfg.hud.fontSize or 17
  local W = TL_W
  local H = math.max(ROW_H + CV_G + 2 * PAD + 8, (#CV_ROWS + 1) * ROW_H + 2 * PAD + 6)
  local P = {w = W, h = H, widgets = {}, visible = false, centered = true}
  self.cvPanel = P
  local root = UnityEngine.GameObject.New("CurvePanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(W, H))
  local tlH = self.tlPanel and self.tlPanel.h or (3 * ROW_H + 2 * PAD + 10)
  P.margin = {x = 0, y = (cfg.hud.timelineY or 70) + tlH + 6}
  setProp(rrt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(0, P.margin.y))
  P.root = root

  P.title = self:NewLabel(root, "Title", PAD, H - PAD - ROW_H, W - 2 * PAD, ROW_H, fs - 1, 3, "")

  -- the curve graph: x = time through the segment, y = progress
  local gx, gy = PAD, PAD
  local g = {kind = "cvgraph", x0 = gx, y0 = gy, x1 = gx + CV_G, y1 = gy + CV_G}
  g.bg = self:NewImage(root, "CvBg", gx, gy, CV_G, CV_G, {0.13, 0.13, 0.16})
  self:NewImage(root, "CvMidV", gx + CV_G / 2, gy, 1, CV_G, {0.22, 0.22, 0.26})
  self:NewImage(root, "CvMidH", gx, gy + CV_G / 2, CV_G, 1, {0.22, 0.22, 0.26})
  g.cursor = self:NewImage(root, "CvCursor", gx, gy, 1, CV_G, {1, 1, 1, 0.35})
  g.stems = {{}, {}}
  for h = 1, 2 do
    for j = 1, CV_STEM do g.stems[h][j] = self:NewImage(root, "CvStem" .. h .. "_" .. j, gx, gy, 2, 2, {0.6, 0.6, 0.65}) end
  end
  g.dots = {}
  for j = 1, CV_DOTS do g.dots[j] = self:NewImage(root, "CvDot" .. j, gx, gy, 4, 4, {0.95, 0.78, 0.3}) end
  g.handles = {
    self:NewImage(root, "CvH1", gx, gy, 10, 10, {0.4, 0.8, 1}),
    self:NewImage(root, "CvH2", gx, gy, 10, 10, {1, 0.45, 0.45}),
  }
  P.graph = g
  table.insert(P.widgets, g)

  local rx = gx + CV_G + 14
  local rw = W - rx - PAD
  local btns = {kind = "cvbtn", cells = {}}
  for r, row in ipairs(CV_ROWS) do
    local y = H - PAD - (r + 1) * ROW_H - 2
    local cw = rw / #row
    for n, b in ipairs(row) do
      local x = rx + (n - 1) * cw + 1
      local isLabel = b[1]:sub(1, 1) == "="
      local c = {x0 = x, y0 = y, x1 = x + cw - 2, y1 = y + ROW_H - 4, value = b[1], isLabel = isLabel}
      c.bg = self:NewImage(root, "Cv" .. b[1], x, y, cw - 2, ROW_H - 4, isLabel and CV_LABEL_BG or CELL_OFF)
      c.label = self:NewLabel(root, "Cv" .. b[1] .. "T", x, y, cw - 2, ROW_H - 4, fs - 3, 4, b[2])
      table.insert(btns.cells, c)
    end
  end
  P.buttons = btns
  table.insert(P.widgets, btns)
  root:SetActive(false)
end

------------------------------------------------------------------------------
-- tracks panel (top centre): one row per track - which character plays it,
-- its take or pose keys, timing and placement
------------------------------------------------------------------------------

local TRK = {W = 1000, ROWS = 3, LABEL_W = 250}
-- per track: line 1 the track, line 2 the clip under the playhead and the
-- keys (of the layer being keyed), line 3 its animation layers
TRK.LINE1 = {{"assign", "Assign"}, {"start", "Start here"}, {"f-", "-1f"}, {"f+", "+1f"}, {"place", "Place here"},
             {"dup", "Copy"}, {"mute", "Mute"}, {"del", "Delete"}, {"action", "+ Action"}}
TRK.LINE2 = {{"split", "Split"}, {"cutin", "Cut start"}, {"cutout", "Cut end"}, {"untrim", "Untrim"},
             {"delclip", "Del clip"}, {"key+", "+ Key"}, {"key-", "- Key"}, {"interp", "Interp"}, {"join", "Join"}}
TRK.AUDIO = {{"aload", "Load WAV"}, {"astart", "Start here"}, {"af-", "-1f"}, {"af+", "+1f"},
             {"avol-", "Vol -"}, {"avol+", "Vol +"}, {"amute", "Mute"}, {"adel", "Remove"}, {"ainfo", "Go to start"}}
TRK.LINE3 = {{"layer", "Layer >"}, {"layer+", "+ Layer"}, {"lmode", "Additive"}, {"w-", "-10%"}, {"w+", "+10%"},
             {"lmute", "Mute L"}, {"ldel", "Del layer"}, {"", ""}, {"blend", "Blend"}}

function Hud:BuildTracksPanel()
  local fs = cfg.hud.fontSize or 17
  local H = (TRK.ROWS * 3 + 2) * ROW_H + 2 * PAD + 6
  local P = {w = TRK.W, h = H, widgets = {}, visible = false, top = true}
  self.trPanel = P
  local root = UnityEngine.GameObject.New("TracksPanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0.5, 1))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0.5, 1))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0.5, 1))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(TRK.W, H))
  P.margin = {x = 0, y = cfg.hud.tracksY or 24}
  setProp(rrt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(0, -P.margin.y))
  P.root = root
  local x0, inner = PAD, TRK.W - 2 * PAD
  local function rowY(k) return H - PAD - k * ROW_H end
  local function cellAt(name, x, y, w, h, text, isLabel)
    local c = {x0 = x, y0 = y, x1 = x + w, y1 = y + h}
    c.bg = self:NewImage(root, name, x, y, w, h, isLabel and CV_LABEL_BG or CELL_OFF)
    c.label = self:NewLabel(root, name .. "T", x + (isLabel and 6 or 0), y, w - (isLabel and 6 or 0), h, fs - 3, isLabel and 3 or 4, text)
    return c
  end
  P.title = self:NewLabel(root, "Title", x0, rowY(1), inner - 460, ROW_H, fs - 1, 3, "")
  local head = {kind = "trbtn", cells = {}}
  for n, b in ipairs({{"action", "+ Action"}, {"track", "+ Track"}, {"page-", "< Page"}, {"page+", "Page >"}}) do
    local w = n <= 2 and 130 or 90
    local x = x0 + inner - (n == 1 and 450 or n == 2 and 320 or n == 3 and 186 or 90)
    local c = cellAt("TrHead" .. b[1], x, rowY(1) + 2, w - 4, ROW_H - 4, b[2])
    c.value = "head:" .. b[1]
    head.cells[#head.cells + 1] = c
  end
  table.insert(P.widgets, head)
  P.rows = {}
  local bw = (inner - TRK.LABEL_W - 4) / 9
  for r = 1, TRK.ROWS do
    local row = {kind = "trbtn", cells = {}}
    for line = 1, 3 do
      local y = rowY(r * 3 - 2 + line) + 2
      local lab = cellAt("TrLab" .. r .. "_" .. line, x0 + 6, y, TRK.LABEL_W - 8, ROW_H - 4, "", true)
      lab.value = "row:" .. r .. ":select"
      lab.isRowLabel = true
      row.cells[#row.cells + 1] = lab
      row["label" .. line] = lab
      local acts = line == 1 and TRK.LINE1 or line == 2 and TRK.LINE2 or TRK.LINE3
      for n, a in ipairs(acts) do
        local c = cellAt("TrB" .. r .. "_" .. line .. "_" .. n, x0 + TRK.LABEL_W + (n - 1) * bw, y, bw - 2, ROW_H - 4, a[2])
        c.value = "row:" .. r .. ":" .. a[1]
        c.action = a[1] ~= "" and a[1] or nil
        if a[1] == "" then c.bg.go:SetActive(false); c.label.go:SetActive(false); c.blank = true end
        row.cells[#row.cells + 1] = c
      end
    end
    row.swatch = self:NewImage(root, "TrSw" .. r, x0, rowY(r * 3 + 1) + 2, 4, 3 * ROW_H - 4, TLX.COLORS[r])
    P.rows[r] = row
    table.insert(P.widgets, row)
  end
  -- the audio track (a WAV file played along)
  do
    local row = {kind = "trbtn", cells = {}}
    local y = rowY(TRK.ROWS * 3 + 2) + 2
    row.label = cellAt("TrAudioLab", x0 + 6, y, TRK.LABEL_W - 8, ROW_H - 4, "", true)
    row.label.value = "audio:info"
    row.cells[1] = row.label
    for n, a in ipairs(TRK.AUDIO) do
      local c = cellAt("TrAudio" .. n, x0 + TRK.LABEL_W + (n - 1) * bw, y, bw - 2, ROW_H - 4, a[2])
      c.value = "audio:" .. a[1]
      c.action = a[1]
      row.cells[#row.cells + 1] = c
    end
    row.swatch = self:NewImage(root, "TrAudioSw", x0, y, 4, ROW_H - 4, TLX.AUDIO_COLOR)
    P.audioRow = row
    table.insert(P.widgets, row)
  end
  root:SetActive(false)
end

------------------------------------------------------------------------------
-- action picker (under the tracks panel): type to search, click to record
------------------------------------------------------------------------------

TRK.ACOLS, TRK.AROWS = 4, 6

function Hud:BuildActionPanel()
  local fs = cfg.hud.fontSize or 17
  local W = TRK.W
  local H = (TRK.AROWS + 1) * ROW_H + 2 * PAD + 4
  local P = {w = W, h = H, widgets = {}, visible = false, top = true}
  self.actPanel = P
  local root = UnityEngine.GameObject.New("ActionPanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.92})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0.5, 1))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0.5, 1))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0.5, 1))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(W, H))
  local trH = self.trPanel and self.trPanel.h or 0
  P.margin = {x = 0, y = (cfg.hud.tracksY or 24) + trH + 6}
  setProp(rrt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(0, -P.margin.y))
  P.root = root
  local x0, inner = PAD, W - 2 * PAD
  local function rowY(k) return H - PAD - k * ROW_H end
  local function cellAt(name, x, y, w, h, text)
    local c = {x0 = x, y0 = y, x1 = x + w, y1 = y + h}
    c.bg = self:NewImage(root, name, x, y, w, h, CELL_OFF)
    c.label = self:NewLabel(root, name .. "T", x + 4, y, w - 8, h, fs - 3, 3, text)
    return c
  end
  P.title = self:NewLabel(root, "Title", x0, rowY(1), inner - 510, ROW_H, fs - 1, 3, "")
  local head = {cells = {}}
  for n, b in ipairs({{"all", "Menu only"}, {"clear", "Clear"}, {"page-", "< Page"}, {"page+", "Page >"}, {"close", "Close"}}) do
    local c = cellAt("ActHead" .. b[1], x0 + inner - 500 + (n - 1) * 100, rowY(1) + 2, 96, ROW_H - 4, b[2])
    c.value = b[1]
    head.cells[n] = c
  end
  table.insert(P.widgets, head)
  local grid = {cells = {}}
  local cw = inner / TRK.ACOLS
  for r = 1, TRK.AROWS do
    for col = 1, TRK.ACOLS do
      local n = (r - 1) * TRK.ACOLS + col
      local c = cellAt("Act" .. n, x0 + (col - 1) * cw, rowY(r + 1) + 2, cw - 4, ROW_H - 4, "")
      c.value = "item:" .. n
      grid.cells[n] = c
    end
  end
  P.grid = grid
  table.insert(P.widgets, grid)
  root:SetActive(false)
end

------------------------------------------------------------------------------
-- poser controller
------------------------------------------------------------------------------

local Poser = {
  enabled = false,
  states = {},          -- member key -> PoseState
  current = nil,
  selected = boneIndex["Head_J"] or cycle[1],
  space = "world",      -- gizmo + keyboard axes: "world" or "local" (bone); ; switches
  useIK = true,
  showMarkers = true,
  showGizmo = true,
  gizmoHover = nil,     -- {kind, index} of the gizmo part under the mouse
  object = nil,         -- selected scene object (light / look target) instead of a bone
  lights = {},
  pickedKey = nil,      -- character picked by clicking it (overrides the photo-mode selection)
  lastGameKey = nil,
  pendingClick = nil,   -- left press on empty space; a click if released without moving
  dormant = {},         -- member key -> true: pose dropped by an emote, not captured again yet
  dormantKey = nil,     -- the selected character, if dormant
  pendingDrag = nil,    -- {key, bone}: start dragging once the woken character is captured
  movementBlocked = false,
  hud = nil,
  drag = nil,
  lastMessage = nil, lastMessageTime = 0,
  rotating = false,
}

local function now() return (Time and Time.realtimeSinceStartup) or os.clock() end
local function dt() return (Time and (Time.unscaledDeltaTime or Time.deltaTime)) or 0.016 end

function Poser:Notify(msg)
  self.lastMessage = msg
  self.lastMessageTime = now()
  if not (self.hud and self.hud.ok) then
    pcall(Z.TipsVM.ShowTips, msg)
  end
end

local function cameraView() return Z.UIMgr:GetView("camerasys_main_pc") end

-- One way to pick who is posed: click the character. Until one is clicked
-- it's your own character (photo mode's member list doesn't pick).
local function selectedMember()
  local list = Z.DataMgr.Get("camerasys_member_data").MemberListData
  for key, data in pairs(list) do
    if data.baseData and data.baseData.isSelf then return key, data end
  end
end

local function memberName(data)
  local ok, name = pcall(function() return data.socialData.basicData.name end)
  return ok and name and tostring(name) or "?"
end

--@if RESTRICTED
-- True only for charIds that are on the local player's game friend list
-- (client-side, synchronous; no RPC). Any failure is treated as "not a friend".
function Poser:IsFriendCharId(charId)
  if type(charId) ~= "number" or charId <= 0 then return false end
  local ok, fd = pcall(function() return Z.DataMgr.Get("friend_main_data") end)
  if not ok or fd == nil then return false end
  local ok2, res = pcall(function() return fd:IsFriendByCharId(charId) end)
  return ok2 and res == true
end
--@end

-- Make sure self.current matches the photo-mode selection; drop dead states.
function Poser:SyncTarget()
  if self.combat then self.current = nil; return end  -- photo mode's Combat Mode: hands off
  local list = Z.DataMgr.Get("camerasys_member_data").MemberListData
  for key, st in pairs(self.states) do
    local data = list[key]
    if data == nil or data.baseData.model ~= st.model then
      self.states[key] = nil
      if self.current == st then self.current = nil end
    end
  end
  if not self.enabled or self.drag then return end

  local key, data = selectedMember()
  -- the character clicked last, else your own
  if self.pickedKey then
    if list[self.pickedKey] then key, data = self.pickedKey, list[self.pickedKey] else self.pickedKey = nil end
  end
  if key == nil or data.baseData.model == nil or not data.baseData.model.Loaded then return end
  --@if RESTRICTED
  -- restricted build: only the local player, game friends and characters
  -- spawned here (saved ones, NPCs, monsters) can be posed
  if not data.baseData.isSelf and not self:IsFriendCharId(key) and not (self.chars and self.chars.live[key]) then
    self.current = nil
    return
  end
  --@end
  -- after an emote reset the character plays freely until a point is clicked
  if self.dormant[key] then
    self.current = nil
    self.dormantKey = key
    return
  end
  -- a character playing a game action / clip for a track is left alone until
  -- it's recorded (taking it over would stop its animation)
  if self.bake and self.bake.key == key then
    self.current = nil
    return
  end
  self.dormantKey = nil
  local st = self.states[key]
  if st == nil then
    local ok, res = pcall(function()
      return PoseState.New(key, data.baseData.model, boneTransformManager:Get(key))
    end)
    if not ok then
      -- this runs every frame: say it once per character and reason
      local line = tostring(key) .. ": " .. tostring(res)
      if self.setupErr ~= line then
        self.setupErr = line
        plog.log("can't set up character %s", line)
        self:Notify("Can't pose this character, see " .. plog.where)
      end
      return
    end
    plog.log("posing %s", memberName(data))
    st = res
    self.states[key] = st
  end
  st.name = memberName(data)
  self.current = st
  -- posing your own character: it stays where it is (like the free-move
  -- mode's lock), until photo mode ends
  if data.baseData.isSelf and self.posOverride == nil then
    self:SetPositionOverride(true)
    if self.posOverride then plog.log("your position locked while posing") end
  end
end

function Poser:Select(i)
  if i then self.selected = i; self.object = nil end
end

function Poser:SelectObject(obj)
  self.object = obj
  self.selected = nil
end

function Poser:StepCycle(dir)
  local j = self.selected or boneIndex["Head_J"] or cycle[1]
  while bones[j].finger do j = bones[j].parent end  -- from a finger, step relative to its hand
  local pos = 1
  for k, i in ipairs(cycle) do if i == j then pos = k break end end
  if j ~= self.selected and dir < 0 then pos = pos + 1 end  -- "previous" from a finger = its hand
  pos = ((pos - 1 + dir) % #cycle) + 1
  self:Select(cycle[pos])
end

local function poseableChildren(i)
  local out = {}
  local function collect(list)
    for _, c in ipairs(list) do
      if bones[c].poseable then table.insert(out, c) else collect(bones[c].children) end
    end
  end
  collect(bones[i].children)
  return out
end

function Poser:SelectParent()
  if not self.selected then return end
  local p = bones[self.selected].pparent
  if p then self:Select(p) end
end

function Poser:SelectChild()
  if not self.selected then return end
  local c = poseableChildren(self.selected)[1]
  if c then self:Select(c) else self:Notify("No child bone") end
end

function Poser:SelectSibling()
  if not self.selected then return end
  local p = bones[self.selected].pparent
  if not p then return end
  local sibs = poseableChildren(p)
  for k, c in ipairs(sibs) do
    if c == self.selected then self:Select(sibs[k % #sibs + 1]) return end
  end
end

-- pose files
-- the mod's folder for saved files (<game>/Mod; see ext/utils/mod_root.lua)
local function luaRoot() return require('ext.utils.mod_root').Get() end

-- a file to save to / load from. Loading: the game's own file window. Saving,
-- or if that fails: the native mod's, else <mod folder>/<dir>/<name>. Saving with
-- `again` and no native window: a name is typed in the HUD (Poser._prompt),
-- then `again` runs once more and gets <mod folder>/<dir>/<typed>.<ext>
local function filePath(save, what, dir, name, filter, ext, again)
  local path = luaRoot() .. "/" .. dir
  filter = filter or "JSON|*.json|All Files|*.*"
  local function makeDir()
    pcall(function()
      tolua.getmethod(typeof('System.IO.Directory'), 'CreateDirectory', typeof('System.String')):Call(path)
    end)
  end
  local title = (save and "Save " or "Load ") .. what
  if not save then
    makeDir()
    local what2, picked = require('ext.camera.poser_files').Open(title, filter, path)
    if what2 == "picked" then return picked end
    if what2 == "cancelled" then return nil end
  end
  local fd = GetGlobal('filedialog')
  if fd ~= nil then
    local opts = {title = title, filter = filter, defaultExt = ext or "json"}
    if save then return fd.showSaveDialog(opts) end
    return fd.showLoadDialog(opts)
  end
  makeDir()
  if save and again then
    local c = Poser._chosen
    if c and c.what == what then Poser._chosen = nil; return c.path end
    Poser._prompt = {what = what, dir = path, text = (name:gsub("%.[^.]*$", "")),
      ext = "." .. (ext or name:match("%.([^.]+)$") or "json"), again = again}
    return nil
  end
  return path .. "/" .. name
end
local function posePath(save, again) return filePath(save, "pose", "poses", "pose.json", nil, nil, again) end

local function writeJson(path, data)
  local f = io.open(path, "w+b")
  if not f then return false end
  f:write(cjson.encode(data))
  f:close()
  return true
end
local function readJson(path)
  local f = io.open(path, "r+b")
  if not f then return nil, "can't read " .. tostring(path) end
  local txt = f:read("*all"); f:close()
  local ok, data = pcall(cjson.decode, txt)
  if not ok or type(data) ~= "table" then return nil, "not a valid file" end
  return data
end

------------------------------------------------------------------------------
-- scene presets: effect settings, lights, particles and furniture
------------------------------------------------------------------------------

local function v3t(v) return {x = v.x, y = v.y, z = v.z} end
local function q4t(q) return {x = q.x, y = q.y, z = q.z, w = q.w} end

function Poser:SerializeScene()
  local out = {version = 1, effects = self.fx and self.fx:Serialize() or {}, lights = {}, furniture = {}, particles = {}}
  if self.env then out.env = self.env:Serialize() end
  if self.chars then out.characters = self.chars:Serialize() end
  out.poses = self:ScenePoses()
  for _, l in ipairs(self.lights) do
    if l:Alive() then
      out.lights[#out.lights + 1] = {
        pos = v3t(l.pos), rot = q4t(l.rot), kind = l.kind, intensity = l.intensity, range = l.range,
        spotAngle = l.spotAngle, color = {l.color[1], l.color[2], l.color[3]}, colorName = l.colorName,
        colorIndex = l.colorIndex, shadows = l.shadows, style = l.style,
      }
    end
  end
  for _, p in ipairs(self.particles or {}) do
    if p:Alive() then out.particles[#out.particles + 1] = p:Serialize() end
  end
  for _, pr in ipairs(self.props or {}) do
    if pr:Alive() then
      out.furniture[#out.furniture + 1] = {id = pr.item.id, pos = v3t(pr.pos), rot = q4t(pr.rot),
        wallpaper = pr.wallpaper and pr.wallpaper.id or nil}
    end
  end
  return out
end

local function isVec(v) return type(v) == "table" and type(v.x) == "number" and type(v.y) == "number" and type(v.z) == "number" end
local function isQuat(q) return isVec(q) and type(q.w) == "number" end

function Poser:DeserializeScene(data)
  -- time of day / weather (presets from before this: back to the game's)
  if type(data.env) == "table" or self.env then self:Env():Deserialize(data.env) end
  -- effects
  self.fx = self.fx or PoserFx.New()
  if self.fx:Ensure() then self.fx:Deserialize(data.effects or {}) end
  -- lights: replace the current ones
  for _, l in ipairs(self.lights) do l:Destroy() end
  self.lights = {}
  if self.object and self.object.isLight then self.object = nil end
  for _, d in ipairs(type(data.lights) == "table" and data.lights or {}) do
    if isVec(d.pos) and isQuat(d.rot) then
      local l = PoserLight.New(d.pos, d.rot)
      local o = {
        kind = (d.kind == "spot") and "spot" or "point",
        intensity = tonumber(d.intensity) or l.intensity, range = tonumber(d.range) or l.range,
        spotAngle = tonumber(d.spotAngle) or l.spotAngle,
        color = (type(d.color) == "table" and #d.color >= 3) and d.color or l.color,
        colorName = d.colorName or "custom", colorIndex = tonumber(d.colorIndex) or 1,
        shadows = (d.shadows == "off" or d.shadows == "hard") and d.shadows or "soft",
        style = d.style == "lamp" and "lamp" or "game",
      }
      l:CopyFrom(o)
      table.insert(self.lights, l)
    end
  end
  -- particles: replace too
  self:ClearParticles()
  for _, d in ipairs(type(data.particles) == "table" and data.particles or {}) do
    if type(d) == "table" and type(d.path) == "string" and isVec(d.pos) and isQuat(d.rot) then
      local p = FXT.Particles.Spawn({name = tostring(d.name or d.path), path = d.path, particle = true}, d.pos, d.rot)
      if p then p:CopyFrom(d); table.insert(self.particles, p) end
    end
  end
  -- saved characters (presets from before this leave them alone)
  local keyMap = {}
  if type(data.characters) == "table" and (#data.characters > 0 or self.chars) then
    for _, rec in ipairs(self:Chars():Live()) do self:ForgetState(rec.key) end
    local missing
    missing, keyMap = self.chars:Deserialize(data.characters)
    keyMap = keyMap or {}
    if missing > 0 then
      plog.log("preset: %d characters couldn't be spawned", missing)
      self:Notify(missing .. " saved characters couldn't be spawned")
    end
  end
  -- furniture: replace too; items are looked up in the catalog by id
  for _, pr in ipairs(self.props or {}) do pr:Destroy() end
  self.props = {}
  if self.object and self.object.isProp then self.object = nil end
  local wanted = type(data.furniture) == "table" and data.furniture or {}
  if #wanted > 0 then
    if self.catalog == nil then self.catalog = PoserProps.LoadCatalog() or false end
    local byId = {}
    for _, c in ipairs(self.catalog and self.catalog.categories or {}) do
      for _, it in ipairs(c.items) do byId[it.id] = it end
    end
    local missing = 0
    for _, d in ipairs(wanted) do
      local item = byId[tonumber(d.id)]
      if item and isVec(d.pos) and isQuat(d.rot) then
        local pr = PoserProps.Spawn(item, d.pos, d.rot)
        if pr and tonumber(d.wallpaper) then
          if self.wallCatalog == nil then self.wallCatalog = PoserProps.LoadWallpapers() or false end
          for _, wc in ipairs(self.wallCatalog and self.wallCatalog.categories or {}) do
            for _, wi in ipairs(wc.items) do
              if wi.id == tonumber(d.wallpaper) then pr.pendingWallpaper = wi end
            end
          end
        end
        if pr then table.insert(self.props, pr) else missing = missing + 1 end
      else
        missing = missing + 1
      end
    end
    if missing > 0 then plog.log("preset: %d furniture pieces couldn't be placed", missing) end
  end
  -- poses: put on each character once it (its face, its extra bones) is ready
  self.scenePoses = nil
  local n = 0
  local members = Z.DataMgr.Get("camerasys_member_data").MemberListData
  for _, e in ipairs(type(data.poses) == "table" and data.poses or {}) do
    local key
    if type(e) == "table" and type(e.pose) == "table" then
      if e.who == "self" then
        for k, m in pairs(members) do if m.baseData and m.baseData.isSelf then key = k end end
      elseif e.who == "spawned" then key = keyMap[tonumber(e.key)]
      else key = tonumber(e.key); if key and members[key] == nil then key = nil end end
    end
    if key then
      self.scenePoses = self.scenePoses or {}
      self.scenePoses[key] = {pose = e.pose, since = now()}
      n = n + 1
    end
  end
  if n > 0 then plog.log("preset: %d poses to put back", n) end
end

function Poser:SavePreset()
  local path = filePath(true, "scene preset", "presets", "scene.json", nil, nil, function() self:SavePreset() end)
  if not path then return end
  if writeJson(path, self:SerializeScene()) then self:Notify("Preset saved: " .. path)
  else self:Notify("Can't write " .. path) end
end

function Poser:LoadPreset()
  local path = filePath(false, "scene preset", "presets", "scene.json")
  if not path then return end
  local data, err = readJson(path)
  if not data then self:Notify(err); return end
  local ok, perr = pcall(self.DeserializeScene, self, data)
  if not ok then plog.log("preset load failed: %s", tostring(perr)); self:Notify("Preset load failed, see " .. plog.where); return end
  self:Notify("Preset loaded")
end

function Poser:SavePose()
  local st = self.current
  if not (st and st.ready) then return end
  local path = posePath(true, function() self:SavePose() end)
  if not path then return end
  local f = io.open(path, "w+b")
  if not f then self:Notify("Can't write " .. path) return end
  local data = st:Serialize()
  -- posed extra bones (hair, outfit) by name
  if st.xb and st.xb.status == "ready" and st.xb:Count() > 0 then data.extra = st.xb:Snapshot() end
  f:write(cjson.encode(data))
  f:close()
  self:Notify("Pose saved: " .. path)
end

function Poser:LoadPose()
  local st = self.current
  if not (st and st.ready) then return end
  local path = posePath(false)
  if not path then return end
  local f = io.open(path, "r+b")
  if not f then self:Notify("Can't read " .. path) return end
  local s = f:read("*all"); f:close()
  local ok, data = pcall(cjson.decode, s)
  if not ok or type(data) ~= "table" then self:Notify("Not a pose file") return end
  st:PushUndo()
  st:Deserialize(data)
  -- extra bones: switched on for this (found first, then set)
  if type(data.extra) == "table" and next(data.extra) then
    local xb = self:ExtraFor(st, true)
    if xb then
      if xb.status == "ready" then xb:SetFromKey(data.extra, true) else st.xbPending = data.extra end
    end
  elseif st.xb and st.xb.status == "ready" then
    st.xb:SetFromKey({}, true)
  end
  self:Notify("Pose loaded")
end

------------------------------------------------------------------------------
-- character movement is blocked while the poser is on
------------------------------------------------------------------------------

-- own ignore source, so the free camera / custom move (EPayWebView) don't undo it
local MOVE_MASKS = {"Move", "Rush", "ClimbRush", "Jump"}
function Poser:SetMovementBlocked(blocked)
  if self.movementBlocked == blocked then return end
  self.movementBlocked = blocked
  for _, name in ipairs(MOVE_MASKS) do
    pcall(function()
      Z.IgnoreMgr:SetInputIgnore(Panda.ZGame.EInputMask[name], blocked, Panda.ZGame.EIgnoreMaskSource.EGm)
    end)
  end
  -- the mod's WASD character mover (clicking a member's head icon); its raw
  -- Q/E/Z/X/Backspace keys also clash with the poser. Head/eyes look-target
  -- mode is left running: the poser edits that target.
  if blocked and playerCustomMove and playerCustomMove.mode == nil
      and playerCustomMove.inputBlockHelper and playerCustomMove.inputBlockHelper.blocked then
    -- keep its position override, or the moved character snaps back
    local saved = playerCustomMove.savedBelongFlags
    if saved ~= nil and self.posOverride == nil then
      self:TakePositionOverride(saved)
      playerCustomMove.savedBelongFlags = nil
    end
    pcall(playerCustomMove.Stop, playerCustomMove)
    plog.log("stopped character move mode while posing (position override kept)")
  end
end

-- Position override: the game keeps putting your character's model back where
-- the character really is (MoveModuleComp.modelSyncType_). While it's 0 the
-- model stays where the poser / a replay puts it - the same switch the
-- character mover (player_custom_move) uses. Given back when photo mode ends.
local posSync
local function positionSync()
  if posSync == nil then
    local ok, r = pcall(function()
      return {
        getMove = tolua.getmethod(typeof('Panda.ZGame.ZEntity'), 'get_MoveModuleComp'),
        field = R.GetNonPublicField(typeof('Panda.ZGame.MoveModuleComp'), 'modelSyncType_'),
        none = System.Enum.ToObject(typeof('Panda.ZGame.EModelBelongFlags'), 0),
      }
    end)
    if not ok then plog.log("position override unavailable: %s", tostring(r)) end
    posSync = ok and r or false
  end
  return posSync or nil
end

-- saved: the game's original value, when someone else already turned it off
function Poser:TakePositionOverride(saved)
  local ps = positionSync()
  if not ps then return end
  local ok, err = pcall(function()
    local comp = ps.getMove:Call(Z.EntityMgr.PlayerEnt)
    if saved == nil then saved = ps.field:GetValue(comp) end
    ps.field:SetValue(comp, ps.none)
    self.posOverride = {comp = comp, saved = saved}
  end)
  if not ok then plog.log("position override: %s", tostring(err)) end
end

function Poser:SetPositionOverride(on)
  if on then
    if self.posOverride ~= nil then return end
    -- the character mover has it already: leave it to the mover
    if playerCustomMove and playerCustomMove.savedBelongFlags ~= nil then return end
    self:TakePositionOverride(nil)
    if self.posOverride then plog.log("position override on (timeline moves your character)") end
  elseif self.posOverride then
    local po = self.posOverride
    self.posOverride = nil
    local ps = positionSync()
    if ps then pcall(function() ps.field:SetValue(po.comp, po.saved) end) end
    plog.log("position override off")
  end
end

------------------------------------------------------------------------------
-- emotes: picking one or seeking the action slider drops the custom pose
------------------------------------------------------------------------------

local function memberList()
  local ok, list = pcall(function() return Z.DataMgr.Get("camerasys_member_data").MemberListData end)
  return ok and list or {}
end

-- model nil = the player's own character
function Poser:OnAnimChange(model, replay, why)
  local list = memberList()
  for key, st in pairs(self.states) do
    local data = list[key]
    local isSelf = data and data.baseData and data.baseData.isSelf
    if (model ~= nil and st.model == model) or (model == nil and isSelf) then
      if self.drag then self:EndDrag() end
      st:Release(not replay)
      self.states[key] = nil
      if self.current == st then self.current = nil end
      self.dormant[key] = true
      plog.log("pose of %s reset (%s)", tostring(st.name), why)
      self:Notify("Custom pose reset (" .. why .. "): click a point to pose again")
    end
  end
end

-- live joint positions of a character without a pose state (dormant)
function Poser:LiveBonePositions(key)
  local ok, bt = pcall(function() return boneTransformManager:Get(key) end)
  if not ok or not bt then return nil end
  local wp = {}
  for i = 1, #bones do
    local binder = bt.binders[i]
    if binder and Binder_get_IsBound:Invoke(binder, emptyArray) then
      wp[i] = vec(Binder_get_Position:Invoke(binder, emptyArray))
    end
  end
  return wp
end

-- clicking a point of a dormant character: capture it now, then drag
function Poser:Wake(bone)
  local key = self.dormantKey
  if not key then return end
  self.dormant[key] = nil
  self.dormantKey = nil
  self:Select(bone)
  self.pendingDrag = {key = key, bone = bone}
  self:SyncTarget()
end

------------------------------------------------------------------------------
-- motion recording (F9, also outside photo mode) and the timeline
------------------------------------------------------------------------------

local SPEEDS = {0.25, 0.5, 1, 2}

function Poser:Timeline()
  self.tl = self.tl or {t = 0, playing = false, speed = 1, keys = {}, applyChar = true, applyCam = true, applyFx = true, fps = CamKeys.FPS, speedKeys = {}, tracks = {}}
  self.tl.fps = self.tl.fps or CamKeys.FPS
  self.tl.speedKeys = self.tl.speedKeys or {}
  self.tl.tracks = self.tl.tracks or {}
  self.takes = self.takes or {}
  return self.tl
end

function Poser:FxRecorder()
  if not self.fxrec then
    local rc = cfg.record or {}
    self.fxrec = PoserFxRec.New({radius = rc.effectRadius, maxTemplates = rc.maxEffects, copyTextures = rc.effectTextures})
  end
  return self.fxrec
end

function Poser:Recorder()
  if not self.rec then
    local names, parents = {}, {}
    for i, b in ipairs(bones) do names[i] = b.name; parents[i] = b.parent end
    local posBones = {}
    for _, i in ipairs({ROOT, HIP}) do if i then posBones[#posBones + 1] = i end end
    local io = {
      bound = function(b) return Binder_get_IsBound:Invoke(b, emptyArray) end,
      pos = function(b) return vec(Binder_get_Position:Invoke(b, emptyArray)) end,
      rot = function(b) return quat(Binder_get_Rotation:Invoke(b, emptyArray)) end,
      scale = function(b) return vec(Binder_get_Scale:Invoke(b, emptyArray)) end,
    }
    local rc = cfg.record or {}
    self.rec = PoserRec.New(names, parents, posBones, io, {fps = rc.fps, maxSeconds = rc.maxSeconds, smooth = rc.smooth})
  end
  return self.rec
end

-- the mobs near you, recorded along (record.mobs = false: not)
function Poser:MobRecorder()
  if not self.mobrec then
    local rc = cfg.record or {}
    self.mobrec = require('ext.camera.poser_mobs').New({radius = rc.mobRadius, max = rc.maxMobs, log = plog.log})
  end
  return self.mobrec
end
function Poser:RecordMobs()
  return cfg.record == nil or cfg.record.mobs ~= false
end

-- a new recorder / effects recorder of its own (for recording actions)
function Poser:NewRecorder()
  local keep = self.rec
  self.rec = nil
  local r = self:Recorder()
  self.rec = keep
  return r
end
function Poser:NewFxRecorder()
  local keep = self.fxrec
  self.fxrec = nil
  local r = self:FxRecorder()
  self.fxrec = keep
  return r
end

local function selfMemberKey()
  for key, data in pairs(memberList()) do
    if data.baseData and data.baseData.isSelf then return key, data end
  end
end

local function modelUid(model)
  local ok, uid = pcall(getModelEcsUID, model)
  return ok and uid or nil
end

-- what to record: your photo-mode character, or your character in the world
-- (also in photo mode's Combat Mode, where you fight with the real one)
function Poser:RecordSource()
  if cameraView() and not self:InCombatTab() then
    local key, data = selfMemberKey()
    if key and data.baseData.model then
      local ok, bt = pcall(function() return boneTransformManager:Get(key) end)
      if ok and bt then return {model = data.baseData.model, binders = bt.binders, photo = true, uid = modelUid(data.baseData.model)} end
    end
  end
  local ok, model = pcall(function() return Z.EntityMgr.PlayerEnt.Model end)
  if not ok or model == nil then return nil end
  if not (self.recBT and self.recBT.model == model and self.recBT.uid == modelUid(model)) then
    local bok, bt = pcall(BoneTransform.New, model)
    if not bok then plog.log("recorder: can't bind your character: %s", tostring(bt)); return nil end
    self.recBT = bt
    bt.uid = modelUid(model)
  end
  return {model = model, binders = self.recBT.binders, uid = modelUid(model)}
end

-- your character's track (the selected one if it's yours); made if missing
function Poser:SelfTrack(make)
  local tl = self:Timeline()
  local sel = tl.selTrack and tl.tracks[tl.selTrack]
  if sel and sel.who and sel.who.self then return sel, tl.selTrack end
  for i, tr in ipairs(tl.tracks) do
    if tr.who and tr.who.self then return tr, i end
  end
  if not make then return nil end
  local key = selfMemberKey()
  local tr = Tracks.NewTrack({name = "You", who = {self = true, key = key}, start = self.recStartScene or 0})
  table.insert(tl.tracks, tr)
  return tr, #tl.tracks
end

-- a finished recording becomes a take, added as a clip at the end of your
-- character's track (it plays where it was recorded; Join stitches it on)
function Poser:FinishTake()
  local rec, fx = self.rec, self.fxrec
  if not (rec and #rec.frames > 0) then return nil end
  local tl = self:Timeline()
  local mobs = self.mobrec
  if mobs and (mobs.recording or mobs:Count() == 0) then mobs = nil end
  self.takes[#self.takes + 1] = {rec = rec, fx = fx, mobs = mobs, name = "Take " .. (#self.takes + 1)}
  local track, idx = self:SelfTrack(true)
  table.insert(track.clips, Tracks.NewClip(#self.takes))
  tl.selTrack = idx
  self.trPage = math.floor((idx - 1) / TRK.ROWS)
  self.rec, self.fxrec, self.mobrec = nil, nil, nil  -- the next recording starts fresh
  self.recStartScene = nil
  return track
end

function Poser:ToggleRecording()
  local rec = self:Recorder()
  if rec.recording then
    rec:Stop()
    if cfg.record == nil or cfg.record.effects ~= false then self:FxRecorder():End() end
    if self.mobrec then self.mobrec:End() end
    local msg = string.format("Recording stopped: %.1f s, %d frames", rec:Duration(), #rec.frames)
    local nm = self.mobrec and self.mobrec:Count() or 0
    if nm > 0 then msg = msg .. string.format(", %d mob%s", nm, nm == 1 and "" or "s") end
    if #rec.frames > 2 and (rec.static or 0) >= #rec.frames - 2 then
      msg = msg .. " - nothing moved (wrong character recorded?)"
      plog.log("recorder: every frame was the same; source %s", rec.wasPhoto and "photo-mode character" or "your real character")
    end
    plog.log("recorder: %s (skipped %d, unchanged %d, rebinds %d)", msg, rec.skipped or 0, rec.static or 0, rec.rebinds or 0)
    if rec.lastError then plog.log("recorder: last error: %s", tostring(rec.lastError)) end
    local track = self:FinishTake()
    if track then msg = msg .. string.format(" -> clip %d of %s", #track.clips, track.name or "your track") end
    self:Timeline().playing = false
    plog.tip(msg)
    self:Notify(msg)
    return
  end
  local src = self:RecordSource()
  if not src then plog.tip("Recording: no character to record"); return end
  -- record along: with the timeline open, the playhead goes to the end of
  -- your track (where the new clip will go) and the other tracks play while
  -- you record
  local tl = self:Timeline()
  self.recStartScene = 0
  if self.showTimeline then
    local mine = self:SelfTrack(false)
    local stop = mine and select(2, Tracks.Span(mine, self:Layout(mine)))
    if stop then
      tl.t = TimeWarp.TimeFor(tl.speedKeys, stop)
    else
      self.recStartScene = self:RecTime(tl.t)
    end
    if #tl.tracks > 0 then tl.playing = true end
  end
  -- a recording that isn't a take yet (loaded from an older file) keeps its
  -- place as a take before the new one starts
  if #rec.frames > 0 then
    local keep = self.recStartScene
    self.recStartScene = 0
    self:FinishTake()
    self.recStartScene = keep
    rec = self:Recorder()
  end
  rec:Start(src, now())
  rec.wasPhoto = src.photo
  if cfg.record == nil or cfg.record.effects ~= false then self:FxRecorder():Begin() end
  if self:RecordMobs() then
    local ok, err = pcall(function() self:MobRecorder():Begin() end)
    if not ok then plog.log("recorder: mobs: %s", tostring(err)) end
  end
  plog.log("recorder: started (%s)", src.photo and "photo-mode character" or (cameraView() and "your character (Combat Mode)" or "world"))
  local msg = string.format("Recording... press %s again to stop", keyLabel("record"))
  plog.tip(msg)
  self:Notify(msg)
end

function Poser:TickRecorder()
  local rec = self.rec
  if not (rec and rec.recording) then return end
  -- skills/stances can swap or rebuild the character's model: follow it
  local t = now()
  if not self.recCheckAt or t >= self.recCheckAt then
    self.recCheckAt = t + 0.5
    local cur = rec.source
    if cur and not cur.photo then
      local ok, model = pcall(function() return Z.EntityMgr.PlayerEnt.Model end)
      if ok and model ~= nil and (model ~= cur.model or modelUid(model) ~= cur.uid) then
        local src = self:RecordSource()
        if src then
          rec:SetSource(src)
          plog.log("recorder: character model changed while recording, rebound (uid %s -> %s)", tostring(cur.uid), tostring(src.uid))
        end
      end
    end
  end
  local before = #rec.frames
  local running = rec:Tick(now())
  if #rec.frames > before and cfg.weaponsFollow ~= false then self:RecordWeapons(rec, rec.frames[#rec.frames]) end
  local fxr = self.fxrec
  if fxr and fxr.recording and #rec.frames > before then
    local f = rec.frames[#rec.frames]
    local center = f.gp or {x = 0, y = 0, z = 0}
    fxr:Sample(f.t, center)
  end
  local mr = self.mobrec
  if mr and mr.recording and #rec.frames > before then
    local f = rec.frames[#rec.frames]
    local ok, err = pcall(mr.Sample, mr, f.t, f.gp or {x = 0, y = 0, z = 0})
    if not ok and not self.mobErr then self.mobErr = true; plog.log("recorder: mobs: %s", tostring(err)) end
  end
  if not running then
    if fxr and fxr.recording then fxr:End() end
    if mr and mr.recording then mr:End() end
    self:FinishTake()
    self:Timeline().playing = false
    local msg = string.format("Recording stopped at the %d s limit", math.floor(rec.maxSeconds))
    plog.tip(msg)
    self:Notify(msg)
  end
end

-- weapons in the newest recorded frame: which bone each hangs from, where it
-- is relative to it and whether it's shown (replays put them back there)
function Poser:RecordWeapons(rec, frame)
  local src = rec.source
  local io = weaponIO()
  if not (src and src.model and io) then return end
  local binders = src.binders
  local function world(name)
    local i = boneIndex[name]
    local b = i and binders[i]
    if not (b and Binder_get_IsBound:Invoke(b, emptyArray)) then return nil end
    return {pos = vec(Binder_get_Position:Invoke(b, emptyArray)), rot = Q.norm(quat(Binder_get_Rotation:Invoke(b, emptyArray)))}
  end
  local ok, snap = pcall(PoserWeapons.Snapshot, io, src.model, world)
  if not ok then
    if not self.recWeaponErr then self.recWeaponErr = true; plog.log("recorder: weapons: %s", tostring(snap)) end
    return
  end
  rec.hasWeapons = true
  frame.wpn = snap or {}
  if snap and not self.recWeaponLogged then
    self.recWeaponLogged = true
    for _, w in ipairs(snap) do plog.log("recorder: weapon %s on %s (bone %s, shown %s)", w.slot, w.mount, w.bone, tostring(w.shown)) end
  end
end

function Poser:TimelineLength()
  local tl = self:Timeline()
  local L = 5
  for _, tr in ipairs(self:PlayTracks()) do
    local _, stop = Tracks.Span(tr, self:Layout(tr))
    if stop then L = math.max(L, TimeWarp.TimeFor(tl.speedKeys, stop)) end
  end
  local sk = tl.speedKeys
  if #sk > 0 then L = math.max(L, TimeWarp.TimeFor(sk, sk[#sk].r)) end
  if #tl.keys > 0 then L = math.max(L, tl.keys[#tl.keys].t) end
  if tl.audio and self.audio and self.audio.wav then L = math.max(L, (tl.audio.start or 0) + self.audio:Duration()) end
  return L
end

-- the tracks the timeline plays. Without any (a recording made before tracks,
-- or tests), the last recording plays on your character.
function Poser:PlayTracks()
  local tl = self:Timeline()
  if #tl.tracks > 0 then return tl.tracks end
  if self.rec and #self.rec.frames > 0 and not self.rec.recording then
    self.implicitTrack = self.implicitTrack or Tracks.NewTrack({who = {self = true}, name = "Recording", clips = {Tracks.NewClip(0)}})
    return {self.implicitTrack}
  end
  return {}
end

-- take number -> {rec, fx}; 0 is the recording that isn't a take yet
function Poser:TakeObj(i)
  if i == 0 then return self.rec and {rec = self.rec, fx = self.fxrec, mobs = self.mobrec} or nil end
  return self.takes[i]
end

-- where each clip of a track plays (scene times and placements)
function Poser:Layout(track)
  local function dur(i)
    local t = self:TakeObj(i)
    return t and t.rec:Duration() or 0
  end
  local function sample(i, t)
    local take = self:TakeObj(i)
    return take and #take.rec.frames > 0 and take.rec:Sample(t) or nil
  end
  return Tracks.Chain(track, Tracks.Layout(track, dur), sample)
end

-- the character a track plays on (member key), if it's here
function Poser:WhoKey(who)
  if type(who) ~= "table" then return nil end
  if who.self then return (selfMemberKey()) end
  if who.key ~= nil and memberList()[who.key] then return who.key end
  return nil
end

-- pose state for a character, made without selecting it
function Poser:StateFor(key)
  if key == nil or self.combat then return nil end
  local st = self.states[key]
  if st then return st end
  local data = memberList()[key]
  if not (data and data.baseData and data.baseData.model and data.baseData.model.Loaded) then return nil end
  self.dormant[key] = nil
  local ok, res = pcall(function() return PoseState.New(key, data.baseData.model, boneTransformManager:Get(key)) end)
  if not ok then plog.log("can't set up character %s: %s", tostring(key), tostring(res)); return nil end
  res.name = memberName(data)
  self.states[key] = res
  plog.log("timeline: posing %s for a track", res.name)
  return res
end

-- write a pose into a character: rot/lp by bone index, placement, weapons
local function setStatePose(st, rot, lp, gp, gr, wpn)
  for i, q in pairs(rot) do st.rot[i] = q end
  st.qcache = {}
  st.edited = true
  st.helpersDirty = false  -- the recorded helper bones are the game's own
  for i, p in pairs(lp) do
    if st.pos[i] then
      local sc = st.parentScale[i] or {x = 1, y = 1, z = 1}
      st.pos[i] = {x = p.x, y = p.y, z = p.z}
      st.offset[i] = {x = p.x * sc.x, y = p.y * sc.y, z = p.z * sc.z}
      st.pcache[i] = nil
    end
  end
  if gp then pcall(st.SetGoPos, st, gp) end
  if gr then pcall(st.SetGoRot, st, gr) end
  st.weaponReplay = wpn  -- nil: no weapon data, weapons just follow the pose
end

-- what a track shows at scene time r: the clip under it, else its pose keys,
-- else the nearest clip's first/last frame. Returns kind, data
function Poser:TrackPoseAt(track, r, layout)
  layout = layout or self:Layout(track)
  local e, tt, inside = Tracks.Locate(layout, r)
  if (not inside) and #track.keys > 0 then return "pose", Tracks.PoseSample(track.keys, r) end
  if e then
    local take = self:TakeObj(e.clip.take)
    if take and #take.rec.frames > 0 then
      local f = take.rec:Sample(tt)
      if f then return "clip", f, e, tt, inside end
    end
  end
  if #track.keys > 0 then return "pose", Tracks.PoseSample(track.keys, r) end
  return nil
end

-- a clip's frame at take time tt, bones by name, placed where the clip plays
function Poser:ClipPoseAt(e, tt)
  local take = self:TakeObj(e.clip.take)
  if not (take and #take.rec.frames > 0) then return nil end
  local f = take.rec:Sample(tt)
  if not f then return nil end
  local gp, gr = f.gp, f.gr
  if e.place and gp then gp, gr = Tracks.Place(e.place, gp, gr) end
  local pose = {rot = {}, lp = {}, gp = gp, gr = gr, wpn = f.wpn}
  for i, q in pairs(f.rot) do local b = bones[i]; if b then pose.rot[b.name] = q end end
  for i, v in pairs(f.lp or {}) do local b = bones[i]; if b then pose.lp[b.name] = v end end
  return pose
end

-- what a track shows at scene time r under its layers (bones by name, a copy):
-- the clip (crossfading from the one before), else its pose keys
function Poser:TrackBaseAt(track, r, layout)
  layout = layout or self:Layout(track)
  local e, tt, inside = Tracks.Locate(layout, r)
  if (not inside) and #track.keys > 0 then return Tracks.CopyPose(Tracks.PoseSample(track.keys, r)) end
  if e then
    local pose = self:ClipPoseAt(e, tt)
    if pose then
      local u = inside and Tracks.BlendAt(layout, e, r)
      if u then
        local p = layout[e.i - 1]
        local ptake = self:TakeObj(p.clip.take)
        local pt = math.min(p.b + (r - e.s0), ptake and ptake.rec:Duration() or p.b)
        local from = self:ClipPoseAt(p, pt)
        if from then pose = Tracks.Blend(from, pose, u) end
      end
      return Tracks.CopyPose(pose)
    end
  end
  if #track.keys > 0 then return Tracks.CopyPose(Tracks.PoseSample(track.keys, r)) end
  return nil
end

-- with its layers on (upto: just the first upto of them)
function Poser:TrackPoseNamed(track, r, upto, layout)
  local pose = self:TrackBaseAt(track, r, layout)
  if not pose then return nil end
  for li, L in ipairs(track.layers or {}) do
    if upto and li > upto then break end
    Tracks.ApplyLayer(pose, L, r)
  end
  return pose
end

-- put a track's character in its pose at scene time r
function Poser:ApplyTrack(track, r)
  if track.mute then return end
  local key = self:WhoKey(track.who)
  if key == nil then return end
  -- recording along: your live character isn't driven; nor one playing an action
  if self.rec and self.rec.recording and track.who and track.who.self then return end
  if self.bake and self.bake.key == key then return end
  local st = self:StateFor(key)
  if not (st and st.ready) then return end  -- captured next frame
  local d = self:TrackPoseNamed(track, r)
  if not d then return end
  local rot, lp = {}, {}
  local frot, fpos
  for name, q in pairs(d.rot) do
    local i = boneIndex[name]
    if i then rot[i] = q else frot = frot or {}; frot[name] = q end
  end
  for name, v in pairs(d.lp or {}) do
    local i = boneIndex[name]
    if i then lp[i] = v else fpos = fpos or {}; fpos[name] = v end
  end
  setStatePose(st, rot, lp, d.gp, d.gr, d.wpn)
  -- keyed face bones: the face is found first (a frame or two) if needed
  if frot then
    local face = self:FaceFor(st)
    if face and face.status == "ready" then face:SetFromKey(frot, fpos) end
    -- names the face doesn't have: extra bones (switched on for this)
    local rest
    for n, q in pairs(frot) do
      if not (face and face.base and face.base[n]) then rest = rest or {}; rest[n] = q end
    end
    if rest and (face == nil or face.status == "ready" or face.status == "failed") then
      local xb = self:ExtraFor(st, true)
      if xb and xb.status == "ready" then xb:SetFromKey(rest) elseif xb then st.xbPending = rest end
    end
  end
end

-- the current pose of a character, as a pose key (bones by name)
function Poser:CapturePose(st)
  local pose = {rot = {}, lp = {}}
  for i = 2, #bones do
    local q = st.rot[i]
    if q then pose.rot[bones[i].name] = {x = q.x, y = q.y, z = q.z, w = q.w} end
  end
  for i, p in pairs(st.pos) do pose.lp[bones[i].name] = {x = p.x, y = p.y, z = p.z} end
  pose.gp, pose.gr = st:GetGoPos(), st:GetGoRot()
  -- a held face goes in too (face bones by name, as shown with its sliders)
  local face = st.face
  if face and face.status == "ready" and face.held then
    local frot, fpos = face:Snapshot()
    for n, q in pairs(frot) do pose.rot[n] = q end
    for n, v in pairs(fpos) do pose.lp[n] = v end
  end
  -- posed extra bones too (by name)
  if st.xb and st.xb.status == "ready" then
    for n, q in pairs(st.xb:Snapshot()) do pose.rot[n] = q end
  end
  return pose
end

-- scene files: every posed character's pose (bones by name, placement)
function Poser:ScenePoses()
  local out = {}
  local live = self.chars and self.chars.live or {}
  for key, st in pairs(self.states) do
    local d = memberList()[key]
    if st.ready and d and d.baseData then
      local ok, pose = pcall(self.CapturePose, self, st)
      if ok then
        local who = d.baseData.isSelf and "self" or (live[key] and "spawned" or "player")
        out[#out + 1] = {who = who, key = key, name = memberName(d), pose = pose}
      else plog.log("scene: pose of %s: %s", tostring(key), tostring(pose)) end
    end
  end
  return out
end

-- one pose from a scene file: true once it's all on (or given up)
function Poser:PutScenePose(key, e)
  local st = self:StateFor(key)
  if not (st and st.ready) then return now() - e.since > 60 end
  local d = e.pose
  if not e.joints then
    e.joints = true
    local rot, lp, gp, gr = {}, {}, nil, nil
    e.frot, e.fpos = nil, nil
    for name, q in pairs(type(d.rot) == "table" and d.rot or {}) do
      local i = boneIndex[name]
      if isQuat(q) then
        if i then rot[i] = Q.norm(q) else e.frot = e.frot or {}; e.frot[name] = Q.norm(q) end
      end
    end
    for name, v in pairs(type(d.lp) == "table" and d.lp or {}) do
      local i = boneIndex[name]
      if isVec(v) then
        if i then lp[i] = v else e.fpos = e.fpos or {}; e.fpos[name] = v end
      end
    end
    if isVec(d.gp) then gp = d.gp end
    if isQuat(d.gr) then gr = d.gr end
    setStatePose(st, rot, lp, gp, gr, nil)
    st.helpersDirty = true
  end
  if not e.frot then return true end
  -- face bones once the face is found; the other names are extra bones
  local face = not st.generic and self:FaceFor(st) or nil
  if face and face.status ~= "ready" and face.status ~= "failed" and now() - e.since < 60 then return false end
  if face and face.status == "ready" then pcall(face.SetFromKey, face, e.frot, e.fpos) end
  local rest
  for n, q in pairs(e.frot) do
    if not (face and face.status == "ready" and face.base and face.base[n]) then rest = rest or {}; rest[n] = q end
  end
  if rest then
    local xb = self:ExtraFor(st, true)
    if xb and xb.status == "ready" then xb:SetFromKey(rest) elseif xb then st.xbPending = rest end
  end
  return true
end

function Poser:TickScenePoses()
  for key, e in pairs(self.scenePoses) do
    local ok, done = pcall(self.PutScenePose, self, key, e)
    if not ok then plog.log("scene: pose of %s: %s", tostring(key), tostring(done)) end
    if not ok or done then self.scenePoses[key] = nil end
  end
  if next(self.scenePoses) == nil then self.scenePoses = nil end
end

-- older entry point (one recording on your character)
function Poser:ApplyRecording(r)
  for _, tr in ipairs(self:PlayTracks()) do self:ApplyTrack(tr, r) end
end

-- camera dolly: MMD-style orbit keys (target, distance, angles, FOV) with a
-- timing curve per channel; the math is in poser_camkeys.lua

local function freeCam()
  local ok, fc = pcall(require, 'ext.camera.free_camera')
  return ok and fc or nil
end

local function isSelfKey(key)
  local data = memberList()[key]
  return data and data.baseData and data.baseData.isSelf or false
end

-- world position of a followed point: {key = member key, self = true for
-- your own character (saved timelines find it again), bone = bone name}
function Poser:FollowPos(follow)
  if type(follow) ~= "table" then return nil end
  local i = boneIndex[follow.bone]
  if not i then return nil end
  local key = follow.key
  if follow.self then key = selfMemberKey() or key end
  if key == nil then return nil end
  local st = self.states[key]
  if st and st.ready then
    local ok, _, wp = pcall(st.FK, st)
    if ok and wp and wp[i] then return wp[i] end
  end
  local wp = self:LiveBonePositions(key)
  return wp and wp[i] or nil
end

function Poser:CamOpts()
  local memo = {}
  return {fps = self:Timeline().fps, resolve = function(f)
    local id = (f.self and "self" or tostring(f.key)) .. ":" .. tostring(f.bone)
    if memo[id] == nil then memo[id] = self:FollowPos(f) or false end
    return memo[id] or nil
  end}
end

-- index of the key whose segment contains t
function Poser:SegmentAt(t)
  return CamKeys.SegmentAt(self:Timeline().keys, t)
end

-- {pos, ang = euler {x pitch, y yaw, z tilt}, fov, target, dist, seg}
function Poser:SampleCamera(t)
  return CamKeys.Sample(self:Timeline().keys, t, self:CamOpts())
end

function Poser:ApplyCameraKeys(t)
  local s = self:SampleCamera(t)
  if not s then return end
  local fc = freeCam()
  if not fc then return end
  local aok, err = pcall(function()
    if not fc.active then fc:EnableFreeCam() end
    fc.pos = Vector3.New(s.pos.x, s.pos.y, s.pos.z)
    fc.rot = Vector3.New(s.ang.x, s.ang.y, s.ang.z)
    if s.fov then fc.fov = s.fov end
    fc:CommitPos()
  end)
  if not aok and not self.camErrLogged then self.camErrLogged = true; plog.log("dolly: %s", tostring(err)) end
end

-- Slow motion: speed keys (poser_timewarp.lua) ramp how fast the recording
-- (character, weapons, effects) plays along the timeline; camera keys stay in
-- timeline time, so the camera can sweep at full speed around a slowed moment.
local SLOWMOS = {1, 0.5, 0.25, 0.1}
function Poser:RecTime(t) return TimeWarp.RecTime(self:Timeline().speedKeys, t) end

-- set the speed key at the moment of the recording under the playhead (adds
-- one). Keys are pinned to that moment; the playhead moves with it, since the
-- speeds before it decide where it lands on the timeline.
function Poser:SetSpeedKey(speed)
  local tl = self:Timeline()
  local _, k = self:SpeedKeyAt(tl.t)
  local r = k and k.r or self:RecTime(tl.t)
  TimeWarp.Set(tl.speedKeys, r, speed)
  self:SeekTimeline(TimeWarp.TimeFor(tl.speedKeys, r))
  self:Notify(string.format("Speed key at %.2f s of the recording: %g%% (%d speed keys)", r, speed * 100, #tl.speedKeys))
end

-- speed under the playhead
function Poser:SpeedNow()
  local tl = self:Timeline()
  return TimeWarp.Speed(tl.speedKeys, self:RecTime(tl.t))
end

function Poser:SpeedKeyAt(t)
  local tl = self:Timeline()
  local i = TimeWarp.KeyNear(tl.speedKeys, t, 0.5 / tl.fps)
  return i, i and tl.speedKeys[i]
end

-- a replay moves your character and the camera: the position override keeps
-- the game from snapping the character back, the free camera from pulling the
-- view back to the game's
function Poser:PrepareTimeline()
  local tl = self:Timeline()
  if tl.applyChar then
    for _, tr in ipairs(self:PlayTracks()) do
      if not tr.mute and tr.who and tr.who.self and (#tr.keys > 0 or #tr.clips > 0)
          and not (self.rec and self.rec.recording) then
        self:SetPositionOverride(true)
        break
      end
    end
  end
  local fc = freeCam()
  if fc and not fc.active and (tl.applyCam or tl.applyChar) then
    local ok, err = pcall(fc.EnableFreeCam, fc)
    if not ok and not self.fcErrLogged then self.fcErrLogged = true; plog.log("timeline: free camera: %s", tostring(err)) end
  end
end

function Poser:ApplyTimeline(t)
  local tl = self:Timeline()
  if self.combat then return end
  self:PrepareTimeline()
  local rt = self:RecTime(t)
  local recording = self.rec and self.rec.recording
  local tracks = self:PlayTracks()
  if tl.applyChar then
    for _, tr in ipairs(tracks) do self:ApplyTrack(tr, rt) end
  end
  if tl.applyCam and not recording then self:ApplyCameraKeys(t) end
  -- keyed time of day / weather (with the Effects toggle)
  if tl.applyFx and self.env then self.env:Sample(t) end
  -- each take's effects, from the clip playing it (moved with that clip)
  local active = {}
  if tl.applyFx then
    for _, tr in ipairs(tracks) do
      if not tr.mute then
        local e, tt, inside = Tracks.Locate(self:Layout(tr), rt)
        local take = e and inside and self:TakeObj(e.clip.take)
        if take and take.fx and not active[take.fx] then active[take.fx] = {tt = tt, place = e.place} end
      end
    end
  end
  local function show(fx)
    if not fx or fx == (recording and self.fxrec or false) then return end
    local a = active[fx]
    if a then
      local place = a.place and function(p, q) return Tracks.Place(a.place, p, q) end or nil
      fx:Apply(a.tt, tl.playing, place)
    else
      fx:Hide()
    end
  end
  for _, take in ipairs(self.takes) do show(take.fx) end
  if #tl.tracks == 0 then show(self.fxrec) end
  -- each take's mobs, with the characters (moved with the clip playing it)
  local mobsOn = {}
  if tl.applyChar then
    for _, tr in ipairs(tracks) do
      if not tr.mute then
        local e, tt, inside = Tracks.Locate(self:Layout(tr), rt)
        local take = e and inside and self:TakeObj(e.clip.take)
        if take and take.mobs and not mobsOn[take.mobs] then mobsOn[take.mobs] = {tt = tt, place = e.place} end
      end
    end
  end
  local function showMobs(m)
    if not m or m.recording then return end
    local a = mobsOn[m]
    if a then
      local place = a.place and function(p, q) return Tracks.Place(a.place, p, q) end or nil
      m:Apply(a.tt, tl.playing, place)
    else
      m:Hide()
    end
  end
  for _, take in ipairs(self.takes) do showMobs(take.mobs) end
  if #tl.tracks == 0 then showMobs(self.mobrec) end
end

-- recorded mobs' copies go back to the game (leaving photo mode etc.)
function Poser:ReleaseMobs()
  for _, take in ipairs(self.takes or {}) do if take.mobs then pcall(take.mobs.Release, take.mobs) end end
  if self.mobrec and not self.mobrec.recording then pcall(self.mobrec.Release, self.mobrec) end
end

function Poser:SeekTimeline(t)
  local tl = self:Timeline()
  tl.t = math.max(0, math.min(self:TimelineLength(), t))
  self:ApplyTimeline(tl.t)
end

function Poser:TickTimeline()
  local tl = self.tl
  if not (tl and tl.playing) then return end
  tl.t = tl.t + dt() * tl.speed
  local L = self:TimelineLength()
  if tl.t >= L then tl.t = L; tl.playing = false end
  self:ApplyTimeline(tl.t)
end

-- the camera as it is now: position, euler angles, field of view
function Poser:CameraNow()
  local fc = freeCam()
  if fc and fc.active and fc.pos and fc.rot then
    return {x = fc.pos.x, y = fc.pos.y, z = fc.pos.z}, {x = fc.rot.x, y = fc.rot.y, z = fc.rot.z}, fc:GetFov()
  end
  local tr = Z.CameraMgr.MainCamTrans
  local p, r = tr.position, tr.rotation
  return {x = p.x, y = p.y, z = p.z}, CamKeys.toEuler({x = r.x, y = r.y, z = r.z, w = r.w}), fc and fc:GetFov() or nil
end

-- how far ahead the camera's target point is: the selected object or point
-- (or the hips) of the posed character, measured along the view ray; 3 m if
-- nothing is in front
function Poser:FocusDistance(pos, ang)
  local f = CamKeys.forward(ang)
  local cands = {}
  local obj = self.object
  if obj and obj.GetPos and (not obj.Alive or obj:Alive()) then
    local ok, p = pcall(obj.GetPos, obj)
    if ok and p then cands[#cands + 1] = p end
  end
  local st = self.current
  if st and st.ready then
    local ok, _, wp = pcall(st.FK, st)
    if ok and wp then
      if self.selected and wp[self.selected] then cands[#cands + 1] = wp[self.selected] end
      if HIP and wp[HIP] then cands[#cands + 1] = wp[HIP] end
    end
  end
  for _, p in ipairs(cands) do
    local d = (p.x - pos.x) * f.x + (p.y - pos.y) * f.y + (p.z - pos.z) * f.z
    if d > 0.2 and d < 80 then return d end
  end
  return 3
end

function Poser:AddCameraKey()
  local tl = self:Timeline()
  local t = CamKeys.snap(tl.t, tl.fps)
  local pos, ang, fov = self:CameraNow()
  local i = CamKeys.KeyNear(tl.keys, t, 0.5 / tl.fps)
  local old = i and tl.keys[i]
  local key = CamKeys.FromCamera(t, pos, ang, fov, old and old.dist or self:FocusDistance(pos, ang))
  if old then
    key.interp, key.curves = old.interp, old.curves
    if old.follow then CamKeys.SetFollow(key, old.follow, self:FollowPos(old.follow)) end
    tl.keys[i] = key
    self:Notify(string.format("Camera key %d replaced (frame %d)", i, CamKeys.frameOf(t, tl.fps)))
    return
  end
  table.insert(tl.keys, key)
  CamKeys.Sort(tl.keys)
  self:Notify(string.format("Camera key at frame %d (%d keys)", CamKeys.frameOf(t, tl.fps), #tl.keys))
end

function Poser:NearestKey(t, within)
  local best, bd
  for i, k in ipairs(self:Timeline().keys) do
    local d = math.abs(k.t - t)
    if d <= within and (not bd or d < bd) then best, bd = i, d end
  end
  return best
end

function Poser:TimelineButton(id)
  local tl = self:Timeline()
  if id == "play" then
    if not tl.playing and tl.t >= self:TimelineLength() - 1e-3 then tl.t = 0 end
    tl.playing = not tl.playing
  elseif id == "start" then
    tl.playing = false
    self:SeekTimeline(0)
  elseif id == "addkey" then
    self:AddCameraKey()
  elseif id == "delkey" then
    local i = self:NearestKey(tl.t, math.max(1 / tl.fps, math.min(0.25, self:TimelineLength() * 0.01)))
    if i then table.remove(tl.keys, i); self:Notify("Camera key removed") else self:Notify("No camera key here") end
  elseif id == "prevkey" or id == "nextkey" then
    -- camera keys and the selected track's pose (or layer) keys
    local times = {}
    for _, k in ipairs(tl.keys) do times[#times + 1] = k.t end
    local sel = tl.selTrack and tl.tracks[tl.selTrack]
    if sel then for _, k in ipairs((Tracks.EditKeys(sel))) do times[#times + 1] = TimeWarp.TimeFor(tl.speedKeys, k.r) end end
    table.sort(times)
    local target
    for _, t in ipairs(times) do
      if id == "prevkey" and t < tl.t - 1e-3 then target = t end
      if id == "nextkey" and t > tl.t + 1e-3 and not target then target = t end
    end
    if target then tl.playing = false; self:SeekTimeline(target) end
  elseif id == "interp" then
    local i = self:SegmentAt(tl.t)
    if not i then self:Notify("Add a camera key first"); return end
    local k = tl.keys[i]
    local cur = 1
    for n, m in ipairs(CamKeys.PATHS) do if m == CamKeys.pathOf(k) then cur = n end end
    local nxt = CamKeys.PATHS[cur % #CamKeys.PATHS + 1]
    k.interp = nxt ~= "spline" and nxt or nil
    self:Notify(string.format("Camera key %d -> next: %s", i, CamKeys.PATH_LABEL[nxt]))
    if tl.applyCam then self:ApplyCameraKeys(tl.t) end
  elseif id == "curves" then
    self.showCurves = not self.showCurves
  elseif id == "graph" then
    self.showGraph = not self.showGraph
  elseif id == "keypose" then
    self:KeyPose(false)
  elseif id == "autokey" then
    tl.autoKey = not tl.autoKey or nil
    self:Notify(tl.autoKey and "Auto key on: every pose change is keyed at the playhead (move the playhead, pose, repeat)"
      or "Auto key off")
  elseif id == "tracks" then
    self.showTracks = not self.showTracks
  elseif id == "cam" then
    tl.applyCam = not tl.applyCam
  elseif id == "char" then
    tl.applyChar = not tl.applyChar
  elseif id == "fxs" then
    tl.applyFx = not tl.applyFx
    self:ApplyTimeline(tl.t)
  elseif id == "slowmo" then
    -- speed key at the playhead: each click picks the next speed
    local _, k = self:SpeedKeyAt(tl.t)
    local cur = k and k.speed or self:SpeedNow()
    local n = 0
    for i, sp in ipairs(SLOWMOS) do if math.abs(sp - cur) < 1e-6 then n = i end end
    self:SetSpeedKey(SLOWMOS[n % #SLOWMOS + 1])
  elseif id == "speed" then
    local k = 1
    for i, sp in ipairs(SPEEDS) do if sp == tl.speed then k = i end end
    tl.speed = SPEEDS[k % #SPEEDS + 1]
  elseif id == "rec" and self.bake then
    self:FinishActionBake("stopped")
  elseif id == "rec" then
    self:ToggleRecording()
  elseif id == "clearkeys" then
    tl.keys = {}
    self:Notify("Camera keys cleared")
  elseif id == "new" then
    -- everything goes: ask for a second click
    local t = now()
    if not (self.newAskedAt and t - self.newAskedAt < 3) then
      self.newAskedAt = t
      self:Notify("Click New again to clear the whole timeline (recording, effects, camera and speed keys)")
      return
    end
    self.newAskedAt = nil
    self:TlForget()
    if self.rec and self.rec.recording then self:ToggleRecording() end
    if self.rec then self.rec.frames = {}; self.rec.hasWeapons = nil end
    if self.fxrec then self.fxrec:Clear() end
    for _, take in ipairs(self.takes or {}) do if take.fx then pcall(take.fx.Clear, take.fx) end end
    for _, take in ipairs(self.takes or {}) do if take.mobs then pcall(take.mobs.Clear, take.mobs) end end
    if self.mobrec then pcall(self.mobrec.Clear, self.mobrec); self.mobrec = nil end
    self.takes, tl.tracks, tl.selTrack = {}, {}, nil
    tl.keys, tl.speedKeys = {}, {}
    if self.env then self.env.timeKeys, self.env.weatherKeys = {}, {} end
    tl.t, tl.playing = 0, false
    for _, st in pairs(self.states) do st.weaponReplay = nil end
    self:Notify("Timeline cleared")
  elseif id == "save" then
    local path = filePath(true, "timeline", "timelines", "timeline.json", nil, nil, function() self:TimelineButton(id) end)
    if not path then return end
    -- a recording that isn't a take yet becomes one
    if #tl.tracks == 0 and self.rec and #self.rec.frames > 0 and not self.rec.recording then self:FinishTake() end
    local data = {version = 3, fps = tl.fps, speedKeys = tl.speedKeys, keys = tl.keys, takes = {}, tracks = {}}
    if self.env then data.envKeys = FXT.Env.SerializeKeys(self.env) end
    local nfx, nall = 0, 0
    for _, take in ipairs(self.takes) do
      local t = {name = take.name, recording = take.rec:Serialize()}
      if take.fx and take.fx:Count() > 0 then
        t.effects = take.fx:Serialize()
        nall = nall + take.fx:Count()
        nfx = nfx + #t.effects.effects
      end
      if take.mobs and take.mobs:Count() > 0 then t.mobs = take.mobs:Serialize() end
      data.takes[#data.takes + 1] = t
    end
    for _, tr in ipairs(tl.tracks) do data.tracks[#data.tracks + 1] = Tracks.Serialize(tr) end
    if tl.audio then data.audio = {path = tl.audio.path, start = tl.audio.start, volume = tl.audio.volume, mute = tl.audio.mute} end
    -- the scene: Effects panel settings (only what was changed from the
    -- game's), spawned lights and furniture - same as a scene preset
    do
      local ok, scene = pcall(self.SerializeScene, self)
      if ok then data.scene = scene else plog.log("timeline: scene: %s", tostring(scene)) end
    end
    if writeJson(path, data) then
      local extra = nall > 0 and string.format(" (%d of %d effects)", nfx, nall) or ""
      self:Notify("Timeline saved: " .. path .. extra)
      if nfx < nall then plog.log("timeline: %d effects had no game address and weren't saved", nall - nfx) end
    else
      self:Notify("Can't write " .. path)
    end
  elseif id == "load" then
    local path = filePath(false, "timeline", "timelines", "timeline.json")
    if not path then return end
    local data, err = readJson(path)
    if not data then self:Notify(err); return end
    self:TlForget()
    local keys = {}
    for _, k in ipairs(type(data.keys) == "table" and data.keys or {}) do
      local nk = CamKeys.Migrate(k)  -- older timelines stored position + rotation
      if nk then keys[#keys + 1] = nk end
    end
    CamKeys.Sort(keys)
    tl.keys = keys
    tl.speedKeys = TimeWarp.Clean(data.speedKeys)
    do
      local env = self:Env()
      local lost
      -- the scene's looks first: weather keys may name them
      local se = type(data.scene) == "table" and data.scene.env
      if type(se) == "table" then env:LoadLooks(se.looks) end
      env.timeKeys, env.weatherKeys, lost = FXT.Env.CleanKeys(data.envKeys, env:Names())
      if lost > 0 then self:Notify(string.format("%d weather keys: weather not on this map", lost)) end
    end
    if type(data.scene) == "table" then
      -- replaces the current effects settings, lights and furniture
      local ok, err = pcall(self.DeserializeScene, self, data.scene)
      if not ok then plog.log("timeline: scene: %s", tostring(err)) end
    elseif type(data.fxSettings) == "table" then
      -- a timeline from just before scenes were saved: effects settings only
      self.fx = self.fx or PoserFx.New()
      local ok, err = pcall(function() if self.fx:Ensure() then self.fx:Deserialize(data.fxSettings) end end)
      if not ok then plog.log("timeline: effects settings: %s", tostring(err)) end
    end
    -- an earlier version had one slow-motion factor for the whole timeline
    if #tl.speedKeys == 0 and type(data.slowmo) == "number" and data.slowmo > 0 and data.slowmo ~= 1 then
      tl.speedKeys = {{r = 0, speed = data.slowmo}}
    end
    -- takes and tracks replace the current ones
    for _, take in ipairs(self.takes) do if take.fx then pcall(take.fx.Clear, take.fx) end end
    if self.fxrec then self.fxrec:Clear() end
    for _, take in ipairs(self.takes) do if take.mobs then pcall(take.mobs.Clear, take.mobs) end end
    if self.mobrec then pcall(self.mobrec.Clear, self.mobrec) end
    self.takes, tl.tracks, tl.selTrack = {}, {}, nil
    self.rec, self.fxrec, self.mobrec, self.implicitTrack = nil, nil, nil, nil
    local takeList = type(data.takes) == "table" and data.takes or {}
    if #takeList == 0 and data.recording then  -- one recording, before takes
      takeList = {{recording = data.recording, effects = data.effects}}
      data.tracks = {{kind = "take", take = 1, who = {self = true}, offset = 0, name = "Take 1"}}
    end
    local skipped, nfx = 0, 0
    for n, t in ipairs(takeList) do
      local rec = self:Recorder()
      self.rec = nil
      local ok, rerr = rec:Deserialize(type(t) == "table" and t.recording or nil)
      if ok then
        local take = {rec = rec, name = (type(t.name) == "string" and t.name) or ("Take " .. n)}
        if t.effects then
          take.fx = self:FxRecorder()
          self.fxrec = nil
          nfx = nfx + take.fx:Deserialize(t.effects)
        end
        if type(t.mobs) == "table" then
          local mobs = self:MobRecorder()
          self.mobrec = nil
          if mobs:Deserialize(t.mobs) > 0 then take.mobs = mobs end
        end
        self.takes[#self.takes + 1] = take
      else
        skipped = skipped + 1
        plog.log("timeline: take %d skipped: %s", n, tostring(rerr))
        self.takes[#self.takes + 1] = {rec = rec, name = "(unreadable take)"}
      end
    end
    for _, d in ipairs(type(data.tracks) == "table" and data.tracks or {}) do
      local tr = Tracks.Deserialize(d, #self.takes)
      if tr then tl.tracks[#tl.tracks + 1] = tr end
    end
    if nfx > 0 then plog.log("timeline: loading %d recorded effects", nfx) end
    -- the audio track: the file stays where it was, only its path is saved
    tl.audio = nil
    if self.audio then self.audio:Unload() end
    local ad = data.audio
    if type(ad) == "table" and type(ad.path) == "string" then
      tl.audio = {path = ad.path, start = type(ad.start) == "number" and math.max(0, ad.start) or 0,
        volume = type(ad.volume) == "number" and math.max(0, math.min(1, ad.volume)) or 1, mute = ad.mute == true or nil}
      local ok, why = self:LoadAudio(ad.path)
      if not ok then self:Notify("Timeline's audio missing: " .. tostring(why) .. " (Load WAV to pick it again)") end
    end
    tl.t, tl.playing = 0, false
    self:Notify(string.format("Timeline loaded (%.1f s, %d tracks, %d camera keys%s)", self:TimelineLength(), #tl.tracks, #keys,
      skipped > 0 and string.format(", %d takes unreadable", skipped) or ""))
  end
end

function Poser:TlPanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.tlPanel
  if not (P and P.visible) then return false end
  local ox, oy = panelOrigin(P)
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    if w.kind == "tlbar" then
      if x >= w.x0 and x <= w.x1 and y >= w.y0 and y <= w.y1 then return true, w end
    else
      for _, c in ipairs(w.cells) do
        if x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
      end
    end
  end
  return true
end

function Poser:ScrubFromMouse(mp)
  local P = self.hud.tlPanel
  local ox = panelOrigin(P)
  local u = math.max(0, math.min(1, (mp.x - ox - P.bar.x0) / (P.bar.x1 - P.bar.x0)))
  self:SeekTimeline(u * self:TimelineLength())
end

function Poser:TlClick(w, cell, mp)
  if not w then return end
  if w.kind == "tlbar" then
    local tl = self:Timeline()
    tl.playing = false
    -- on a key tick: drag the key to another frame
    local P = self.hud.tlPanel
    local ox = panelOrigin(P)
    local L = self:TimelineLength()
    local bw = P.bar.x1 - P.bar.x0
    local best, bd
    for _, k in ipairs(tl.keys) do
      local d = math.abs(mp.x - (ox + P.bar.x0 + bw * k.t / L))
      if d <= 5 and (not bd or d < bd) then best, bd = k, d end
    end
    if best then
      self.drag = {kind = "tlkey", key = best, L = L, x0 = mp.x, last = {x = mp.x, y = mp.y}}
      setCameraInputBlocked(true)
      self:SeekTimeline(best.t)
      return
    end
    self.drag = {kind = "tlscrub", last = {x = mp.x, y = mp.y}}
    setCameraInputBlocked(true)
    self:ScrubFromMouse(mp)
  elseif cell then
    self:TimelineButton(cell.value)
  end
end

function Poser:UpdateTimelinePanel(mp)
  local hud = self.hud
  local P = hud.tlPanel
  if not P then return end
  local show = self.showTimeline == true
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  local inside, hw, hcell = self:TlPanelAt(mp)
  if inside then self.panelHover = true end
  local tl = self:Timeline()
  local rec = self.rec
  local L = self:TimelineLength()

  local status = string.format("<b>Timeline</b>   %.2f / %.2f s   frame %d", tl.t, L, CamKeys.frameOf(tl.t, tl.fps))
  if self.bake then
    status = status .. string.format("   <color=#ff5555>● REC action '%s' %.1f s</color>", self.bake.entry.name, now() - self.bake.t0)
  elseif rec and rec.recording then
    status = status .. string.format("   <color=#ff5555>● REC %.1f s</color>", now() - rec.t0)
  elseif #self:PlayTracks() > 0 then
    local sp = self:SpeedNow()
    if #tl.speedKeys > 0 then status = status .. string.format("   <color=#7ee08a>speed %d%%</color>", math.floor(sp * 100 + 0.5)) end
  else
    status = status .. string.format("   <color=#9a9a9a>%s to record</color>", keyLabel("record"))
  end
  status = status .. string.format("   <color=#9a9a9a>%d camera keys</color>", #tl.keys)
  local nfx, loading = 0, 0
  for _, take in ipairs(self.takes or {}) do
    if take.fx then
      nfx = nfx + take.fx:Count()
      if take.fx:Loading() then loading = loading + #take.fx.toLoad end
    end
  end
  if #tl.tracks > 0 then status = status .. string.format("   <color=#9a9a9a>%d tracks</color>", #tl.tracks) end
  if loading > 0 then
    status = status .. string.format("   <color=#ffb060>loading effects (%d left)</color>", loading)
  elseif nfx > 0 then
    status = status .. string.format("   <color=#9a9a9a>%d effects</color>", nfx)
  end
  if P.lastStatus ~= status then setProp(P.title.text, 'UnityEngine.UI.Text', 'text', status); P.lastStatus = status end

  local bar = P.bar
  local bw = bar.x1 - bar.x0
  -- one lane per track, one segment per clip (pose keys: their span)
  local playTracks = self:PlayTracks()
  local n = 0
  local function seg(lane, a, b, col, alpha)
    n = n + 1
    local sg = bar.segs[n]
    if not sg then return end
    local xa = bar.x0 + bw * math.max(0, math.min(1, TimeWarp.TimeFor(tl.speedKeys, a) / L))
    local xb = bar.x0 + bw * math.max(0, math.min(1, TimeWarp.TimeFor(tl.speedKeys, b) / L))
    local w = math.max(3, xb - xa - 1)
    local sig = string.format("%.1f,%.1f,%d,%.2f,%.2f", xa, w, lane, col[1], alpha)
    if sg.sig ~= sig then
      sg.sig = sig
      setProp(sg.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(w, bar.laneH))
      setProp(sg.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(xa, bar.y0 + 6 + (ROW_H - 8) - lane * bar.laneH))
      setColor(sg.img, col, alpha)
    end
    if not sg.on then sg.go:SetActive(true); sg.on = true end
  end
  for k = 1, math.min(#playTracks, TLX.LANES) do
    local tr = playTracks[k]
    local base = TLX.COLORS[(k - 1) % #TLX.COLORS + 1]
    local alpha = tr.mute and 0.25 or (tl.selTrack == k and 1 or 0.75)
    local layout = self:Layout(tr)
    for ci, e in ipairs(layout) do
      local f = (ci % 2 == 0) and 0.7 or 1  -- alternate shades so clips are told apart
      seg(k, e.s0, e.s1, {base[1] * f, base[2] * f, base[3] * f}, alpha)
    end
    if #layout == 0 and #tr.keys > 0 then seg(k, tr.keys[1].r, tr.keys[#tr.keys].r, {0.95, 0.5, 0.95}, alpha * 0.6) end
  end
  -- the audio track, in the next free lane (timeline time, not slowed)
  if tl.audio and self.audio and self.audio.wav and #playTracks < TLX.LANES then
    local a0 = tl.audio.start or 0
    local a1 = a0 + self.audio:Duration()
    seg(#playTracks + 1, TimeWarp.RecTime(tl.speedKeys, a0), TimeWarp.RecTime(tl.speedKeys, a1), TLX.AUDIO_COLOR, tl.audio.mute and 0.25 or 0.8)
  end
  for k = n + 1, TLX.SEGS do
    local sg = bar.segs[k]
    if sg.on then sg.go:SetActive(false); sg.on = false end
  end
  -- pose keys of the selected pose track
  local selTr = tl.selTrack and tl.tracks[tl.selTrack]
  local pkeys = selTr and Tracks.EditKeys(selTr) or {}
  for k = 1, TLX.POSE_TICKS do
    local key = pkeys[k]
    local tick = bar.poseTicks[k]
    local on = key ~= nil
    if on then
      local x = bar.x0 + bw * (TimeWarp.TimeFor(tl.speedKeys, key.r) / L) - 2
      if tick.lastX ~= x then
        setProp(tick.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(x, bar.y0 + ROW_H - 2))
        tick.lastX = x
      end
    end
    if tick.on ~= on then tick.go:SetActive(on); tick.on = on end
  end
  setProp(bar.head.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(bar.x0 + bw * (tl.t / L) - 1, bar.y0))
  for k = 1, TL_SPEED_TICKS do
    local key = tl.speedKeys[k]
    local tick = bar.speedTicks[k]
    local on = key ~= nil
    if on then
      local x = bar.x0 + bw * (TimeWarp.TimeFor(tl.speedKeys, key.r) / L) - 2
      if tick.lastX ~= x then
        setProp(tick.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(x, bar.y0))
        tick.lastX = x
      end
    end
    if tick.on ~= on then tick.go:SetActive(on); tick.on = on end
  end
  local seg = self:SegmentAt(tl.t)
  for k = 1, TL_TICKS do
    local key = tl.keys[k]
    local tick = bar.ticks[k]
    local on = key ~= nil
    if on then
      -- the segment under the playhead: start blue, end red (like the curve handles)
      local col = (k == seg and "s") or (seg and k == seg + 1 and "e") or "n"
      if tick.col ~= col then
        tick.col = col
        setColor(tick.img, col == "s" and {0.4, 0.8, 1} or col == "e" and {1, 0.45, 0.45} or {1, 0.83, 0.3})
      end
      local x = bar.x0 + bw * (key.t / L) - 1
      if tick.lastX ~= x then
        setProp(tick.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(x, bar.y0 + 2))
        tick.lastX = x
      end
    end
    if tick.on ~= on then tick.go:SetActive(on); tick.on = on end
  end

  for _, c in ipairs(P.buttons.cells) do
    local label = nil
    local active = false
    if c.value == "play" then label = tl.playing and "Pause" or "Play"; active = tl.playing
    elseif c.value == "interp" then
      local i = self:SegmentAt(tl.t)
      local k = i and tl.keys[i]
      label = k and CamKeys.PATH_LABEL[CamKeys.pathOf(k)] or "Spline"
    elseif c.value == "curves" then active = self.showCurves == true
    elseif c.value == "tracks" then active = self.showTracks == true
    elseif c.value == "cam" then active = tl.applyCam
    elseif c.value == "char" then active = tl.applyChar
    elseif c.value == "fxs" then active = tl.applyFx
    elseif c.value == "slowmo" then
      local _, sk = self:SpeedKeyAt(tl.t)
      label = sk and string.format("Speed %gx", sk.speed) or "+ Speed"
      active = sk ~= nil
    elseif c.value == "speed" then label = (tl.speed == math.floor(tl.speed) and string.format("%dx", tl.speed) or string.format("%gx", tl.speed))
    elseif c.value == "rec" then active = (rec ~= nil and rec.recording) or self.bake ~= nil; label = active and "Stop rec" or "Rec" end
    if label and c.text ~= label then setProp(c.label.text, 'UnityEngine.UI.Text', 'text', label); c.text = label end
    local state = active and "on" or ((hw == P.buttons and hcell == c) and "hover" or "off")
    if c.state ~= state then
      c.state = state
      setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or CELL_OFF, 1)
      setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color', state == "on" and Color.New(0.08, 0.08, 0.08, 1) or Color.New(1, 1, 1, 1))
    end
  end
end

------------------------------------------------------------------------------
-- tracks panel logic
------------------------------------------------------------------------------

function Poser:TrPanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.trPanel
  if not (P and P.visible) then return false end
  local ox, oy = panelOrigin(P)
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    for _, c in ipairs(w.cells) do
      if not c.disabled and not c.blank and x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
    end
  end
  return true
end

function Poser:TrClick(w, cell)
  if not (cell and cell.value) then return end
  local v = cell.value
  if v:sub(1, 5) == "head:" then
    self:TracksHeader(v:sub(6))
    return
  end
  if v:sub(1, 6) == "audio:" then
    self:AudioAction(v:sub(7))
    return
  end
  local r, what = v:match("^row:(%d+):(.+)$")
  if not r then return end
  local tl = self:Timeline()
  local idx = (self.trPage or 0) * TRK.ROWS + tonumber(r)
  if not tl.tracks[idx] then return end
  tl.selTrack = idx
  if what ~= "select" then self:TrackAction(idx, what) end
end

-- the character the user has selected (clicked or picked in photo mode)
function Poser:SelectedCharKey()
  if self.current then return self.current.key end
  if self.dormantKey or self.pickedKey then return self.dormantKey or self.pickedKey end
  local ok, key = pcall(selectedMember)
  return ok and key or nil
end

function Poser:CharName(who)
  local key = self:WhoKey(who)
  if key == nil then return nil end
  local st = self.states[key]
  if st and st.name then return st.name end
  local data = memberList()[key]
  return data and memberName(data) or tostring(key)
end

function Poser:TracksHeader(what)
  local tl = self:Timeline()
  if what == "action" then
    -- the selected character's track (made if they have none)
    local key = self:SelectedCharKey()
    if key == nil then self:Notify("Click a character first, then + Action"); return end
    local idx
    local sel = tl.selTrack and tl.tracks[tl.selTrack]
    if sel and self:WhoKey(sel.who) == key then idx = tl.selTrack end
    if not idx then
      for i, tr in ipairs(tl.tracks) do
        if self:WhoKey(tr.who) == key then idx = i; break end
      end
    end
    if not idx then
      self:TracksHeader("track")
      idx = #tl.tracks
    end
    tl.selTrack = idx
    self.trPage = math.floor((idx - 1) / TRK.ROWS)
    self:OpenActionPicker(idx)
  elseif what == "track" then
    local key = self:SelectedCharKey()
    local tr = Tracks.NewTrack({name = "Track " .. (#tl.tracks + 1), who = key ~= nil and {key = key, self = isSelfKey(key) or nil} or nil,
      start = self:RecTime(tl.t)})
    if tr.who then tr.name = self:CharName(tr.who) or tr.name end
    table.insert(tl.tracks, tr)
    tl.selTrack = #tl.tracks
    self.trPage = math.floor((#tl.tracks - 1) / TRK.ROWS)
    self:Notify(tr.who and (tr.name .. ": track added - record (your character) or add pose keys")
      or "Track added: select a character and press Assign")
  elseif what == "page-" then
    self.trPage = math.max(0, (self.trPage or 0) - 1)
  elseif what == "page+" then
    local pages = math.max(1, math.ceil(#tl.tracks / TRK.ROWS))
    self.trPage = math.min(pages - 1, (self.trPage or 0) + 1)
  end
end

------------------------------------------------------------------------------
-- audio track: tl.audio = {path, start (timeline seconds), volume, mute};
-- the sound itself is in self.audio (poser_audio.lua)
------------------------------------------------------------------------------

function Poser:AudioPlayer()
  self.audio = self.audio or FXT.Audio.NewPlayer({log = plog.log})
  return self.audio
end

-- load the sound of tl.audio (keeps the settings); true or nil, why
function Poser:LoadAudio(path)
  local ok, why = self:AudioPlayer():Load(path)
  if not ok then plog.log("audio: %s: %s", tostring(path), tostring(why)) end
  return ok, why
end

function Poser:AudioAction(what)
  if what == "info" then return end
  local tl = self:Timeline()
  local a = tl.audio
  local fps = tl.fps
  if what == "aload" then
    local path = filePath(false, "audio (WAV)", "audio", "audio.wav", "WAV audio|*.wav|All Files|*.*", "wav")
    if not path then return end
    local ok, why = self:LoadAudio(path)
    if not ok then self:Notify("Can't load the audio: " .. tostring(why)); return end
    tl.audio = {path = path, start = a and a.start or 0, volume = a and a.volume or 1}
    self:Notify(string.format("Audio: %s (%.1f s) - loading, then it plays along from %.2f s", FXT.Audio.BaseName(path),
      self.audio:Duration(), tl.audio.start))
    return
  end
  if not a then self:Notify("Load WAV first"); return end
  if what == "astart" then
    a.start = CamKeys.snap(tl.t, fps)
    self:Notify(string.format("Audio starts at %.2f s", a.start))
  elseif what == "af-" or what == "af+" then
    a.start = math.max(0, (a.start or 0) + (what == "af+" and 1 or -1) / fps)
  elseif what == "avol-" or what == "avol+" then
    a.volume = math.max(0, math.min(1, math.floor((a.volume or 1) * 10 + 0.5) / 10 + (what == "avol+" and 0.1 or -0.1)))
    self:Notify(string.format("Audio volume %d%%", math.floor(a.volume * 100 + 0.5)))
  elseif what == "amute" then
    a.mute = not a.mute or nil
  elseif what == "adel" then
    tl.audio = nil
    if self.audio then self.audio:Unload() end
    self:Notify("Audio removed")
  elseif what == "ainfo" then
    tl.playing = false
    self:SeekTimeline(a.start or 0)
  end
end

-- every frame: load in chunks, follow the playhead
function Poser:TickAudio()
  local au = self.audio
  if not au then return end
  if au:Loading() then
    au:TickLoad(1)
    if au.err then self:Notify("Audio: " .. au.err)
    elseif au.ready then self:Notify("Audio loaded: " .. tostring(au.name)) end
  end
  local tl = self.tl
  local a = tl and tl.audio
  if not a then au:Stop(); return end
  au:Sync(tl.t - (a.start or 0), tl.playing and cameraView() ~= nil, tl.speed or 1, a.mute and 0 or (a.volume or 1))
end

------------------------------------------------------------------------------
-- timeline undo: a copy of everything the timeline's buttons and drags edit
-- (camera keys, speed keys, tracks with their clips, keys and layers, weather
-- keys, audio settings) taken before an edit and kept if it changed something;
-- a drag is one step. Takes (recordings) aren't copied: they're only added.
------------------------------------------------------------------------------

function Poser:TlSnapshot()
  local tl = self:Timeline()
  local s = {keys = tl.keys, speedKeys = tl.speedKeys, tracks = tl.tracks, selTrack = tl.selTrack, audio = tl.audio}
  if self.env then s.env = {timeKeys = self.env.timeKeys, weatherKeys = self.env.weatherKeys} end
  return Tracks.Copy(s)
end

function Poser:TlBegin(what)
  self.tlDepth = (self.tlDepth or 0) + 1
  if not self.tlPend then self.tlPend = self:TlSnapshot(); self.tlPend.what = what end
end

-- after an edit: keep the snapshot if something changed (a drag keeps it
-- until it ends)
function Poser:TlEnd()
  self.tlDepth = math.max(0, (self.tlDepth or 1) - 1)
  if self.tlDepth == 0 and not (self.drag and self.drag.kind ~= "tlscrub") then self:TlCommit() end
end

function Poser:TlCommit()
  local s = self.tlPend
  self.tlPend = nil
  if not s then return end
  local what = s.what
  s.what = nil
  if Tracks.Same(s, self:TlSnapshot()) then return end
  s.what, s.seq = what, PoseState.NextSeq()
  self.tlUndo = self.tlUndo or {}
  table.insert(self.tlUndo, s)
  if #self.tlUndo > (cfg.undoLimit or 100) then table.remove(self.tlUndo, 1) end
  self.tlRedo = {}
end

-- a new or loaded timeline: the old steps no longer fit it
function Poser:TlForget()
  self.tlUndo, self.tlRedo, self.tlPend = {}, {}, nil
end

function Poser:TlRestore(s)
  local tl = self:Timeline()
  local oldAudio = tl.audio
  tl.keys, tl.speedKeys, tl.tracks, tl.selTrack, tl.audio = s.keys or {}, s.speedKeys or {}, s.tracks or {}, s.selTrack, s.audio
  if self.env and s.env then self.env.timeKeys, self.env.weatherKeys = s.env.timeKeys or {}, s.env.weatherKeys or {} end
  if tl.audio and not (oldAudio and oldAudio.path == tl.audio.path and self.audio and (self.audio.ready or self.audio:Loading())) then
    self:LoadAudio(tl.audio.path)
  elseif not tl.audio and self.audio then
    self.audio:Stop()
  end
  self.graphData = nil
  self.trEditVer = (self.trEditVer or 0) + 1
  self:SeekTimeline(tl.t)
end

-- Ctrl+Z / Ctrl+Shift+Z: the newest pose or timeline step (redo: the one
-- undone last)
function Poser:UndoAny(redo)
  if self.drag then return end
  local st = self.current
  local pl = st and st.ready and (redo and (st.redo or {}) or st.undo) or {}
  local tlist = (redo and self.tlRedo or self.tlUndo) or {}
  local ps, ts = pl[#pl], tlist[#tlist]
  local pseq, tseq = ps and (ps.seq or 0), ts and ts.seq
  local useTl
  if not ps and not ts then self:Notify(redo and "Nothing to redo" or "Nothing to undo"); return end
  if not ps then useTl = true elseif not ts then useTl = false
  elseif redo then useTl = tseq < pseq else useTl = tseq > pseq end
  if useTl then
    local s = table.remove(tlist)
    local cur = self:TlSnapshot()
    cur.seq, cur.what = s.seq, s.what
    if redo then table.insert(self.tlUndo, cur) else self.tlRedo = self.tlRedo or {}; table.insert(self.tlRedo, cur) end
    self:TlRestore(s)
    self:Notify(string.format("%s: timeline%s", redo and "Redo" or "Undo", s.what and (" (" .. s.what .. ")") or ""))
  else
    st:Undo(redo)
    self:Notify(redo and "Redo: pose" or "Undo: pose")
  end
end

------------------------------------------------------------------------------
-- face (poser_face.lua): found on first use, per posed character
------------------------------------------------------------------------------

function Poser:FaceFor(st)
  if not (st and st.ready) then return nil end
  if st.face then return st.face end
  if st.faceErr then return nil end  -- tried already
  local body = {}
  for _, b in ipairs(bones) do body[b.name] = true end
  local ok, io = pcall(FXT.Face.UnityIO, st.model, {log = plog.log, family = cfg.face and cfg.face.family})
  if not ok then plog.log("face: %s", tostring(io)); st.faceErr = tostring(io); return nil end
  local dir = luaRoot() .. "/poses"
  st.face = FXT.Face.New(io, {log = plog.log, bodySet = body,
    path = function(f)
      pcall(function() tolua.getmethod(typeof('System.IO.Directory'), 'CreateDirectory', typeof('System.String')):Call(dir) end)
      return dir .. "/face_" .. f .. ".json"
    end,
    readFile = function(p) return readJson(p) end,
    writeFile = function(p, d) if not writeJson(p, d) then error("can't write " .. p) end end})
  st.face.groupsOn = cfg.face and cfg.face.groups and true or nil  -- off unless the config says so
  pcall(st.face.Setup, st.face)
  return st.face
end

-- test of bones outside the body (poser_extra.lua)
function Poser:StartBoneTest()
  if self.boneTest then self.boneTest:Cancel(); self.boneTest = nil; self:Notify("Bone test stopped"); return end
  local st = self.current
  if not (st and st.ready) then self:Notify("Select a character first"); return end
  local ok, err = pcall(function()
    local X = require 'ext.camera.poser_extra'
    local body = {}
    for _, b in ipairs(bones) do body[b.name] = true end
    local io = X.AddParts(FXT.Face.UnityIO(st.model, {log = plog.log}), st.model, plog.log)
    self.boneTest = X.New(io, {log = plog.log, bodySet = body})
    self.boneTestOf = st
  end)
  if ok then self:Notify("Bone test running: keep the game still")
  else plog.log("bone test: %s", tostring(err)); self:Notify("Bone test failed, see " .. plog.where) end
end

function Poser:TickBoneTest()
  local t = self.boneTest
  if not t then return end
  if self.current ~= self.boneTestOf then t:Cancel() end
  local over, text = t:Tick()
  if over then
    self.boneTest, self.boneTestOf = nil, nil
    plog.log("%s", text)
    self:Notify(text)
  end
end

-- every frame: finish finding the face, learn expressions
function Poser:TickFace()
  local st = self.current
  local face = st and st.face
  if not face then return end
  if face.status == "ready" and st.facePending then
    pcall(face.Restore, face, st.facePending)
    st.facePending = nil
  end
  if face.status ~= "ready" and face.status ~= "failed" then
    local ok, err = pcall(face.Setup, face)
    if not ok then face.status, face.why = "failed", tostring(err) end
    if face.status == "ready" then self:Notify(string.format("Face found: %d bones (%s)", #face.names, tostring(face.family))) end
    if face.status == "failed" then self:Notify("Face: " .. tostring(face.why)) end
  end
  if not face:Learning() then pcall(face.KeepBlinkOff, face); pcall(face.TickPreview, face) end
  if face:Learning() then
    local ok, err = pcall(face.Tick, face)
    if not ok then face.learn = nil; plog.log("face learning: %s", tostring(err)); self:Notify("Learning failed: " .. tostring(err)) end
    if not face:Learning() and ok then
      local n = 0
      for _ in pairs(face.deltas) do n = n + 1 end
      self:Notify(string.format("Learned %d expressions - the sliders are ready", n))
    end
  end
end

function Poser:CharPlacement(key)
  local st = self:StateFor(key)
  local pos, rot = st and st:GetGoPos(), st and st:GetGoRot()
  if not pos then
    pcall(function()
      local m = memberList()[key].baseData.model
      pos, rot = vec(m:GetAttrGoPosition()), quat(m:GetAttrGoRotation())
    end)
  end
  return pos, rot
end

-- move the whole track so that what it shows at scene time r is where its
-- character stands now (clips after the first follow on, so all move)
function Poser:PlaceTrackAt(tr, r)
  local key = self:WhoKey(tr.who)
  if key == nil then return false, "assign a character first" end
  local kind, f, e = self:TrackPoseAt(tr, r)
  if kind ~= "clip" or not (f.gp and f.gr) then return false, "no clip with placement data here" end
  local gp, gr = Tracks.Place(e.place, f.gp, f.gr)
  local pos, rot = self:CharPlacement(key)
  if not (pos and rot) then return false, "can't read where the character is" end
  tr.place = Tracks.Compose(Tracks.PlaceAt(gp, gr, pos, rot), tr.place)
  return true
end

-- key of a track at timeline time t (within half a frame), in the pose keys
-- or the layer being keyed
function Poser:PoseKeyAt(tr, t)
  local tl = self:Timeline()
  for i, k in ipairs((Tracks.EditKeys(tr)) or {}) do
    if math.abs(TimeWarp.TimeFor(tl.speedKeys, k.r) - t) <= 0.5 / tl.fps + 1e-6 then return i end
  end
end

function Poser:TrackAction(idx, what)
  self.trEditVer = (self.trEditVer or 0) + 1
  local tl = self:Timeline()
  local tr = tl.tracks[idx]
  if not tr then return end
  local fps = tl.fps
  local name = tr.name or ("Track " .. idx)
  local function refresh() self:SeekTimeline(tl.t) end
  local function confirm(id, msg)
    local t = now()
    if self.trAsk and self.trAsk.id == id and self.trAsk.idx == idx and t - self.trAsk.t < 3 then
      self.trAsk = nil
      return true
    end
    self.trAsk = {id = id, idx = idx, t = t}
    self:Notify(msg)
    return false
  end
  -- the clip under the playhead
  local r = self:RecTime(tl.t)
  local layout = self:Layout(tr)
  local e, tt, inside = Tracks.Locate(layout, r)
  local function needClip()
    if e and inside then return true end
    self:Notify("Put the playhead on one of this track's clips (its coloured lane)")
    return false
  end
  if what == "assign" then
    local key = self:SelectedCharKey()
    if key == nil then self:Notify("Click a character first, then Assign"); return end
    tr.who = {key = key, self = isSelfKey(key) or nil}
    local who = self:CharName(tr.who) or "?"
    tr.name = who
    -- recorded clips on someone else start where they stand
    local note = ""
    if not tr.who.self and #tr.clips > 0 and not tr.place then
      if self:PlaceTrackAt(tr, layout[1].s0) then note = ", placed where they stand" end
    end
    self:Notify(string.format("%s plays on %s%s", name, who, note))
    refresh()
  elseif what == "start" then
    tr.start = self:RecTime(CamKeys.snap(tl.t, fps))
    self:Notify(string.format("%s starts at the playhead", name))
    refresh()
  elseif what == "f-" or what == "f+" then
    tr.start = (tr.start or 0) + (what == "f+" and 1 or -1) / fps
    refresh()
  elseif what == "place" then
    local ok, why = self:PlaceTrackAt(tr, r)
    self:Notify(ok and (name .. " placed where the character stands") or ("Can't place: " .. why))
    refresh()
  elseif what == "dup" then
    local copy = Tracks.Deserialize(Tracks.Serialize(tr), #self.takes) or Tracks.NewTrack()
    copy.who = nil
    copy.name = name .. " copy"
    table.insert(tl.tracks, idx + 1, copy)
    tl.selTrack = idx + 1
    self:Notify(copy.name .. ": select a character and press Assign")
  elseif what == "mute" then
    tr.mute = not tr.mute
    refresh()
  elseif what == "del" then
    if not confirm("del", "Click Delete again to remove the track " .. name) then return end
    table.remove(tl.tracks, idx)
    if tl.selTrack and tl.selTrack >= idx then tl.selTrack = math.max(1, tl.selTrack - 1) end
    if #tl.tracks == 0 then tl.selTrack = nil end
    self:Notify(name .. " removed")
    refresh()
  elseif what == "split" then
    if not needClip() then return end
    local i = Tracks.Split(tr, layout, r)
    self:Notify(i and string.format("%s: clip split at the playhead (%d clips)", name, #tr.clips) or "Too close to the clip's edge to split")
  elseif what == "cutin" then
    if not needClip() then return end
    e.clip.clipIn = tt
    self:Notify(name .. ": cut before the playhead (the rest moves up)")
    refresh()
  elseif what == "cutout" then
    if not needClip() then return end
    e.clip.clipOut = tt
    self:Notify(name .. ": cut after the playhead (the next clips move up)")
    refresh()
  elseif what == "join" then
    if not needClip() then return end
    if e.i == 1 then self:Notify("The first clip has nothing before it to join"); return end
    e.clip.join = not e.clip.join or nil
    self:Notify(e.clip.join and (name .. ": clip carries on from where the one before ended")
      or (name .. ": clip plays where it was recorded"))
    refresh()
  elseif what == "untrim" then
    if not needClip() then return end
    e.clip.clipIn, e.clip.clipOut = nil, nil
    self:Notify(name .. ": clip back to its full length")
    refresh()
  elseif what == "delclip" then
    if not needClip() then return end
    if not confirm("delclip", "Click Del clip again to remove this clip") then return end
    table.remove(tr.clips, e.i)
    self:Notify(string.format("%s: clip removed (%d left)", name, #tr.clips))
    refresh()
  elseif what == "key+" then
    local key = self:WhoKey(tr.who)
    local st = key ~= nil and self:StateFor(key)
    if not (st and st.ready) then self:Notify("Assign a character to this track first (and wait for it to load)"); return end
    local keys, L = Tracks.EditKeys(tr)
    local kr = self:RecTime(CamKeys.snap(tl.t, fps))
    local i = self:PoseKeyAt(tr, tl.t)
    if i then kr = keys[i].r end
    if L then
      local li = tr.layer
      local _, added, nb = Tracks.LayerKey(L, kr, self:CapturePose(st), function(rr) return self:TrackPoseNamed(tr, rr, li - 1) end, 1e-4)
      if added == nil then self:Notify("Nothing under the layer here to key over"); return end
      local note = (L.weight or 1) < 1 and string.format(" - the layer is at %d%%, so it shows less", math.floor(L.weight * 100 + 0.5)) or ""
      self:Notify(string.format("%s: %s key %s, %d bones changed (%d keys)%s", name, L.name or "layer",
        added and "added" or "replaced", nb or 0, #L.keys, note))
      refresh()
    else
      local _, added = Tracks.PoseSet(tr.keys, kr, self:CapturePose(st), 1e-4)
      local note = inside and " - pose keys play only where no clip is; + Layer keys over clips" or ""
      self:Notify(string.format("%s: pose key %s (%d keys)%s", name, added and "added" or "replaced", #tr.keys, note))
    end
  elseif what == "key-" then
    local keys = Tracks.EditKeys(tr)
    local i = self:PoseKeyAt(tr, tl.t)
    if i then
      table.remove(keys, i)
      self:Notify(string.format("%s: key removed (%d left)", name, #keys))
      refresh()
    else
      self:Notify("No key here (the pink marks on the timeline)")
    end
  elseif what == "interp" or what == "hold" then
    local keys = Tracks.EditKeys(tr)
    local i = self:PoseKeyAt(tr, tl.t)
    if not i then self:Notify("Go to a key first (the pink marks on the timeline)"); return end
    local k = keys[i]
    local m = Tracks.InterpOf(k)
    if what == "hold" then m = m == "step" and "auto" or "step" else m = Tracks.NextInterp(m) end
    Tracks.SetInterp(k, m)
    local why = {auto = "smooth curve through the keys", ease = "slows into and out of this key",
      linear = "straight to the next key", step = "holds until the next key (a cut)"}
    self:Notify(string.format("Key interpolation: %s - %s", Tracks.INTERP_LABEL[m], why[m]))
    refresh()
  elseif what == "layer" then
    local n = #(tr.layers or {})
    if n == 0 then self:Notify("No layers yet: + Layer adds one"); return end
    tr.layer = ((tr.layer or 0) + 1) % (n + 1)
    local L = tr.layers[tr.layer]
    self:Notify(L and string.format("Keying %s (%s): + Key stores only the bones you change", L.name, Tracks.LAYER_MODE_LABEL[L.mode])
      or "Keying the pose keys (under the layers)")
  elseif what == "layer+" then
    tr.layers = tr.layers or {}
    local L = Tracks.NewLayer({name = "Layer " .. (#tr.layers + 1)})
    table.insert(tr.layers, L)
    tr.layer = #tr.layers
    self:Notify(string.format("%s: %s added (additive) - pose the character and + Key; it plays over the clips and keys", name, L.name))
  elseif what == "lmode" or what == "w-" or what == "w+" or what == "lmute" or what == "ldel" then
    local _, L = Tracks.EditKeys(tr)
    if not L then self:Notify("Pick a layer first (Layer >)"); return end
    if what == "lmode" then
      local li = tr.layer
      Tracks.SetLayerMode(L, L.mode == "add" and "override" or "add", function(rr) return self:TrackPoseNamed(tr, rr, li - 1) end)
      self:Notify(L.mode == "add" and (L.name .. ": additive - adds its changes to what's below")
        or (L.name .. ": override - replaces what's below on the bones it holds"))
    elseif what == "w-" or what == "w+" then
      L.weight = math.max(0, math.min(1, math.floor((L.weight or 1) * 10 + 0.5) / 10 + (what == "w+" and 0.1 or -0.1)))
      self:Notify(string.format("%s: weight %d%%", L.name, math.floor(L.weight * 100 + 0.5)))
    elseif what == "lmute" then
      L.mute = not L.mute
    elseif what == "ldel" then
      if not confirm("ldel", "Click Del layer again to remove " .. (L.name or "the layer") .. " and its keys") then return end
      table.remove(tr.layers, tr.layer)
      tr.layer = math.min(tr.layer, #tr.layers)
      self:Notify(string.format("%s: layer removed (%d left)", name, #tr.layers))
    end
    refresh()
  elseif what == "blend" then
    if not needClip() then return end
    if e.i == 1 then self:Notify("The first clip has nothing before it to blend from"); return end
    e.clip.blend = Tracks.NextBlend(e.clip.blend)
    if e.clip.blend == 0 then e.clip.blend = nil end
    self:Notify(e.clip.blend and string.format("%s: clip crossfades in from the one before over %g s", name, e.clip.blend)
      or (name .. ": clip cuts in (no crossfade)"))
    refresh()
  elseif what == "action" then
    if self:WhoKey(tr.who) == nil then self:Notify("Assign a character to this track first"); return end
    self:OpenActionPicker(idx)
  end
end

------------------------------------------------------------------------------
-- game actions into a track: the character is let go, plays the action, is
-- recorded until it ends, and the recording goes in as a clip at the playhead
------------------------------------------------------------------------------

function Poser:ActionCatalog()
  if not self.actions then
    local ok, list = pcall(PoserActions.Load)
    self.actions = ok and list or {}
    plog.log("actions: %d in the catalog%s", #self.actions, ok and "" or (": " .. tostring(list)))
  end
  return self.actions
end

function Poser:ClipCatalog()
  if not self.clips then
    local ok, list = pcall(PoserActions.Clips)
    self.clips = ok and list or {}
    plog.log("actions: %d animation clips known%s", #self.clips, ok and "" or (": " .. tostring(list)))
  end
  return self.clips
end

function Poser:OpenActionPicker(trackIdx)
  self.actPick = {track = trackIdx, query = "", page = 0}
  self:ActionCatalog()
  self:Notify("Type to search the game's actions, click one to record it into the track")
end

function Poser:CloseActionPicker() self.actPick = nil end

-- play an animation clip by name on a character (its animator, base layer,
-- holding the last frame)
local clipPlay
function Poser.PlayClip(model, name)
  if not clipPlay then
    clipPlay = {
      m = tolua.getmethod(typeof('Panda.ZGame.AnimCompBase'), 'PlayManualClip', typeof('System.String'), typeof('Panda.ZAnim.EAnimLayer'),
        typeof('System.Single'), typeof('System.Single'), typeof('System.Boolean'), typeof('System.Boolean'),
        typeof('System.Int32'), typeof('System.Single'), typeof('System.Double')),
      layer = System.Enum.ToObject(typeof('Panda.ZAnim.EAnimLayer'), 0),
    }
  end
  local ok, comp = pcall(function() return model.AnimComp end)
  if not ok or comp == nil then comp = tolua.getmethod(model:GetType(), 'get_AnimComp'):Call(model) end
  clipPlay.m:Call(comp, name, clipPlay.layer, 0.1, 0, false, true, -1, 1, -1)
end

-- how long an action / clip runs (seconds), from the game; nil if unknown
function Poser.ActionLength(entry, model)
  local gender
  pcall(function() gender = model:GetLuaAttrGender() end)
  if type(gender) ~= "number" then
    pcall(function() gender = Z.ContainerMgr.CharSerialize.charBase.gender end)
  end
  gender = tonumber(gender) or 1
  local len
  if entry.clip then
    pcall(function()
      local mgr = Panda.ZAnim.ZAnimClipManager.Instance
      len = mgr:GetClipLength(entry.clip)
      if not (type(len) == "number" and len > 0) then len = mgr:GetClipLength("bin/ecs/anim/" .. entry.clip) end
    end)
  else
    pcall(function()
      local info = Z.ZAnimActionPlayMgr:GetActionAnimInfoByActionId(entry.id)
      len = info:GetTotalTime(gender)
      if not (type(len) == "number" and len > 0) then len = info:GetDefaultClipLength(gender) end
    end)
  end
  if type(len) == "number" and len > 0 and len < 600 then return len end
  return nil
end

-- after recording: the game stops playing it (else it keeps coming back)
function Poser.StopAction(model, key)
  pcall(function() Z.ZAnimActionPlayMgr:ResetAction(model) end)
  pcall(function()
    local data = memberList()[key]
    if data then
      if data.baseData then data.baseData.isActionState = false end
      if data.actionData then data.actionData.actionId = 0 end
    end
  end)
end

function Poser:StartActionBake(trackIdx, entry)
  local tl = self:Timeline()
  local tr = tl.tracks[trackIdx]
  local key = tr and self:WhoKey(tr.who)
  if key == nil then self:Notify("This track has no character"); return end
  if self.rec and self.rec.recording then self:Notify("Stop the recording first"); return end
  local data = memberList()[key]
  local model = data and data.baseData and data.baseData.model
  if not model then self:Notify("Can't find the character"); return end
  local ok, bt = pcall(function() return boneTransformManager:Get(key) end)
  if not (ok and bt) then self:Notify("Can't read the character's skeleton"); return end
  -- let go of the character so the game can animate it
  local st = self.states[key]
  if st then
    pcall(st.Release, st, true)
    self.states[key] = nil
    if self.current == st then self.current = nil end
  end
  tl.playing = false
  local rec, fx = self:NewRecorder(), nil
  if cfg.record == nil or cfg.record.effects ~= false then fx = self:NewFxRecorder() end
  local src = {model = model, binders = bt.binders, photo = true, uid = modelUid(model)}
  self.bake = {key = key, track = tr, entry = entry, r = self:RecTime(tl.t), rec = rec, fx = fx, t0 = now(),
    model = model, maxSeconds = (cfg.record and cfg.record.actionMaxSeconds) or 15}
  local pok, perr = pcall(function()
    if entry.clip then
      Poser.PlayClip(model, entry.clip)
    else
      Z.ZAnimActionPlayMgr:PlayAction(model, entry.id, false, 0, -1, true, 0, false, true, 0, 0)
    end
  end)
  if not pok then
    plog.log("actions: can't play %s (%s): %s", entry.name, tostring(entry.id or entry.clip), tostring(perr))
    self:Notify("Can't play that action: " .. tostring(perr))
    self.bake = nil
    return
  end
  self.bake.length = Poser.ActionLength(entry, model)
  rec:Start(src, now())
  if fx then fx:Begin() end
  self:CloseActionPicker()
  plog.log("actions: recording %s (%s) on %s, length %s", entry.name, tostring(entry.id or entry.clip), tostring(memberName(data)),
    self.bake.length and string.format("%.2f s", self.bake.length) or "unknown (stops when it ends)")
  self:Notify(string.format("Recording '%s'... it goes in when the action ends (Rec / %s stops it early)", entry.name, keyLabel("record")))
end

-- every frame while an action is being recorded
function Poser:TickActionBake()
  local b = self.bake
  if not b then return end
  local rec = b.rec
  local before = #rec.frames
  rec:Tick(now())
  if #rec.frames > before then
    local f = rec.frames[#rec.frames]
    if cfg.weaponsFollow ~= false then self:RecordWeapons(rec, f) end
    if b.fx then b.fx:Sample(f.t, f.gp or {x = 0, y = 0, z = 0}) end
  end
  local t = now() - b.t0
  if b.length then
    -- the game says how long it runs
    if t >= b.length + 0.05 then return self:FinishActionBake("done") end
    if t >= b.maxSeconds and b.length > b.maxSeconds then return self:FinishActionBake("time limit") end
    return
  end
  if b.entry.clip then
    -- a clip holds its last frame: it's over once the pose stops changing
    if #rec.frames > before then
      if (rec.static or 0) > (b.lastStatic or 0) then b.still = (b.still or 0) + 1 else b.still = 0; b.moved = true end
      b.lastStatic = rec.static or 0
    end
    if t > 0.5 and (b.still or 0) >= 12 then
      return self:FinishActionBake(b.moved and "the clip ended" or "the clip didn't play (check the name)")
    end
  else
    local ok, aid = pcall(function() return math.floor(b.model:GetLuaAttrActionInfoActionId()) end)
    if ok then
      if aid == b.entry.id then b.seen = true
      elseif b.seen and t > 0.2 then return self:FinishActionBake("the action ended") end
    end
    if not b.seen and t > 2 then return self:FinishActionBake("the action didn't start") end
  end
  if t >= b.maxSeconds then return self:FinishActionBake("time limit") end
end

-- photo mode's Combat Mode tab: the player fights, so the poser lets go of
-- everything (playback, characters, movement, position, camera) until another
-- tab is picked. F9 recording keeps going, to record the fight.
function Poser:InCombatTab()
  if not cameraView() then return false end
  local ok, pt, battle = pcall(function() return Z.DataMgr.Get("camerasys_data").CameraPatternType, E.TakePhotoSate.Battle end)
  return ok and battle ~= nil and pt == battle
end

function Poser:CheckCombatTab()
  local combat = self:InCombatTab()
  if combat == (self.combat == true) then return end
  if combat then
    self.combat = true
    local tl = self:Timeline()
    tl.playing = false
    if self.bake then self:CancelActionBake() end
    self:CloseActionPicker()
    if self.drag then self:EndDrag() end
    for key, st in pairs(self.states) do pcall(st.Release, st, true) end
    self.states, self.current = {}, nil
    for _, take in ipairs(self.takes or {}) do if take.fx then pcall(take.fx.Hide, take.fx) end end
    if self.fxrec then pcall(self.fxrec.Hide, self.fxrec) end
    self:ReleaseMobs()
    self:SetPositionOverride(false)
    self:SetMovementBlocked(false)
    local fc = freeCam()
    if fc and fc.active then pcall(fc.DisableFreeCam, fc) end
    plog.log("combat mode: poser let go of everything")
    self:Notify("Combat Mode: the poser lets go until you switch tabs (F9 still records)")
  else
    self.combat = nil
    if self.enabled then self:SetMovementBlocked(true) end
    plog.log("combat mode left: poser back")
    self:Notify("Poser back: click a point to pose, or scrub the timeline")
  end
end

-- Photo mode has its own keys for its side panels ("Hide left popup" / "Hide
-- right popup"). When a poser key (or typing in a search) is the
-- same key, the game hides the panel too; its interface key then only brings
-- back the right panel's title bar. A panel that closes on a frame the poser
-- took a key is opened again.
function Poser:PoserKeyDown()
  if self:UiTyping() then return nil end
  local alt = keyboard.GetKey(KeyCode.LeftAlt) or keyboard.GetKey(KeyCode.RightAlt)
  local altOnly = {
    toggleWeapon = true, toggleGizmo = true, toggleFx = true, toggleFurniture = true,
    toggleTimeline = true, togglePoses = true, toggleChars = true,
    addLight = true, lightType = true, lightColor = true,
    rotXPos = true, rotXNeg = true, rotYPos = true, rotYNeg = true, rotZPos = true, rotZNeg = true,
  }
  for action, code in pairs(K) do
    if keyboard.GetKeyDown(code) then
      if (altOnly[action] and alt) or (not altOnly[action] and not alt) then
        return cfg.keys[action]
      end
    end
  end
  if self.actPick or self.charTyping or Poser._prompt then
    for _, k in ipairs(PoserActions.KEYS) do
      local code = KeyCode[k[1]]
      if code and keyboard.GetKeyDown(code) then return k[1] end
    end
  end
end

function Poser:GuardGamePanels()
  local view = cameraView()
  if not view then self.panelSeen = nil; return end
  local key = self.enabled and self:PoserKeyDown() or nil
  if key then self.panelKeyFrame, self.panelKey = self.frame, key end
  -- the game may handle the key before or after the poser in a frame
  local recent = self.panelKeyFrame and self.frame - self.panelKeyFrame <= 1 and self.panelKey
  local right, left = view.isOpenTeamPanel_, view.isPcSideNodesShow_
  local seen = self.panelSeen
  if seen and recent then
    if seen.right == true and right == false then
      local ok = pcall(view.setRightPanelVisible, view, true)
      if ok then right = true end
      plog.log("game's right panel closed on poser key %s: %s", tostring(recent), ok and "opened again" or "couldn't reopen")
    end
    if seen.left == true and left == false then
      local ok = pcall(view.setPcSideNodesVisibleByShortcut, view, true)
      if ok then left = true end
      plog.log("game's left panel closed on poser key %s: %s", tostring(recent), ok and "opened again" or "couldn't reopen")
    end
  end
  self.panelSeen = {right = right, left = left}
end

-- stop recording an action without adding it
function Poser:CancelActionBake()
  local b = self.bake
  if not b then return end
  self.bake = nil
  pcall(b.rec.Stop, b.rec)
  if b.fx then pcall(b.fx.End, b.fx); pcall(b.fx.Clear, b.fx) end
  Poser.StopAction(b.model, b.key)
  plog.log("actions: %s cancelled", tostring(b.entry and b.entry.name))
end

function Poser:FinishActionBake(why)
  local b = self.bake
  if not b then return end
  self.bake = nil
  b.rec:Stop()
  if b.fx then b.fx:End() end
  Poser.StopAction(b.model, b.key)
  local tl = self:Timeline()
  -- exactly the length the game gives
  if b.length then
    while #b.rec.frames > 2 and b.rec.frames[#b.rec.frames].t > b.length + 1e-3 do table.remove(b.rec.frames) end
  end
  -- a clip that never moved isn't worth a clip; a held last frame is trimmed
  if b.entry.clip and not b.length and not b.moved then b.rec.frames = {} end
  if b.entry.clip and not b.length and (b.still or 0) > 1 then
    for _ = 1, math.min(b.still - 1, #b.rec.frames - 2) do table.remove(b.rec.frames) end
  end
  if #b.rec.frames < 2 then
    self:Notify("Nothing recorded: " .. tostring(why))
    plog.log("actions: %s: nothing recorded (%s)", b.entry.name, tostring(why))
    if b.fx then b.fx:Clear() end
    self:SeekTimeline(tl.t)
    return
  end
  self.takes[#self.takes + 1] = {rec = b.rec, fx = b.fx, name = b.entry.name}
  local clip = Tracks.NewClip(#self.takes)
  local tr = b.track
  -- into the track at the playhead: inside a clip it's split there
  local layout = self:Layout(tr)
  local e, _, inside = Tracks.Locate(layout, b.r)
  local at
  if #layout == 0 then
    tr.start, at = b.r, 1
  elseif inside then
    local second = Tracks.Split(tr, layout, b.r)
    at = second or (e.i + 1)
  elseif b.r < layout[1].s0 then
    tr.start, at = b.r, 1
  else
    at = #tr.clips + 1
  end
  table.insert(tr.clips, at, clip)
  plog.log("actions: %s recorded (%.1f s, %s), clip %d of %s", b.entry.name, b.rec:Duration(), tostring(why), at, tostring(tr.name))
  self:Notify(string.format("'%s' added to %s (%.1f s)", b.entry.name, tr.name or "the track", b.rec:Duration()))
  self:SeekTimeline(tl.t)
end

function Poser:ActPanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.actPanel
  if not (P and P.visible) then return false end
  local ox, oy = panelOrigin(P)
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    for _, c in ipairs(w.cells) do
      if c.on ~= false and x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
    end
  end
  return true
end

function Poser:ActionMatches()
  local ap = self.actPick
  if not ap then return {} end
  ap.mode = ap.mode or "menu"
  local sig = ap.query .. "|" .. ap.mode
  if ap.lastSig ~= sig or not ap.matches then
    local clips = ap.mode == "clips" and self:ClipCatalog() or {}
    ap.matches = PoserActions.Pick(self:ActionCatalog(), clips, ap.mode, ap.query)
    -- nothing in the menu list: fall back to every action
    ap.widened = nil
    if #ap.matches == 0 and ap.mode == "menu" and ap.query ~= "" then
      ap.matches = PoserActions.Pick(self:ActionCatalog(), {}, "actions", ap.query)
      ap.widened = true
    end
    ap.lastSig = sig
    ap.page = 0
  end
  return ap.matches
end

function Poser:ActClick(cell)
  local ap = self.actPick
  if not (ap and cell and cell.value) then return end
  local per = TRK.ACOLS * TRK.AROWS
  local list = self:ActionMatches()
  if cell.value == "close" then self:CloseActionPicker()
  elseif cell.value == "clear" then ap.query = ""
  elseif cell.value == "all" then
    local nextMode = {menu = "actions", actions = "clips", clips = "menu"}
    ap.mode = nextMode[ap.mode or "menu"]
  elseif cell.value == "page-" then ap.page = math.max(0, ap.page - 1)
  elseif cell.value == "page+" then ap.page = math.min(math.max(0, math.ceil(#list / per) - 1), ap.page + 1)
  else
    local n = tonumber(cell.value:match("^item:(%d+)$"))
    local entry = n and list[ap.page * per + n]
    if entry then self:StartActionBake(ap.track, entry) end
  end
end

-- typing into the search while the picker is open
local Input_inputString
pcall(function() Input_inputString = tolua.getproperty(typeof('UnityEngine.Input'), 'inputString') end)
function Poser:TypedText()
  local ok, typed = pcall(function() return UnityEngine.Input.inputString end)
  if not (ok and type(typed) == "string") and Input_inputString then
    ok, typed = pcall(function() return Input_inputString:Get(nil, nil) end)
  end
  if not (ok and type(typed) == "string" and typed ~= "") then
    typed = ""
    local KC = keyboard.KeyCode
    for _, k in ipairs(PoserActions.KEYS) do
      local code = KC[k[1]]
      if code and keyboard.GetKeyDown(code) then typed = typed .. k[2] end
    end
  end
  return typed
end
function Poser:ActionTyping()
  local ap = self.actPick
  if not ap then return end
  local typed = self:TypedText()
  if typed ~= "" then ap.query = PoserActions.Type(ap.query, typed) end
  if keyboard.GetKeyDown and keyboard.KeyCode.Escape and keyboard.GetKeyDown(keyboard.KeyCode.Escape) then self:CloseActionPicker() end
end

function Poser:UpdateActionPanel(mp)
  local hud = self.hud
  local P = hud.actPanel
  if not P then return end
  -- the picker only lives while the tracks panel is shown (else it would keep
  -- swallowing key presses out of sight)
  if self.actPick and not (self.showTimeline == true and self.showTracks == true) then self.actPick = nil end
  local show = self.actPick ~= nil
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  local inside, _, hcell = self:ActPanelAt(mp)
  if inside then self.panelHover = true end
  local ap = self.actPick
  local list = self:ActionMatches()
  local per = TRK.ACOLS * TRK.AROWS
  local pages = math.max(1, math.ceil(#list / per))
  local tr = self:Timeline().tracks[ap.track]
  local title = string.format("<b>Add an action</b> to %s   type to search: <color=#ffd060>%s_</color>   <color=#9a9a9a>%d %s, page %d/%d</color>",
    tr and tr.name or "?", ap.query, #list, ap.widened and "found in all actions" or "found", ap.page + 1, pages)
  if P.lastTitle ~= title then setProp(P.title.text, 'UnityEngine.UI.Text', 'text', title); P.lastTitle = title end
  local function paint(c, state)
    if c.state == state then return end
    c.state = state
    setColor(c.bg.img, state == "hover" and CELL_HOVER or CELL_OFF, 1)
  end
  for _, c in ipairs(P.widgets[1].cells) do
    if c.value == "all" then
      local text = ({menu = "Emote menu", actions = "All actions", clips = "Clips"})[ap.mode or "menu"]
      if c.text ~= text then setProp(c.label.text, 'UnityEngine.UI.Text', 'text', text); c.text = text end
    end
    paint(c, hcell == c and "hover" or "off")
  end
  for n, c in ipairs(P.grid.cells) do
    local e = list[ap.page * per + n]
    local on = e ~= nil
    if c.on ~= on then c.on = on; c.bg.go:SetActive(on); c.label.go:SetActive(on) end
    if on then
      local text
      if e.typed then text = string.format("<color=#ffd060>Play clip \"%s\"</color>", e.name)
      elseif e.clip then text = e.name
      else text = e.internal and e.internal ~= e.name and string.format("%s  <color=#9a9a9a>%s</color>", e.name, e.internal) or e.name end
      if c.text ~= text then setProp(c.label.text, 'UnityEngine.UI.Text', 'text', text); c.text = text end
      paint(c, hcell == c and "hover" or "off")
    end
  end
end

function Poser:UpdateTracksPanel(mp)
  local hud = self.hud
  local P = hud.trPanel
  if not P then return end
  local show = self.showTimeline == true and self.showTracks == true
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  local inside, hw, hcell = self:TrPanelAt(mp)
  if inside then self.panelHover = true end
  local tl = self:Timeline()
  local pages = math.max(1, math.ceil(#tl.tracks / TRK.ROWS))
  self.trPage = math.min(self.trPage or 0, pages - 1)
  local title = string.format("<b>Tracks</b>   <color=#9a9a9a>%d tracks, %d takes%s</color>", #tl.tracks, #self.takes,
    pages > 1 and string.format(", page %d/%d", self.trPage + 1, pages) or "")
  if #tl.tracks == 0 then title = title .. "   <color=#9a9a9a>record (" .. keyLabel("record") .. ") or + Track for pose keys</color>" end
  if P.lastTitle ~= title then setProp(P.title.text, 'UnityEngine.UI.Text', 'text', title); P.lastTitle = title end

  local winner = {}
  for i, tr in ipairs(tl.tracks) do
    local key = not tr.mute and self:WhoKey(tr.who)
    if key ~= nil and key ~= false then winner[key] = i end
  end
  local function paint(c, state)
    if c.state == state then return end
    c.state = state
    setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or state == "sel" and {0.28, 0.3, 0.4}
      or state == "off-label" and CV_LABEL_BG or state == "dis" and {0.12, 0.12, 0.14} or CELL_OFF, 1)
    setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color', state == "on" and Color.New(0.08, 0.08, 0.08, 1)
      or state == "dis" and Color.New(0.45, 0.45, 0.45, 1) or Color.New(1, 1, 1, 1))
  end
  local function setText(c, text)
    if c.text ~= text then setProp(c.label.text, 'UnityEngine.UI.Text', 'text', text); c.text = text end
  end
  for _, c in ipairs(P.widgets[1].cells) do paint(c, (hw == P.widgets[1] and hcell == c) and "hover" or "off") end
  do
    local row = P.audioRow
    local a = tl.audio
    local au = self.audio
    local info
    if not a then info = "<color=#9a9a9a>♪ no audio - Load WAV</color>"
    else
      local state = ""
      if au and au.err then state = " <color=#ff7070>error</color>"
      elseif au and au:Loading() then state = string.format(" <color=#ffb060>loading %d%%</color>", math.floor(au:Progress() * 100))
      elseif not (au and au.ready) then state = " <color=#ff7070>missing</color>" end
      info = string.format("♪ <b>%s</b> %.2f s %d%%%s%s", FXT.Audio.BaseName(a.path), a.start or 0,
        math.floor((a.volume or 1) * 100 + 0.5), a.mute and " <color=#9a9a9a>muted</color>" or "", state)
    end
    setText(row.label, info)
    paint(row.label, (hw == row and hcell == row.label) and "hover" or "off-label")
    for _, c in ipairs(row.cells) do
      if c.action then
        local dis = a == nil and c.action ~= "aload"
        if c.action == "avol+" and a then dis = (a.volume or 1) >= 1 end
        if c.action == "avol-" and a then dis = (a.volume or 1) <= 0 end
        c.disabled = dis
        local active = c.action == "amute" and a ~= nil and a.mute == true
        paint(c, dis and "dis" or (active and "on" or ((hw == row and hcell == c) and "hover" or "off")))
      end
    end
  end
  local r = self:RecTime(tl.t)
  for row_i = 1, TRK.ROWS do
    local row = P.rows[row_i]
    local idx = self.trPage * TRK.ROWS + row_i
    local tr = tl.tracks[idx]
    local on = tr ~= nil
    if row.on ~= on then
      row.on = on
      row.swatch.go:SetActive(on)
      for _, c in ipairs(row.cells) do
        if not c.blank then c.bg.go:SetActive(on); c.label.go:SetActive(on) end
      end
    end
    if on then
      local layout = self:Layout(tr)
      local e, _, insideClip = Tracks.Locate(layout, r)
      local who = self:CharName(tr.who)
      local key = self:WhoKey(tr.who)
      local note = ""
      if tr.mute then note = "  <color=#9a9a9a>(muted)</color>"
      elseif key ~= nil and winner[key] ~= idx then note = "  <color=#ffb060>(overridden)</color>" end
      setText(row.label1, string.format("<b>%s</b> %s%s", tr.name or ("Track " .. idx),
        who and ("· " .. who) or "<color=#ffb060>· no character</color>", note))
      local info
      if e and insideClip then
        local take = self:TakeObj(e.clip.take)
        local trimmed = (e.clip.clipIn or e.clip.clipOut) and " trimmed" or ""
        local bl = e.clip.blend and string.format(" <color=#9a9a9a>fade %g s</color>", e.clip.blend) or ""
        info = string.format("clip %d/%d: %s  %.1f s%s%s", e.i, #layout, take and take.name or "?", e.b - e.a, trimmed, bl)
      else
        info = string.format("<color=#9a9a9a>%d clips, %d pose keys</color>", #layout, #tr.keys)
      end
      setText(row.label2, info)
      local ekeys, L = Tracks.EditKeys(tr)
      local nl = #(tr.layers or {})
      local linfo
      if L then
        linfo = string.format("<b>%s</b> %d/%d  %s %d%%%s  <color=#9a9a9a>%d keys</color>", L.name or "Layer", tr.layer, nl,
          L.mode == "add" and "add" or "over", math.floor((L.weight or 1) * 100 + 0.5), L.mute and " <color=#ffb060>muted</color>" or "", #L.keys)
      else
        linfo = nl > 0 and string.format("<color=#9a9a9a>keying pose keys · %d layers over them</color>", nl)
          or "<color=#9a9a9a>no layers</color>"
      end
      setText(row.label3, linfo)
      local sel = tl.selTrack == idx
      for _, c in ipairs({row.label1, row.label2, row.label3}) do
        paint(c, sel and "sel" or ((hw == row and hcell == c) and "hover" or "off-label"))
      end
      local col = TLX.COLORS[(idx - 1) % #TLX.COLORS + 1]
      if row.swatch.col ~= col then row.swatch.col = col; setColor(row.swatch.img, col, 1) end
      local keyHere = self:PoseKeyAt(tr, tl.t)
      for _, c in ipairs(row.cells) do
        local a = c.action
        if a then
          local active, dis = false, false
          if a == "mute" then active = tr.mute == true
          elseif a == "place" then active = tr.place ~= nil; dis = #tr.clips == 0
          elseif a == "split" or a == "cutin" or a == "cutout" or a == "delclip" then dis = not (e and insideClip)
          elseif a == "untrim" then dis = not (e and insideClip and (e.clip.clipIn or e.clip.clipOut))
          elseif a == "join" then dis = not (e and insideClip and e.i > 1); active = e ~= nil and insideClip and e.clip.join == true
          elseif a == "key+" then active = keyHere ~= nil
          elseif a == "key-" then dis = keyHere == nil
          elseif a == "action" then dis = self.bake ~= nil or key == nil
          elseif a == "interp" then
            dis = keyHere == nil
            setText(c, keyHere and Tracks.INTERP_LABEL[Tracks.InterpOf(ekeys[keyHere])] or "Interp")
          elseif a == "layer" then dis = nl == 0; setText(c, L and string.format("Layer %d >", tr.layer) or "Layer >")
          elseif a == "lmode" then dis = L == nil; setText(c, L and Tracks.LAYER_MODE_LABEL[L.mode] or "Additive")
          elseif a == "w-" then dis = L == nil or (L.weight or 1) <= 0
          elseif a == "w+" then dis = L == nil or (L.weight or 1) >= 1
          elseif a == "lmute" then dis = L == nil; active = L ~= nil and L.mute == true
          elseif a == "ldel" then dis = L == nil
          elseif a == "blend" then
            dis = not (e and insideClip and e.i > 1); active = not dis and e.clip.blend ~= nil
            setText(c, (not dis and e.clip.blend) and string.format("Fade %gs", e.clip.blend) or "Blend")
          end
          c.disabled = dis
          paint(c, dis and "dis" or (active and "on" or ((hw == row and hcell == c) and "hover" or "off")))
        end
      end
    end
  end
end

function Poser:DragKeyFromMouse(d, mp)
  if not d.moved and math.abs(mp.x - d.x0) < 3 then return end
  d.moved = true
  local tl = self:Timeline()
  local P = self.hud.tlPanel
  local ox = panelOrigin(P)
  local u = math.max(0, math.min(1, (mp.x - ox - P.bar.x0) / (P.bar.x1 - P.bar.x0)))
  local t = CamKeys.snap(u * d.L, tl.fps)
  if t ~= d.key.t then
    d.key.t = t
    CamKeys.Sort(tl.keys)
    self:SeekTimeline(t)
  end
end

function Poser:CvPanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.cvPanel
  if not (P and P.visible) then return false end
  local ox, oy = panelOrigin(P)
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    if w.kind == "cvgraph" then
      if x >= w.x0 - 8 and x <= w.x1 + 8 and y >= w.y0 - 8 and y <= w.y1 + 8 then return true, w end
    else
      for _, c in ipairs(w.cells) do
        if not c.isLabel and x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
      end
    end
  end
  return true
end

-- the key whose segment the curve panel edits (the one under the playhead)
function Poser:CvKey()
  local tl = self:Timeline()
  local i = CamKeys.SegmentAt(tl.keys, tl.t)
  return i, i and tl.keys[i]
end

local function cvCurveChannel(ch) return ch == "all" and "x" or ch end

function Poser:CvClick(w, cell, mp)
  if not w then return end
  if w.kind == "cvgraph" then
    local _, k = self:CvKey()
    if not k then self:Notify("Add camera keys first (+ Key)"); return end
    local P = self.hud.cvPanel
    local ox, oy = panelOrigin(P)
    local c = CamKeys.curveOf(k, cvCurveChannel(self.cvChan or "all"))
    local best, bd
    for h = 1, 2 do
      local hx = ox + w.x0 + c[h * 2 - 1] * CV_G
      local hy = oy + w.y0 + c[h * 2] * CV_G
      local d = (mp.x - hx) ^ 2 + (mp.y - hy) ^ 2
      if d <= 14 * 14 and (not bd or d < bd) then best, bd = h, d end
    end
    if best then
      self.drag = {kind = "cvhandle", h = best, last = {x = mp.x, y = mp.y}}
      setCameraInputBlocked(true)
    end
  elseif cell then
    self:CurveButton(cell.value)
  end
end

function Poser:CurveHandleFromMouse(h, mp)
  local P = self.hud.cvPanel
  local g = P.graph
  local ox, oy = panelOrigin(P)
  local u = math.max(0, math.min(1, (mp.x - ox - g.x0) / CV_G))
  local v = math.max(0, math.min(1, (mp.y - oy - g.y0) / CV_G))
  local _, k = self:CvKey()
  if not k then return end
  local ch = self.cvChan or "all"
  local c = CamKeys.copyCurve(CamKeys.curveOf(k, cvCurveChannel(ch)))
  c[h * 2 - 1], c[h * 2] = u, v
  CamKeys.SetCurve(k, ch, c)
  if self:Timeline().applyCam then self:ApplyCameraKeys(self:Timeline().t) end
end

function Poser:CurveButton(id)
  local tl = self:Timeline()
  local i, k = self:CvKey()
  local ch = self.cvChan or "all"
  local function needKey()
    if not k then self:Notify("Add camera keys first (+ Key)") end
    return k ~= nil
  end
  local function refresh() if tl.applyCam then self:ApplyCameraKeys(tl.t) end end
  local function fp(key) return key.follow and self:FollowPos(key.follow) or nil end
  if id:sub(1, 5) == "chan:" then
    self.cvChan = id:sub(6)
  elseif id:sub(1, 7) == "preset:" then
    if not needKey() then return end
    for _, pr in ipairs(CamKeys.PRESETS) do
      if pr.id == id:sub(8) then
        CamKeys.SetCurve(k, ch, pr.c)
        self:Notify(string.format("Key %d: %s (%s)", i, pr.label, ch == "all" and "all channels" or CamKeys.CHANNEL_LABEL[ch]))
      end
    end
    refresh()
  elseif id == "copycurve" then
    if not needKey() then return end
    self.cvClip = CamKeys.copyCurve(CamKeys.curveOf(k, cvCurveChannel(ch)))
    self:Notify("Curve copied")
  elseif id == "pastecurve" then
    if not needKey() then return end
    if not self.cvClip then self:Notify("Copy a curve first"); return end
    CamKeys.SetCurve(k, ch, self.cvClip)
    refresh()
  elseif id:sub(1, 5) == "path:" then
    if not needKey() then return end
    local m = id:sub(6)
    k.interp = m ~= "spline" and m or nil
    refresh()
  elseif id == "frameprev" or id == "framenext" then
    tl.playing = false
    local step = (id == "framenext" and 1 or -1) / tl.fps
    self:SeekTimeline(CamKeys.snap(tl.t, tl.fps) + step)
  elseif id == "copykey" then
    if not needKey() then return end
    self.keyClip = CamKeys.copy(k)
    self:Notify(string.format("Camera key %d copied", i))
  elseif id == "pastekey" then
    if not self.keyClip then self:Notify("Copy a key first"); return end
    local nk = CamKeys.copy(self.keyClip)
    nk.t = CamKeys.snap(tl.t, tl.fps)
    local j = CamKeys.KeyNear(tl.keys, nk.t, 0.5 / tl.fps)
    if j then tl.keys[j] = nk else table.insert(tl.keys, nk) end
    CamKeys.Sort(tl.keys)
    self:Notify(string.format("Camera key pasted at frame %d", CamKeys.frameOf(nk.t, tl.fps)))
    refresh()
  elseif id:sub(1, 4) == "fov:" or id == "fovreset" then
    local fc = freeCam()
    if not fc then return end
    pcall(function() if not fc.active then fc:EnableFreeCam() end end)
    if id == "fovreset" then
      fc:SetFov(nil)
      self:Notify("Field of view back to the game's")
    else
      fc:SetFov((fc:GetFov() or 45) + tonumber(id:sub(5)))
      self:Notify(string.format("Field of view %.0f: + Key stores it", fc.fov or 0))
    end
  elseif id:sub(1, 4) == "spd:" then
    self:SetSpeedKey(tonumber(id:sub(5)))
  elseif id == "spddel" then
    local j = self:SpeedKeyAt(tl.t)
    if j then
      local r = self:RecTime(tl.t)  -- stay on this moment of the recording
      table.remove(tl.speedKeys, j)
      self:SeekTimeline(TimeWarp.TimeFor(tl.speedKeys, r))
      self:Notify("Speed key removed")
    else
      self:Notify("No speed key here (the green marks on the timeline)")
    end
  elseif id:sub(1, 5) == "tilt:" or id == "tiltreset" then
    -- the camera's dutch angle now; + Key stores it
    local fc = freeCam()
    if not fc then return end
    local ok, err = pcall(function()
      if not fc.active then fc:EnableFreeCam() end
      local r = fc.rot
      local z = id == "tiltreset" and 0 or ((r.z + 180) % 360 - 180) + tonumber(id:sub(6))
      fc.rot = Vector3.New(r.x, r.y, z)
      fc:CommitPos()
      self:Notify(string.format("Tilt %.0f: + Key stores it", z))
    end)
    if not ok then plog.log("tilt: %s", tostring(err)) end
  elseif id == "near" or id == "far" then
    if not needKey() then return end
    CamKeys.SetDistance(k, k.dist * (id == "near" and 0.8 or 1.25), fp(k))
    refresh()
  elseif id == "focus" then
    if not needKey() then return end
    local f = fp(k)
    local pos = CamKeys.position(CamKeys.worldTarget(k, f), k.dist, k.ang)
    local d = self:FocusDistance(pos, k.ang)
    CamKeys.SetDistance(k, d, f)
    self:Notify(string.format("Key %d turns around a point %.2f m ahead", i, d))
    refresh()
  elseif id == "follow" then
    if not needKey() then return end
    if k.follow then
      CamKeys.SetFollow(k, nil, fp(k))
      self:Notify(string.format("Key %d stopped following", i))
    else
      local st = self.current
      if not (st and st.ready and self.selected and bones[self.selected]) then
        self:Notify("Select a character's point to follow")
        return
      end
      local f = {key = st.key, self = isSelfKey(st.key) or nil, bone = bones[self.selected].name}
      local pos = self:FollowPos(f)
      if not pos then self:Notify("Can't find that point"); return end
      CamKeys.SetFollow(k, f, pos)
      self:Notify(string.format("Key %d follows %s (set it on both keys of a shot)", i, bones[self.selected].label or f.bone))
    end
    refresh()
  end
end

local function cellPaint(c, state)
  if c.state == state then return end
  c.state = state
  setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or state == "label" and CV_LABEL_BG or CELL_OFF, 1)
  setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color', state == "on" and Color.New(0.08, 0.08, 0.08, 1) or Color.New(1, 1, 1, 1))
end

local function setPos(img, x, y)
  setProp(img.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(x, y))
end

------------------------------------------------------------------------------
-- graph view (above the timeline and curve panel): what the interpolation
-- does over the whole timeline - the camera's channels, or the selected
-- bone's rotation on the selected track (clips, keys, layers, crossfades).
-- Time runs along the same x as the timeline bar; click or drag to scrub.
------------------------------------------------------------------------------

TLX.GRAPH = {H = 170, N = 120, TICKS = 64,
  HEAD = {{"src:cam", "Camera"}, {"src:bone", "Bone"}, {"src:speed", "Speed"}, {"grp:pos", "Position"}, {"grp:ang", "Angles"}, {"grp:lens", "Dist / FOV"}}}

function Hud:BuildGraphPanel()
  local fs = cfg.hud.fontSize or 17
  local G = TLX.GRAPH
  local W = TL_W
  local H = ROW_H + G.H + 2 * PAD + 8
  local P = {w = W, h = H, widgets = {}, visible = false, centered = true, margin = {x = 0, y = 0}}
  self.grPanel = P
  local root = UnityEngine.GameObject.New("GraphPanel")
  root.transform:SetParent(self.root.transform, false)
  local bg = root:AddComponent(typeof('UnityEngine.UI.Image'))
  setProp(bg, 'UnityEngine.UI.Graphic', 'raycastTarget', true)
  setColor(bg, {0.05, 0.05, 0.07, 0.86})
  local rrt = root:GetComponent(typeof('UnityEngine.RectTransform'))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMin', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'anchorMax', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'pivot', Vector2.New(0.5, 0))
  setProp(rrt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(W, H))
  P.root, P.rt = root, rrt
  local x0, inner = PAD, W - 2 * PAD
  local ty = H - PAD - ROW_H
  P.title = self:NewLabel(root, "Title", x0, ty, inner - #G.HEAD * 104, ROW_H, fs - 1, 3, "")
  local head = {kind = "grbtn", cells = {}}
  for n, b in ipairs(G.HEAD) do
    local x = x0 + inner - (#G.HEAD - n + 1) * 104
    local c = {x0 = x, y0 = ty + 2, x1 = x + 100, y1 = ty + ROW_H - 2, value = b[1]}
    c.bg = self:NewImage(root, "Gr" .. b[1], x, ty + 2, 100, ROW_H - 4, CELL_OFF)
    c.label = self:NewLabel(root, "Gr" .. b[1] .. "T", x, ty + 2, 100, ROW_H - 4, fs - 3, 4, b[2])
    head.cells[n] = c
  end
  P.head = head
  table.insert(P.widgets, head)
  local plot = {kind = "grplot", x0 = x0, y0 = PAD + 2, x1 = x0 + inner, y1 = PAD + 2 + G.H, cells = {}}
  self:NewImage(root, "GrBg", plot.x0, plot.y0, inner, G.H, {0.12, 0.12, 0.15})
  plot.zero = self:NewImage(root, "GrZero", plot.x0, plot.y0, inner, 1, {0.3, 0.3, 0.36})
  plot.ticks = {}
  for k = 1, G.TICKS do
    local t = self:NewImage(root, "GrTick" .. k, plot.x0, plot.y0, 1, G.H, {1, 1, 1, 0.18})
    t.go:SetActive(false)
    plot.ticks[k] = t
  end
  plot.segs = {}
  for ch = 1, 3 do
    plot.segs[ch] = {}
    for j = 1, G.N - 1 do plot.segs[ch][j] = self:MakeSegment("GrS" .. ch .. "_" .. j, 2, root) end
  end
  -- a square on every curve at every key: drag it up/down to change the value
  plot.dots = {}
  for ch = 1, 3 do
    plot.dots[ch] = {}
    for k = 1, G.TICKS do
      local dt = self:NewImage(root, "GrDot" .. ch .. "_" .. k, plot.x0, plot.y0, 8, 8, {1, 1, 1})
      dt.go:SetActive(false)
      plot.dots[ch][k] = dt
    end
  end
  -- tangent handles of the selected bone key
  plot.tanSegs, plot.tanEnds = {}, {}
  for h = 1, 2 do
    plot.tanSegs[h] = self:MakeSegment("GrTanS" .. h, 1, root)
    setColor(plot.tanSegs[h].img, {0.85, 0.85, 0.9}, 1)
    plot.tanEnds[h] = self:NewImage(root, "GrTanE" .. h, plot.x0, plot.y0, 9, 9, h == 1 and {0.4, 0.8, 1} or {1, 0.45, 0.45})
    plot.tanEnds[h].go:SetActive(false)
  end
  plot.head = self:NewImage(root, "GrHead", plot.x0, plot.y0, 2, G.H, {1, 1, 1, 0.8})
  plot.hi = self:NewLabel(root, "GrHi", plot.x0 + 4, plot.y1 - ROW_H, 300, ROW_H, fs - 4, 3, "")
  plot.lo = self:NewLabel(root, "GrLo", plot.x0 + 4, plot.y0, 300, ROW_H, fs - 4, 3, "")
  plot.msg = self:NewLabel(root, "GrMsg", plot.x0, plot.y0, inner, G.H, fs - 2, 4, "")
  P.plot = plot
  table.insert(P.widgets, plot)
  root:SetActive(false)
end

function Poser:GraphPanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.grPanel
  if not (P and P.visible) then return false end
  local ox, oy = panelOrigin(P)
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  local pl = P.plot
  if x >= pl.x0 and x <= pl.x1 and y >= pl.y0 and y <= pl.y1 then return true, pl end
  for _, c in ipairs(P.head.cells) do
    if not c.disabled and x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, P.head, c end
  end
  return true
end

function Poser:GraphClick(w, cell, mp)
  if not w then return end
  if w.kind == "grplot" then
    local tl = self:Timeline()
    tl.playing = false
    local hit = self:GraphHit(mp)
    local d = self.graphData
    local P = self.hud.grPanel
    if hit and hit.kind == "tangent" and d.sel then
      self.drag = {kind = "grtan", side = hit.side, ki = d.sel.ki, ch = d.sel.ch, range = P.plot.ranges[d.sel.ch],
        ranges = P.plot.ranges, last = {x = mp.x, y = mp.y}}
      setCameraInputBlocked(true)
      return
    end
    if hit and hit.kind == "value" then
      self.graphSel = {ki = hit.ki, ch = hit.ch}
      self.drag = {kind = "grvalue", ki = hit.ki, ch = hit.ch, y0 = mp.y, v0 = d.keyVals[hit.ch][hit.ki],
        range = P.plot.ranges[hit.ch], ranges = P.plot.ranges, unit = d.chans[hit.ch][4], last = {x = mp.x, y = mp.y}}
      setCameraInputBlocked(true)
      self:SeekTimeline(d.keys[hit.ki])
      return
    elseif hit and hit.kind == "time" then
      local t = d.keys[hit.ki]
      if d.what == "cam" then
        self.drag = {kind = "tlkey", key = d.refs[hit.ki], L = self:TimelineLength(), x0 = mp.x, last = {x = mp.x, y = mp.y}}
      else
        self.drag = {kind = "grtime", key = d.refs[hit.ki],
          keys = d.what == "speed" and self:Timeline().speedKeys or Tracks.EditKeys(d.track), L = self:TimelineLength(),
          x0 = mp.x, last = {x = mp.x, y = mp.y}}
      end
      setCameraInputBlocked(true)
      self:SeekTimeline(t)
      return
    end
    -- same x as the timeline bar: scrub like on it
    self.drag = {kind = "tlscrub", last = {x = mp.x, y = mp.y}}
    setCameraInputBlocked(true)
    self:ScrubFromMouse(mp)
  elseif cell then
    local v = cell.value
    self.graphSel = nil
    if v:sub(1, 4) == "src:" then self.graphSrc = v:sub(5)
    elseif v:sub(1, 4) == "grp:" then self.graphSrc = "cam"; self.graphGrp = v:sub(5) end
    self.graphData = nil
  end
end

-- the track and bone the Bone graph shows
function Poser:GraphTarget()
  local tl = self:Timeline()
  local tr = tl.selTrack and tl.tracks[tl.selTrack]
  local curKey = self.current and self.current.key
  if not tr and curKey ~= nil then
    for _, t in ipairs(self:PlayTracks()) do if self:WhoKey(t.who) == curKey then tr = t end end
  end
  tr = tr or self:PlayTracks()[1]
  local bi = self.selected
  if not (bi and bones[bi]) then bi = boneIndex["Hip_J"] or boneIndex["Hips"] or 2 end
  return tr, bi
end

-- an angle moved by whole turns to sit nearest ref (graph curves are unwrapped)
TLX.near360 = function(v, ref) return v + 360 * math.floor((ref - v) / 360 + 0.5) end

-- the curve's value at timeline time t (between its samples)
TLX.curveAt = function(vals, t, L)
  local n = #vals
  if n == 0 or L <= 0 then return nil end
  local f = math.max(0, math.min(1, t / L)) * (n - 1) + 1
  local j = math.min(n - 1, math.floor(f))
  local a, b = vals[j], vals[j + 1] or vals[j]
  return a + (b - a) * (f - j)
end

-- {chans = {{label, color, vals, unit}}, keys = {timeline times}, refs = {key
-- tables}, keyVals = {[ch] = {per key}}, shared, unit, title, what = "cam"|"bone"}
function Poser:GraphData()
  local tl = self:Timeline()
  local L = self:TimelineLength()
  local G = TLX.GRAPH
  local src = self.graphSrc or "cam"
  local N = G.N
  local function times(j) return L * (j - 1) / (N - 1) end
  local AX = BW.AXIS_COLORS
  local dragging = self.drag and (self.drag.kind == "grvalue" or self.drag.kind == "grtime" or self.drag.kind == "grtan" or self.drag.kind == "tlkey")
  local maxAge = dragging and 0.04 or (src == "cam" and 0.25 or 2)
  if src == "cam" then
    local grp = self.graphGrp or "ang"
    local sig = string.format("cam:%s:%.4f:%d", grp, L, #tl.keys)
    local d = self.graphData
    if d and d.sig == sig and now() - d.at < maxAge then return d end
    d = {sig = sig, at = now(), chans = {}, keys = {}, refs = {}, keyVals = {}, shared = grp ~= "lens", what = "cam", grp = grp}
    for _, k in ipairs(tl.keys) do d.keys[#d.keys + 1] = k.t; d.refs[#d.refs + 1] = k end
    if #tl.keys == 0 then
      d.msg = "No camera keys yet: move the camera and press + Key"
    else
      local opts = self:CamOpts()
      local function vals(sm)
        if not sm then return 0 / 0, 0 / 0, 0 / 0 end
        if grp == "pos" then return sm.pos.x, sm.pos.y, sm.pos.z
        elseif grp == "ang" then return sm.ang.x, sm.ang.y, sm.ang.z end
        return sm.dist or 0, sm.fov or 0, nil
      end
      local a, b, c = {}, {}, {}
      for j = 1, N do a[j], b[j], c[j] = vals(CamKeys.Sample(tl.keys, times(j), opts)) end
      if grp == "pos" then
        d.chans = {{"X", AX.x, a, " m"}, {"Y", AX.y, b, " m"}, {"Z", AX.z, c, " m"}}; d.unit = " m"
      elseif grp == "ang" then
        d.chans = {{"Pitch", AX.x, Tracks.Unwrap(a), "°"}, {"Yaw", AX.y, Tracks.Unwrap(b), "°"}, {"Tilt", AX.z, Tracks.Unwrap(c), "°"}}; d.unit = "°"
      else
        d.chans = {{"Distance", {0.95, 0.78, 0.3}, a, " m"}, {"FOV", {0.4, 0.85, 0.85}, b, "°"}}
      end
      for n = 1, #d.chans do d.keyVals[n] = {} end
      for ki, k in ipairs(tl.keys) do
        local v = {vals(CamKeys.Sample(tl.keys, k.t, opts))}
        for n, ch in ipairs(d.chans) do
          local x = v[n]
          if grp == "ang" and x == x then x = TLX.near360(x, TLX.curveAt(ch[3], k.t, L) or x) end
          d.keyVals[n][ki] = x
        end
      end
      d.title = "Camera " .. (grp == "pos" and "position" or grp == "ang" and "angles" or "distance and field of view")
    end
    self.graphData = d
    return d
  end
  if src == "speed" then
    -- playback speed (slow motion keys), pinned to moments of the recording
    local sk = tl.speedKeys
    local sig = string.format("speed:%.4f:%d", L, #sk)
    local d = self.graphData
    if d and d.sig == sig and now() - d.at < maxAge then return d end
    d = {sig = sig, at = now(), chans = {}, keys = {}, refs = {}, keyVals = {{}}, shared = true, unit = "x", what = "speed"}
    local v = {}
    for j = 1, N do v[j] = TimeWarp.Speed(sk, TimeWarp.RecTime(sk, times(j))) end
    d.chans = {{"Speed", {0.45, 0.9, 0.55}, v, "x"}}
    for ki, k in ipairs(sk) do
      d.keys[ki] = TimeWarp.TimeFor(sk, k.r)
      d.refs[ki] = k
      d.keyVals[1][ki] = k.speed
    end
    d.title = "Playback speed (1x normal, below: slow motion)"
    if #sk == 0 then d.msg = "No speed keys yet: + Speed on the timeline adds one at the playhead" end
    self.graphData = d
    return d
  end
  -- a bone on a track: everything that plays there, sampled
  local tr, bi = self:GraphTarget()
  local d = self.graphData
  local gs = self.graphSel
  local sig = string.format("bone:%s:%s:%.4f:%d:%d:%d:%s", tostring(tr), tostring(bi), L, self.trEditVer or 0,
    tr and (tr.layers and #tr.layers or 0) or 0, tr and (tr.layer or 0) or 0, gs and (gs.ki .. "/" .. gs.ch) or "")
  if d and d.sig == sig and now() - d.at < maxAge then return d end
  d = {sig = sig, at = now(), chans = {}, keys = {}, refs = {}, keyVals = {}, shared = true, unit = "°", what = "bone", track = tr, bone = bi}
  self.graphData = d
  if not tr then d.msg = "No tracks: record, or + Track for pose keys"; return d end
  local name = bones[bi].name
  local ekeys = Tracks.EditKeys(tr)
  for _, k in ipairs(ekeys) do d.keys[#d.keys + 1] = TimeWarp.TimeFor(tl.speedKeys, k.r); d.refs[#d.refs + 1] = k end
  local layout = self:Layout(tr)
  local function eulerAt(r)
    local pose = self:TrackPoseNamed(tr, r, nil, layout)
    local q = pose and (bi == ROOT and pose.gr or pose.rot[name])
    if q then return Q.euler(q) end
  end
  local x, y, z = {}, {}, {}
  local any = false
  for j = 1, N do
    local e = eulerAt(self:RecTime(times(j)))
    if e then x[j], y[j], z[j] = e.x, e.y, e.z; any = true
    else x[j], y[j], z[j] = 0 / 0, 0 / 0, 0 / 0 end
  end
  if not any then d.msg = "Nothing on this track yet"; return d end
  d.chans = {{"X", AX.x, Tracks.Unwrap(x), "°"}, {"Y", AX.y, Tracks.Unwrap(y), "°"}, {"Z", AX.z, Tracks.Unwrap(z), "°"}}
  for n = 1, 3 do d.keyVals[n] = {} end
  for ki, k in ipairs(ekeys) do
    local e = eulerAt(k.r)
    local t = d.keys[ki]
    for n, ax in ipairs({"x", "y", "z"}) do
      d.keyVals[n][ki] = e and TLX.near360(e[ax], TLX.curveAt(d.chans[n][3], t, L) or e[ax]) or 0 / 0
    end
  end
  -- the selected key's slopes on each side (for its handles), per timeline second
  if gs and ekeys[gs.ki] then
    local k = ekeys[gs.ki]
    local hr = 1 / 240
    local e0, em, ep = eulerAt(k.r), eulerAt(k.r - hr), eulerAt(k.r + hr)
    local t0 = d.keys[gs.ki]
    local tm, tp = TimeWarp.TimeFor(tl.speedKeys, k.r - hr), TimeWarp.TimeFor(tl.speedKeys, k.r + hr)
    if e0 and em and ep then
      d.sel = {ki = gs.ki, ch = gs.ch, i = {}, o = {}}
      for _, ax in ipairs({"x", "y", "z"}) do
        local a = TLX.near360(em[ax], e0[ax])
        local b = TLX.near360(ep[ax], e0[ax])
        d.sel.i[ax] = (e0[ax] - a) / math.max(t0 - tm, 1e-6)
        d.sel.o[ax] = (b - e0[ax]) / math.max(tp - t0, 1e-6)
      end
    end
  end
  local _, L2 = Tracks.EditKeys(tr)
  d.title = string.format("%s · %s rotation%s", tr.name or "Track", BW.Label and BW.Label(bi) or name,
    L2 and (" · keys of " .. (L2.name or "layer")) or "")
  return d
end

-- what's under the mouse on the plot: {kind = "value", ki, ch} on a key's
-- square, {kind = "time", ki} on a key's line, or nil
function Poser:GraphHit(mp)
  local P = self.hud and self.hud.grPanel
  local d = self.graphData
  if not (P and P.visible and d and P.plot.ranges) then return nil end
  local pl = P.plot
  local ox, oy = panelOrigin(P)
  local L = self:TimelineLength()
  if L <= 0 then return nil end
  local w = pl.x1 - pl.x0
  for h, tp in ipairs(pl.tanPts or {}) do
    if math.abs(mp.x - tp.x) <= 7 and math.abs(mp.y - tp.y) <= 7 then return {kind = "tangent", side = h == 1 and "i" or "o"} end
  end
  local best, bd
  for ki, t in ipairs(d.keys) do
    local kx = ox + pl.x0 + w * math.max(0, math.min(1, t / L))
    if math.abs(mp.x - kx) <= 6 then
      for n = 1, #d.chans do
        local v = d.keyVals[n] and d.keyVals[n][ki]
        if v and v == v then
          local ky = oy + pl.yOf(n, v)
          local dist = math.abs(mp.y - ky) + math.abs(mp.x - kx) * 0.5
          if dist <= 8 and (not bd or dist < bd) then best, bd = {kind = "value", ki = ki, ch = n}, dist end
        end
      end
      if not best and mp.y >= oy + pl.y0 and mp.y <= oy + pl.y1 then best = {kind = "time", ki = ki} end
    end
  end
  return best
end

-- change channel ch of key ki by dv (in the graph's units)
function Poser:GraphNudge(d, ki, ch, dv)
  if dv == 0 or dv ~= dv then return end
  local k = d.refs[ki]
  if not k then return end
  if d.what == "speed" then
    k.speed = math.max(TimeWarp.MIN, math.min(TimeWarp.MAX, k.speed + dv))
    return
  end
  if d.what == "cam" then
    local fp = k.follow and self:FollowPos(k.follow) or nil
    if d.grp == "pos" then
      local tgt = CamKeys.worldTarget(k, fp)
      tgt = {x = tgt.x, y = tgt.y, z = tgt.z}
      local ax = ({"x", "y", "z"})[ch]
      tgt[ax] = tgt[ax] + dv
      CamKeys.SetWorldTarget(k, tgt, fp)
    elseif d.grp == "ang" then
      -- the camera turns where it stands
      local pos = CamKeys.position(CamKeys.worldTarget(k, fp), k.dist, k.ang)
      local ax = ({"x", "y", "z"})[ch]
      k.ang[ax] = k.ang[ax] + dv
      if ax == "x" then k.ang.x = math.max(-89, math.min(89, k.ang.x)) end
      local f = CamKeys.forward(k.ang)
      CamKeys.SetWorldTarget(k, {x = pos.x + f.x * k.dist, y = pos.y + f.y * k.dist, z = pos.z + f.z * k.dist}, fp)
    elseif ch == 1 then
      CamKeys.SetDistance(k, k.dist + dv, fp)
    else
      local fc = freeCam()
      k.fov = math.max(1, math.min(170, (k.fov or (fc and fc:GetFov()) or 60) + dv))
    end
    return
  end
  -- a bone key: turn the bone, as it shows there, about the graph's axis
  local tr, bi = d.track, d.bone
  local name = bones[bi].name
  local r = k.r
  local full = self:TrackPoseNamed(tr, r)
  local qr = full and (bi == ROOT and full.gr or full.rot[name])
  if not qr then return end
  local e = Q.euler(qr)
  local ax = ({"x", "y", "z"})[ch]
  e[ax] = e[ax] + dv
  local C = Q.norm(Q.mul(Q.fromEuler(e), Q.conj(qr)))  -- what turns it from now to there
  local _, L = Tracks.EditKeys(tr)
  if L then
    local li = tr.layer
    local pose = self:TrackPoseNamed(tr, r, li)
    if bi == ROOT then pose.gr = pose.gr and Q.norm(Q.mul(C, pose.gr))
    elseif pose.rot[name] then pose.rot[name] = Q.norm(Q.mul(C, pose.rot[name])) end
    Tracks.LayerKey(L, r, pose, function(rr) return self:TrackPoseNamed(tr, rr, li - 1) end, 1e-4)
  elseif bi == ROOT then
    if k.gr then k.gr = Q.norm(Q.mul(C, k.gr)) end
  else
    k.rot[name] = Q.norm(Q.mul(C, k.rot[name] or qr))
  end
  self.trEditVer = (self.trEditVer or 0) + 1
end

function Poser:GraphValueFromMouse(dr, mp)
  local P = self.hud.grPanel
  local scale = (dr.range[2] - dr.range[1]) / TLX.GRAPH.H
  local function held(k) local ok, v = pcall(keyboard.GetKey, k); return ok and v == true end
  local fine = held(KeyCode.LeftShift) or held(KeyCode.RightShift)
  local v = dr.v0 + (mp.y - dr.y0) * scale * (fine and 0.1 or 1)
  if held(KeyCode.LeftControl) or held(KeyCode.RightControl) then
    local step = (dr.unit == " m") and 0.01 or (dr.unit == "x") and 0.05 or 1
    v = math.floor(v / step + 0.5) * step
  end
  local d = self:GraphData()
  local cur = d.keyVals[dr.ch] and d.keyVals[dr.ch][dr.ki]
  if not (cur and cur == cur) then return end
  local dv = v - cur
  if math.abs(dv) < 1e-6 then return end
  self:GraphNudge(d, dr.ki, dr.ch, dv)
  self.graphData = nil
  local tl = self:Timeline()
  self:SeekTimeline(tl.t)
  dr.moved = true
end

-- a tangent handle: its angle on screen sets the key's slope on that side
-- (both sides together; Shift: just this one)
function Poser:GraphTanFromMouse(dr, mp)
  local P = self.hud.grPanel
  local pl = P.plot
  local d = self:GraphData()
  if d.what ~= "bone" or not d.sel then return end
  local k = d.refs[dr.ki]
  local v = d.keyVals[dr.ch] and d.keyVals[dr.ch][dr.ki]
  if not (k and v and v == v) then return end
  local L = self:TimelineLength()
  local ox, oy = panelOrigin(P)
  local w = pl.x1 - pl.x0
  local px, py = ox + pl.x0 + w * d.keys[dr.ki] / L, oy + pl.yOf(dr.ch, v)
  local dx, dy = mp.x - px, mp.y - py
  if dr.side == "i" then dx = math.min(dx, -2) else dx = math.max(dx, 2) end
  local target = (dy / dx) * (w / L) * ((dr.range[2] - dr.range[1]) / TLX.GRAPH.H)  -- per timeline second
  local ax = ({"x", "y", "z"})[dr.ch]
  local name = d.bone == ROOT and Tracks.GR or bones[d.bone].name
  local tl = self:Timeline()
  local speed = math.max(1e-3, TimeWarp.Speed(tl.speedKeys, k.r))  -- scene seconds per timeline second
  local curI, curO = d.sel.i[ax] / speed, d.sel.o[ax] / speed
  local cur = dr.side == "i" and curI or curO
  local own = Tracks.TanOf(k, name, ax, dr.side) or cur
  local new = own + (target / speed - cur)
  local function held(c) local ok, r = pcall(keyboard.GetKey, c); return ok and r == true end
  local broken = held(KeyCode.LeftShift) or held(KeyCode.RightShift)
  local oi = Tracks.TanOf(k, name, ax, "i") or curI
  local oo = Tracks.TanOf(k, name, ax, "o") or curO
  if dr.side == "i" then Tracks.SetTan(k, name, ax, new, broken and oo or new)
  else Tracks.SetTan(k, name, ax, broken and oi or new, new) end
  self.trEditVer = (self.trEditVer or 0) + 1
  self.graphData = nil
  self:SeekTimeline(tl.t)
end

-- delete key ki of what the graph shows (camera, speed or the edited bone keys)
function Poser:GraphDeleteKey(ki)
  local d = self.graphData
  local k = d and d.refs[ki]
  if not k then return end
  local tl = self:Timeline()
  local list, what
  if d.what == "cam" then list, what = tl.keys, "Camera key"
  elseif d.what == "speed" then list, what = tl.speedKeys, "Speed key"
  elseif d.track then
    local L
    list, L = Tracks.EditKeys(d.track)
    what = L and ((L.name or "Layer") .. " key") or "Pose key"
  end
  for i, o in ipairs(list or {}) do
    if o == k then
      table.remove(list, i)
      self.graphSel = nil
      self.graphData = nil
      self.trEditVer = (self.trEditVer or 0) + 1
      self:SeekTimeline(tl.t)
      self:Notify(string.format("%s deleted (%d left) - Ctrl+Z brings it back", what, #list))
      return true
    end
  end
end

function Poser:GraphTimeFromMouse(dr, mp)
  if not dr.moved and math.abs(mp.x - dr.x0) < 3 then return end
  dr.moved = true
  local tl = self:Timeline()
  local P = self.hud.grPanel
  local ox = panelOrigin(P)
  local pl = P.plot
  local u = math.max(0, math.min(1, (mp.x - ox - pl.x0) / (pl.x1 - pl.x0)))
  local t = CamKeys.snap(u * dr.L, tl.fps)
  local r = self:RecTime(t)
  local keys = dr.keys
  for _, o in ipairs(keys) do
    if o ~= dr.key and math.abs(o.r - r) < 0.5 / tl.fps then return end  -- a key is there already
  end
  if math.abs(dr.key.r - r) < 1e-6 then return end
  dr.key.r = r
  table.sort(keys, function(a, b) return a.r < b.r end)
  self.trEditVer = (self.trEditVer or 0) + 1
  self.graphData = nil
  self:SeekTimeline(t)
end

function Poser:UpdateGraphPanel(mp)
  local hud = self.hud
  local P = hud.grPanel
  if not P then return end
  local tlP = hud.tlPanel
  if tlP and tlP.graphCell then
    cellPaint(tlP.graphCell, self.showGraph and "on" or "off")
  end
  if tlP and tlP.autoCell then
    cellPaint(tlP.autoCell, (self.tl and self.tl.autoKey) and "on" or "off")
  end
  local show = self.showTimeline == true and self.showGraph == true
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  -- above the timeline, and above the curve panel when it's open
  local cvP = hud.cvPanel
  local my = (cfg.hud.timelineY or 70) + (tlP and tlP.h or 0) + 6 + ((cvP and cvP.visible) and (cvP.h + 6) or 0)
  if P.margin.y ~= my then
    P.margin.y = my
    setProp(P.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(0, my))
  end
  local inside, hw, hcell = self:GraphPanelAt(mp)
  if inside then self.panelHover = true end
  local tl = self:Timeline()
  local L = self:TimelineLength()
  local G = TLX.GRAPH
  local d = self:GraphData()
  local src = self.graphSrc or "cam"
  local grp = self.graphGrp or "ang"
  for _, c in ipairs(P.head.cells) do
    local v = c.value
    local active = v == "src:" .. src or (src == "cam" and v == "grp:" .. grp)
    c.disabled = false
    cellPaint(c, active and "on" or ((hw == P.head and hcell == c) and "hover" or "off"))
  end
  local legend = {}
  for _, ch in ipairs(d.chans) do
    legend[#legend + 1] = string.format("<color=#%02x%02x%02x>%s</color>", math.floor(ch[2][1] * 255), math.floor(ch[2][2] * 255),
      math.floor(ch[2][3] * 255), ch[1])
  end
  local title = string.format("<b>Graph</b>   %s   %s", d.title or "", table.concat(legend, " "))
  if P.lastTitle ~= title then setProp(P.title.text, 'UnityEngine.UI.Text', 'text', title); P.lastTitle = title end

  local pl = P.plot
  local ox, oy = panelOrigin(P)
  local w = pl.x1 - pl.x0
  local drawSig = string.format("%s:%.1f:%.1f:%.4f", d.sig .. tostring(d.at), ox, oy, L)
  if pl.drawn ~= drawSig then
    pl.drawn = drawSig
    local msg = d.msg or ""
    if pl.msgText ~= msg then setProp(pl.msg.text, 'UnityEngine.UI.Text', 'text', msg); pl.msgText = msg end
    local ranges = {}
    local fr = self.drag and (self.drag.kind == "grvalue" or self.drag.kind == "grtan") and self.drag.ranges
    if fr then
      for n = 1, #d.chans do ranges[n] = fr[n] end
    elseif d.shared then
      local lists = {}
      for _, ch in ipairs(d.chans) do lists[#lists + 1] = ch[3] end
      local lo, hi = Tracks.GraphRange(lists)
      for n = 1, #d.chans do ranges[n] = {lo, hi} end
    else
      for n, ch in ipairs(d.chans) do ranges[n] = {Tracks.GraphRange({ch[3]})} end
    end
    local function yOf(n, v) local r = ranges[n]; return pl.y0 + (v - r[1]) / (r[2] - r[1]) * G.H end
    pl.ranges, pl.yOf = ranges, yOf
    -- handles of the selected key (bone keys)
    pl.tanPts = nil
    local sel = d.what == "bone" and d.sel
    local sv = sel and d.keyVals[sel.ch] and d.keyVals[sel.ch][sel.ki]
    local kt = sel and d.keys[sel.ki]
    if sel and sv and sv == sv and kt and L > 0 then
      local ax = ({"x", "y", "z"})[sel.ch]
      local px, py = pl.x0 + w * kt / L, yOf(sel.ch, sv)
      local toPx = (G.H / (ranges[sel.ch][2] - ranges[sel.ch][1])) / (w / L)
      pl.tanPts = {}
      for h, side in ipairs({"i", "o"}) do
        local k = sel[side][ax] * toPx
        local n = math.sqrt(1 + k * k)
        local sgn = side == "i" and -1 or 1
        local ex, ey = px + sgn * 40 / n, py + sgn * 40 * k / n
        placeSegment(pl.tanSegs[h], {x = ox + px, y = oy + py}, {x = ox + ex, y = oy + ey})
        showSegment(pl.tanSegs[h], true)
        setPos(pl.tanEnds[h], ex - 4, ey - 4)
        if not pl.tanEnds[h].on then pl.tanEnds[h].go:SetActive(true); pl.tanEnds[h].on = true end
        pl.tanPts[h] = {x = ox + ex, y = oy + ey}
      end
    else
      for h = 1, 2 do
        showSegment(pl.tanSegs[h], false)
        if pl.tanEnds[h].on then pl.tanEnds[h].go:SetActive(false); pl.tanEnds[h].on = false end
      end
    end
    for n = 1, 3 do
      local ch = d.chans[n]
      for k = 1, G.TICKS do
        local dot = pl.dots[n][k]
        local v = ch and d.keyVals[n] and d.keyVals[n][k]
        local kt = d.keys[k]
        local on = v ~= nil and v == v and kt ~= nil and L > 0
        if on then
          setPos(dot, pl.x0 + w * math.max(0, math.min(1, kt / L)) - 4, math.max(pl.y0, math.min(pl.y1, yOf(n, v))) - 4)
          dot.col = nil
        end
        if dot.on ~= on then dot.go:SetActive(on); dot.on = on end
      end
    end
    for n = 1, 3 do
      local ch = d.chans[n]
      for j = 1, G.N - 1 do
        local sg = pl.segs[n][j]
        local a, b = ch and ch[3][j], ch and ch[3][j + 1]
        local on = a ~= nil and b ~= nil and a == a and b == b
        if on then
          placeSegment(sg, {x = ox + pl.x0 + w * (j - 1) / (G.N - 1), y = oy + yOf(n, a)},
            {x = ox + pl.x0 + w * j / (G.N - 1), y = oy + yOf(n, b)})
          if sg.col ~= ch[2] then sg.col = ch[2]; setColor(sg.img, ch[2], 1) end
        end
        showSegment(sg, on)
      end
    end
    local hiT, loT = "", ""
    if #d.chans > 0 then
      if d.shared then
        local fmt = d.unit == "x" and "%.2f%s" or "%.1f%s"
        hiT = string.format(fmt, ranges[1][2], d.unit or "")
        loT = string.format(fmt, ranges[1][1], d.unit or "")
      else
        local hs, ls = {}, {}
        for n, ch in ipairs(d.chans) do
          hs[#hs + 1] = string.format("%s %.1f%s", ch[1], ranges[n][2], ch[4] or "")
          ls[#ls + 1] = string.format("%s %.1f%s", ch[1], ranges[n][1], ch[4] or "")
        end
        hiT, loT = table.concat(hs, "  "), table.concat(ls, "  ")
      end
    end
    setProp(pl.hi.text, 'UnityEngine.UI.Text', 'text', hiT)
    setProp(pl.lo.text, 'UnityEngine.UI.Text', 'text', loT)
    -- the zero line (speed: the 1x line), when it's in view
    local ref = d.what == "speed" and 1 or 0
    local zon = d.shared and #d.chans > 0 and ranges[1][1] < ref and ranges[1][2] > ref
    if zon then setPos(pl.zero, pl.x0, yOf(1, ref)) end
    if pl.zeroOn ~= zon then pl.zero.go:SetActive(zon == true); pl.zeroOn = zon end
    for k = 1, G.TICKS do
      local kt = d.keys[k]
      local t = pl.ticks[k]
      local on = kt ~= nil and L > 0
      if on then setPos(t, pl.x0 + w * math.max(0, math.min(1, kt / L)), pl.y0) end
      if t.on ~= on then t.go:SetActive(on); t.on = on end
    end
  end
  local hx = pl.x0 + w * (L > 0 and math.max(0, math.min(1, tl.t / L)) or 0) - 1
  if pl.lastHead ~= hx then setPos(pl.head, hx, pl.y0); pl.lastHead = hx end
  -- key squares: the one under the mouse (or being dragged) white
  local dr = self.drag
  local hot = (dr and dr.kind == "grvalue") and {ki = dr.ki, ch = dr.ch} or (not dr and hw == pl and self:GraphHit(mp)) or nil
  for n = 1, #d.chans do
    for k = 1, math.min(#d.keys, G.TICKS) do
      local dot = pl.dots[n][k]
      local col = (hot and hot.ki == k and (hot.ch == n or hot.kind == "time")) and "hot" or "n"
      if dot.col ~= col then
        dot.col = col
        setColor(dot.img, col == "hot" and {1, 1, 1} or d.chans[n][2], 1)
      end
    end
  end
end

function Poser:UpdateCurvePanel(mp)
  local hud = self.hud
  local P = hud.cvPanel
  if not P then return end
  local show = self.showTimeline == true and self.showCurves == true
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  local inside, hw, hcell = self:CvPanelAt(mp)
  if inside then self.panelHover = true end
  local tl = self:Timeline()
  local keys = tl.keys
  local i, k = self:CvKey()
  local nk = i and keys[i + 1]
  local ch = self.cvChan or "all"
  local c = k and CamKeys.curveOf(k, cvCurveChannel(ch)) or CamKeys.LINEAR

  local title
  if not k then
    title = "<b>Camera curves</b>   <color=#9a9a9a>move the camera and press + Key to add keys</color>"
  else
    local path = CamKeys.pathOf(k)
    title = string.format("<b>Camera curves</b>   key %d %s   frame %d %s   <color=#9a9a9a>%s</color>",
      i, nk and ("-> " .. (i + 1)) or "(last)", CamKeys.frameOf(k.t, tl.fps),
      nk and ("-> " .. CamKeys.frameOf(nk.t, tl.fps)) or "", CamKeys.PATH_LABEL[path])
    if nk and path ~= "hold" and CamKeys.isCut(keys, i, tl.fps) then title = title .. "  <color=#ffb060>(1 frame apart: cut)</color>" end
    if ch == "all" then
      for _, name in ipairs(CamKeys.CHANNELS) do
        if not CamKeys.sameCurve(CamKeys.curveOf(k, name), c) then
          title = title .. "  <color=#ffb060>channels differ: showing X</color>"
          break
        end
      end
    end
    if k.follow then title = title .. "   follows " .. tostring(k.follow.bone) end
  end
  if P.lastTitle ~= title then setProp(P.title.text, 'UnityEngine.UI.Text', 'text', title); P.lastTitle = title end

  -- the curve
  local g = P.graph
  local sig = table.concat(c, ",")
  if g.sig ~= sig then
    g.sig = sig
    for j = 1, CV_DOTS do
      local x, y = CamKeys.curvePoint(c, (j - 1) / (CV_DOTS - 1))
      setPos(g.dots[j], g.x0 + x * CV_G - 2, g.y0 + y * CV_G - 2)
    end
    local ends = {{0, 0}, {1, 1}}
    for h = 1, 2 do
      local hx, hy = c[h * 2 - 1], c[h * 2]
      for j = 1, CV_STEM do
        local f = j / (CV_STEM + 1)
        local x = ends[h][1] + (hx - ends[h][1]) * f
        local y = ends[h][2] + (hy - ends[h][2]) * f
        setPos(g.stems[h][j], g.x0 + x * CV_G - 1, g.y0 + y * CV_G - 1)
      end
      setPos(g.handles[h], g.x0 + hx * CV_G - 5, g.y0 + hy * CV_G - 5)
    end
  end
  local cu = (k and nk and nk.t > k.t) and math.max(0, math.min(1, (tl.t - k.t) / (nk.t - k.t))) or nil
  local con = cu ~= nil
  if g.cursorOn ~= con then g.cursor.go:SetActive(con); g.cursorOn = con end
  if con and g.lastCu ~= cu then setPos(g.cursor, g.x0 + cu * CV_G, g.y0); g.lastCu = cu end

  local fc = freeCam()
  local fov = fc and fc:GetFov() or nil
  for _, cell in ipairs(P.buttons.cells) do
    local v = cell.value
    local label
    if v == "=fov" then label = fov and string.format("FOV %.0f", fov) or "FOV"
    elseif v == "=dist" then label = k and string.format("Dist %.2f m", k.dist) or "Distance"
    elseif v == "=speed" then
      label = string.format("Speed %d%%", math.floor(self:SpeedNow() * 100 + 0.5))
    elseif v == "=tilt" then
      local z = fc and fc.active and fc.rot and fc.rot.z
      label = z and string.format("Tilt %.0f", (z + 180) % 360 - 180) or "Tilt"
    end
    if label and cell.text ~= label then setProp(cell.label.text, 'UnityEngine.UI.Text', 'text', label); cell.text = label end
    local active = false
    if v:sub(1, 5) == "chan:" then active = v:sub(6) == ch
    elseif v:sub(1, 5) == "path:" then active = k ~= nil and CamKeys.pathOf(k) == v:sub(6)
    elseif v:sub(1, 7) == "preset:" then
      for _, pr in ipairs(CamKeys.PRESETS) do
        if pr.id == v:sub(8) and k and CamKeys.sameCurve(pr.c, c) then active = true end
      end
    elseif v == "follow" then active = k ~= nil and k.follow ~= nil
    elseif v == "fovreset" then active = fc ~= nil and fc.fov == nil end
    local state
    if cell.isLabel then state = "label"
    elseif active then state = "on"
    elseif hw == P.buttons and hcell == cell then state = "hover"
    else state = "off" end
    cellPaint(cell, state)
  end
end

function Poser:Enable()
  if not cameraView() then
    pcall(Z.TipsVM.ShowTips, "Poser works in photo mode")
    return
  end
  self.enabled = true
  self.dormant = {}  -- turning the poser on poses everyone again
  self:SetMovementBlocked(true)
  if not self.hud then self.hud = Hud.New() end
  self.hud:SetVisible(true)
  self:SyncTarget()
  plog.log("poser on (hud=%s, character=%s)", tostring(self.hud.ok), self.current and tostring(self.current.name) or "none")
  -- saved files can't go in the game folder: say once where they go
  local MR = require('ext.utils.mod_root')
  if MR.why and MR.why ~= "lua_root.txt" and not Poser._toldRoot then
    Poser._toldRoot = true
    self:Notify("Saved files go to " .. MR.Get() .. " (" .. MR.why .. ")")
  end
  if not self.hud.ok then plog.tip("Poser on (no overlay, see " .. plog.where .. ")") end
end

function Poser:Disable()
  self:EndDrag()
  self.enabled = false
  self:SetMovementBlocked(false)
  self.pendingDrag = nil
  self.gizmoHover, self.markerHover = nil, nil
  if self.hud then self.hud:SetVisible(false) end
end

function Poser:ReleaseCurrent()
  local st = self.current
  if not st then return end
  st:Release()
  self.states[st.key] = nil
  self.current = nil
  self:Disable()  -- otherwise the next frame would grab the same character again
  pcall(Z.TipsVM.ShowTips, "Poser: released " .. tostring(st.name))
end

function Poser:Shutdown()
  self:EndDrag()
  for _, l in ipairs(self.lights) do l:Destroy() end
  if self.fx then self.fx:Destroy(); self.fx = nil end
  if self.env then pcall(self.env.Release, self.env) end
  for _, pr in ipairs(self.props or {}) do pr:Destroy() end
  self.props = {}
  self:ClearParticles()
  self.showFurniture = false
  self.furnMode, self.wallTarget = "furniture", nil
  self.showFx = false
  self.lights = {}
  self.object = nil
  self.pickedKey, self.pendingClick = nil, nil
  self.dormant, self.dormantKey, self.pendingDrag = {}, nil, nil
  if self.tl then self.tl.playing = false end
  if self.audio then self.audio:Stop() end
  if self.fxrec then self.fxrec:Hide() end
  for _, take in ipairs(self.takes or {}) do if take.fx then pcall(take.fx.Hide, take.fx) end end
  self:ReleaseMobs()
  if self.rec and self.rec.recording and self.rec.source and self.rec.source.photo then
    self.rec:Stop()
    plog.log("recorder: stopped (left photo mode)")
  end
  self:SetMovementBlocked(false)
  self:SetPositionOverride(false)
  self.combat = nil
  for _, st in pairs(self.states) do
    pcall(st.RestoreCaptured, st)
    pcall(ikHelper.SetIKEnabled, st.model, true)  -- leaving photo mode: IK back on
  end
  self.states = {}
  self.current = nil
  self.enabled = false
  if self.boneTest then pcall(self.boneTest.Cancel, self.boneTest); self.boneTest = nil end
  if self.chars then pcall(self.chars.Clear, self.chars); self.chars:Uninstall() end
  if self.hud then self.hud:Destroy(); self.hud = nil end
end

-- movable scene objects currently around (dead lights are dropped)
function Poser:Objects()
  for k = #self.lights, 1, -1 do
    if not self.lights[k]:Alive() then self.lights[k]:RegisterLamp(false); table.remove(self.lights, k) end
  end
  local props = self.props or {}
  for k = #props, 1, -1 do
    if not props[k]:Alive() then table.remove(props, k) end
  end
  local parts = self.particles or {}
  for k = #parts, 1, -1 do
    if not parts[k]:Alive() then parts[k]:Destroy(); table.remove(parts, k) end
  end
  local out = {}
  for _, l in ipairs(self.lights) do out[#out + 1] = l end
  for _, p in ipairs(props) do out[#out + 1] = p end
  for _, p in ipairs(parts) do out[#out + 1] = p end
  if LookTarget:Alive() then out[#out + 1] = LookTarget end
  for _, o in ipairs(self:FaceObjects()) do out[#out + 1] = o end
  for _, o in ipairs(self:ExtraObjects()) do out[#out + 1] = o end
  if self.object and not self.object:Alive() then self.object = nil end
  return out
end

function Poser:AddLight()
  local t = Z.CameraMgr.MainCamTrans
  local camPos, camFwd = vec(t.position), vec(t.forward)
  local lc = cfg.light or {}
  local pos
  local st = self.current
  if st and st.ready and HIP then
    -- in front of the character, a bit above and toward the camera
    local _, wp = st:FK()
    local hip = wp[HIP]
    local toCam = V.norm(V.sub(camPos, hip))
    pos = V.add(V.add(hip, V.scale(toCam, lc.distance or 1.5)), {x = 0, y = lc.height or 0.6, z = 0})
  else
    pos = V.add(camPos, V.scale(camFwd, lc.distance or 1.5))
  end
  -- spot lights shine along +Z: aim at the character / where the camera looks
  local aim = (st and st.ready and HIP) and V.sub(select(2, st:FK())[HIP], pos) or camFwd
  local light = PoserLight.New(pos, Q.fromTo({x = 0, y = 0, z = 1}, aim))
  table.insert(self.lights, light)
  self:SelectObject(light)
  self:Notify(light.name .. " added")
end

function Poser:DuplicateLight(src)
  local right = vec(Z.CameraMgr.MainCamTrans.right)
  local l = PoserLight.New(V.add(src:GetPos(), V.scale(right, 0.4)), src:GetRot())
  l:CopyFrom(src)
  table.insert(self.lights, l)
  self:SelectObject(l)
  self:Notify(l.name .. " (copy of " .. src.name .. ")")
end

-- particles: placed from the list (the furniture panel's "particles" mode)
function Poser:ClearParticles()
  for _, p in ipairs(self.particles or {}) do p:Destroy() end
  self.particles = {}
  if self.object and self.object.isParticle then self.object = nil end
end

function Poser:ToggleParticles()
  if self.furnMode == "particles" then
    self.showFurniture = not self.showFurniture
  else
    self.furnMode, self.furnCat, self.furnPage = "particles", 1, 1
    self.showFurniture = true
  end
  if not self.showFurniture then return end
  self.showFx = false
  if self.partCatalog == nil then self.partCatalog = FXT.Particles.LoadCatalog() end
end

function Poser:DuplicateParticle(src)
  local right = vec(Z.CameraMgr.MainCamTrans.right)
  local p = FXT.Particles.Spawn(src.item, V.add(src:GetPos(), V.scale(right, 0.4)), src:GetRot())
  if not p then self:Notify("Couldn't copy it, see " .. plog.where); return end
  p:CopyFrom(src)
  table.insert(self.particles, p)
  self:SelectObject(p)
  self:Notify(p.name .. " added")
end

function Poser:ParticleClick(w, cell, l)
  if w.kind ~= "button" then l:SetValue(w.id, cell.value)
  elseif cell.value == "duplicate" then self:DuplicateParticle(l)
  elseif cell.value == "again" then
    if not l:Restart() then self:Notify("Couldn't start it, see " .. plog.where) end
  else self:DeleteObject(l) end
end

-- bottom-left corner of the light panel in screen pixels
-- bones window (built by Hud:BuildBonePanel)

-- the window's bottom-left corner on screen (kept on screen)
------------------------------------------------------------------------------
-- face window logic
------------------------------------------------------------------------------

function Poser:FacePanelOrigin()
  local P = self.hud.facePanel
  local sw, sh = BW.Screen()
  local pos = self.faceWinPos or {x = cfg.hud.faceWindowX or (sw - P.w - 24), y = cfg.hud.faceWindowY or (sh - P.h - 140)}
  return math.max(0, math.min(sw - P.w, pos.x)), math.max(0, math.min(sh - P.h, pos.y))
end

function Poser:FacePanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.facePanel
  if not (P and P.visible) then return false end
  local ox, oy = self:FacePanelOrigin()
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    if w.cells then
      for _, c in ipairs(w.cells) do
        if x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
      end
    elseif x >= w.x0 and x <= w.x1 and y >= w.y0 and y <= w.y1 then
      return true, w, {x = x}
    end
  end
  return true
end

-- what the window lists: expressions of a region, or the face bones
function Poser:FaceList(face)
  local tab = self.faceTab or "mouth"
  if tab == "bones" then return face.names or {}, true end
  if tab == "groups" then return {}, false end
  local out = {}
  for _, e in ipairs(FXT.Face.Catalog(face.family, face.parts)) do if e.part == tab then out[#out + 1] = e end end
  return out, false
end

-- the Groups tab: the picked group, or nil on another tab / when it's off
function Poser:FaceGroup(face)
  if self.faceTab ~= "groups" or not face.groupsOn then return nil end
  local list = face:GroupList()
  if #list == 0 then return nil end
  self.faceGroup = math.max(1, math.min(#list, self.faceGroup or 1))
  return list[self.faceGroup], #list
end

-- the picked group in the scene: a handle that moves all of it and a point per
-- bone, for the gizmo. Same interface as lights; the same table every frame.
FXT.FaceObj = {isFace = true}
FXT.FaceObj.__index = FXT.FaceObj
function FXT.FaceObj:Alive()
  local P = self.poser
  local face = P.current and P.current.face
  return face == self.face and P:FaceGizmoGroup() == self.g and self:Spot() ~= nil
end
function FXT.FaceObj:Spot()
  local S = self.poser:FaceScene(self.face, self.g)
  if not S then return nil end
  if self.bone then return S.bones[self.bone] end
  return S.handles[self.side]
end
function FXT.FaceObj:GetPos() return FXT.Face.ToWorld(self.face:HeadWorld(), self:Spot().pos) end
function FXT.FaceObj:GetRot() return Q.norm(Q.mul(self.face:HeadWorld().rot, self:Spot().rot)) end
function FXT.FaceObj:Put(pos, rot)
  local H = self.face:HeadWorld()
  if pos then pos = FXT.Face.ToHead(H, pos) end
  if rot then rot = Q.norm(Q.mul(Q.conj(H.rot), rot)) end
  if self.bone then self.face:PlaceBone(self.g, self.bone, pos, rot)
  else self.face:PlaceGroup(self.g, self.side, pos, rot) end
  self.poser.faceSceneCache = nil
  self.poser.poseChanged = true
end
function FXT.FaceObj:SetPos(p) self:Put(p, nil) end
function FXT.FaceObj:SetRot(q) self:Put(nil, q) end
function FXT.FaceObj:Rotatable() return true end
function FXT.FaceObj:Reset()
  if self.bone then self.face:ResetBone(self.bone)
  else for _, f in ipairs(FXT.Face.GROUP_FIELDS) do self.face:SetGroup(self.g.id, f.id, 0) end end
  self.poser.faceSceneCache = nil
  self.poser.poseChanged = true
end
function FXT.FaceObj:Describe()
  return (self.bone and "one bone of the group" or "moves the whole group") .. "   " .. keyLabel("resetBone") .. " resets it"
end
function FXT.FaceObj:MarkerLabel(selected)
  if self.bone then
    return selected and "<color=#ffd54a><size=20>●</size></color>" or "<color=#8fd8ffcc><size=12>●</size></color>"
  end
  return selected and "<color=#ffd54a><size=30>◆</size></color>" or "<color=#ff9a3c><size=26>◆</size></color>"
end

-- the group to show in the scene: Face window open on the Groups tab
function Poser:FaceGizmoGroup()
  local st = self.current
  local face = st and st.ready and st.face
  if not (self.showFace and face and face.status == "ready") or face:Learning() or face.preview then return nil end
  return (self:FaceGroup(face))
end

function Poser:FaceScene(face, g)
  local c = self.faceSceneCache
  if c and c.frame == self.frame and c.face == face and c.g == g then return c.S end
  local ok, S = pcall(face.GroupScene, face, g)
  if not ok then
    if not self.faceSceneWarned then self.faceSceneWarned = true; plog.log("face groups: %s", tostring(S)) end
    S = nil
  end
  self.faceSceneCache = {frame = self.frame, face = face, g = g, S = S}
  return S
end

function Poser:FaceObjects()
  local g = self:FaceGizmoGroup()
  local face = g and self.current.face
  local S = g and self:FaceScene(face, g)
  if not S then self.faceObjs = nil; return {} end
  local F = self.faceObjs
  if not F or F.face ~= face or F.g ~= g or F.names ~= face.names then
    F = {face = face, g = g, names = face.names, list = {}}
    local function add(side, bone, name)
      F.list[#F.list + 1] = setmetatable({poser = self, face = face, g = g, side = side, bone = bone, name = name}, FXT.FaceObj)
    end
    for _, side in ipairs({1, -1}) do
      if S.handles[side] then add(side, nil, g.label .. (g.pair and (side == 1 and " (left)" or " (right)") or "")) end
    end
    for _, n in ipairs(S.order) do add(nil, n, n) end
    self.faceObjs = F
    -- a newly picked group: the gizmo goes to it at once
    if F.list[1] and not self.drag then self:SelectObject(F.list[1]) end
  end
  return F.list
end

------------------------------------------------------------------------------
-- extra bones (poser_xbones.lua): hair and outfit bones, shown as points on
-- the character like the body's joints. Off unless switched on in the Bones
-- window (or extraBones = true in the config).
------------------------------------------------------------------------------

-- hide / show the posed character's weapon (as free move's Backspace did):
-- hidden = no weapon on either mount; shown again through the game's own
-- weapon change for you, else the mounts it had
function Poser:ToggleWeapon()
  local st = self.current
  local model = st and st.model
  if model == nil then self:Notify("Pick a character first"); return end
  local A = Z.ModelAttr
  local ok, err = pcall(function()
    local l, r = model:GetLuaAttr(A.EModelCMountWeaponL).Value, model:GetLuaAttr(A.EModelCMountWeaponR).Value
    if l ~= "" or r ~= "" then
      st.weaponMounts = {l, r}
      model:SetLuaAttr(A.EModelCMountWeaponL, "")
      model:SetLuaAttr(A.EModelCMountWeaponR, "")
      self:Notify("Weapon hidden (" .. keyLabel("toggleWeapon") .. " shows it)")
      return
    end
    local shown = false
    if isSelfKey(st.key) then
      shown = pcall(function()
        local R = require 'ext.utils.reflection'
        local ent = Z.EntityMgr.PlayerEnt
        local id = tolua.getmethod(typeof('Panda.ZGame.EntityAttrExtensions'), 'GetAttrModelWeaponId', typeof('Panda.ZGame.ZModel')):Call(model)
        local comp = R.GetPublicMethod(typeof('Panda.ZGame.ZEntity'), 'GetComponent'):MakeGenericMethod(typeof('Panda.ZGame.WeaponComp'))
          :Invoke(ent, tolua.toarray({}, typeof(System.Object)))
        tolua.getmethod(typeof('Panda.ZGame.WeaponComp'), 'ChangeWeapon', typeof('System.Int32')):Call(comp, id)
      end)
    end
    if not shown and st.weaponMounts then
      model:SetLuaAttr(A.EModelCMountWeaponL, st.weaponMounts[1])
      model:SetLuaAttr(A.EModelCMountWeaponR, st.weaponMounts[2])
      shown = true
    end
    self:Notify(shown and "Weapon shown" or "No weapon to show")
  end)
  if not ok then plog.log("weapon toggle: %s", tostring(err)); self:Notify("Weapon toggle failed (see poser.log)") end
end

-- a character's extra bones; made if they're on (or make)
function Poser:ExtraFor(st, make)
  if not (st and st.ready) then return nil end
  if st.xb then return st.xb end
  if self.extraOn == nil then self.extraOn = cfg.extraBones == true end
  if make then self.extraOn = true end
  if not self.extraOn or st.xbErr then return nil end
  FXT.XB = FXT.XB or require 'ext.camera.poser_xbones'
  local ok, res = pcall(function()
    local body = {}
    for _, b in ipairs(bones) do body[b.name] = true end
    local X = require 'ext.camera.poser_extra'
    local io = FXT.XB.AddNames(X.AddParts(FXT.Face.UnityIO(st.model, {log = plog.log}), st.model, plog.log), st.model, plog.log)
    return FXT.XB.New(io, {log = plog.log, bodySet = body})
  end)
  if not ok then plog.log("extra bones: %s", tostring(res)); st.xbErr = tostring(res); return nil end
  st.xb = res
  return res
end

function Poser:TickExtra()
  for _, st in pairs(self.states) do
    local xb = st.xb
    if xb and xb.status ~= "ready" and xb.status ~= "failed" then
      local ok, err = pcall(xb.Setup, xb)
      if not ok then xb.status, xb.why = "failed", tostring(err) end
      if xb.status == "ready" then
        if st == self.current then self:Notify("Extra bones: " .. xb:Summary()) end
        if st.xbPending then xb:SetFromKey(st.xbPending); st.xbPending = nil end
      end
    end
  end
end

function Poser:SetExtraOn(on)
  self.extraOn = on
  if not on then
    for _, st in pairs(self.states) do
      if st.xb then pcall(st.xb.Release, st.xb); st.xb = nil end
    end
    if self.object and self.object.isXB then self.object = nil end
    self:Notify("Extra bones off: hair and outfit move by themselves again")
  else
    self:ExtraFor(self.current, true)
    self:Notify("Extra bones on: finding the hair and outfit bones...")
  end
end

-- the picked extra bone's point, if one is picked
function Poser:PickedExtra()
  local o = self.object
  if o and o.isXB and o:Alive() then return o end
end

-- the Bones window's X/Y/Z slider on a picked extra bone
function Poser:ExtraSliderFromMouse(w, mp)
  local o = self:PickedExtra()
  local xb = o and o.xb
  if not (xb and xb.orig[o.bone]) then return end
  local ox = self:BonePanelOrigin()
  local deg = sliderV(w, (mp.x - ox - w.bx) / w.bw)
  if keyboard.GetKey(KeyCode.LeftControl) or keyboard.GetKey(KeyCode.RightControl) then deg = math.floor(deg / 15 + 0.5) * 15 end
  local e = self:ExtraEuler(xb, o.bone)
  e = {x = e.x, y = e.y, z = e.z}
  e[w.axis] = deg
  local q = Q.norm(Q.mul(xb.orig[o.bone], Q.fromEuler(e)))
  xb:Set(o.bone, q)
  self.xbEulerCache = {name = o.bone, q = q, e = e}
  self.poseChanged = true
end

function Poser:ExtraStatus(xb)
  if not self.extraOn then return "<color=#9a9a9a>off</color>" end
  if not xb then return "<color=#ff7070>" .. tostring(self.current and self.current.xbErr or "no character") .. "</color>" end
  if xb.status == "failed" then return "<color=#ff7070>" .. tostring(xb.why) .. "</color>" end
  if xb.status ~= "ready" then return "<color=#ffb060>finding the hair and outfit bones...</color>" end
  return string.format("<color=#9a9a9a>%s · %d posed</color>", xb:Summary(), xb:Count())
end

-- a bone's turn from where it was found, as X/Y/Z degrees
function Poser:ExtraEuler(xb, name)
  local o, q = xb.orig[name], xb:Get(name)
  if not (o and q) then return {x = 0, y = 0, z = 0} end
  local c = self.xbEulerCache
  if c and c.name == name and c.q and math.abs(c.q.x - q.x) + math.abs(c.q.y - q.y) + math.abs(c.q.z - q.z) + math.abs(c.q.w - q.w) < 1e-6 then
    return c.e
  end
  return Q.euler(Q.mul(Q.conj(o), q))
end

-- the points of the extra bones on the character (while the joints show):
-- click one to pick it, drag the rings or the Bones window's sliders to turn
-- it. Same table every frame.
FXT.XObj = {isFace = true, isXB = true}
FXT.XObj.__index = FXT.XObj
function FXT.XObj:Alive()
  local P = self.poser
  local st = P.current
  return P.extraOn == true and P.showMarkers and st ~= nil and st.xb == self.xb and self.xb.status == "ready"
    and self.xb:World(self.bone) ~= nil
end
function FXT.XObj:GetPos() return self.xb:World(self.bone).pos end
function FXT.XObj:GetRot() return self.xb:World(self.bone).rot end
function FXT.XObj:SetPos() end
function FXT.XObj:SetRot(q)
  self.xb:SetWorld(self.bone, q)
  self.poser.poseChanged = true
end
function FXT.XObj:Rotatable() return true end
function FXT.XObj:Movable() return false end
function FXT.XObj:Reset()
  self.xb:Reset(self.bone)
  self.poser.poseChanged = true
end
function FXT.XObj:Describe()
  return string.format("%s bone   rings turn it   %s gives it back to the game", self.part, keyLabel("resetBone"))
end
function FXT.XObj:MarkerLabel(selected)
  if selected then return "<color=#ffd54a><size=20>●</size></color>" end
  if self.xb:Posed(self.bone) then return "<color=#ff9a3ccc><size=14>●</size></color>" end
  return "<color=#9be29bcc><size=11>●</size></color>"
end

function Poser:ExtraObjects()
  local st = self.current
  local xb = st and st.xb
  if not (self.extraOn and self.showMarkers and xb and xb.status == "ready") then self.xbObjs = nil; return {} end
  local L = self.xbObjs
  if not L or L.xb ~= xb then
    L = {xb = xb, list = {}}
    for _, b in ipairs(xb.bones) do
      L.list[#L.list + 1] = setmetatable({poser = self, xb = xb, bone = b.name, name = b.name, part = b.part.label}, FXT.XObj)
    end
    self.xbObjs = L
  end
  return L.list
end

-- a face bone's turn from where it was found, as X/Y/Z degrees
function Poser:FaceBoneEuler(face, name)
  local b, o = face.base[name], face.orig[name]
  if not (b and o) then return {x = 0, y = 0, z = 0} end
  local c = self.faceEulerCache
  if c and c.name == name and c.q and math.abs(c.q.x - b.rot.x) + math.abs(c.q.y - b.rot.y) + math.abs(c.q.z - b.rot.z) + math.abs(c.q.w - b.rot.w) < 1e-6 then
    return c.e
  end
  return Q.euler(Q.mul(Q.conj(o.rot), b.rot))
end

function Poser:FaceSliderFromMouse(d, mp)
  local face = self.current and self.current.face
  if not (face and face.status == "ready") then return end
  local P = self.hud.facePanel
  local w = P.rows[d.row]
  local ox = self:FacePanelOrigin()
  local u = math.max(0, math.min(1, (mp.x - ox - w.bx) / w.bw))
  if d.clip then
    local v = math.floor(u * 100 + 0.5) / 100
    face:SetWeight(d.clip, v)
  elseif d.group then
    local f = d.field
    local v = (u * 2 - 1) * f.range
    if math.abs(v) < f.range * 0.02 then v = 0 end  -- catches in the middle
    if keyboard.GetKey(KeyCode.LeftControl) or keyboard.GetKey(KeyCode.RightControl) then
      local step = f.range / (f.id == "size" and 10 or f.range == 45 and 9 or 20)
      v = math.floor(v / step + 0.5) * step
    end
    face:SetGroup(d.group, f.id, v)
  elseif d.bone then
    local deg = (u * 2 - 1) * BW.F.RANGE
    if keyboard.GetKey(KeyCode.LeftControl) or keyboard.GetKey(KeyCode.RightControl) then deg = math.floor(deg / 5 + 0.5) * 5 end
    local e = self:FaceBoneEuler(face, d.bone)
    e = {x = e.x, y = e.y, z = e.z}
    e[d.axis] = deg
    local q = Q.norm(Q.mul(face.orig[d.bone].rot, Q.fromEuler(e)))
    face:SetRot(d.bone, q)
    self.faceEulerCache = {name = d.bone, q = q, e = e}
  end
  self.poseChanged = true
end

function Poser:FaceClick(w, cell, mp)
  if not w then return end
  local st = self.current
  local face = st and st.face
  if w.kind == "fbar" then
    local ox, oy = self:FacePanelOrigin()
    self.drag = {kind = "facewin", dx = mp.x - ox, dy = mp.y - oy, last = {x = mp.x, y = mp.y}}
    return
  elseif w.kind == "fclose" then
    self.showFace = false
    return
  end
  if not (face and face.status == "ready") then
    self:Notify(face and face.why and ("Face: " .. face.why) or "Finding the face bones...")
    return
  end
  local list, isBones = self:FaceList(face)
  local page = self.facePage or 0
  if w.kind == "ftab" then
    if cell.value == "groups" and not face.groupsOn then return end
    self.faceTab, self.facePage = cell.value, 0
  elseif w.kind == "fact" then
    local v = cell.value
    if v == "groups" then
      st:PushUndo()
      face:SetGroupsOn(not face.groupsOn)
      if face.groupsOn then self.faceTab = "groups" elseif self.faceTab == "groups" then self.faceTab = "mouth" end
      self.facePage = 0
      self.poseChanged = true
      self:Notify(face.groupsOn and "Groups on: drag the orange handle for the whole group, the blue points for single bones" or "Groups off (what you set is kept for next time)")
      return
    end
    if (v == "page-" or v == "page+") and self:FaceGroup(face) then
      local _, n = self:FaceGroup(face)
      self.faceGroup = (self.faceGroup - 1 + (v == "page+" and 1 or -1)) % n + 1
      return
    end
    if v ~= "game" and v ~= "page-" and v ~= "page+" then face:Preview(false) end
    if v == "game" then
      if face.preview then
        face:Preview(false)
        self:Notify("Back to your face")
      elseif face:Preview(true) then
        self:Notify("The game's own " .. face:PreviewNames() .. " (full strength); press again for yours")
      else
        self:Notify("Move an expression slider first, then press Game version")
      end
    elseif v == "hold" then
      st:PushUndo()
      face:Hold(not face.held)
      self:Notify(face.held and "Face held: the game's face animation is stopped, yours is shown" or "Face given back to the game")
    elseif v == "learn" then
      local ok, why = face:StartLearning()
      self:Notify(ok and "Learning the game's expressions: the face will change for a few seconds" or ("Can't learn: " .. tostring(why)))
    elseif v == "neutral" then
      st:PushUndo()
      face:Neutral()
      face:Hold(true)
      self.poseChanged = true
      self:Notify("Face back to neutral")
    elseif v == "page-" or v == "page+" then
      local per = isBones and BW.F.BONE_ROWS or BW.F.ROWS
      local pages = math.max(1, math.ceil(#list / per))
      self.facePage = math.max(0, math.min(pages - 1, page + (v == "page+" and 1 or -1)))
    end
  elseif w.kind == "frow" then
    local r = w.row
    local onLabel = cell and cell.x and cell.x < BW.F.LABEL + PAD
    if self.faceTab == "groups" then
      local g, n = self:FaceGroup(face)
      if not g then return end
      if r == 1 then
        self.faceGroup = self.faceGroup % n + 1
        return
      end
      local field = FXT.Face.GROUP_FIELDS[r - 1]
      if not field then return end
      st:PushUndo()
      if onLabel then
        face:SetGroup(g.id, field.id, 0)
        self.poseChanged = true
        return
      end
      self.drag = {kind = "faceslider", row = r, group = g.id, field = field, last = {x = mp.x, y = mp.y}}
    elseif isBones then
      if r <= BW.F.BONE_ROWS then
        local name = list[page * BW.F.BONE_ROWS + r]
        if name then self.faceBone = name end
        return
      end
      local bone = self.faceBone
      if not bone or onLabel then return end
      st:PushUndo()
      self.drag = {kind = "faceslider", row = r, bone = bone, axis = ({"x", "y", "z"})[r - BW.F.BONE_ROWS], last = {x = mp.x, y = mp.y}}
    else
      local e = list[page * BW.F.ROWS + r]
      if not e then return end
      if not face.deltas[e.clip] then
        self:Notify(face:Learned() and (e.adj and not (face.tried and face.tried[e.clip]) and "Press Learn to add these shapes" or "This one showed no change on this face") or "Press Learn first (once per face type)")
        return
      end
      st:PushUndo()
      if onLabel then
        -- click the name: full on / off
        face:SetWeight(e.clip, (face.weights[e.clip] or 0) > 0 and 0 or 1)
        self.poseChanged = true
        return
      end
      self.drag = {kind = "faceslider", row = r, clip = e.clip, last = {x = mp.x, y = mp.y}}
    end
    setCameraInputBlocked(true)
    self:FaceSliderFromMouse(self.drag, mp)
  end
end

function Poser:UpdateFacePanel(mp)
  local hud = self.hud
  local P = hud.facePanel
  if not P then return end
  local st = self.current
  local show = self.showFace == true and st ~= nil and st.ready == true
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  local face = self:FaceFor(st)
  local ox, oy = self:FacePanelOrigin()
  if P.ox ~= ox or P.oy ~= oy then
    P.ox, P.oy = ox, oy
    setProp(P.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(ox, oy))
  end
  local inside, hw, hcell = self:FacePanelAt(mp)
  if inside then self.panelHover = true end
  local status
  if not face then status = "<color=#ff7070>" .. tostring(st.faceErr or "no face") .. "</color>"
  elseif face.status == "failed" then status = "<color=#ff7070>" .. tostring(face.why) .. "</color>"
  elseif face.status ~= "ready" then
    local why, u = nil, nil
    if face.MeasureProgress then why, u = face:MeasureProgress() end
    status = string.format("<color=#ffb060>getting the face ready%s%s...</color>",
      u and string.format(" %d%%", math.floor(u * 100)) or "", why and (" (" .. why .. ")") or "")
  elseif face:Learning() then status = string.format("<color=#ffb060>learning %d%%</color>", math.floor(face:LearnProgress() * 100))
  else
    status = string.format("<color=#9a9a9a>%s · %d bones%s</color>%s", tostring(face.family or "?"), #face.names,
      face:Learned() and "" or " · press Learn", face.preview and "  <color=#ffb060>game version</color>" or face.held and "  <color=#9be29b>held</color>" or "")
  end
  BW.SetText(P.title, "<b>Face</b>   " .. status)
  local ready = face and face.status == "ready"
  local tab = self.faceTab or "mouth"
  for _, c in ipairs(P.tabs.cells) do
    if c.value == "groups" then
      local vis = (ready and face.groupsOn) == true
      if c.vis ~= vis then c.vis = vis; c.bg.go:SetActive(vis); c.label.go:SetActive(vis) end
    end
    BW.Paint(c, c.value == tab and "on" or ((hw == P.tabs and hcell == c) and "hover" or "off"))
  end
  for _, c in ipairs(P.acts.cells) do
    if c.value == "learn" then BW.SetText(c.label, "Learn") elseif c.value == "neutral" then BW.SetText(c.label, "Neutral")
    elseif c.value == "game" then BW.SetText(c.label, "Game version") elseif c.value == "page-" then BW.SetText(c.label, "<")
    elseif c.value == "page+" then BW.SetText(c.label, ">") end
    local active = ready and ((c.value == "hold" and face.held) or (c.value == "game" and face.preview ~= nil) or (c.value == "groups" and face.groupsOn)) or false
    if c.value == "groups" then BW.SetText(c.label, (ready and face.groupsOn) and "Groups: on" or "Groups: off") end
    if c.value == "hold" then BW.SetText(c.label, (ready and face.held) and "Release face" or "Hold face") end
    BW.Paint(c, not ready and "dis" or (active and "on" or ((hw == P.acts and hcell == c) and "hover" or "off")))
  end
  local list, isBones = {}, false
  if ready then list, isBones = self:FaceList(face) end
  local per = isBones and BW.F.BONE_ROWS or BW.F.ROWS
  local pages = math.max(1, math.ceil(#list / per))
  self.facePage = math.min(self.facePage or 0, pages - 1)
  local page = self.facePage
  for r, w in ipairs(P.rows) do
    local label, val, kind, sel, dim = "", nil, nil, false, false
    if ready and tab == "groups" then
      local g, n = self:FaceGroup(face)
      local field = FXT.Face.GROUP_FIELDS[r - 1]
      if g and r == 1 then
        label, kind = string.format("<b>%s</b>  %d/%d  (click: next)", g.label, self.faceGroup, n), "pick"
      elseif g and field then
        label = field.label
        val, kind = face:GroupValue(g.id, field.id), "group"
      end
    elseif ready and not isBones then
      local e = list[page * BW.F.ROWS + r]
      if e then
        label = e.label
        dim = not face.deltas[e.clip]
        val, kind = (face.weights[e.clip] or 0), "weight"
      end
    elseif ready and isBones then
      if r <= BW.F.BONE_ROWS then
        local name = list[page * BW.F.BONE_ROWS + r]
        if name then label = name; sel = name == self.faceBone; kind = "pick" end
      elseif self.faceBone then
        local axis = ({"x", "y", "z"})[r - BW.F.BONE_ROWS]
        local e = self:FaceBoneEuler(face, self.faceBone)
        label = "<b>" .. axis:upper() .. "</b>  " .. self.faceBone
        val, kind = e[axis], "angle"
      end
    end
    BW.SetText(w.label, dim and ("<color=#777777>" .. label .. "</color>") or label)
    local barOn = kind == "weight" or kind == "angle" or kind == "group"
    for _, img in ipairs({w.bar, w.fill, w.knob}) do
      if img.on ~= barOn then img.go:SetActive(barOn); img.on = barOn end
    end
    local midOn = kind == "angle" or kind == "group"
    if w.mid.on ~= midOn then w.mid.go:SetActive(midOn); w.mid.on = midOn end
    local pickOn = kind ~= nil
    if w.pickBg.on ~= pickOn then w.pickBg.go:SetActive(pickOn); w.pickBg.on = pickOn end
    if pickOn then
      local col = sel and CELL_ON or ((hw == w and hcell and hcell.x and hcell.x < BW.F.LABEL + PAD) and CELL_HOVER or CELL_OFF)
      if w.pickCol ~= col then w.pickCol = col; setColor(w.pickBg.img, col, 1) end
    end
    local text = ""
    if barOn then
      local u, x0, x1
      if kind == "weight" then
        u = math.max(0, math.min(1, val))
        x0, x1 = w.bx, w.bx + w.bw * u
        text = string.format("%d%%", math.floor(val * 100 + 0.5))
      else
        local field = kind == "group" and FXT.Face.GROUP_FIELDS[r - 1]
        u = math.max(0, math.min(1, (val / (field and field.range or BW.F.RANGE) + 1) / 2))
        local mid = w.bx + w.bw / 2
        x0, x1 = math.min(mid, w.bx + w.bw * u), math.max(mid, w.bx + w.bw * u)
        text = field and string.format(field.fmt, field.show and field.show(val) or val) or string.format("%.0f°", val)
      end
      local sig = string.format("%.1f,%.1f", x0, x1)
      if w.sig ~= sig then
        w.sig = sig
        setProp(w.fill.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(x0, w.by))
        setProp(w.fill.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(math.max(1, x1 - x0), w.bh))
        setProp(w.knob.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(w.bx + w.bw * u - 3, w.by - 4))
      end
    end
    BW.SetText(w.val, text)
  end
end

function Poser:BonePanelOrigin()
  local P = self.hud.bonePanel
  local sw, sh = BW.Screen()
  -- default: top-left, above the help text (the right side has the light and effects panels)
  local pos = self.boneWinPos or {x = cfg.hud.boneWindowX or 24, y = cfg.hud.boneWindowY or (sh - P.h - 24)}
  local x = math.max(0, math.min(sw - P.w, pos.x))
  local y = math.max(0, math.min(sh - P.h, pos.y))
  return x, y
end

function Poser:BonePanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.bonePanel
  if not (P and P.visible) then return false end
  local ox, oy = self:BonePanelOrigin()
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    if w.cells then
      for _, c in ipairs(w.cells) do
        if (c.shown ~= false) and x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
      end
    elseif x >= w.x0 and x <= w.x1 and y >= w.y0 and y <= w.y1 then
      return true, w
    end
  end
  return true
end

-- rotation of bone i from its captured pose, in its own axes (root: the
-- whole character's turn); returns base, current
function Poser:BoneRot(st, i)
  if i == ROOT then
    local cur = st:GetGoRot()
    if cur and st.origGoRot then return st.origGoRot, cur end
    return nil
  end
  if st.orig[i] and st.rot[i] then return st.orig[i], st.rot[i] end
end

-- X/Y/Z of bone i; the last values set from the window are kept while the
-- bone hasn't been turned some other way (angles near 90° are ambiguous)
function Poser:BoneEuler(st, i)
  local base, cur = self:BoneRot(st, i)
  if not base then return nil end
  local c = self.boneEulerCache
  if c and c.st == st and c.i == i then
    local d = math.abs(c.q.x * cur.x + c.q.y * cur.y + c.q.z * cur.z + c.q.w * cur.w)
    if d > 0.999999 then return c.e end
  end
  return Q.euler(Q.mul(Q.conj(base), cur))
end

function Poser:SetBoneEuler(st, i, axis, deg)
  self.poseEdit = i
  local base = self:BoneRot(st, i)
  if not base then return end
  local e = self:BoneEuler(st, i)
  e = {x = e.x, y = e.y, z = e.z}
  e[axis] = deg
  local q = Q.norm(Q.mul(base, Q.fromEuler(e)))
  if i == ROOT then st:SetGoRot(q) else st.rot[i] = q; st:Touch(i) end
  self.boneEulerCache = {st = st, i = i, e = e, q = q}
end

function Poser:BoneSliderFromMouse(w, mp)
  if self.object and self.object.isXB then return self:ExtraSliderFromMouse(w, mp) end
  local st, i = self.current, self.selected
  if not (st and st.ready and i) then return end
  local ox = self:BonePanelOrigin()
  local deg = sliderV(w, (mp.x - ox - w.bx) / w.bw)
  -- (ctrl() is defined further down)
  if keyboard.GetKey(KeyCode.LeftControl) or keyboard.GetKey(KeyCode.RightControl) then deg = math.floor(deg / 15 + 0.5) * 15 end
  self:SetBoneEuler(st, i, w.axis, deg)
end

function Poser:BoneClick(w, cell, mp)
  if not w then return end
  local st, i = self.current, self.selected
  if w.kind == "bar" then
    local ox, oy = self:BonePanelOrigin()
    self.drag = {kind = "bonewin", last = {x = mp.x, y = mp.y}, dx = mp.x - ox, dy = mp.y - oy}
    setCameraInputBlocked(true)
  elseif w.kind == "close" then
    self.showBones = false
  elseif w.kind == "tab" then
    self.boneTab = cell.value
  elseif w.kind == "bone" then
    if cell.bone then self:Select(cell.bone) end
  elseif w.kind == "act" and cell.value == "extra" then
    self:SetExtraOn(not self.extraOn)
  elseif w.kind == "rot" then
    if not (st and st.ready and (i or self:PickedExtra())) then return end
    st:PushUndo()
    self.drag = {kind = "bonerot", widget = w, last = {x = mp.x, y = mp.y}}
    setCameraInputBlocked(true)
    self:BoneSliderFromMouse(w, mp)
  elseif w.kind == "act" and st and st.ready then
    local v = cell.value
    local xo = self:PickedExtra()
    if v == "undo" then
      if st:Undo() then self:Notify("Undo") end
    elseif xo then
      st:PushUndo()
      self.poseChanged = true
      if v == "reset" then xo:Reset()
      elseif v == "zero" then xo.xb:Set(xo.bone, xo.xb.orig[xo.bone])
      elseif v == "mirror" then self:Notify("Mirror is for the body's joints") end
    elseif not i then
      self:Notify("Pick a bone first")
    elseif v == "reset" then
      st:PushUndo(); st:ResetBone(i); self.poseChanged = true
    elseif v == "zero" then
      st:PushUndo()
      for _, a in ipairs(BW.AXES) do self:SetBoneEuler(st, i, a, 0) end
    elseif v == "mirror" then
      st:PushUndo()
      self.poseChanged = true
      if st:MirrorFrom(i) then self:Notify("Mirrored " .. BW.Label(i) .. " to the other side")
      else self:Notify("Pick a left/right bone to mirror") end
    end
  end
end

function Poser:UpdateBonePanel(mp)
  local hud = self.hud
  local P = hud.bonePanel
  if not P then return end
  local st = self.current
  local show = self.showMarkers and self.showBones ~= false and st ~= nil and st.ready == true
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  local ox, oy = self:BonePanelOrigin()
  if P.ox ~= ox or P.oy ~= oy then
    P.ox, P.oy = ox, oy
    setProp(P.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(ox, oy))
  end
  local inside, hw, hcell = self:BonePanelAt(mp)
  if inside then self.panelHover = true end

  local i = self.selected
  if i ~= P.lastSel then
    P.lastSel = i
    if i and BW.groupOf[i] then self.boneTab = BW.groupOf[i] end
  end
  local tab = self.boneTab or 1
  local group = P.groups[tab] or P.groups[1]
  BW.SetText(P.title, "<b>Bones</b>   <color=#9be29b>" .. tostring(st.name) .. "</color>"
    .. (self.extraOn and ("   <size=13>extra: " .. self:ExtraStatus(st.xb) .. "</size>") or ""))
  local xo = self:PickedExtra()
  local e = xo and self:ExtraEuler(xo.xb, xo.bone) or (i and self:BoneEuler(st, i)) or nil
  BW.SetText(P.boneLabel, xo and ("<color=#ffd54a><b>" .. xo.bone .. "</b></color>   <color=#999999><size=13>" .. xo.part .. " · physics off while posed</size></color>")
    or i and ("<color=#ffd54a><b>" .. BW.Label(i) .. "</b></color>   <color=#999999><size=13>bone axes, from the start pose · Ctrl snaps 15°</size></color>")
    or "<color=#bbbbbb>Pick a bone above or click a point</color>")

  for _, w in ipairs(P.widgets) do
    if w.kind == "rot" then
      local v = e and e[w.axis] or 0
      local key = e and string.format("%.2f", v) or "none"
      if w.lastKey ~= key then
        w.lastKey = key
        local t = sliderT(w, v)
        local mid, kx = w.bx + w.bw / 2, w.bx + w.bw * t
        setProp(w.fill.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(math.min(mid, kx), w.y0 + 8))
        setProp(w.fill.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(math.max(1, math.abs(kx - mid)), w.bh))
        setProp(w.knob.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(kx - 3, w.y0 + 4))
        setProp(w.val.text, 'UnityEngine.UI.Text', 'text', e and string.format("%.1f°", v) or "")
        w.fill.go:SetActive(e ~= nil)
        w.knob.go:SetActive(e ~= nil)
      end
    elseif w.cells then
      for _, c in ipairs(w.cells) do
        if w.kind == "bone" then
          local b = group.list[c.value]
          if c.bone ~= b or c.shown == nil then
            c.bone = b
            c.shown = b ~= nil
            c.bg.go:SetActive(c.shown); c.label.go:SetActive(c.shown)
            if b then setProp(c.label.text, 'UnityEngine.UI.Text', 'text', BW.Label(b)) end
          end
          if b then BW.Paint(c, b == i and "on" or ((w == hw and c == hcell) and "hover" or "off")) end
        else
          local on = (w.kind == "tab" and c.value == tab) or (c.value == "extra" and self.extraOn == true)
          if c.value == "extra" then BW.SetText(c.label, self.extraOn and "Extra: on" or "Extra: off") end
          BW.Paint(c, on and "on" or ((w == hw and c == hcell) and "hover" or "off"))
        end
      end
    end
  end
end

-- the settings panel of the selected object (lights / particles)
function Poser:ObjPanel()
  return self.object and self.object.isParticle and self.hud.particlePanel or self.hud.lightPanel
end

function Poser:PanelOrigin()
  local P = self:ObjPanel()
  local ok, sw = pcall(function() return UnityEngine.Screen.width end)
  if not ok or not sw then sw = 1920 end
  return sw - P.margin.x - P.w, P.margin.y
end

-- is mp on the (visible) light panel? returns true, widget, cell
function Poser:PanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and self:ObjPanel()
  if not (P and P.visible) then return false end
  local ox, oy = self:PanelOrigin()
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    if w.kind == "slider" then
      if x >= w.x0 and x <= w.x1 and y >= w.y0 and y <= w.y1 then return true, w end
    else
      for _, c in ipairs(w.cells) do
        if x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
      end
    end
  end
  return true
end

function Poser:SliderFromMouse(w, mp)
  local l = self.object
  if not (l and (l.isLight or l.isParticle)) then return end
  if w.id == "spotAngle" and l.kind ~= "spot" then return end
  local ox = self:PanelOrigin()
  local t = (mp.x - ox - w.bx) / w.bw
  if l.isParticle then
    local v = sliderV(w, t)
    if math.abs(v - 1) < 0.04 then v = 1 end  -- catches at the effect's own value
    l:SetValue(w.id, v)
    return
  end
  setLightValue(l, w.id, sliderV(w, t))
end

function Poser:PanelClick(w, cell, mp)
  local l = self.object
  if not (w and l and (l.isLight or l.isParticle)) then return end
  if w.kind == "slider" then
    self.drag = {kind = "panel", widget = w, last = {x = mp.x, y = mp.y}}
    setCameraInputBlocked(true)
    self:SliderFromMouse(w, mp)
  elseif l.isParticle then
    if cell then self:ParticleClick(w, cell, l) end
  elseif w.kind == "button" then
    if cell.value == "duplicate" then self:DuplicateLight(l) else self:DeleteLight(l) end
  elseif cell then
    setLightValue(l, w.id, cell.value)
  end
end

-- effects panel hit test (only the visible tab); returns inside, widget, cell
function Poser:FxPanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.fxPanel
  if not (P and P.visible) then return false end
  local ox, oy = panelOrigin(P)
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    if w.tab == nil or w.tab == self.fxTab then
      if w.kind == "fxslider" or w.kind == "envslider" or w.kind == "lookslider" then
        if x >= w.x0 and x <= w.x1 and y >= w.y0 and y <= w.y1 then return true, w end
      else
        for _, c in ipairs(w.cells) do
          if x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
        end
      end
    end
  end
  return true
end

function Poser:FxSliderFromMouse(w, mp)
  if w.kind == "envslider" then
    local ox = panelOrigin(self.hud.fxPanel)
    local t = math.max(0, math.min(1, (mp.x - ox - w.bx) / w.bw))
    -- quarter hours, so keys land on round times
    self:Env():SetTime(math.min(23.75, math.floor(t * 24 * 4 + 0.5) / 4))
    return
  end
  if w.kind == "lookslider" then
    if not w.hi then return end
    local ox = panelOrigin(self.hud.fxPanel)
    local t = math.max(0, math.min(1, (mp.x - ox - w.bx) / w.bw))
    local v = w.lo + t * (w.hi - w.lo)
    local env = self:Env()
    if w.sub then
      local c = FXT.Env.CopyValue(env:Value(w.field) or {1, 1, 1, 1})
      c[w.sub] = v
      v = c
    end
    self:LookEdited(env:EditValue(w.field, v))
    return
  end
  local fx = self.fx
  local e = fx and fx:Effect(w.effect)
  if not (e and e.available) then return end
  local ox = panelOrigin(self.hud.fxPanel)
  local lo, hi = fx:Range(e, w.field, w.sub)
  local t = math.max(0, math.min(1, (mp.x - ox - w.bx) / w.bw))
  fx:SetValue(e, w.field, lo + t * (hi - lo), w.sub)
end

function Poser:FxClick(w, cell, mp)
  local fx = self.fx
  if not (w and fx) then return end
  if w.kind == "fxtab" then
    self.fxTab = cell.value
  elseif w.kind == "fxbtn" then
    if cell.value == "reset" then
      fx:ResetAll()
      if self.env then self.env:Release() end
      self:Notify("Scene settings back to the game's")
    elseif cell.value == "save" then
      self:SavePreset()
    elseif cell.value == "load" then
      self:LoadPreset()
    end
  elseif w.kind == "fxmode" then
    local e = fx:Effect(w.effect)
    if e then fx:SetMode(e, cell.value) end
  elseif w.kind == "envmode" or w.kind == "envkey" or w.kind == "envweather" or w.kind == "envlook" then
    self:EnvClick(w, cell)
  elseif w.kind == "looktoggle" then
    if self:Env():ShownEntry() then
      self:LookEdited(self.env:EditValue(w.field, cell.value))
    else
      self:Notify("No weather on this map to edit")
    end
  elseif w.kind == "fxslider" or w.kind == "envslider" or w.kind == "lookslider" then
    self.drag = {kind = "fxpanel", widget = w, last = {x = mp.x, y = mp.y}}
    setCameraInputBlocked(true)
    self:FxSliderFromMouse(w, mp)
  end
end

local GREY = {0.55, 0.55, 0.55}

function Poser:Env()
  self.env = self.env or FXT.Env.New()
  return self.env
end

-- Weather tab buttons. Keys go at the playhead (timeline seconds).
function Poser:EnvClick(w, cell)
  local env = self:Env()
  local ch = w.channel
  if w.kind == "envmode" then
    if ch == "time" then env:SetTimeMode(cell.value) else env:SetWeatherMode(cell.value) end
    if cell.value == "custom" and ch == "weather" and #env:Names() == 0 then
      self:Notify("This map has no weather presets")
    end
  elseif w.kind == "envweather" then
    local e = env:Entries()[cell.value + 1]
    if e then
      env:SetWeather(e.name)
      self:Notify("Weather: " .. e.name)
    end
  elseif w.kind == "envlook" then
    self:EnvLookButton(cell.value)
  elseif w.kind == "envkey" then
    local tl = self:Timeline()
    local keys = ch == "time" and env.timeKeys or env.weatherKeys
    local tol = 0.5 / (tl.fps or CamKeys.FPS)
    if cell.value == "add" then
      if ch == "time" then
        if env.timeMode ~= "custom" then env:SetTimeMode("custom") end
        env:KeyTime(tl.t, tol)
        self:Notify(string.format("Time key %s at %.2fs", FXT.Env.Clock(env.time), tl.t))
      else
        if env.weatherMode ~= "custom" then env:SetWeatherMode("custom") end
        if not env:Entry(env.weather) then self:Notify("This map has no weather presets"); return end
        env:KeyWeather(tl.t, tol)
        self:Notify(string.format("Weather key %s at %.2fs", tostring(env:Entry(env.weather).short), tl.t))
      end
    elseif cell.value == "del" then
      local i = FXT.Env.KeyNear(keys, tl.t, math.max(tol, 0.05))
      if i then table.remove(keys, i); self:Notify("Key removed") else self:Notify("No key at the playhead") end
    else
      local t = FXT.Env.Step(keys, tl.t, cell.value == "prev" and -1 or 1)
      if t then self:SeekTimeline(t) end
    end
  end
end

-- after an edit on the Rain & sky tab
function Poser:LookEdited(look, created)
  if not look then self:Notify("No weather on this map to edit"); return end
  if created then self:Notify("Editing a copy: " .. look.name .. " (the map's own is kept)") end
end

local function fileStem(path)
  return (tostring(path):match("([^/\\]+)$") or "look"):gsub("%.[Jj][Ss][Oo][Nn]$", "")
end

-- Weather tab: Save look / Load look / Remove look
function Poser:EnvLookButton(id)
  local env = self:Env()
  if id == "save" then
    local look = env:CurrentLook()
    if not look then self:Notify("No weather on this map to save"); return end
    local path = filePath(true, "look", "looks", "look.json", nil, nil, function() self:EnvLookButton(id) end)
    if not path then return end
    local name = fileStem(path)
    local data = FXT.Env.LookData(look)
    data.name = name
    if writeJson(path, data) then
      -- a look takes the file's name (its keys follow)
      if env:Entry(look.name) and env:Entry(look.name).look == look then env:RenameLook(look.name, name) end
      self:Notify("Look saved: " .. path)
    else
      self:Notify("Can't write " .. path)
    end
  elseif id == "load" then
    local path = filePath(false, "look", "looks", "look.json")
    if not path then return end
    local data, err = readJson(path)
    if not data then self:Notify(err); return end
    if type(data.name) ~= "string" or data.name == "" then data.name = fileStem(path) end
    local look = FXT.Env.CleanLook(data)
    if not look then self:Notify("Not a weather look: " .. path); return end
    env:AddLook(look)
    if #env:Entries() > FXT.cols * FXT.rows then
      self:Notify("Too many looks to show: remove one")
    end
    env:SetWeather(look.name)
    self:Notify("Look loaded: " .. look.name .. (look.from and (" (from " .. look.from .. ")") or ""))
  elseif id == "remove" then
    local e = env:ShownEntry()
    if not (e and e.look) then self:Notify("Only looks can be removed, not the map's own weather"); return end
    local n = env:RemoveLook(e.name) or 0
    self:Notify("Removed " .. e.name .. (n > 0 and string.format(" (%d keys use it: they're skipped)", n) or ""))
  end
end

function Poser:UpdateLookPage(P, hw, hcell)
  local env = self:Env()
  if not (self.lookPageFrame and (self.frame or 0) - self.lookPageFrame <= 2) then env:Rescan() end
  self.lookPageFrame = self.frame or 0
  local e = env:ShownEntry()
  self.lookRanges = self.lookRanges or {}
  local function paint(c, state)
    if c.state ~= state then
      c.state = state
      setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or CELL_OFF, state == "na" and 0.35 or 1)
      setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color',
        state == "on" and Color.New(0.08, 0.08, 0.08, 1) or Color.New(1, 1, 1, state == "na" and 0.35 or 1))
    end
  end
  for _, w in ipairs(P.widgets) do
    if w.kind == "looktitle" then
      local txt
      if not e then txt = "<color=#999999>No weather on this map</color>"
      elseif e.look then txt = "Editing <b>" .. e.name .. "</b>" .. (e.look.from and ("  <color=#999999>from " .. e.look.from .. "</color>") or "")
      else txt = "<color=#999999>" .. e.short .. " (the map's): an edit makes a copy</color>" end
      if w.text ~= txt then w.text = txt; setProp(w.label.text, 'UnityEngine.UI.Text', 'text', txt) end
    elseif w.kind == "looktoggle" then
      local v = e and env:Value(w.field)
      for _, c in ipairs(w.cells) do
        if v == nil then paint(c, "na")
        else paint(c, c.value == v and "on" or ((w == hw and c == hcell) and "hover" or "off")) end
      end
    elseif w.kind == "lookslider" then
      local v = e and env:Value(w.field)
      if type(v) == "table" then v = v[w.sub or 1] end
      if type(v) ~= "number" then
        w.lo, w.hi = nil, nil
        if w.lastKey ~= "na" then
          w.lastKey = "na"
          setProp(w.fill.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(1, w.bh))
          setColor(w.fill.img, GREY, 0.4)
          if w.val then setProp(w.val.text, 'UnityEngine.UI.Text', 'text', "") end
        end
      else
        -- the range stays put while a look is edited (keyed by the preset it came from)
        local rkey = ((e.look and e.look.from) or e.name) .. "/" .. w.field
        local r = self.lookRanges[rkey]
        if not r then
          local lo, hi = FXT.Env.Range(w.row, env:Value(w.field))
          r = {lo, hi}
          self.lookRanges[rkey] = r
        end
        if v > r[2] then r[2] = v end
        w.lo, w.hi = r[1], r[2]
        local t = math.max(0, math.min(1, (v - w.lo) / math.max(1e-6, w.hi - w.lo)))
        local key = string.format("%.4f", t)
        if w.lastKey ~= key then
          w.lastKey = key
          setProp(w.fill.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(math.max(1, w.bw * t), w.bh))
          setProp(w.knob.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(w.bx + w.bw * t - 2, w.y0 + 2))
          setColor(w.fill.img, w.fillColor, 1)
          if w.val then setProp(w.val.text, 'UnityEngine.UI.Text', 'text', string.format(v >= 10 and "%.1f" or "%.3f", v)) end
        end
        if w.swatch then
          local c = env:Value(w.field)
          local sk = string.format("%.3f,%.3f,%.3f", c[1], c[2], c[3])
          if w.swatchKey ~= sk then
            w.swatchKey = sk
            local m = math.max(1, c[1], c[2], c[3])
            setColor(w.swatch.img, {c[1] / m, c[2] / m, c[3] / m})
          end
        end
      end
    end
  end
end

function Poser:UpdateEnvPage(P, hw, hcell)
  local env = self:Env()
  -- tab just opened: the scene may have changed since the list was read
  if not (self.envPageFrame and (self.frame or 0) - self.envPageFrame <= 2) then env:Rescan() end
  self.envPageFrame = self.frame or 0
  local entries = env:Entries()
  local tl = self:Timeline()
  local function paint(c, state, text)
    if c.state ~= state then
      c.state = state
      setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or CELL_OFF, state == "na" and 0.35 or 1)
      setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color',
        state == "on" and Color.New(0.08, 0.08, 0.08, 1) or Color.New(1, 1, 1, state == "na" and 0.35 or 1))
    end
    if text and c.text ~= text then c.text = text; setProp(c.label.text, 'UnityEngine.UI.Text', 'text', text) end
  end
  local function hov(w, c) return (w == hw and c == hcell) and "hover" or "off" end
  for _, w in ipairs(P.widgets) do
    if w.kind == "envmode" then
      local mode = w.channel == "time" and env.timeMode or env.weatherMode
      for _, c in ipairs(w.cells) do paint(c, c.value == mode and "on" or hov(w, c)) end
    elseif w.kind == "envslider" then
      local custom = env.timeMode == "custom"
      local h = custom and env.time or (env:GameTime() or env.time)
      local t = math.max(0, math.min(1, h / 24))
      local key = string.format("%.4f%s", t, tostring(custom))
      if w.lastKey ~= key then
        w.lastKey = key
        setProp(w.fill.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(math.max(1, w.bw * t), w.bh))
        setProp(w.knob.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(w.bx + w.bw * t - 2, w.y0 + 2))
        setColor(w.fill.img, custom and CELL_ON or GREY, custom and 1 or 0.6)
        local txt = FXT.Env.Clock(h)
        if not custom then txt = "<color=#999999>" .. txt .. "</color>" end
        setProp(w.val.text, 'UnityEngine.UI.Text', 'text', txt)
      end
    elseif w.kind == "envweather" then
      local shown = env:ShownEntry()
      for _, c in ipairs(w.cells) do
        local e = entries[c.value + 1]
        if e then
          -- looks in italics, after the map's own
          paint(c, e == shown and "on" or hov(w, c), e.look and ("<i>" .. e.short .. "</i>") or e.short)
        else
          paint(c, "na", "")
        end
      end
    elseif w.kind == "envlook" then
      local shown = env:ShownEntry()
      for _, c in ipairs(w.cells) do
        local state = hov(w, c)
        if c.value == "remove" and not (shown and shown.look) then state = "na" end
        if c.value == "save" and not shown then state = "na" end
        paint(c, state)
      end
    elseif w.kind == "envkey" then
      local keys = w.channel == "time" and env.timeKeys or env.weatherKeys
      local txt = #keys == 1 and "1 key" or (#keys .. " keys")
      if w.countText ~= txt then w.countText = txt; setProp(w.count.text, 'UnityEngine.UI.Text', 'text', txt) end
      local at = FXT.Env.KeyNear(keys, tl.t, math.max(0.5 / (tl.fps or CamKeys.FPS), 0.05)) ~= nil
      for _, c in ipairs(w.cells) do
        local state = hov(w, c)
        if c.value == "del" and not at then state = "na" end
        if c.value == "prev" and not FXT.Env.Step(keys, tl.t, -1) then state = "na" end
        if c.value == "next" and not FXT.Env.Step(keys, tl.t, 1) then state = "na" end
        if c.value == "add" and at then state = "on" end
        paint(c, state)
      end
    end
  end
end

function Poser:ToggleFx()
  self.showFx = not self.showFx
  if self.showFx then self.showFurniture = false end
  if self.showFx then
    self.fx = self.fx or PoserFx.New()
    if not self.fx:Ensure() then self:Notify("Effects unavailable, see " .. plog.where) end
  end
end

function Poser:UpdateFxPanel(mp)
  local hud = self.hud
  local P = hud.fxPanel
  if not P then return end
  local show = self.showFx and self.fx ~= nil and self.fx.ready
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  self.fxTab = self.fxTab or FXT.tabs[1]
  for name, page in pairs(P.tabs) do
    local on = name == self.fxTab
    if page.shown ~= on then page.go:SetActive(on); page.shown = on end
  end
  local inside, hw, hcell = self:FxPanelAt(mp)
  if inside then self.panelHover = true end

  local fx = self.fx
  if self.fxTab == "Weather" then self:UpdateEnvPage(P, hw, hcell) end
  if self.fxTab == LOOK_TAB then self:UpdateLookPage(P, hw, hcell) end
  for _, w in ipairs(P.widgets) do
    if (w.tab == nil or w.tab == self.fxTab) and w.kind:sub(1, 3) ~= "env" and w.kind:sub(1, 4) ~= "look" then
      local e = w.effect and fx:Effect(w.effect)
      if w.kind == "fxslider" then
        if e and e.available and (not fx.HasParam or fx:HasParam(e, w.field)) then
          local lo, hi = fx:Range(e, w.field, w.sub)
          local v = fx:Value(e, w.field, w.sub)
          local t = math.max(0, math.min(1, (v - lo) / (hi - lo)))
          local changed = e.mode == "custom" and (not fx.Touched or fx:Touched(e, w.field))
          local key = string.format("%.4f%s%s", t, e.mode, changed and "t" or "")
          if w.swatch then
            local c = fx:FullValue(e, w.field)
            if type(c) == "table" then
              key = key .. string.format("%.3f%.3f%.3f", c.r or 0, c.g or 0, c.b or 0)
            end
          end
          if w.lastKey ~= key then
            w.lastKey = key
            setProp(w.fill.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(math.max(1, w.bw * t), w.bh))
            setProp(w.knob.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(w.bx + w.bw * t - 2, w.y0 + 2))
            -- coloured: your value; grey: following the game
            local custom = changed
            setColor(w.fill.img, custom and w.fillColor or GREY, custom and 1 or 0.6)
            if w.val then
              local txt = w.rowKind == "dir" and string.format("%.0f°", v) or string.format("%.2f", v)
              if not custom then txt = "<color=#999999>" .. txt .. "</color>" end
              setProp(w.val.text, 'UnityEngine.UI.Text', 'text', txt)
            end
            if w.swatch then
              local c = fx:FullValue(e, w.field)
              if type(c) == "table" then
                -- show HDR colours scaled into range
                local m = math.max(1, c.r or 0, c.g or 0, c.b or 0)
                setColor(w.swatch.img, {(c.r or 0) / m, (c.g or 0) / m, (c.b or 0) / m}, 1)
              end
            end
          end
        elseif w.lastKey ~= "na" then
          w.lastKey = "na"
          w.fill.go:SetActive(false)
          w.knob.go:SetActive(false)
          if w.val then setProp(w.val.text, 'UnityEngine.UI.Text', 'text', "<color=#777777>n/a</color>") end
        end
      else
        local cur
        if w.kind == "fxtab" then cur = self.fxTab
        elseif w.kind == "fxmode" then cur = e and e.available and e.mode or nil end
        for _, c in ipairs(w.cells) do
          local state = (cur ~= nil and c.value == cur) and "on" or ((w == hw and c == hcell) and "hover" or "off")
          if w.kind == "fxmode" and not (e and e.available) then state = "na" end
          if c.state ~= state then
            c.state = state
            setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or CELL_OFF, state == "na" and 0.35 or 1)
            setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color',
              state == "on" and Color.New(0.08, 0.08, 0.08, 1) or Color.New(1, 1, 1, state == "na" and 0.35 or 1))
          end
        end
      end
    end
  end
end

-- the panel shows either the furniture catalog or, for the selected piece,
-- the wallpapers (furnMode "wallpaper")
function Poser:FurnCatalog()
  if self.furnMode == "wallpaper" then return self.wallCatalog end
  if self.furnMode == "particles" then return self.partCatalog end
  if self.furnMode == "chars" then return self:CharCatalog() end
  if self.furnMode == "poses" then return self.poseCat end
  return self.catalog
end

-- the pose library (PoseStudio poses): the furniture panel's "poses" mode
FXT.PoseLib = require 'ext.camera.poser_poselib'

-- .NET files: they know names in any language and folders outside the game's
FXT.PoseIO = {}
function FXT.PoseIO.call(class, name, arg)
  return tolua.getmethod(typeof('System.IO.' .. class), name, typeof('System.String')):Call(arg)
end
function FXT.PoseIO.list(name, path)
  local out = {}
  local ok, err = pcall(function()
    local a = FXT.PoseIO.call('Directory', name, path)
    for k = 0, a.Length - 1 do
      out[#out + 1] = tostring(a[k]):match("([^/\\]+)[/\\]*$")
    end
  end)
  if not ok then plog.log("pose library: can't list %s: %s", tostring(path), tostring(err)) end
  return out
end
function FXT.PoseIO.files(path) return FXT.PoseIO.list('GetFiles', path) end
function FXT.PoseIO.dirs(path) return FXT.PoseIO.list('GetDirectories', path) end
function FXT.PoseIO.exists(path)
  local ok, r = pcall(FXT.PoseIO.call, 'Directory', 'Exists', path)
  return ok and r == true
end
function FXT.PoseIO.read(path)
  local f = io.open(path, "rb")
  if f then
    local txt = f:read("*a"); f:close()
    if txt then return txt end
  end
  local ok, txt = pcall(FXT.PoseIO.call, 'File', 'ReadAllText', path)
  return ok and type(txt) == "string" and txt or nil
end
-- the folders to look in: PoseStudio's own library, Lua/poselib, config poseLibrary
function FXT.PoseIO.roots()
  local appdata
  pcall(function()
    appdata = tolua.getmethod(typeof('System.Environment'), 'GetEnvironmentVariable', typeof('System.String')):Call("APPDATA")
  end)
  appdata = type(appdata) == "string" and appdata ~= "" and appdata or (os.getenv and os.getenv("APPDATA"))
  local own = luaRoot() .. "/poselib"
  if not FXT.PoseIO.exists(own) then pcall(FXT.PoseIO.call, 'Directory', 'CreateDirectory', own) end
  local want = {}
  if appdata then want[1] = {name = "PoseStudio", path = (appdata:gsub("\\", "/")) .. "/PoseStudio/library"} end
  want[#want + 1] = {name = "poselib", path = own}
  local extra = cfg.poseLibrary
  if type(extra) == "string" then extra = {extra} end
  for _, p in ipairs(type(extra) == "table" and extra or {}) do
    p = tostring(p):gsub("\\", "/"):gsub("/+$", "")
    want[#want + 1] = {name = p:match("([^/]+)$") or p, path = p}
  end
  local out = {}
  for _, r in ipairs(want) do
    if FXT.PoseIO.exists(r.path) then out[#out + 1] = r end
  end
  return out, want
end

function Poser:TogglePoseLib()
  if self.furnMode == "poses" then
    self.showFurniture = not self.showFurniture
  else
    self.furnMode, self.furnCat, self.furnPage = "poses", 1, 1
    self.showFurniture = true
  end
  if not self.showFurniture then return end
  self.showFx = false
  -- read again on every opening, so new files show up
  local roots, want = FXT.PoseIO.roots()
  local cats, n = FXT.PoseLib.Scan(roots, FXT.PoseIO)
  self.poseCat = {categories = cats}
  if n == 0 then
    self:Notify("No poses found. Put .json or .anim files in Lua/poselib")
    for _, r in ipairs(want) do plog.log("pose library: looked in %s", r.path) end
  end
end

function Poser:UseLibPose(item)
  local st = self.current
  if not (st and st.ready) then self:Notify("Select a character first"); return end
  local txt = FXT.PoseIO.read(item.path)
  if not txt then self:Notify("Can't read " .. item.name); return end
  local data, err = FXT.PoseLib.Read(txt, item.ext, cjson.decode)
  if not data then self:Notify(item.name .. ": " .. tostring(err)); return end
  local ok, res, why = pcall(st.SetLibPose, st, data)
  if not ok then
    plog.log("pose library: %s: %s", item.path, tostring(res))
    self:Notify("Couldn't use " .. item.name .. ", see " .. plog.where)
  elseif not res then
    self:Notify(item.name .. ": " .. tostring(why))
  else
    self.poseChanged = true
    self:Notify(item.name)
  end
end

-- a pose library pose on this character, where they stand and facing as they face
function PoseState:SetLibPose(data)
  local nodes, offset = {}, {}
  for i = 2, #bones do
    if not self.skip[i] then
      nodes[#nodes + 1] = {name = bones[i].name, parent = bones[bones[i].parent].name}
      offset[bones[i].name] = self.offset[i]
    end
  end
  local rig, why = FXT.PoseLib.Rig(nodes, offset)
  if not rig then return false, why end
  local rot, hip = FXT.PoseLib.Solve(rig, data)
  if not rot then return false, hip end
  local face, spot = self:GetGoRot(), self:GetGoPos()
  if not (face and spot) then return false, "can't tell where the character stands" end
  self:PushUndo()
  local wr, wp = {[1] = Q.norm(self:WorldRot(1))}, {[1] = self:WorldPos(1)}
  for i = 2, #bones do
    local p = bones[i].parent
    local to = rot[bones[i].name]
    if to and not (bones[i].locked or self.skip[i]) then
      self.rot[i] = Q.norm(Q.mul(Q.conj(wr[p]), Q.mul(face, to)))
      self:Touch(i)
    end
    if i == HIP and self.pos[i] then
      local s = self.parentScale[i]
      local o = Q.rotate(Q.conj(wr[p]), V.sub(V.add(spot, Q.rotate(face, hip)), wp[p]))
      local was = self.offset[i]
      local function step(a, b, k) return math.abs(k) < 1e-6 and 0 or (a - b) / k end
      self.pos[i] = {x = self.pos[i].x + step(o.x, was.x, s.x), y = self.pos[i].y + step(o.y, was.y, s.y), z = self.pos[i].z + step(o.z, was.z, s.z)}
      self.offset[i] = o
      self:Touch(i)
    end
    wr[i] = Q.norm(Q.mul(wr[p], self.rot[i]))
    wp[i] = V.add(wp[p], Q.rotate(wr[p], self.offset[i]))
  end
  return true
end

-- saved characters: the furniture panel's "chars" mode
FXT.Chars = require 'ext.camera.poser_chars'
function Poser:Chars()
  if not self.chars then
    local dir = luaRoot() .. "/characters"
    pcall(function()
      tolua.getmethod(typeof('System.IO.Directory'), 'CreateDirectory', typeof('System.String')):Call(dir)
    end)
    self.chars = FXT.Chars.New(dir)
  end
  return self.chars
end

function Poser:ToggleChars()
  if self.furnMode == "chars" then
    self.showFurniture = not self.showFurniture
  else
    self.furnMode, self.furnCat, self.furnPage = "chars", 1, 1
    self.showFurniture = true
  end
  if not self.showFurniture then return end
  self.showFx = false
  self:Chars()
end

-- the character being posed (picked by clicking, else your own)
function Poser:CharToSave()
  local list = Z.DataMgr.Get("camerasys_member_data").MemberListData
  local key, d = self.pickedKey, self.pickedKey and list[self.pickedKey]
  if not d and self.current and list[self.current.key] then key, d = self.current.key, list[self.current.key] end
  if not d then key, d = selectedMember() end
  if d and d.baseData and d.baseData.model and d.baseData.model.Loaded then return key, d end
end

function Poser:CharCatalog()
  local cache = self.charCat
  if cache and cache.frame == self.frame and cache.frame ~= nil then return cache end
  local chars = self:Chars()
  local spawn = {name = "Spawn", items = {}}
  local inScene = {name = "In the scene: click to remove", items = {}}
  local del = {name = "Delete saved", items = {}}
  local _, d = self:CharToSave()
  --@if RESTRICTED
  -- public build: only your own character is saved
  if d and not (d.baseData and d.baseData.isSelf) then d = nil end
  --@end
  if d then
    spawn.items[1] = {char = "save", particle = true, id = 0, name = "<color=#ffd54a>+ Save " .. memberName(d) .. "</color>",
      hint = "Save how " .. memberName(d) .. " looks now"}
  end
  for _, e in ipairs(chars.list) do
    spawn.items[#spawn.items + 1] = {char = "spawn", particle = true, id = e.id, name = e.name, hint = "Spawn " .. e.name}
    local sure = self.charSure and self.charSure.id == e.id and now() < self.charSure.till
    del.items[#del.items + 1] = {char = "delete", particle = true, id = e.id,
      name = sure and ("<color=#ff8080>Delete " .. e.name .. "?</color>") or e.name,
      hint = sure and "Click again to delete" or ("Delete " .. e.name)}
  end
  for _, rec in ipairs(chars:Live()) do
    inScene.items[#inScene.items + 1] = {char = "remove", particle = true, id = rec.id, key = rec.key,
      name = rec.name .. (rec.attached and "" or " (loading)"), hint = "Remove " .. rec.name .. " from the scene"}
  end
  self.charCat = {frame = self.frame, categories = {spawn, self:CharTableCat("npc", "NPCs"), self:CharTableCat("mob", "Monsters"), inScene, del}}
  return self.charCat
end

-- the game's NPCs / monsters: a search cell, then the matches
function Poser:CharTableCat(kind, label)
  self.charQuery = self.charQuery or {}
  self.charLists = self.charLists or {}
  local q = self.charQuery[kind] or ""
  local typing = self.charTyping == kind
  local c = self.charLists[kind]
  if not (c and c.query == q and c.typing == typing) then
    local items = {{char = "search", particle = true, kind = kind,
      name = typing and string.format("<color=#ffd060>Search: %s_</color>", q)
        or (q ~= "" and string.format("<color=#ffd060>Search: %s</color>", q) or "<color=#ffd060>Search...</color>"),
      hint = typing and "Type a name (or a model number), Enter or Esc when done" or "Click, then type to search"}}
    for _, e in ipairs(FXT.Chars.Filter(FXT.Chars.Catalog(kind), q)) do
      items[#items + 1] = {char = "npc", particle = true, info = e, id = e.modelId, name = e.desc and ("<color=#a8a8a8>" .. e.name .. "</color>") or e.name,
        hint = string.format("Spawn %s  <color=#8a8a8a>model #%d</color>", e.name, e.modelId)}
    end
    c = {query = q, typing = typing, cat = {name = label, items = items}}
    self.charLists[kind] = c
  end
  return c.cat
end

-- typing into an NPC / monster search
function Poser:CharTyping()
  local kind = self.charTyping
  local typed = self:TypedText()
  if typed ~= "" then
    self.charQuery[kind] = PoserActions.Type(self.charQuery[kind] or "", typed)
    self.furnPage = 1
  end
  local KC = keyboard.KeyCode
  if (KC.Escape and keyboard.GetKeyDown(KC.Escape)) or (KC.Return and keyboard.GetKeyDown(KC.Return))
    or (KC.KeypadEnter and keyboard.GetKeyDown(KC.KeypadEnter)) then self.charTyping = nil end
end

-- Ctrl+D: another copy of the selected spawned character / monster, a metre
-- to the side, in the same pose (joints, face, extra bones)
function Poser:Duplicate()
  local st = self.current
  if not (st and st.ready) then self:Notify("Select a character first"); return end
  local chars = self:Chars()
  local rec = chars.live[st.key]
  if not rec then self:Notify("Only spawned characters and monsters can be copied (save a player in Characters first)"); return end
  local snap = st:Snap()
  local pos = snap.goPos or st:GetGoPos()
  if not pos then self:Notify("Couldn't copy " .. rec.name); return end
  local t = Z.CameraMgr.MainCamTrans
  local right = vec(t.right)
  right.y = 0
  right = V.len(right) > 1e-3 and V.norm(right) or {x = 1, y = 0, z = 0}
  snap.goPos = V.add(pos, V.scale(right, 1))
  local rot = snap.goRot or Q.copy(IDENT)
  local nr, err
  if rec.npc then nr, err = chars:SpawnModel(rec.npc, snap.goPos, rot) else nr, err = chars:Spawn(rec.id, snap.goPos, rot) end
  if not nr then self:Notify(err or ("Couldn't copy " .. rec.name)); return end
  nr.pick = true
  self.dupPose = self.dupPose or {}
  self.dupPose[nr.key] = snap
  self:Notify("Copying " .. rec.name .. "...")
end

-- the copy is ready: its pose; the face and extra bones once they're found
function Poser:PutDuplicatePose(st)
  local snap = self.dupPose[st.key]
  self.dupPose[st.key] = nil
  local xbSnap, faceSnap = snap.xb, snap.face
  snap.xb, snap.face = nil, nil
  local xb = st.xb
  st.xb = nil
  local ok, err = pcall(st.Restore, st, snap)
  st.xb = xb
  if not ok then plog.log("duplicate: %s", tostring(err)) end
  if faceSnap then
    if st.face and st.face.status == "ready" then pcall(st.face.Restore, st.face, faceSnap) else st.facePending = faceSnap end
  end
  if xbSnap and next(xbSnap) then
    xb = st.xb or self:ExtraFor(st, true)
    if xb and xb.status == "ready" then xb:SetFromKey(xbSnap) else st.xbPending = xbSnap end
  end
end

-- where a spawned character goes: beside the one picked (else you), facing the camera
function Poser:CharSpawnPlace()
  local _, d = self:CharToSave()
  local model = d and d.baseData.model or Z.EntityMgr.PlayerEnt.Model
  local t = Z.CameraMgr.MainCamTrans
  local right, camPos = vec(t.right), vec(t.position)
  right.y = 0
  right = V.len(right) > 1e-3 and V.norm(right) or {x = 1, y = 0, z = 0}
  local pos = V.add(vec(model:GetAttrGoPosition()), V.scale(right, 1))
  local face = {x = camPos.x - pos.x, y = 0, z = camPos.z - pos.z}
  face = V.len(face) > 1e-3 and V.norm(face) or {x = 0, y = 0, z = 1}
  -- half-angle form of a turn around the vertical from +z to face
  local w = math.sqrt(math.max(0, (1 + face.z) / 2))
  local y = math.sqrt(math.max(0, (1 - face.z) / 2)) * (face.x < 0 and -1 or 1)
  return pos, {x = 0, y = y, z = 0, w = w}
end

-- let go of a character that's about to disappear
function Poser:ForgetState(key)
  local st = self.states[key]
  if st then
    if self.drag then self:EndDrag() end
    pcall(st.Release, st)
    self.states[key] = nil
    if self.current == st then self.current = nil end
  end
  self.dormant[key] = nil
  if self.pickedKey == key then self.pickedKey = nil end
end

function Poser:CharClick(item)
  local chars = self:Chars()
  if item.char == "save" then
    local _, d = self:CharToSave()
    if not d then self:Notify("Select a character first"); return end
    local e, err = chars:Save(d)
    self:Notify(e and (e.name .. " saved") or err)
  elseif item.char == "spawn" or item.char == "npc" then
    local pos, rot = self:CharSpawnPlace()
    local rec, err
    if item.char == "npc" then rec, err = chars:SpawnModel(item.info, pos, rot)
    else rec, err = chars:Spawn(item.id, pos, rot) end
    if rec then rec.pick = true end
    self:Notify(rec and ("Loading " .. rec.name .. "...") or err)
  elseif item.char == "search" then
    self.charTyping = self.charTyping ~= item.kind and item.kind or nil
  elseif item.char == "remove" then
    self:ForgetState(item.key)
    local rec = chars:Remove(item.key)
    if rec then self:Notify(rec.name .. " removed") end
  elseif item.char == "delete" then
    if self.charSure and self.charSure.id == item.id and now() < self.charSure.till then
      self.charSure = nil
      local e = chars:Forget(item.id)
      if e then self:Notify(e.name .. " deleted from the list") end
    else
      self.charSure = {id = item.id, till = now() + 4}
      self:Notify("Click again to delete " .. item.name)
    end
  end
end

function Poser:TickChars()
  if not self.chars or next(self.chars.live) == nil then return end
  for _, ev in ipairs(self.chars:Tick(now()) or {}) do
    local rec, what = ev[1], ev[2]
    if what == "ready" then
      if rec.pick then rec.pick = nil; self.pickedKey = rec.key end
      self:Notify(rec.name .. " added (only you see it)")
    else
      self:Notify("Couldn't load " .. rec.name .. ", see " .. plog.where)
    end
  end
end

function Poser:OpenWallpaper()
  local prop = self.object
  if not (prop and prop.isProp) then self:Notify("Select a placed piece first"); return end
  if self.wallCatalog == nil then self.wallCatalog = PoserProps.LoadWallpapers() or false end
  if not self.wallCatalog then self:Notify("No wallpaper list found, see " .. plog.where); return end
  if self.furnMode ~= "wallpaper" then self.furnCat, self.furnPage = 1, 1 end
  self.furnMode = "wallpaper"
  self.wallTarget = prop
  self.showFurniture = true
  self.showFx = false
end

function Poser:ToggleFurniture()
  if self.furnMode ~= "furniture" and self.showFurniture then
    -- from the wallpaper / particles picker straight to the furniture catalog
    self.furnMode = "furniture"
    self.furnCat, self.furnPage = 1, 1
  else
    self.showFurniture = not self.showFurniture
    if self.furnMode ~= "furniture" then self.furnCat, self.furnPage = 1, 1 end
    self.furnMode = "furniture"
  end
  if not self.showFurniture then return end
  self.showFx = false
  if self.catalog == nil then
    self.catalog = PoserProps.LoadCatalog() or false
    self.furnCat, self.furnPage = 1, 1
  end
  if not self.catalog or #self.catalog.categories == 0 then
    self:Notify("No furniture list found, see " .. plog.where)
  end
end

function Poser:FurnCategory()
  local c = self:FurnCatalog()
  if not (c and #c.categories > 0) then return end
  self.furnCat = math.max(1, math.min(#c.categories, self.furnCat or 1))
  local cat = c.categories[self.furnCat]
  -- particles: drop the ones this game version doesn't have
  if self.furnMode == "particles" and (not cat.checked or self.partFailed) then
    self.partFailed = nil
    pcall(FXT.Particles.Clean, cat)
  end
  return cat
end

-- item shown in row n of the current page
function Poser:FurnItem(n)
  local cat = self:FurnCategory()
  if not cat then return end
  return cat.items[((self.furnPage or 1) - 1) * FURN_ROWS + n]
end

function Poser:FurnPanelAt(mp)
  local hud = self.hud
  local P = hud and hud.ok and hud.furnPanel
  if not (P and P.visible) then return false end
  local ox, oy = panelOrigin(P)
  local x, y = mp.x - ox, mp.y - oy
  if x < 0 or y < 0 or x > P.w or y > P.h then return false end
  for _, w in ipairs(P.widgets) do
    for _, c in ipairs(w.cells) do
      if x >= c.x0 and x <= c.x1 and y >= c.y0 and y <= c.y1 then return true, w, c end
    end
  end
  return true
end

function Poser:FurnClick(w, cell)
  if not (w and cell) then return end
  local c = self:FurnCatalog()
  if not (c and #c.categories > 0) then return end
  if w.kind == "furncat" then
    self.furnCat = (((self.furnCat or 1) - 1 + cell.value) % #c.categories) + 1
    self.furnPage = 1
  elseif w.kind == "furnpage" then
    local cat = self:FurnCategory()
    local pages = math.max(1, math.ceil(#cat.items / FURN_ROWS))
    self.furnPage = math.max(1, math.min(pages, (self.furnPage or 1) + cell.value))
  elseif w.kind == "furnitem" then
    local item = self:FurnItem(cell.value)
    if item and item.char then
      self:CharClick(item)
    elseif item and item.pose then
      self:UseLibPose(item)
    elseif item and self.furnMode == "wallpaper" then
      local prop = self.wallTarget
      if not (prop and prop:Alive()) then self:Notify("That piece is gone"); return end
      if prop:SetWallpaper(item) then
        self:Notify(item.reset and "Original material back" or (item.name .. " applied (only you see it)"))
      else
        self:Notify("Couldn't apply it, see " .. plog.where)
      end
    elseif item and item.particle then
      self:SpawnParticle(item)
    elseif item then
      self:SpawnProp(item)
    end
  end
end

-- on the floor between the character and the camera, facing the camera
function Poser:SpawnProp(item)
  local t = Z.CameraMgr.MainCamTrans
  local camPos, camFwd = vec(t.position), vec(t.forward)
  local base
  local st = self.current
  if st and st.ready then base = st:GetGoPos() end
  if not base then base = V.add(camPos, V.scale(camFwd, 3)); base.y = camPos.y - 1.6 end
  local d = {x = camPos.x - base.x, y = 0, z = camPos.z - base.z}
  if V.len(d) < 1e-3 then d = {x = -camFwd.x, y = 0, z = -camFwd.z} end
  d = V.norm(d)
  local pos = V.add(base, V.scale(d, (cfg.furniture and cfg.furniture.distance) or 1.5))
  local prop = PoserProps.Spawn(item, pos, Q.fromTo({x = 0, y = 0, z = 1}, d))
  if not prop then self:Notify("Couldn't load " .. item.name .. ", see " .. plog.where); return end
  self.props = self.props or {}
  table.insert(self.props, prop)
  self:SelectObject(prop)
  self:Notify(item.name .. " placed (only you see it)")
end

function Poser:DeleteObject(obj)
  if obj.isLight then self:DeleteLight(obj); return end
  if obj.isProp or obj.isParticle then
    local list = (obj.isProp and self.props or self.particles) or {}
    for k, p in ipairs(list) do
      if p == obj then table.remove(list, k) break end
    end
    obj:Destroy()
    if self.object == obj then self.object = nil end
    self:Notify(obj.name .. " removed")
  end
end

function Poser:UpdateFurnIcon(cl, item)
  if not cl.icon then return end
  local path = item and not item.particle and PoserProps.IconName(item) or nil
  if cl.iconPath == path then return end
  cl.iconPath = path
  cl.icon.go:SetActive(path ~= nil)
  if path then
    local ok, err = pcall(function() cl.icon.img:SetImage(path) end)
    if not ok and not self.iconErrLogged then
      self.iconErrLogged = true
      plog.log("furniture: SetImage(%s) failed: %s", path, tostring(err))
    end
  end
end

function Poser:UpdateFurniturePanel(mp)
  local hud = self.hud
  local P = hud.furnPanel
  if not P then return end
  local show = self.showFurniture == true
  if show ~= P.visible then P.root:SetActive(show); P.visible = show; if show then hud:RefreshText(P.root) end end
  if not show then return end
  local inside, hw, hcell = self:FurnPanelAt(mp)
  if inside then self.panelHover = true end

  local c = self:FurnCatalog()
  local cat = self:FurnCategory()
  local titleText = self.furnMode == "wallpaper"
    and string.format("<b>Wallpaper</b>   <color=#9a9a9a><size=%d>for %s (local only)</size></color>", (cfg.hud.fontSize or 17) - 3,
      self.wallTarget and tostring(self.wallTarget.name) or "?")
    or self.furnMode == "poses" and string.format("<b>Poses</b>   <color=#9a9a9a><size=%d>click one to use it</size></color>", (cfg.hud.fontSize or 17) - 3)
    or self.furnMode == "chars" and string.format("<b>Characters</b>   <color=#9a9a9a><size=%d>only you see them</size></color>", (cfg.hud.fontSize or 17) - 3)
    or self.furnMode == "particles" and string.format("<b>Particles</b>   <color=#9a9a9a><size=%d>only you see them</size></color>", (cfg.hud.fontSize or 17) - 3)
    or string.format("<b>Furniture</b>   <color=#9a9a9a><size=%d>local only: nobody else sees it</size></color>", (cfg.hud.fontSize or 17) - 3)
  if P.lastTitle ~= titleText and P.titleLabel then setProp(P.titleLabel.text, 'UnityEngine.UI.Text', 'text', titleText); P.lastTitle = titleText end
  local catText, pageText = "<color=#ff8080>empty list</color>", ""
  local pages = 1
  if cat then
    pages = math.max(1, math.ceil(#cat.items / FURN_ROWS))
    self.furnPage = math.max(1, math.min(pages, self.furnPage or 1))
    catText = string.format("%s  <color=#9a9a9a>(%d)  %d/%d</color>", cat.name, #cat.items, self.furnCat, #c.categories)
    pageText = string.format("page %d / %d", self.furnPage, pages)
  end
  if P.lastCat ~= catText then setProp(P.catLabel.text, 'UnityEngine.UI.Text', 'text', catText); P.lastCat = catText end
  if P.lastPage ~= pageText then setProp(P.pageLabel.text, 'UnityEngine.UI.Text', 'text', pageText); P.lastPage = pageText end

  local hoverText = ""
  for _, w in ipairs(P.widgets) do
    for _, cl in ipairs(w.cells) do
      local text, active = nil, cat ~= nil
      if w.kind == "furnitem" then
        local item = self:FurnItem(cl.value)
        active = item ~= nil
        text = item and item.name or ""
        -- no icons for particles: the name fills the cell
        local tall = item ~= nil and item.particle == true
        if (cl.tall or false) ~= tall then
          cl.tall = tall
          setRect(cl.label.rt, cl.x0 + 2, cl.y0 + 1, cl.x1 - cl.x0 - 4, tall and (cl.y1 - cl.y0 - 2) or FURN_NAME_H)
          setProp(cl.label.text, 'UnityEngine.UI.Text', 'fontSize', (cfg.hud.fontSize or 17) - (tall and 4 or 5))
        end
        if cl.text ~= text then setProp(cl.label.text, 'UnityEngine.UI.Text', 'text', text); cl.text = text end
        self:UpdateFurnIcon(cl, item)
        if w == hw and cl == hcell and item and (item.char or item.pose) then hoverText = item.hint or item.name
        elseif w == hw and cl == hcell and item then hoverText = string.format("%s  <color=#8a8a8a>#%s</color>", item.name, tostring(item.id)) end
      elseif w.kind == "furnpage" then
        active = cat ~= nil and pages > 1
      end
      local state = not active and "na" or ((w == hw and cl == hcell) and "hover" or "off")
      if cl.state ~= state then
        cl.state = state
        if w.kind == "furnitem" then
          setColor(cl.bg.img, state == "hover" and CELL_HOVER or CELL_OFF, state == "na" and 0 or (state == "hover" and 1 or 0.6))
        else
          setColor(cl.bg.img, state == "hover" and CELL_HOVER or CELL_OFF, state == "na" and 0.35 or 1)
        end
      end
    end
  end
  if P.lastHover ~= hoverText then setProp(P.hoverLabel.text, 'UnityEngine.UI.Text', 'text', hoverText); P.lastHover = hoverText end
end

-- refresh the panel from the selected light / particles
function Poser:UpdateLightPanel(mp)
  local hud = self.hud
  local value = function(o, id) if o.isParticle then return o:Value(id) end return lightValue(o, id) end
  local P = self:ObjPanel()
  if not P then return end
  local l = self.object
  local show = self.showMarkers and l ~= nil and (l.isLight == true or l.isParticle == true) and l:Alive()
  for _, o in ipairs({hud.lightPanel, hud.particlePanel}) do
    local vis = o == P and show
    if vis ~= o.visible then o.root:SetActive(vis); o.visible = vis end
  end
  self.panelHover = nil
  if not show then return end
  local inside, hw, hcell = self:PanelAt(mp)
  self.panelHover = inside or nil

  local title = l.isParticle and string.format("<b>%s</b>", l.name)
    or string.format("<b>%s</b>   <color=#%s>●</color> %s", l.name, hexColor(l.color), l.colorName)
  if P.lastTitle ~= title then setProp(P.title.text, 'UnityEngine.UI.Text', 'text', title); P.lastTitle = title end
  if l.isParticle then
    local st = l:StateText()
    BW.SetText(P.info, st ~= "" and ("<color=#ffb060>" .. st .. "</color>")
      or "<color=#9a9a9a>Shift+click in the list: swap this one</color>")
  end

  for _, w in ipairs(P.widgets) do
    if w.kind == "slider" then
      local disabled = w.id == "spotAngle" and l.kind ~= "spot"
      local v = value(l, w.id)
      local t = sliderT(w, v)
      local key = string.format("%.4f%s", t, disabled and "d" or "")
      if w.lastKey ~= key then
        w.lastKey = key
        setProp(w.fill.rt, 'UnityEngine.RectTransform', 'sizeDelta', Vector2.New(math.max(1, w.bw * t), w.bh))
        setProp(w.knob.rt, 'UnityEngine.RectTransform', 'anchoredPosition', Vector2.New(w.bx + w.bw * t - 3, w.y0 + 4))
        local text = disabled and "<color=#777777>spot only</color>" or string.format(w.fmt, w.fmt == "%d°" and math.floor(v + 0.5) or v)
        setProp(w.val.text, 'UnityEngine.UI.Text', 'text', text)
        w.fill.go:SetActive(not disabled)
        w.knob.go:SetActive(not disabled)
      end
    else
      local cur = w.kind ~= "button" and value(l, w.id) or nil
      for _, c in ipairs(w.cells) do
        local state = (c.value == cur) and "on" or ((w == hw and c == hcell) and "hover" or "off")
        if c.state ~= state then
          c.state = state
          if w.kind == "swatch" then
            -- swatches keep their colour; the selected one gets a bright frame via its label
            local col = LIGHT_COLORS[c.value].c
            setColor(c.bg.img, col, state == "off" and 0.75 or 1)
            if not c.frame then
              c.frame = hud:NewLabel(P.root, w.id .. c.value .. "F", c.x0, c.y0, c.x1 - c.x0, c.y1 - c.y0, 14, 4, "")
            end
            setProp(c.frame.text, 'UnityEngine.UI.Text', 'text', state == "on" and "<color=#000000>●</color>" or "")
          else
            setColor(c.bg.img, state == "on" and CELL_ON or state == "hover" and CELL_HOVER or CELL_OFF)
            if c.label then
              setProp(c.label.text, 'UnityEngine.UI.Graphic', 'color', state == "on" and Color.New(0.08, 0.08, 0.08, 1) or Color.New(1, 1, 1, 1))
            end
          end
        end
      end
    end
  end
end

function Poser:DeleteLight(light)
  for k, l in ipairs(self.lights) do
    if l == light then table.remove(self.lights, k) break end
  end
  light:Destroy()
  if self.object == light then self.object = nil end
  self:Notify(light.name .. " removed")
end

local function down(k) return keyboard.GetKeyDown(k) end
local function held(k) return keyboard.GetKey(k) end
local function ctrl() return held(KeyCode.LeftControl) or held(KeyCode.RightControl) end
local function shift() return held(KeyCode.LeftShift) or held(KeyCode.RightShift) end

------------------------------------------------------------------------------
-- mouse dragging of joint points
------------------------------------------------------------------------------

local function camInfo()
  local t = Z.CameraMgr.MainCamTrans
  return {pos = vec(t.position), right = vec(t.right), up = vec(t.up), fwd = vec(t.forward)}
end

-- world point under the mouse at the same camera depth as worldPos
local function mouseWorldAt(worldPos, mp, cam)
  local depth = V.dot(V.sub(worldPos, cam.pos), cam.fwd)
  local p = Z.CameraMgr.MainCamera:ScreenToWorldPoint(Vector3.New(mp.x, mp.y, depth))
  return vec(p)
end

function Poser:MarkerAtMouse(mp)
  local hud = self.hud
  if not (hud and hud.ok and self.showMarkers) then return end
  local best, bestD = nil, (cfg.pickRadius or 18) ^ 2
  for i, m in pairs(hud.markers) do
    if m.visible and m.sx then
      local d = (m.sx - mp.x) ^ 2 + (m.sy - mp.y) ^ 2
      -- prefer the selected bone when points overlap
      if i == self.selected then d = d * 0.5 end
      if d < bestD then best, bestD = i, d end
    end
  end
  return best
end

-- Key pose: the selected character's pose as a key at the playhead, in its
-- track (made if it has none). Over a recorded clip it goes into a layer
-- (pose keys only play where no clip is). auto: from Auto key (quiet when
-- there's nothing to key).
function Poser:KeyPose(auto)
  local st = self.current
  if not (st and st.ready) then
    if not auto then self:Notify("Click a character first, then Key pose") end
    return
  end
  local tl = self:Timeline()
  local key = st.key
  local idx
  local sel = tl.selTrack and tl.tracks[tl.selTrack]
  if sel and self:WhoKey(sel.who) == key then idx = tl.selTrack end
  if not idx then
    for i, tr in ipairs(tl.tracks) do if self:WhoKey(tr.who) == key then idx = i end end  -- the one that plays
  end
  if not idx then
    local who = {key = key, self = isSelfKey(key) or nil}
    local tr = Tracks.NewTrack({name = self:CharName(who) or "Pose", who = who, start = 0})
    table.insert(tl.tracks, tr)
    idx = #tl.tracks
    plog.log("timeline: track for %s made by Key pose", tostring(tr.name))
  end
  tl.selTrack = idx
  self.trPage = math.floor((idx - 1) / TRK.ROWS)
  local tr = tl.tracks[idx]
  local _, _, inside = Tracks.Locate(self:Layout(tr), self:RecTime(tl.t))
  if inside and (tr.layer or 0) == 0 then
    tr.layers = tr.layers or {}
    if #tr.layers == 0 then table.insert(tr.layers, Tracks.NewLayer({name = "Layer 1"})) end
    tr.layer = #tr.layers
  end
  self:TrackAction(idx, "key+")
end

-- Auto key: once a pose edit is finished (mouse up, key released), key it
function Poser:TickAutoKey()
  if not self.poseChanged then return end
  local d = self.drag
  if (d and (d.bone or d.kind == "bonerot" or d.kind == "faceslider" or (d.obj and (d.obj.isAvatar or d.obj.isFace)))) or self.rotating then return end
  self.poseChanged = nil
  local tl = self.tl
  if not (tl and tl.autoKey and self.showTimeline) or tl.playing then return end
  self:KeyPose(true)
end

-- pinned hands/feet back in place after this frame's pose edit
function Poser:EnforcePins()
  local edited = self.poseEdit
  self.poseEdit = nil
  if edited ~= nil then self.poseChanged = true end
  local st = self.current
  if edited == nil or not (st and st.ready and st.pins and next(st.pins)) then return end
  local ok, cam = pcall(camInfo)
  local okE, err = pcall(st.EnforcePins, st, edited, ok and cam and cam.fwd or nil)
  if not okE and not self.pinErr then self.pinErr = true; plog.log("pins: %s", tostring(err)) end
end

-- the Pin button: pin/unpin the selected hand or foot (any bone of its limb)
function Poser:TogglePin()
  local st = self.current
  if not (st and st.ready) then self:Notify("Select a character first"); return end
  st.pins = st.pins or {}
  local ch = self.selected and PoseState.ChainOf(self.selected)
  if not ch then
    local n = 0
    for _ in pairs(st.pins) do n = n + 1 end
    self:Notify(n > 0 and string.format("%d pinned - select a hand or foot (or its arm/leg) to unpin it", n)
      or "Select a hand or foot (or a bone of its arm/leg) to pin it")
    return
  end
  local on = st.pins[ch.c] == nil
  st:SetPin(ch.c, on)
  if on and not self.useIK then self.useIK = true end
  self:Notify(string.format("%s %s%s", bones[ch.c].name, on and "pinned: it stays put while you pose the body" or "unpinned",
    on and " (IK on)" or ""))
end

function Poser:BeginDrag(i, mp)
  local st = self.current
  if i == ROOT then
    local root = self:RootObject(st)
    if root:Alive() then
      st:PushUndo()
      self:Select(i)
      local p = root:GetPos()
      local grab = mouseWorldAt(p, mp, camInfo())
      self.drag = {kind = "objmove", obj = root, bone = i, off = V.sub(p, grab), last = {x = mp.x, y = mp.y}}
      setCameraInputBlocked(true)
      return
    end
  end
  local kind
  if shift() then kind = "twist"
  elseif ctrl() then kind = "rotate"
  elseif (i == HIP or i == ROOT) and st.pos[i] then kind = "move"
  elseif ikChains[i] and self.useIK then kind = "ik"
  elseif self.useIK and PoseState.ChainOf(i, true) then kind = "pole"
  elseif bones[i].pparent and bones[i].pparent ~= HIP and bones[i].pparent ~= ROOT then kind = "aim"
  else kind = "rotate" end  -- e.g. thighs / lower spine: aiming the hips would swing the whole body
  st:PushUndo()
  self:Select(i)
  local _, wp = st:FK()
  self.drag = {bone = i, kind = kind, last = {x = mp.x, y = mp.y}, grab = wp[i]}
  setCameraInputBlocked(true)
end

function Poser:EndDrag()
  if self.drag then
    self.drag = nil
    setCameraInputBlocked(false)
  end
  if self.tlPend and (self.tlDepth or 0) == 0 then self:TlCommit() end
end

-- object point under the mouse
function Poser:ObjectAtMouse(mp)
  local hud = self.hud
  if not (hud and hud.ok and hud.objMarkers and self.showMarkers) then return end
  local best, bestD = nil, (cfg.pickRadius or 18) ^ 2
  for obj, m in pairs(hud.objMarkers) do
    if m.visible and m.sx then
      local d = (m.sx - mp.x) ^ 2 + (m.sy - mp.y) ^ 2
      if obj == self.object then d = d * 0.5 end
      if obj.bone and d > 100 then d = math.huge end  -- face bones are close together: 10 pixels
      if d < bestD then best, bestD = obj, d end
    end
  end
  return best
end

-- drag an object's point: it moves in the plane facing the camera
function Poser:BeginObjectDrag(obj, mp)
  self:SelectObject(obj)
  if obj.isFace and self.current then self.current:PushUndo() end
  local p = obj:GetPos()
  local grab = mouseWorldAt(p, mp, camInfo())
  self.drag = {kind = "objmove", obj = obj, off = V.sub(p, grab), last = {x = mp.x, y = mp.y}}
  setCameraInputBlocked(true)
end

-- at chest height between the character and the camera
function Poser:SpawnParticle(item)
  if shift() and self.object and self.object.isParticle then
    if self.object:SetItem(item) then self:Notify("Changed to " .. item.name)
    else
      self.partFailed = true
      self:Notify(item.name .. " isn't in this game version: removed from the list")
    end
    return
  end
  local t = Z.CameraMgr.MainCamTrans
  local camPos, camFwd = vec(t.position), vec(t.forward)
  local pos
  local st = self.current
  if st and st.ready and HIP then
    local hip = select(2, st:FK())[HIP]
    pos = V.add(hip, V.scale(V.norm(V.sub(camPos, hip)), 0.5))
  else
    pos = V.add(camPos, V.scale(camFwd, 2.5))
  end
  local p = FXT.Particles.Spawn(item, pos, IDENT)
  if not p then
    self.partFailed = true
    self:Notify(item.name .. " isn't in this game version: removed from the list")
    return
  end
  self.particles = self.particles or {}
  table.insert(self.particles, p)
  self:SelectObject(p)
  self:Notify(item.name .. " added (only you see it)")
end

function Poser:UpdateObjectDrag(d, mp, dx, dy, cam)
  local obj = d.obj
  if d.kind == "objmove" then
    if obj.isFace and dx == 0 and dy == 0 then return end  -- a click only picks it
    obj:SetPos(V.add(mouseWorldAt(obj:GetPos(), mp, cam), d.off))
  elseif d.kind == "arrow" then
    if dx ~= 0 or dy ~= 0 then self:UpdateArrowDrag(d, nil, dx, dy, cam) end
  elseif d.kind == "ring" then
    local step = (dx * d.tan.x + dy * d.tan.y) / d.tan2 * d.tanAngle
    if shift() then step = step * 0.25 end
    d.total = d.total + step
    local applied = d.total
    if ctrl() then applied = math.floor(applied / 15 + 0.5) * 15 end
    obj:SetRot(Q.mul(Q.axisAngleV(d.axis, applied), d.rot0))
  end
end

function Poser:UpdateDrag()
  local d, st = self.drag, self.current
  if not mouse.GetMouseButton(0) then
    self:EndDrag()
    return
  end
  local mp = mouse.GetMousePosition()
  local dx, dy = mp.x - d.last.x, mp.y - d.last.y
  d.last = {x = mp.x, y = mp.y}
  -- a pose edit: pinned hands/feet are put back after it
  if (dx ~= 0 or dy ~= 0) and (d.bone or (d.obj and d.obj.isAvatar)) then self.poseEdit = d.bone or ROOT end
  if d.kind == "tlscrub" then
    self:ScrubFromMouse(mp)
    return
  end
  if d.kind == "tlkey" then
    self:DragKeyFromMouse(d, mp)
    return
  end
  if d.kind == "grvalue" then
    self:GraphValueFromMouse(d, mp)
    return
  end
  if d.kind == "grtime" then
    self:GraphTimeFromMouse(d, mp)
    return
  end
  if d.kind == "grtan" then
    self:GraphTanFromMouse(d, mp)
    return
  end
  if d.kind == "cvhandle" then
    self:CurveHandleFromMouse(d.h, mp)
    return
  end
  if d.kind == "fxpanel" then
    self:FxSliderFromMouse(d.widget, mp)
    return
  end
  if d.kind == "panel" then
    self:SliderFromMouse(d.widget, mp)
    return
  end
  if d.kind == "bonewin" then
    self.boneWinPos = {x = mp.x - d.dx, y = mp.y - d.dy}
    return
  end
  if d.kind == "facewin" then
    self.faceWinPos = {x = mp.x - d.dx, y = mp.y - d.dy}
    return
  end
  if d.kind == "faceslider" then
    self:FaceSliderFromMouse(d, mp)
    return
  end
  if d.kind == "bonerot" then
    self:BoneSliderFromMouse(d.widget, mp)
    return
  end
  local cam = camInfo()
  if d.obj then
    if d.obj:Alive() then self:UpdateObjectDrag(d, mp, dx, dy, cam) else self:EndDrag() end
    return
  end
  if not (st and st.ready) then
    self:EndDrag()
    return
  end
  local i = d.bone
  local wr, wp = st:FK()

  if d.kind == "ring" then
    -- mouse motion along the ring's on-screen tangent -> angle
    local step = (dx * d.tan.x + dy * d.tan.y) / d.tan2 * d.tanAngle
    if shift() then step = step * 0.25 end
    d.total = d.total + step
    local applied = d.total
    if ctrl() then applied = math.floor(applied / 15 + 0.5) * 15 end  -- snap
    d.applied = applied
    st.rot[i] = Q.copy(d.rot0)
    st:RotateWorld(i, d.axis, applied)
    return
  end
  if d.kind == "arrow" then
    if dx ~= 0 or dy ~= 0 then self:UpdateArrowDrag(d, st, dx, dy, cam) end
    return
  end

  if d.kind == "aim" then
    st:AimParentAt(i, mouseWorldAt(wp[i], mp, cam))
  elseif d.kind == "ik" then
    st:SolveIK(ikChains[i], mouseWorldAt(wp[i], mp, cam), cam.fwd)
  elseif d.kind == "pole" then
    st:SwingPole(PoseState.ChainOf(i, true), mouseWorldAt(wp[i], mp, cam))
  elseif d.kind == "move" then
    local target = mouseWorldAt(wp[i], mp, cam)
    st:MoveWorld(i, V.sub(target, wp[i]))
  elseif dx ~= 0 or dy ~= 0 then
    local k = cfg.dragRotateSpeed or 0.4
    if d.kind == "rotate" then
      -- trackball: left/right turns around screen-up, up/down tilts around screen-right
      st:RotateWorld(i, cam.up, -dx * k, wr)
      st:RotateWorld(i, cam.right, dy * k)
    else -- twist around the bone's length (toward its first child, else from its parent)
      local c = poseableChildren(i)[1]
      local axis
      if c then axis = V.sub(wp[c], wp[i])
      elseif bones[i].parent then axis = V.sub(wp[i], wp[bones[i].parent]) end
      if axis and V.len(axis) > 1e-5 then st:RotateWorld(i, axis, dx * k, wr) end
    end
  end
end

------------------------------------------------------------------------------
-- gizmo logic: rotation rings + move arrows
------------------------------------------------------------------------------

local function project(cam, p)
  local sp = cam:WorldToScreenPoint(Vector3.New(p.x, p.y, p.z))
  return {x = sp.x, y = sp.y, z = sp.z}
end

local function distToSegment(px, py, a, b)
  local vx, vy = b.x - a.x, b.y - a.y
  local l2 = vx * vx + vy * vy
  local t = 0
  if l2 > 1e-6 then t = math.max(0, math.min(1, ((px - a.x) * vx + (py - a.y) * vy) / l2)) end
  local cx, cy = a.x + vx * t - px, a.y + vy * t - py
  return math.sqrt(cx * cx + cy * cy)
end

-- What the gizmo is on: the selected object, else the selected bone.
-- {pos, rot, movable, rotatable, bone = i | obj = object}
function Poser:GizmoTarget()
  local obj = self.object
  if obj then
    if not obj:Alive() then self.object = nil; return end
    return {obj = obj, pos = obj:GetPos(), rot = obj:GetRot(), movable = not (obj.Movable and not obj:Movable()), rotatable = obj:Rotatable()}
  end
  local st, i = self.current, self.selected
  if not (i and st and st.ready) then return end
  if i == ROOT then
    local root = self:RootObject(st)
    if root:Alive() then
      return {obj = root, pos = root:GetPos(), rot = root:GetRot(), movable = true, rotatable = true}
    end
  end
  local wr, wp = st:FK()
  return {bone = i, pos = wp[i], rot = wr[i], movable = self:Movable(i), rotatable = true}
end

function Poser:RootObject(st)
  if not (st.rootObj and st.rootObj.st == st) then st.rootObj = AvatarRoot.New(st) end
  return st.rootObj
end

-- world-space axis for ring r
function Poser:GizmoAxis(r, t, cam)
  local def = GIZMO_RINGS[r]
  if def.view then return V.scale(cam.fwd, -1) end  -- toward the viewer
  if self.space == "local" then return V.norm(Q.rotate(t.rot, def.axis)) end
  return def.axis
end

-- world-space axis for move arrow a
function Poser:ArrowAxis(a, t)
  local def = GIZMO_ARROWS[a]
  if self.space == "local" then return V.norm(Q.rotate(t.rot, def.axis)) end
  return def.axis
end

-- can bone i be moved (rather than only rotated)?
function Poser:Movable(i)
  local st = self.current
  if not (st and st.ready) then return false end
  return st.pos[i] ~= nil or (ikChains[i] ~= nil and self.useIK)
end

-- ring index under the mouse (front half of a ring only)
function Poser:RingAtMouse(mp)
  local hud = self.hud
  if not (hud and hud.ok and hud.rings and self.gizmoDrawn) then return end
  local best, bestD = nil, (cfg.gizmo and cfg.gizmo.pickDistance) or 8
  for r, ring in ipairs(hud.rings) do
    for _, seg in ipairs(ring.segs) do
      if seg.visible and seg.front then
        local d = distToSegment(mp.x, mp.y, seg.a, seg.b)
        if d < bestD then best, bestD = r, d end
      end
    end
  end
  return best
end

-- arrow index under the mouse (shaft or head)
function Poser:ArrowAtMouse(mp)
  local hud = self.hud
  if not (hud and hud.ok and hud.arrows and self.gizmoDrawn) then return end
  local best, bestD = nil, ((cfg.gizmo and cfg.gizmo.pickDistance) or 8) + 2
  for a, arrow in ipairs(hud.arrows) do
    if arrow.s0 then
      local d = distToSegment(mp.x, mp.y, arrow.s0, arrow.s1)
      if d < bestD then best, bestD = a, d end
    end
  end
  return best
end

-- what part of the gizmo is under the mouse: "arrow", a  /  "ring", r  /  nil
function Poser:GizmoAtMouse(mp)
  local a = self:ArrowAtMouse(mp)
  if a then return "arrow", a end
  -- another bone's point under the mouse: selecting it wins over rotating
  local m = self.current and self.current.ready and self:MarkerAtMouse(mp)
  if m and m ~= self.selected then return end
  local o = self.object and self.object.isFace and self:ObjectAtMouse(mp)
  if o and o ~= self.object then return end  -- same for a face point
  local r = self:RingAtMouse(mp)
  if r then return "ring", r end
end

function Poser:BeginRingDrag(r, mp)
  local st = self.current
  local t = self:GizmoTarget()
  if not t then return end
  local cam = camInfo()
  local ucam = Z.CameraMgr.MainCamera
  local c = t.pos
  local axis = self:GizmoAxis(r, t, cam)

  -- find the ring point nearest the mouse, and the screen direction a small
  -- positive rotation about the axis moves it
  local ring = self.hud.rings[r]
  local nearest, nd = nil, math.huge
  for _, seg in ipairs(ring.segs) do
    if seg.visible then
      local d = distToSegment(mp.x, mp.y, seg.a, seg.b)
      if d < nd then nearest, nd = seg, d end
    end
  end
  if not nearest then return end
  local p = nearest.wa
  local delta = 3  -- degrees
  local p2 = V.add(c, Q.rotate(Q.axisAngleV(axis, delta), V.sub(p, c)))
  local s1, s2 = project(ucam, p), project(ucam, p2)
  local tan = {x = s2.x - s1.x, y = s2.y - s1.y}
  local tan2 = tan.x * tan.x + tan.y * tan.y
  if tan2 < 4 then  -- ring seen edge-on here: fall back to a sane on-screen direction
    local l = math.sqrt(math.max(tan2, 1e-9))
    tan = l > 1e-6 and {x = tan.x / l * 2, y = tan.y / l * 2} or {x = 2, y = 0}
    tan2 = 4
  end

  if t.bone or (t.obj and (t.obj.isAvatar or t.obj.isFace)) then st:PushUndo() end
  self.drag = {
    kind = "ring", bone = t.bone or (t.obj and t.obj.isAvatar and ROOT), obj = t.obj, ring = r, axis = axis,
    tan = tan, tan2 = tan2, tanAngle = delta,
    rot0 = t.obj and t.obj:GetRot() or Q.copy(st.rot[t.bone]), total = 0, applied = 0,
    last = {x = mp.x, y = mp.y},
  }
  setCameraInputBlocked(true)
end

function Poser:BeginArrowDrag(a, mp)
  local st = self.current
  local t = self:GizmoTarget()
  local arrow = self.hud.arrows[a]
  if not (t and arrow and arrow.s0) then return end
  local axis = self:ArrowAxis(a, t)
  -- screen direction of the arrow and pixels per world unit along it
  local sx, sy = arrow.s1.x - arrow.s0.x, arrow.s1.y - arrow.s0.y
  local slen = math.sqrt(sx * sx + sy * sy)
  if slen < 4 then return end
  if t.bone or (t.obj and (t.obj.isAvatar or t.obj.isFace)) then st:PushUndo() end
  self.drag = {
    kind = "arrow", bone = t.bone or (t.obj and t.obj.isAvatar and ROOT), obj = t.obj, arrow = a, axis = axis,
    dir = {x = sx / slen, y = sy / slen}, ppu = slen / arrow.worldLen,
    start = t.pos, total = 0,
    last = {x = mp.x, y = mp.y},
  }
  setCameraInputBlocked(true)
end

-- arrow drag step: slide the bone (or IK target) along the arrow's axis
function Poser:UpdateArrowDrag(d, st, dx, dy, cam)
  local step = (dx * d.dir.x + dy * d.dir.y) / d.ppu
  if shift() then step = step * 0.25 end
  d.total = d.total + step
  local applied = d.total
  local snap = (cfg.gizmo and cfg.gizmo.moveSnap) or 0.05
  if d.obj and d.obj.isFace then snap = 0.001 end
  if ctrl() and snap > 0 then applied = math.floor(applied / snap + 0.5) * snap end
  local target = V.add(d.start, V.scale(d.axis, applied))
  if d.obj then d.obj:SetPos(target) return end
  local i = d.bone
  if st.pos[i] then
    local _, wp = st:FK()
    st:MoveWorld(i, V.sub(target, wp[i]))
  elseif ikChains[i] then
    st:SolveIK(ikChains[i], target, cam.fwd)
  end
end

-- bones used to hit-test a character's body: limbs, spine, head
local pickBones = {}
for i, b in ipairs(bones) do
  if b.poseable and not b.finger and not b.locked and i ~= ROOT then pickBones[i] = true end
end

-- screen distance from mp to the character's skeleton lines
function Poser:AvatarScreenDist(key, mp, ucam)
  local wp
  local st = self.states[key]
  if st and st.ready and st.generic then
    -- no joints: a point a little above where it stands
    local g = st:GetGoPos()
    if not g then return end
    local s = project(ucam, {x = g.x, y = g.y + 0.8, z = g.z})
    if s.z <= 0 then return end
    return math.sqrt((s.x - mp.x) ^ 2 + (s.y - mp.y) ^ 2)
  elseif st and st.ready then
    local _
    _, wp = st:FK()
  else
    local bt = boneTransformManager:Get(key)
    if not Binder_get_IsBound:Invoke(bt.binders[1], emptyArray) then return end
    wp = {}
    for i in pairs(pickBones) do
      local binder = bt.binders[i]
      if binder and Binder_get_IsBound:Invoke(binder, emptyArray) then
        wp[i] = vec(Binder_get_Position:Invoke(binder, emptyArray))
      end
    end
  end
  local sp = {}
  for i in pairs(pickBones) do
    if wp[i] then
      local s = project(ucam, wp[i])
      if s.z > 0 then sp[i] = s end
    end
  end
  local best = math.huge
  for i in pairs(pickBones) do
    local p = bones[i].pparent
    if sp[i] and p and sp[p] then best = math.min(best, distToSegment(mp.x, mp.y, sp[p], sp[i])) end
  end
  return best
end

-- photo-mode member key of the character under the mouse
function Poser:AvatarAtMouse(mp)
  local list = Z.DataMgr.Get("camerasys_member_data").MemberListData
  local ucam = Z.CameraMgr.MainCamera
  local best, bestD = nil, cfg.avatarPickRadius or 28
  for key, data in pairs(list) do
    local model = data.baseData and data.baseData.model
    if model ~= nil and model.Loaded then
      local ok, d = pcall(self.AvatarScreenDist, self, key, mp, ucam)
      if ok and d and d < bestD then best, bestD = key, d end
    end
  end
  return best
end

local function rgba(c, a) return Color.New(c[1], c[2], c[3], a) end
local HOVER = {1.0, 0.85, 0.3}

local function setSegColor(seg, key, col, alpha)
  if seg.colorKey ~= key then
    setProp(seg.img, 'UnityEngine.UI.Graphic', 'color', rgba(col, alpha))
    seg.colorKey = key
  end
end

function Poser:HideGizmo()
  local hud = self.hud
  for _, ring in ipairs(hud.rings) do
    for _, seg in ipairs(ring.segs) do showSegment(seg, false) end
  end
  for _, arrow in ipairs(hud.arrows or {}) do
    arrow.s0 = nil
    for _, seg in ipairs(arrow.segs) do showSegment(seg, false) end
  end
end

function Poser:UpdateGizmo()
  local hud = self.hud
  if not (hud and hud.ok and hud.rings) then return end
  local dragKind = self.drag and self.drag.kind
  local t = self.showGizmo and self.showMarkers and self:GizmoTarget() or nil
  local show = t ~= nil
    and not (dragKind and dragKind ~= "ring" and dragKind ~= "arrow" and dragKind ~= "panel" and dragKind ~= "fxpanel" and dragKind ~= "tlscrub" and dragKind ~= "tlkey" and dragKind ~= "cvhandle")  -- hide while dragging points

  -- hover from the previous draw (what's on screen now), before it's redrawn
  local hoverKind, hoverIdx
  if show and not self.drag then hoverKind, hoverIdx = self:GizmoAtMouse(mouse.GetMousePosition()) end
  self.gizmoHover = hoverKind and {kind = hoverKind, index = hoverIdx} or nil

  self.gizmoDrawn = false
  if not show then self:HideGizmo(); return end

  local g = cfg.gizmo or {}
  local cam = camInfo()
  local ucam = Z.CameraMgr.MainCamera
  local c = t.pos
  local sc = project(ucam, c)
  -- world radius that looks like `radius` pixels on screen
  local su = project(ucam, V.add(c, V.scale(cam.up, 0.1)))
  local ppm = math.sqrt((su.x - sc.x) ^ 2 + (su.y - sc.y) ^ 2) / 0.1
  if ppm < 1e-3 or sc.z <= 0 then self:HideGizmo(); return end
  local baseR = (g.radius or 90) / ppm
  local toCam = V.norm(V.sub(cam.pos, c))
  local hoverW = g.hoverWidth or 2

  -- rings
  local activeRing = dragKind == "ring" and self.drag.ring or nil
  local hoverRing = hoverKind == "ring" and hoverIdx or nil
  local showRings = dragKind ~= "arrow" and t.rotatable
  for r, ring in ipairs(hud.rings) do
    local def = ring.def
    local axis = self:GizmoAxis(r, t, cam)
    local radius = def.view and baseR * 1.18 or baseR
    -- basis perpendicular to the axis
    local ref = math.abs(axis.y) < 0.9 and {x = 0, y = 1, z = 0} or {x = 1, y = 0, z = 0}
    local u = V.norm(V.cross(axis, ref))
    local v = V.cross(axis, u)
    local n = #ring.segs
    local pts, spts = {}, {}
    for k = 0, n do
      local t = (k / n) * 2 * math.pi
      local p = V.add(c, V.add(V.scale(u, math.cos(t) * radius), V.scale(v, math.sin(t) * radius)))
      pts[k] = p
      spts[k] = project(ucam, p)
    end
    local highlighted = (r == activeRing) or (r == hoverRing and not activeRing)
    -- while one ring is dragged, dim the others
    local dimmed = activeRing and r ~= activeRing
    for k = 1, n do
      local seg = ring.segs[k]
      local a, b = spts[k - 1], spts[k]
      local ok = showRings and a.z > 0 and b.z > 0
      if ok then
        local mid = V.scale(V.add(pts[k - 1], pts[k]), 0.5)
        local front = def.view or V.dot(V.sub(mid, c), toCam) >= -radius * 0.05
        seg.a, seg.b, seg.wa, seg.front = a, b, pts[k - 1], front
        placeSegment(seg, a, b, highlighted and front and hoverW or 1)
        local key = (highlighted and "h" or dimmed and "d" or "n") .. (front and "f" or "b")
        local alpha = front and (highlighted and 1 or dimmed and 0.3 or 0.85) or 0.18
        setSegColor(seg, key, highlighted and HOVER or def.color, alpha)
      end
      showSegment(seg, ok)
    end
  end

  -- move arrows, for bones that can be moved
  local movable = t.movable
  local activeArrow = dragKind == "arrow" and self.drag.arrow or nil
  local hoverArrow = hoverKind == "arrow" and hoverIdx or nil
  for a, arrow in ipairs(hud.arrows) do
    arrow.s0 = nil
    local ok = movable and dragKind ~= "ring" and not (activeArrow and a ~= activeArrow)
    local s0, s1
    if ok then
      local axis = self:ArrowAxis(a, t)
      -- without rings, start the arrows near the point
      local r0, r1 = baseR * (t.rotatable and 1.3 or 0.35), baseR * (t.rotatable and 2.0 or 1.15)
      s0 = project(ucam, V.add(c, V.scale(axis, r0)))
      s1 = project(ucam, V.add(c, V.scale(axis, r1)))
      local sx, sy = s1.x - s0.x, s1.y - s0.y
      local slen = math.sqrt(sx * sx + sy * sy)
      ok = s0.z > 0 and s1.z > 0 and slen > 8  -- hide arrows pointing at the camera
      if ok then
        arrow.s0, arrow.s1, arrow.worldLen = s0, s1, r1 - r0
        local highlighted = (a == activeArrow) or (a == hoverArrow and not activeArrow)
        local w = highlighted and hoverW or 1
        local ux, uy = sx / slen, sy / slen
        local head = math.min(16, slen * 0.45)
        local function headPt(sign)
          local ang = math.rad(28) * sign
          local cs, sn = math.cos(ang), math.sin(ang)
          return {x = s1.x - (ux * cs - uy * sn) * head, y = s1.y - (ux * sn + uy * cs) * head}
        end
        placeSegment(arrow.segs[1], s0, s1, w)
        placeSegment(arrow.segs[2], headPt(1), s1, w)
        placeSegment(arrow.segs[3], headPt(-1), s1, w)
        for _, seg in ipairs(arrow.segs) do
          setSegColor(seg, highlighted and "h" or "n", highlighted and HOVER or arrow.def.color, highlighted and 1 or 0.9)
        end
      end
    end
    for _, seg in ipairs(arrow.segs) do showSegment(seg, ok) end
  end
  self.gizmoDrawn = true
end

------------------------------------------------------------------------------
-- input
------------------------------------------------------------------------------

-- is the mouse over one of the game's UI controls (buttons, sliders, lists)?
local SelectableT = typeof('UnityEngine.UI.Selectable')
local ScrollRectT = typeof('UnityEngine.UI.ScrollRect')
local function overGameControl()
  local ok, res = pcall(function()
    local objs = mouse.GetHoveredObjects()
    for k = 0, objs.Count - 1 do
      local go = objs[k]
      if go:GetComponent(SelectableT) ~= nil or go:GetComponent(ScrollRectT) ~= nil then return true end
    end
    return false
  end)
  return ok and res
end

function Poser:ButtonAtMouse(mp)
  local hud = self.hud
  if not (hud and hud.ok and hud.buttons) then return end
  for _, b in ipairs(hud.buttons) do
    if b.visible and mp.x >= b.x0 and mp.x <= b.x1 and mp.y >= b.y0 and mp.y <= b.y1 then return b end
  end
end

function Poser:PressButton(b)
  if b.id == "addLight" then self:AddLight()
  elseif b.id == "fx" then self:ToggleFx()
  elseif b.id == "particles" then self:ToggleParticles()
  elseif b.id == "chars" then self:ToggleChars()
  elseif b.id == "poselib" then self:TogglePoseLib()
  elseif b.id == "extra" then self:StartBoneTest()
  elseif b.id == "furniture" then self:ToggleFurniture()
  elseif b.id == "timeline" then self.showTimeline = not self.showTimeline
  elseif b.id == "bones" then self.showBones = self.showBones == false
  elseif b.id == "pin" then self:TogglePin()
  elseif b.id == "face" then self.showFace = not self.showFace
  elseif b.id == "wallpaper" then self:OpenWallpaper()
  elseif b.id == "delLight" and self.object and (self.object.isLight or self.object.isProp or self.object.isParticle) then self:DeleteObject(self.object) end
end

-- Left button: gizmo, points, buttons; a plain click elsewhere deselects or
-- picks the character under the mouse.
function Poser:HandleMouse()
  local st = self.current
  local ready = st and st.ready
  if self.drag then
    self:UpdateDrag()
    return
  end
  local mp = mouse.GetMousePosition()
  -- right-click a key on the graph: delete it
  if self.showGraph and mouse.GetMouseButtonDown(1) then
    local onGr = self:GraphPanelAt(mp)
    local hit = onGr and self:GraphHit(mp)
    if hit and hit.ki then self:GraphDeleteKey(hit.ki); return end
  end
  if self.pendingClick then
    local pc = self.pendingClick
    if not mouse.GetMouseButton(0) then
      self.pendingClick = nil
      if (mp.x - pc.x) ^ 2 + (mp.y - pc.y) ^ 2 <= 36 then self:ClickEmpty(mp) end
    elseif (mp.x - pc.x) ^ 2 + (mp.y - pc.y) ^ 2 > 36 then
      self.pendingClick = nil  -- it's a drag (camera), not a click
    end
  end
  if not mouse.GetMouseButtonDown(0) then return end
  if self:AltTeleport(st) then return end

  local onBones, bw, bcell = self:BonePanelAt(mp)
  if onBones then self:BoneClick(bw, bcell, mp); return end
  local onFace, fw, fcell = self:FacePanelAt(mp)
  if onFace then self:FaceClick(fw, fcell, mp); return end
  local onPanel, pw, pcell = self:PanelAt(mp)
  if onPanel then self:PanelClick(pw, pcell, mp); return end
  local onTl, tw, tcell = self:TlPanelAt(mp)
  if onTl then self:TlClick(tw, tcell, mp); return end
  local onCv, cw, ccell = self:CvPanelAt(mp)
  if onCv then self:CvClick(cw, ccell, mp); return end
  local onGr, gw, gcell = self:GraphPanelAt(mp)
  if onGr then self:GraphClick(gw, gcell, mp); return end
  local onAct, _, acell = self:ActPanelAt(mp)
  if onAct then self:ActClick(acell); return end
  local onTr, trw, trcell = self:TrPanelAt(mp)
  if onTr then self:TrClick(trw, trcell); return end
  local onFurn, uw, ucell = self:FurnPanelAt(mp)
  if onFurn then self:FurnClick(uw, ucell); return end
  local onFx, fw, fcell = self:FxPanelAt(mp)
  if onFx then self:FxClick(fw, fcell, mp); return end
  local btn = self:ButtonAtMouse(mp)
  if btn then self:PressButton(btn); return end
  local kind, idx = self:GizmoAtMouse(mp)
  if kind == "arrow" then self:BeginArrowDrag(idx, mp); return end
  if kind == "ring" then self:BeginRingDrag(idx, mp); return end
  local obj = self:ObjectAtMouse(mp)
  if obj then self:BeginObjectDrag(obj, mp); return end
  if not ready and self.dormantKey then
    local dhit = self:MarkerAtMouse(mp)
    if dhit then self:Wake(dhit); return end
  end
  local hit = ready and self:MarkerAtMouse(mp)
  if hit then self:BeginDrag(hit, mp); return end
  if not overGameControl() then self.pendingClick = {x = mp.x, y = mp.y} end
end

function Poser:ClickEmpty(mp)
  local key = self:AvatarAtMouse(mp)
  if key and not (self.current and self.current.key == key) then
    self.lastGameKey = selectedMember()  -- so SyncTarget doesn't read this as a menu change
    self.pickedKey = key
    self.object = nil
    self:SyncTarget()
    if self.current then self:Notify("Posing " .. tostring(self.current.name)) end
  else
    self.selected = nil
    self.object = nil
  end
end

function Poser:HandleLightKeys()
  local alt = held(KeyCode.LeftAlt) or held(KeyCode.RightAlt)
  if alt and not ctrl() and down(K.addLight) then self:AddLight() end
  local l = self.object
  if l and (l.isProp or l.isParticle) and down(K.deleteLight) then self:DeleteObject(l); return end
  if not (l and l.isLight) then return end
  if down(K.deleteLight) then self:DeleteLight(l); return end
  local changed = false
  local up, dn = down(K.lightBrighter), down(K.lightDimmer)
  if up or dn then
    if shift() then
      l.range = math.max(0.25, l.range * (up and 1.25 or 0.8))
    else
      l.intensity = math.max(0.01, l.intensity * (up and 1.25 or 0.8))
    end
    changed = true
  end
  if alt and not ctrl() and down(K.lightType) then
    l.kind = (l.kind == "point") and "spot" or "point"
    changed = true
  end
  if alt and not ctrl() and down(K.lightColor) then
    l:SetPreset(l.colorIndex % #LIGHT_COLORS + 1)
    changed = true
  end
  if l.kind == "spot" and ctrl() and (up or dn) then
    -- Ctrl+PgUp/PgDn: cone angle (undo the brightness change above)
    l.intensity = l.intensity / (up and 1.25 or 0.8)
    l.spotAngle = math.max(5, math.min(170, l.spotAngle + (up and 5 or -5)))
  end
  if changed then l:ApplyProps() end
end

-- a game text box (chat, a name...) has the keyboard
function Poser:UiTyping()
  local ok, go = pcall(function() return UnityEngine.EventSystems.EventSystem.current.currentSelectedGameObject end)
  if not ok or go == nil then return false end
  for _, tn in ipairs({'TMPro.TMP_InputField', 'UnityEngine.UI.InputField'}) do
    local ok2, c = pcall(function() return go:GetComponent(typeof(tn)) end)
    if ok2 and c ~= nil then return true end
  end
  return false
end

-- Alt+click: put the posed character where the mouse points on the ground
-- (what the character mover's Alt+click did). Call on a left-click.
function Poser:AltTeleport(st)
  if not (held(KeyCode.LeftAlt) or held(KeyCode.RightAlt)) then return false end
  if not (st and st.ready and st:GetGoPos()) then return false end
  if not self.ray then
    local ok, r = pcall(function()
      return {
        scene = tolua.getmethod(typeof('ZPhysx.Unity.PhysxContext'), 'get_DefaultScene'),
        cast = tolua.getmethod(typeof('ZPhysx.PhysxExt'), 'Raycast', typeof('ZPhysx.Easy.PhysxScene'),
          typeof(UnityEngine.Vector3):MakeByRefType(), typeof(UnityEngine.Vector3):MakeByRefType(),
          typeof('System.Int32'), typeof('System.Single'), typeof('ZPhysx.RaycastHit'):MakeByRefType()),
        point = tolua.getfield(typeof('ZPhysx.RaycastHit'), 'Point'),
        hit = tolua.createinstance(typeof('ZPhysx.RaycastHit')),
      }
    end)
    if not ok then plog.log("Alt+click teleport unavailable: %s", tostring(r)) end
    self.ray = ok and r or false
  end
  local ray = self.ray
  if not ray then return false end
  local ok, p = pcall(function()
    local L = Panda.Utility.ZLayerUtils
    local mask = L.LAYER_MASK_DEFAULT | L.LAYER_MASK_FIELD | L.LAYER_MASK_SMALL_OBJECT | L.LAYER_MASK_SCENE_OBJECT
    local r = UnityEngine.Camera.main:ScreenPointToRay(mouse.GetMousePosition())
    if ray.cast:Call(ray.scene:Call(), r.origin, r.direction, mask, 1000, ray.hit) then
      return vec(ray.point:Get(ray.hit))
    end
  end)
  if not ok then plog.log("Alt+click teleport: %s", tostring(p)); return true end
  if not p then self:Notify("Alt+click: nothing to stand on there"); return true end
  st:PushUndo()
  st:SetGoPos(p)
  self.poseChanged = true
  return true
end

-- WASD: move the posed character along the ground, seen from the camera;
-- Q/E down/up, Z/X turn. Shift = slow. Not with Ctrl (Ctrl+Z, Ctrl+D).
function Poser:MoveKeys(st)
  local alt = held(KeyCode.LeftAlt) or held(KeyCode.RightAlt)
  if ctrl() or alt or not st:GetGoPos() then self.moving = false; return end
  local f, r, u, t = 0, 0, 0, 0
  if K.moveForward and held(K.moveForward) then f = f + 1 end
  if K.moveBack and held(K.moveBack) then f = f - 1 end
  if K.moveRight and held(K.moveRight) then r = r + 1 end
  if K.moveLeft and held(K.moveLeft) then r = r - 1 end
  if K.moveUp and held(K.moveUp) then u = u + 1 end
  if K.moveDown and held(K.moveDown) then u = u - 1 end
  if K.turnLeft and held(K.turnLeft) then t = t - 1 end
  if K.turnRight and held(K.turnRight) then t = t + 1 end
  local active = f ~= 0 or r ~= 0 or u ~= 0 or t ~= 0
  if active and self:UiTyping() then active = false end  -- typing in a game text box (chat...)
  if active and not self.moving then
    st:PushUndo()  -- one undo step per press
    self.moveExpect = nil
    if not self.moveLogged then self.moveLogged = true; plog.log("WASD: moving %s", tostring(st.name)) end
  end
  self.moving = active
  if not active then return end
  local mul = shift() and 0.25 or 1
  local d = dt()
  local ct = Z.CameraMgr.MainCamTrans
  local fw, rt = vec(ct.forward), vec(ct.right)
  fw.y, rt.y = 0, 0
  if V.len(fw) > 1e-4 then fw = V.scale(fw, 1 / V.len(fw)) end
  if V.len(rt) > 1e-4 then rt = V.scale(rt, 1 / V.len(rt)) end
  local step = (cfg.moveSpeed or 1.5) * mul * d
  local p = st:GetGoPos()
  -- did last frame's move stick? (the game may put the character back)
  local ex = self.moveExpect
  if ex and ex.st == st and not st.moveWarned and V.len(V.add(p, V.scale(ex.p, -1))) > 1e-3 then
    st.moveWarned = true
    plog.log("WASD: the game puts %s back each frame (%s)", tostring(st.name), tostring(st.model))
  end
  p = V.add(p, V.add(V.scale(fw, f * step), V.scale(rt, r * step)))
  p.y = p.y + u * step
  st:SetGoPos(p)
  self.moveExpect = {st = st, p = st:GetGoPos() or p}
  if t ~= 0 then
    local rot = st:GetGoRot()
    if rot then
      st:SetGoRot(Q.mul(Q.axisAngleV({x = 0, y = 1, z = 0}, t * (cfg.turnSpeed or 90) * mul * d), rot))
    end
  end
  self.poseChanged = true
end

-- typing a file name to save to (see filePath): Enter saves, Esc cancels
function Poser:NamePromptTyping()
  local p = Poser._prompt
  local KC = keyboard.KeyCode
  local function hit(c) return c and keyboard.GetKeyDown(c) end
  if hit(KC.Escape) then Poser._prompt = nil; self:Notify("Not saved"); return end
  if hit(KC.Return) or hit(KC.KeypadEnter) then
    local name = p.text:gsub("^[%s%.]+", ""):gsub("[%s%.]+$", "")
    if name == "" then return end
    Poser._prompt = nil
    Poser._chosen = {what = p.what, path = p.dir .. "/" .. name .. p.ext}
    local ok, err = pcall(p.again)
    Poser._chosen = nil
    if not ok then plog.log("save failed: %s", tostring(err)); self:Notify("Save failed, see " .. plog.where) end
    return
  end
  for ch in self:TypedText():gmatch(".") do
    if ch == "\b" then p.text = p.text:sub(1, -2)
    elseif ch:match("[%w _%-%.%(%)]") and #p.text < 60 then p.text = p.text .. ch end
  end
end
function Poser:NamePromptLine()
  local p = Poser._prompt
  local name = p.text:gsub("^[%s%.]+", ""):gsub("[%s%.]+$", "")
  if p.checked ~= name then
    p.checked = name
    local f = name ~= "" and io.open(p.dir .. "/" .. name .. p.ext, "rb")
    p.exists = f and true or false
    if f then f:close() end
  end
  return string.format("<color=#ffd54a>Save %s as: %s_%s</color>  <color=#a8a8a8>Enter save, Esc cancel, in %s</color>",
    p.what, p.text, p.ext, p.dir) .. (p.exists and "  <color=#ff8a5a>(replaces that file)</color>" or "")
end

function Poser:HandleInput()
  local st = self.current
  if Poser._prompt then
    -- typing a file name: the letters aren't shortcuts
    self:NamePromptTyping()
    self:HandleMouse()
    return
  end
  if self.actPick and not (self.showTimeline and self.showTracks) then self.actPick = nil end
  if self.actPick then
    -- typing a search: the letters aren't shortcuts
    self:ActionTyping()
    self:HandleMouse()
    return
  end
  if self.charTyping and not (self.showFurniture and self.furnMode == "chars") then self.charTyping = nil end
  if self.charTyping then
    -- typing an NPC / monster search: the letters aren't shortcuts
    self:CharTyping()
    self:HandleMouse()
    return
  end
  if self:UiTyping() then
    -- typing in a game chat/input box: never fire keyboard shortcuts
    self.moving = false
    self.rotating = false
    self:HandleMouse()
    return
  end
  local alt = held(KeyCode.LeftAlt) or held(KeyCode.RightAlt)
  if not alt and not ctrl() then
    if down(K.nextBone) then self:StepCycle(1) end
    if down(K.prevBone) then self:StepCycle(-1) end
    if down(K.parentBone) then self:SelectParent() end
    if down(K.childBone) then self:SelectChild() end
    if down(K.siblingBone) then self:SelectSibling() end
    if down(K.toggleSpace) then self.space = (self.space == "local") and "world" or "local"; self:Notify("Axes: " .. (self.space == "local" and "BONE" or "WORLD")) end
    if down(K.toggleHelp) then self.showHelp = not self.showHelp end
    if down(K.toggleMarkers) then self.showMarkers = not self.showMarkers; self:Notify("Joint markers " .. (self.showMarkers and "shown" or "hidden")) end
    if down(K.toggleIK) then self.useIK = not self.useIK; self:Notify("Hand/foot IK " .. (self.useIK and "on" or "off")) end
    if down(K.save) then self:SavePose() end
    if down(K.load) then self:LoadPose() end
  end
  -- Letter shortcuts use Alt+<Key> so they NEVER conflict with BPSR's in-game H/B/M/C/G/V/T/N/Y/P/K binds
  if alt and not ctrl() then
    if down(K.toggleWeapon) then self:ToggleWeapon() end
    if down(K.toggleGizmo) then self.showGizmo = not self.showGizmo; self:Notify("Gizmo rings " .. (self.showGizmo and "shown" or "hidden")) end
    if down(K.toggleFx) then self:ToggleFx() end
    if down(K.toggleFurniture) then self:ToggleFurniture() end
    if down(K.toggleTimeline) then self.showTimeline = not self.showTimeline end
    if K.togglePoses and down(K.togglePoses) then self:TogglePoseLib() end
    if K.toggleChars and down(K.toggleChars) then self:ToggleChars() end
  end
  self:HandleMouse()
  self:HandleLightKeys()

  if ctrl() and not alt and down(K.undo) then self:UndoAny(shift()) end
  if ctrl() and not alt and K.duplicate and down(K.duplicate) then self:Duplicate() end
  if not (st and st.ready) then return end
  if self:FreeCamMoves() then self.moving = false else self:MoveKeys(st) end
  local i = self.selected

  if not alt and down(K.resetBone) and not ctrl() and self.object and self.object.isFace then
    st:PushUndo()
    self.object:Reset()
    self:Notify(self.object.name .. " reset")
  elseif not alt and down(K.resetBone) and (i or ctrl()) then
    st:PushUndo()
    if ctrl() then st:ResetAll(); self:Notify("Pose reset") else st:ResetBone(i) end
    self.poseChanged = true
  end
  if not i then self.rotating = false; return end  -- the rest works on the selected bone
  if not alt and not ctrl() and down(K.mirror) then
    st:PushUndo()
    self.poseChanged = true
    if st:MirrorFrom(i) then self:Notify("Mirrored " .. bones[i].name .. " to the other side")
    else self:Notify("Select a left/right bone to mirror") end
  end

  -- Alt + I/K/J/L/U/O keyboard rotation (Alt prevents opening in-game I/J/K/L/U/O menus)
  local ax, ay, az = 0, 0, 0
  if alt then
    if held(K.rotXPos) then ax = ax + 1 end
    if held(K.rotXNeg) then ax = ax - 1 end
    if held(K.rotYPos) then ay = ay + 1 end
    if held(K.rotYNeg) then ay = ay - 1 end
    if held(K.rotZPos) then az = az + 1 end
    if held(K.rotZNeg) then az = az - 1 end
  end
  local active = ax ~= 0 or ay ~= 0 or az ~= 0
  if active and not self.rotating then st:PushUndo() end  -- one undo step per key press
  self.rotating = active
  if not active then return end
  self.poseEdit = i

  local mul = 1
  if shift() then mul = mul * 0.25 end
  if ctrl() then mul = mul * 4 end
  local deg = (cfg.rotateSpeed or 60) * mul * dt()
  if i == ROOT and st:GetGoRot() then
    local rot = st:GetGoRot()
    local function turn(axis, a)
      if a == 0 then return end
      if self.space == "local" then axis = Q.rotate(rot, axis) end
      rot = Q.mul(Q.axisAngleV(axis, a * deg), rot)
    end
    turn({x = 1, y = 0, z = 0}, ax)
    turn({x = 0, y = 1, z = 0}, ay)
    turn({x = 0, y = 0, z = 1}, az)
    st:SetGoRot(rot)
    return
  end
  if self.space == "local" then
    if ax ~= 0 then st:RotateLocal(i, 1, 0, 0, ax * deg) end
    if ay ~= 0 then st:RotateLocal(i, 0, 1, 0, ay * deg) end
    if az ~= 0 then st:RotateLocal(i, 0, 0, 1, az * deg) end
  else
    if ax ~= 0 then st:RotateWorld(i, {x = 1, y = 0, z = 0}, ax * deg) end
    if ay ~= 0 then st:RotateWorld(i, {x = 0, y = 1, z = 0}, ay * deg) end
    if az ~= 0 then st:RotateWorld(i, {x = 0, y = 0, z = 1}, az * deg) end
  end
end

------------------------------------------------------------------------------
-- drawing
------------------------------------------------------------------------------

local function handOf(j)
  while j and bones[j].finger do j = bones[j].parent end
  return j
end

function Poser:MarkerVisibleFor(i, wp)
  local b = bones[i]
  local st = self.current
  if st and st.ready and st.skip[i] then return false end
  -- hide points that sit on top of their parent's point (e.g. wrist/hand)
  -- (finger joints are short: the pinky's last joint sits ~1 cm from the one
  -- before it, so for fingers only exact overlaps count)
  if b.pparent and wp[b.pparent] and V.len(V.sub(wp[i], wp[b.pparent])) < (b.finger and 0.002 or 0.012) and i ~= self.selected then return false end
  if not b.finger then return true end
  -- fingers only when something in that hand is selected
  local sel = self.selected
  if not sel then return false end
  return (bones[sel].finger and handOf(sel) == handOf(i)) or handOf(i) == sel
end

function Poser:UpdateObjectMarkers(cam, hover)
  local hud = self.hud
  local seen = {}
  for _, obj in ipairs(self:Objects()) do
    seen[obj] = true
    local m = hud.objMarkers[obj]
    if not m then
      m = hud:MakeText("O_" .. obj.name, cfg.hud.markerSize, {0, 0}, {0.5, 0.5}, 4, true)
      m.visible = true
      hud.objMarkers[obj] = m
    end
    local show = false
    if self.showMarkers then
      local ok, p = pcall(obj.GetPos, obj)
      if ok and p then
        local sp = cam:WorldToScreenPoint(Vector3.New(p.x, p.y, p.z))
        if sp.z > 0 then
          show = true
          m.sx, m.sy = sp.x, sp.y
          m.go.transform.position = Vector3.New(sp.x, sp.y, 0)
          local label = obj:MarkerLabel(obj == self.object or (self.drag and self.drag.obj == obj))
          if obj == hover and obj ~= self.object then label = "<color=#ffffff><size=30>" .. (obj.isLook and "♦" or obj.isFace and (obj.bone and "<size=18>●</size>" or "◆") or obj.isProp and "■" or obj.isParticle and "★" or "●") .. "</size></color>" end
          if m.label ~= label then
            setProp(m.text, 'UnityEngine.UI.Text', 'text', label)
            m.label = label
          end
        end
      end
    end
    if show ~= m.visible then m.go:SetActive(show); m.visible = show end
  end
  for obj, m in pairs(hud.objMarkers) do
    if not seen[obj] then
      pcall(UnityEngine.Object.Destroy, m.go)
      hud.objMarkers[obj] = nil
    end
  end
end

function Poser:UpdateButtons()
  local hud = self.hud
  for _, b in ipairs(hud.buttons or {}) do
    local show = true
    if b.id == "delLight" then show = self.object ~= nil and (self.object.isLight == true or self.object.isProp == true or self.object.isParticle == true) end
    if b.id == "wallpaper" then show = self.object ~= nil and self.object.isProp == true end
    if show ~= b.visible then b.go:SetActive(show); b.bg:SetActive(show); b.visible = show end
  end
end

function Poser:UpdateMarkers()
  local hud = self.hud
  if not (hud and hud.ok) then return end
  local st = self.current
  local cam = Z.CameraMgr.MainCamera
  local wp
  if self.showMarkers and st and st.ready then
    local _
    _, wp = st:FK()
  elseif self.showMarkers and self.dormantKey then
    wp = self:LiveBonePositions(self.dormantKey)
  end
  local parent = self.selected and bones[self.selected].pparent
  local dragging = self.drag and self.drag.bone
  local mp = mouse.GetMousePosition()
  local hover = (not self.drag) and self:MarkerAtMouse(mp)
  local objHover = (not self.drag) and self:ObjectAtMouse(mp)
  self.markerHover = hover or objHover or nil
  self:UpdateObjectMarkers(cam, objHover)
  self:UpdateButtons()
  self:UpdateLightPanel(mp)
  self:UpdateBonePanel(mp)
  self:UpdateFacePanel(mp)
  self:UpdateFxPanel(mp)
  self:UpdateFurniturePanel(mp)
  self:UpdateTimelinePanel(mp)
  self:UpdateCurvePanel(mp)
  self:UpdateGraphPanel(mp)
  self:UpdateTracksPanel(mp)
  self:UpdateActionPanel(mp)
  for i, m in pairs(hud.markers) do
    local show = false
    if wp and wp[i] and self:MarkerVisibleFor(i, wp) then
      local p = wp[i]
      local sp = cam:WorldToScreenPoint(Vector3.New(p.x, p.y, p.z))
      if sp.z > 0 then
        show = true
        m.sx, m.sy = sp.x, sp.y
        m.go.transform.position = Vector3.New(sp.x, sp.y, 0)
        local label
        if i == dragging then label = "<color=#ff9a3c><size=34>●</size></color>"
        elseif i == self.selected then label = "<color=#ffd54a><size=30>●</size></color>"
        elseif i == hover then label = "<color=#ffffff><size=28>●</size></color>"
        elseif i == parent then label = "<color=#6ad1ff>●</color>"
        elseif i == ROOT then label = "<color=#ff8ad8><size=26>●</size></color>"
        elseif st and st.pins and st.pins[i] then label = "<color=#ff5a5a><size=24>■</size></color>"
        elseif ikChains[i] and self.useIK then label = "<color=#9be29b>●</color>"
        elseif bones[i].finger then label = "<color=#ffffffaa><size=14>●</size></color>"
        else label = "<color=#ffffffcc>●</color>" end
        if m.label ~= label then
          setProp(m.text, 'UnityEngine.UI.Text', 'text', label)
          m.label = label
        end
      end
    end
    if show ~= m.visible then m.go:SetActive(show); m.visible = show end
  end
  self:UpdateBoneLines()
end

-- a line from each visible point to its nearest visible parent point
function Poser:UpdateBoneLines()
  local hud = self.hud
  if not hud.boneLines then return end
  local on = cfg.hud.boneLines ~= false
  local sel = self.selected
  for i, m in pairs(hud.markers) do
    local p
    if on and m.visible and i ~= ROOT then
      p = bones[i].pparent
      while p and not (hud.markers[p] and hud.markers[p].visible) do p = bones[p].pparent end
      if p == ROOT then p = nil end
    end
    local seg = hud.boneLines[i]
    if p and not seg then
      seg = hud:MakeSegment("L_" .. bones[i].name, bones[i].finger and 1.5 or (cfg.hud.boneLineWidth or 2), hud.lineRoot)
      hud.boneLines[i] = seg
    end
    if seg then
      if p then
        local pm = hud.markers[p]
        placeSegment(seg, {x = pm.sx, y = pm.sy}, {x = m.sx, y = m.sy})
        local col = (i == sel or p == sel) and "sel" or "off"
        if seg.col ~= col then
          seg.col = col
          setColor(seg.img, col == "sel" and {1, 0.84, 0.29, 0.9} or {1, 1, 1, 0.45})
        end
      end
      showSegment(seg, p ~= nil)
    end
  end
end

local function fmt(n) return string.format("%6.1f", n) end

local dragNames = {
  aim = "moving joint", ik = "IK limb", pole = "swinging knee/elbow", move = "moving", objmove = "moving", panel = "adjusting light", fxpanel = "adjusting effects", tlscrub = "scrubbing", bonewin = "moving the bones window", facewin = "moving the face window", faceslider = "posing the face", bonerot = "rotating", tlkey = "moving a camera key", grvalue = "changing a key's value", grtime = "moving a key", grtan = "shaping a curve", cvhandle = "editing a curve", rotate = "rotating", twist = "twisting",
  ring = "rotating (ring)", arrow = "moving (arrow)",
}

function Poser:UpdateHud()
  local hud = self.hud
  if not (hud and hud.ok) then return end
  local st = self.current
  local i = self.selected
  local b = i and bones[i]
  local lines = {}
  local function add(s) table.insert(lines, s) end

  add("<b><size=20>POSER</size></b>   " .. (st and ("<color=#9be29b>" .. tostring(st.name) .. "</color>") or "<color=#ff8080>no character</color>"))
  if st and not st.ready then add("<color=#ffb060>loading skeleton…</color>") end
  if not st and self.dormantKey then add("<color=#ffb060>pose reset by the action: click a point to pose again</color>") end
  add(string.format("Rings/keys on <b>%s</b> axes   Hand/foot IK <b>%s</b>%s",
    self.space == "local" and "BONE" or "WORLD", self.useIK and "ON" or "OFF",
    self.drag and ("   <color=#ff9a3c>" .. dragNames[self.drag.kind] .. "</color>") or ""))
  add("")
  local obj = self.object
  if obj then
    add("Selected  <color=#ffd54a><b>" .. obj.name .. "</b></color>   " .. obj:Describe())
    if obj.isLight then
      add(string.format("%s/%s brightness (Shift range%s)   Alt+%s point/spot   Alt+%s colour   %s delete",
        keyLabel("lightBrighter"), keyLabel("lightDimmer"), obj.kind == "spot" and ", Ctrl cone" or "",
        keyLabel("lightType"), keyLabel("lightColor"), keyLabel("deleteLight")))
    end
  elseif not b then
    add("<color=#bbbbbb>Nothing selected: click a point</color>")
  else
    local parentName = b.pparent and bones[b.pparent].name or "-"
    add("Bone  <color=#ffd54a><b>" .. b.name .. "</b></color>   <color=#6ad1ff>↑ " .. parentName .. "</color>")
  end
  if b and st and st.ready then
    local delta = Q.euler(Q.mul(Q.conj(st.orig[i]), st.rot[i]))
    add("Change  X" .. fmt(delta.x) .. "   Y" .. fmt(delta.y) .. "   Z" .. fmt(delta.z))
    if st.pos[i] and st.origPos[i] then
      local p, o = st.pos[i], st.origPos[i]
      add(string.format("Offset  %.3f  %.3f  %.3f", p.x - o.x, p.y - o.y, p.z - o.z))
    end
  end
  add("")
  if self.showHelp == nil then self.showHelp = cfg.hud ~= nil and cfg.hud.help == true end
  if not self.showHelp then
    add(string.format("<color=#9a9a9a><size=14>%s help</size></color>", keyLabel("toggleHelp")))
  else
  add("<color=#bbbbbb><size=14>" .. table.concat({
    string.format("%s hide this help   Alt+%s hide/show weapon   Alt+%s poses   Alt+%s spawn", keyLabel("toggleHelp"), keyLabel("toggleWeapon"), keyLabel("togglePoses"), keyLabel("toggleChars")),
    "<b>Mouse</b>: drag a point to move that joint",
    "   <color=#9be29b>green</color> hand/foot points move the whole arm/leg   hip / root (feet) points move the body",
    "   Ctrl+drag rotate bone   Shift+drag twist bone",
    "   click empty space: deselect   click another character: pose them",
    "<b>Rings</b>: drag <color=#ff5555>X</color> <color=#66e566>Y</color> <color=#5a9aff>Z</color> or white (view) ring to rotate   Ctrl snap 15°   Shift fine",
    "<b>Arrows</b> (root, hips, hands/feet): drag to move along an axis   Ctrl snap   Shift fine",
    string.format("%s %s bone   %s parent   %s child   %s sibling",
      keyLabel("prevBone"), keyLabel("nextBone"), keyLabel("parentBone"), keyLabel("childBone"), keyLabel("siblingBone")),
    string.format("Alt+%s/%s %s/%s %s/%s rotate (Shift fine, Ctrl fast)   %s bone/world axes",
      keyLabel("rotXPos"), keyLabel("rotXNeg"), keyLabel("rotYNeg"), keyLabel("rotYPos"), keyLabel("rotZNeg"), keyLabel("rotZPos"), keyLabel("toggleSpace")),
    string.format("%s reset bone   Ctrl+%s reset all   Ctrl+%s undo (pose and timeline, Ctrl+Shift redo)   %s mirror limb   Ctrl+%s copy a spawned character",
      keyLabel("resetBone"), keyLabel("resetBone"), keyLabel("undo"), keyLabel("mirror"), keyLabel("duplicate")),
    string.format("%s%s%s%s move character   %s/%s down/up   %s/%s turn   Alt+click teleport   ` FreeCam",
      keyLabel("moveForward"), keyLabel("moveLeft"), keyLabel("moveBack"), keyLabel("moveRight"),
      keyLabel("moveDown"), keyLabel("moveUp"), keyLabel("turnLeft"), keyLabel("turnRight")),
    string.format("%s IK on/off   %s hide points   Alt+%s hide rings   %s save   %s load",
      keyLabel("toggleIK"), keyLabel("toggleMarkers"), keyLabel("toggleGizmo"), keyLabel("save"), keyLabel("load")),
    string.format("Alt+%s or + Light button: new light (drag its point / arrows)   <color=#7af0ff>♦</color> head/eyes look target",
      keyLabel("addLight")),
    string.format("Alt+%s or Effects button: game GI / reflections / AO / character light", keyLabel("toggleFx")),
    string.format("Alt+%s or Furniture button: place homestead furniture (local only)   %s deletes selected piece",
      keyLabel("toggleFurniture"), keyLabel("deleteLight")),
    "+ Particles button: bubbles, butterflies, fireworks... (drag <color=#ff9ae0>★</color> to move; sliders for size, speed, amount)",
    string.format("%s record your character (also outside photo mode)   Alt+%s or Timeline button: playback + camera dolly",
      keyLabel("record"), keyLabel("toggleTimeline")),
    "Bones button: pick a bone from a list, X/Y/Z sliders (Ctrl snaps 15°); drag its title bar to move it",
    "IK on: drag a knee/elbow to swing it (the foot/hand stays); Pin button holds the selected hand/foot in place (red square)",
    "Animate by posing: timeline Key pose keys the pose at the playhead (Auto key: every change); < Key / Key > step through keys",
    "Face button: expression sliders that mix (Learn once per face type), face bones on the Bones tab; keys include the held face",
    "Tracks: Interp sets a key's curve (Auto/Ease/Linear/Step); + Layer keys fixes over clips (Additive/Override, weight); Blend crossfades clips",
    "Tracks panel, last row: Load WAV - an audio track that plays along with the timeline (Start here moves it)",
    "Graph button (timeline): Camera / Bone / Speed over the whole timeline - drag a key's square up/down (Shift fine, Ctrl snaps), its line sideways to retime, right-click to delete; elsewhere scrubs",
    "Graph, bone keys: click a square for its tangent handles - drag one to shape the curve (Shift: just that side); Interp resets them",
    string.format("%s hide poser   Shift+%s release character", keyLabel("toggle"), keyLabel("toggle")),
  }, "\n") .. "</size></color>")
  end
  if self.lastMessage and now() - self.lastMessageTime < 3 and not Poser._prompt then
    add("")
    add("<color=#ffd54a>" .. self.lastMessage .. "</color>")
  end
  if Poser._prompt then add(""); add(self:NamePromptLine()) end
  local text = table.concat(lines, "\n")
  if text ~= self.lastHudText then
    hud:SetText(text)
    self.lastHudText = text
  end
end

------------------------------------------------------------------------------
-- main loop
------------------------------------------------------------------------------

-- the free camera's WASD mode (BackQuote) is on: WASD/Q/E fly the camera,
-- so the poser leaves the character alone
function Poser:FreeCamMoves()
  local fc = freeCam()
  return (fc and fc.active and fc.usePlayerMovementInput) and true or false
end

-- poser hidden (F6): WASD still moves the posed character. The game's own
-- walking stays blocked while a character is posed; the character mover
-- (head icon) and the free camera's WASD mode take over when they're on.
function Poser:HiddenMove()
  local st = self.current
  local pcm = playerCustomMove
  local moverOn = pcm and pcm.inputBlockHelper and pcm.inputBlockHelper.blocked
  local fcMove = self:FreeCamMoves()
  local want = (st and st.ready and not self.combat and not moverOn and not fcMove) and true or false
  if want ~= (self.movementBlocked == true) then self:SetMovementBlocked(want) end
  if want then
    self:MoveKeys(st)
    if mouse.GetMouseButtonDown(0) then self:AltTeleport(st) end
  else
    self.moving = false
  end
end

function Poser:Update()
  self.frame = (self.frame or 0) + 1
  self:CheckCameraAfterDraw()

  -- recording works anywhere (guarded against Alt+F9 MMD camera & typing)
  local altHeld = held(KeyCode.LeftAlt) or held(KeyCode.RightAlt)
  if down(K.record) and not altHeld and not ctrl() and not self:UiTyping() then
    if self.bake then self:FinishActionBake("stopped") else self:ToggleRecording() end
  end
  self:TickActionBake()
  self:TickRecorder()

  if not cameraView() then
    if down(K.toggle) and not altHeld and not ctrl() and not self:UiTyping() then
      plog.log("toggle pressed outside photo mode")
      plog.tip("Poser works in photo mode")
    end
    if next(self.states) ~= nil or self.hud then self:Shutdown() end
    return
  end

  if down(K.toggle) and not altHeld and not ctrl() and not self:UiTyping() then
    plog.log("toggle pressed (enabled=%s, shift=%s)", tostring(self.enabled), tostring(shift()))
    if shift() then
      self:ReleaseCurrent()
    elseif self.enabled then
      self:Disable()
    else
      self:Enable()
    end
  end

  self:GuardGamePanels()
  self:CheckCombatTab()
  self:SyncTarget()

  if self.enabled then
    if not self.combat then
      local want = not self:FreeCamMoves()
      if want ~= (self.movementBlocked == true) then self:SetMovementBlocked(want) end
    end
    self:HandleInput()
    self:EnforcePins()
    self:TickAutoKey()
  else
    self:HiddenMove()
  end

  self:TickTimeline()
  self:TickAudio()
  self:TickFace()
  self:TickExtra()
  self:TickBoneTest()
  self:TickChars()
  if self.env then self.env:Tick() end
  for _, take in ipairs(self.takes or {}) do
    local fx = take.fx
    if fx and fx:Loading() then
      local ok, err = pcall(fx.TickLoad, fx, now())
      if not ok then plog.log("effects loading: %s", tostring(err)); fx.toLoad = nil end
      break  -- one take at a time
    end
  end
  -- outside photo mode the override only lasts while the timeline is in use
  if self.posOverride and not cameraView() and not (self.showTimeline or (self.tl and self.tl.playing)) then
    self:SetPositionOverride(false)
  end
  for _, p in ipairs(self.particles or {}) do
    local ok, err = pcall(p.Tick, p, now())
    if not ok and not self.partWarned then self.partWarned = true; plog.log("particles: %s: %s", p.item.path, tostring(err)) end
  end
  for _, pr in ipairs(self.props or {}) do
    if pr.pendingWallpaper then pr:ApplyPendingWallpaper() end
    if pr.Tick then pcall(pr.Tick, pr, now()) end
  end
  do
    local ok, err = pcall(PoserLight.TickLamps, self.lights, now())
    if not ok and not self.lampWarned then self.lampWarned = true; plog.log("lamp lights: %s", tostring(err)) end
  end

  if self.scenePoses then self:TickScenePoses() end
  for _, st in pairs(self.states) do
    if not st.ready then st:TryCapture() end
    st:Apply()
    if st.ready and self.dupPose and self.dupPose[st.key] then self:PutDuplicatePose(st) end
    if st.generic and st.ready and not st.genericOn then
      -- its own bones are all there is to pose: extra bones on
      st.genericOn = true
      if self.extraOn ~= true then self:SetExtraOn(true) end
      self:ExtraFor(st, true)
    end
  end

  -- a woken character is captured: start the drag the click asked for
  local pd = self.pendingDrag
  if pd and self.current and self.current.key == pd.key and self.current.ready then
    self.pendingDrag = nil
    if self.enabled and mouse.GetMouseButton(0) and not self.drag then
      self:BeginDrag(pd.bone, mouse.GetMousePosition())
    end
  end

  -- The overlay is normally drawn in LateUpdate, after the game has moved the
  -- camera for this frame; drawing it here would use last frame's camera and
  -- the points would trail the view while it turns. Fallback if LateUpdate
  -- isn't running.
  local lateAlive = self.lateFrame and self.frame - self.lateFrame <= 2
  if cfg.overlayPhase == "update" or not lateAlive then self:Draw() end
end

-- gizmo, joint points and panel
function Poser:Draw()
  if not self.enabled or not cameraView() then return end
  self:UpdateGizmo()
  self:UpdateMarkers()
  self:UpdateHud()
  if self.hud and self.hud.WatchFont then pcall(self.hud.WatchFont, self.hud) end
  local t = Z.CameraMgr.MainCamTrans
  self.drawCam = {pos = vec(t.position), fwd = vec(t.forward)}
end

function Poser:LateUpdate()
  if not self.lateFrame then plog.log("overlay drawn in LateUpdate") end
  self.lateFrame = self.frame or 0
  if cfg.overlayPhase ~= "update" then self:Draw() end
end

-- Diagnostic: if the camera keeps changing between our draw and the next
-- frame's Update, something moves it after we drew (the overlay is a frame behind).
function Poser:CheckCameraAfterDraw()
  local d = self.drawCam
  self.drawCam = nil
  if not d or self.cameraWarned then return end
  local ok, t = pcall(function() return Z.CameraMgr.MainCamTrans end)
  if not ok or not t then return end
  local moved = V.len(V.sub(vec(t.position), d.pos)) > 1e-4 or V.dot(vec(t.forward), d.fwd) < 0.999999
  if moved then
    self.cameraLate = (self.cameraLate or 0) + 1
    if self.cameraLate >= 60 then
      self.cameraWarned = true
      plog.log("camera moves after the overlay is drawn (phase=%s); the points may trail the view by a frame",
        self.lateFrame and "late" or "update")
    end
  end
end

local firstTick = true
local function safeCall(fn)
  local ok, err = xpcall(fn, debug.traceback, Poser)
  if not ok then
    Poser.errors = (Poser.errors or 0) + 1
    -- log the first few in full, then every 100th to avoid flooding
    if Poser.errors <= 5 or Poser.errors % 100 == 0 then
      plog.log("error #%d:\n%s", Poser.errors, tostring(err))
    end
    if Poser.errors == 1 then plog.tip("Poser error, see " .. plog.where) end
    pcall(Poser.EndDrag, Poser)
    if Poser.errors > 20 then
      plog.log("too many errors, poser stopped (press F4 to reload)")
      plog.tip("Poser stopped after errors, see " .. plog.where)
      pcall(Poser.Shutdown, Poser)
      UpdateBeat:RemoveListener(Poser.handle)
      if Poser.lateHandle then LateUpdateBeat:RemoveListener(Poser.lateHandle) end
    end
  end
end

local function safeUpdate()
  if firstTick then
    firstTick = false
    plog.log("update loop running")
  end
  if not Poser.enabled and next(Poser.states) == nil then
    if not (K.toggle and keyboard.GetKeyDown(K.toggle)) then return end
  end
  safeCall(Poser.Update)
end
local function safeLateUpdate()
  if not Poser.enabled and next(Poser.states) == nil then return end
  safeCall(Poser.LateUpdate)
end

-- Emote hooks. Picking an emote (expression VM, or the mod's play helper for
-- other members) and dragging the action slider (both slider UIs) reset the
-- pose of that character. The slider hooks only count while the left button
-- is held, so the UI refreshing itself doesn't reset anything.
local restoreHooks = {}
local function hook(tbl, name, make)
  if type(tbl) ~= "table" or type(tbl[name]) ~= "function" then
    plog.log("emote hook: %s not found", name)
    return
  end
  local orig = tbl[name]
  tbl[name] = make(orig)
  table.insert(restoreHooks, function() tbl[name] = orig end)
end
-- The game calls body animations "actions" and facial expressions "emotes"
-- (E.ExpressionType: Action = 1, Emote = 2). An emote only changes the face,
-- so it leaves a custom body pose alone.
local EMOTE_TYPE = 2
local function faceOnly(exprType)
  local emote = EMOTE_TYPE
  pcall(function() emote = E.ExpressionType.Emote or EMOTE_TYPE end)
  return exprType ~= nil and exprType == emote
end
local function currentExpressionType()
  local ok, t = pcall(function() return Z.DataMgr.Get("expression_data"):GetLogicExpressionType() end)
  return ok and t or nil
end

local function onAnim(model, replay, why)
  if Poser.enabled or next(Poser.states) ~= nil then
    local ok, err = pcall(Poser.OnAnimChange, Poser, model, replay, why)
    if not ok then plog.log("emote hook: %s", tostring(err)) end
  end
end

pcall(function()
  local evm = Z.VMMgr.GetVM("expression")
  hook(evm, "PlayAction", function(orig)
    return function(...) onAnim(nil, false, "action"); return orig(...) end  -- body actions only
  end)
  hook(evm, "ExpressionSinglePlay", function(orig)
    return function(modelData, ...)
      -- the picker sets the expression type just before playing
      if not faceOnly(currentExpressionType()) then
        local model
        pcall(function() model = modelData and modelData.ZModel or nil end)
        onAnim(model, false, "action")
      end
      return orig(modelData, ...)
    end
  end)
end)
pcall(function()
  local playHelper = require 'ext.camera.play_helper'
  hook(playHelper, "PlayModelAction", function(orig)
    return function(memberData, emoteCfg, ...)
      local model = memberData and memberData.baseData and memberData.baseData.model
      local exprType = type(emoteCfg) == "table" and emoteCfg.Type or nil
      if model ~= nil and not faceOnly(exprType) then onAnim(model, false, "action") end
      return orig(memberData, emoteCfg, ...)
    end
  end)
end)
local function sliderHook(className, getModel)
  local ok, cls = pcall(require, className)
  if not ok then plog.log("emote hook: can't load %s", className); return end
  hook(cls, "freezeFrameCtrl", function(orig)
    return function(self, timePer, ...)
      if timePer ~= nil and timePer >= 0 and mouse.GetMouseButton(0) then
        local mok, model = pcall(getModel, self)
        onAnim(mok and model or nil, true, "action slider")
      end
      return orig(self, timePer, ...)
    end
  end)
end
sliderHook("ui.component.camerasys.camerasys_team_edit_tpl", function(self)
  local d = self.data_
  if d and d.baseData and not d.baseData.isSelf then return d.baseData.model end
  return nil
end)
sliderHook("ui.view.camera_action_slider_view", function(self)
  if self.viewData and self.viewData.ZModel then return self.viewData.ZModel end
  local m = self.memberData_
  if m and m.baseData and not m.baseData.isSelf then return m.baseData.model end
  return nil
end)

-- timeline undo: every way the timeline gets edited takes a snapshot first
-- (kept only if something changed; a drag started there is one step)
function Poser.InstallUndoWraps()
  local names = {}
  for _, list in ipairs({TRK.LINE1, TRK.LINE2, TRK.LINE3, TRK.AUDIO, TL_BUTTONS}) do
    for _, b in ipairs(list) do if b[1] ~= "" then names[b[1]] = b[2] end end
  end
  names["track"], names["head:track"] = "+ Track", "+ Track"
  local function wrap(method, label)
    local f = Poser[method]
    Poser[method] = function(self, ...)
      local a1 = ...
      local what = label or (type(a1) == "string" and (names[a1] or a1)) or nil
      if method == "TrackAction" then what = names[select(2, ...)] or select(2, ...) end
      self:TlBegin(what)
      local ok, r1, r2, r3 = pcall(f, self, ...)
      self:TlEnd()
      if not ok then error(r1, 0) end
      return r1, r2, r3
    end
  end
  wrap("TrackAction"); wrap("TracksHeader"); wrap("TimelineButton"); wrap("AudioAction")
  wrap("CvClick", "camera curve"); wrap("GraphClick", "graph"); wrap("TlClick", "timeline"); wrap("GraphDeleteKey", "delete key"); wrap("KeyPose", "key pose")
  wrap("FxClick", "weather keys"); wrap("FinishActionBake", "action"); wrap("FinishTake", "recording")
end
Poser.InstallUndoWraps()

-- keep the free camera from turning while the mouse is on a point or the gizmo
local freeCamOk, freeCam = pcall(require, 'ext.camera.free_camera')
local function poserWantsMouse()
  return Poser.enabled and (Poser.drag ~= nil or Poser.gizmoHover ~= nil or Poser.markerHover ~= nil or Poser.panelHover ~= nil)
end
if freeCamOk and freeCam.AddMouseBlocker then freeCam:AddMouseBlocker(poserWantsMouse) end
-- and from flying with WASD/Q/E while those keys move the posed character
function Poser.OwnsMoveKeys()
  local st = Poser.current
  if not (Poser.movementBlocked and st and st.ready) or ctrl() then return false end
  if freeCam.active and freeCam.usePlayerMovementInput then return false end
  for _, n in ipairs({"moveForward", "moveBack", "moveLeft", "moveRight", "moveUp", "moveDown"}) do
    if K[n] and held(K[n]) then return true end
  end
  return false
end
if freeCamOk and freeCam.AddKeyBlocker then freeCam:AddKeyBlocker(Poser.OwnsMoveKeys) end

Poser.handle = UpdateBeat:CreateListener(safeUpdate, nil)
UpdateBeat:AddListener(Poser.handle)
if LateUpdateBeat ~= nil then
  Poser.lateHandle = LateUpdateBeat:CreateListener(safeLateUpdate, nil)
  LateUpdateBeat:AddListener(Poser.lateHandle)
end

unload.AddUnloadHook(function()
  UpdateBeat:RemoveListener(Poser.handle)
  if Poser.lateHandle then LateUpdateBeat:RemoveListener(Poser.lateHandle) end
  if freeCamOk and freeCam.RemoveMouseBlocker then freeCam:RemoveMouseBlocker(poserWantsMouse) end
  if freeCamOk and freeCam.RemoveKeyBlocker then freeCam:RemoveKeyBlocker(Poser.OwnsMoveKeys) end
  for _, undo in ipairs(restoreHooks) do pcall(undo) end
  pcall(Poser.Shutdown, Poser)
end)

return Poser
