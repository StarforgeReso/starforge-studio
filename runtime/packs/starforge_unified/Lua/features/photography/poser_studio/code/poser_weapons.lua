-- Held weapons follow the pose.
--
-- The game hangs a weapon model on a mount point of the character's skeleton
-- (ap_r_weapon01_point under R_Hand_J when drawn, ep_buff01_point / dp_*_back
-- when stowed...) and places it from the animated skeleton, so a posed hand
-- leaves the weapon behind. While a character is posed, its weapon models are
-- unhooked and placed every frame from the posed bones:
--   live      mount point = posed parent bone x the offset the mount had from
--             that bone when posing started; weapon = mount x the weapon's own
--             offset on that mount. The mount is the one the game wants now
--             (drawn: hand, stowed: back), checked a few times a second.
--   replay    recordings store, per frame and weapon, the bone it hung from,
--             where it was relative to that bone and whether it was shown; the
--             weapon is put there (and shown or hidden) from the replayed bones.
-- Releasing the pose hooks the weapons back on and restores their visibility.
--
-- Everything that touches the game goes through `io` (offline-testable):
--   io.weapons(char)            -> list of {model, main = bool}
--   io.target(char, main)       -> mount the game wants for that weapon now, or nil
--   io.parent(model)            -> mount data the weapon has: {uuid, name, pos, rot (euler deg), scale, raw}
--   io.detach(model, pd)        -> unhook it
--   io.restore(model, pd)       -> hook it on with that mount data
--   io.mount(char, name)        -> world {pos, rot} of a mount point, or nil
--   io.place(model, pos, rot)   -> put the weapon there (world)
--   io.shown(model)             -> is it visible (nil: unknown)
--   io.setShown(model, bool)
--   io.log(fmt, ...)

local M = {}

-- skeleton parent of the mount points (from the rig's bone paths)
M.MOUNT_PARENT = {
  ap_r_weapon01_point = "R_Hand_J", ap_r_weapon02_point = "R_Hand_J", ap_m_weapon01_point = "R_Hand_J",
  ep_r_effect01_point = "R_Hand_J",
  ap_l_weapon01_point = "L_Hand_J", ap_l_weapon02_point = "L_Hand_J", ep_l_effect01_point = "L_Hand_J",
  ap_r_shield01_point = "R_ForeArm_J", ap_l_shield01_point = "L_ForeArm_J",
}
-- mount points on the body (stowed weapons): parented to the nearest of these
M.BODY_BONES = {"Spine3_J", "Spine2_J", "Spine1_J", "Hip_J", "Neck_J", "Head_J"}
M.BODY_MOUNTS = {
  "ep_buff01_point", "dp_r_back01_point", "dp_l_back01_point", "dp_m_back01_point", "dp_chest_mount01_point",
}

-- quaternion helpers ({x,y,z,w})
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
local function add(a, b) return {x = a.x + b.x, y = a.y + b.y, z = a.z + b.z} end
local function sub(a, b) return {x = a.x - b.x, y = a.y - b.y, z = a.z - b.z} end

-- Unity Quaternion.Euler (degrees): Z, then X, then Y
function M.euler(e)
  local function axis(x, y, z, deg)
    local h = math.rad(deg) / 2
    local s = math.sin(h)
    return {x = x * s, y = y * s, z = z * s, w = math.cos(h)}
  end
  return qnorm(qmul(qmul(axis(0, 1, 0, e.y or 0), axis(1, 0, 0, e.x or 0)), axis(0, 0, 1, e.z or 0)))
end

-- b expressed in a's frame / composed back
local function relative(a, b)
  local ic = qconj(a.rot)
  return {pos = qrot(ic, sub(b.pos, a.pos)), rot = qnorm(qmul(ic, b.rot))}
end
local function compose(a, rel)
  return {pos = add(a.pos, qrot(a.rot, rel.pos)), rot = qnorm(qmul(a.rot, rel.rot))}
end
M.relative, M.compose = relative, compose

local function localOf(pd)
  return {pos = pd.pos or {x = 0, y = 0, z = 0}, rot = M.euler(pd.rot or {})}
end

-- bone a mount point hangs from: known, or the nearest body bone
local function mountBone(name, pos, world)
  if M.MOUNT_PARENT[name] then return M.MOUNT_PARENT[name] end
  local best, bd
  for _, b in ipairs(M.BODY_BONES) do
    local w = world(b)
    if w then
      local d = sub(w.pos, pos)
      d = d.x * d.x + d.y * d.y + d.z * d.z
      if not bd or d < bd then best, bd = b, d end
    end
  end
  return best
end
M.mountBone = mountBone

local function call(io, name, ...)
  local f = io[name]
  if not f then return nil end
  local ok, a = pcall(f, ...)
  if ok then return a end
  return nil, a
end

local function slotOf(main) return main and "main" or "sub" end

-- What a character's weapons look like right now, relative to the bones they
-- hang from (for recordings). world(boneName) -> {pos, rot} of the live skeleton.
-- Returns {{slot, bone, rel = {pos, rot}, shown, mount}} or nil.
function M.Snapshot(io, char, world)
  local list = call(io, "weapons", char)
  if not list or #list == 0 then return nil end
  local out = {}
  for _, e in ipairs(list) do
    local pd = call(io, "target", char, e.main) or call(io, "parent", e.model)
    if pd and pd.name and pd.name ~= "" then
      local m = call(io, "mount", char, pd.name)
      local bone = m and mountBone(pd.name, m.pos, world)
      local b = bone and world(bone)
      if b then
        local w = compose(m, localOf(pd))
        out[#out + 1] = {slot = slotOf(e.main), mount = pd.name, bone = bone, rel = relative(b, w), shown = call(io, "shown", e.model)}
      end
    end
  end
  return #out > 0 and out or nil
end

local Follower = {}
Follower.__index = Follower

function M.New(io)
  return setmetatable({io = io, mounts = {}, held = {}}, Follower)
end

local function log(self, ...)
  if self.io.log then pcall(self.io.log, ...) end
end

-- When posing starts (the skeleton still matches the game's): remember where
-- every mount point sits relative to its bone, then take over the weapons.
-- world(boneName) -> {pos, rot} of the posed skeleton
function Follower:Capture(char, world)
  self.char = char
  self.mounts = {}
  local names = {}
  for name in pairs(M.MOUNT_PARENT) do names[#names + 1] = name end
  for _, name in ipairs(M.BODY_MOUNTS) do names[#names + 1] = name end
  local n = 0
  for _, name in ipairs(names) do
    local m = call(self.io, "mount", char, name)
    if m then
      local boneName = mountBone(name, m.pos, world)
      local b = boneName and world(boneName)
      if b then
        self.mounts[name] = {bone = boneName, rel = relative(b, m)}
        n = n + 1
      end
    end
  end
  self:Refresh()
  log(self, "weapons: %d mount points, %d weapons following the pose", n, self:Count())
  return n
end

function Follower:Count()
  local n = 0
  for _ in pairs(self.held) do n = n + 1 end
  return n
end

-- the mount data to use for a weapon: what the game wants now (drawn or
-- stowed), else what the weapon has, unless that's our own unhooked state
function Follower:Wanted(e)
  local pd = call(self.io, "target", self.char, e.main)
  if pd and pd.name and pd.name ~= "" then return pd end
  pd = call(self.io, "parent", e.model)
  if pd and pd.uuid ~= 0 and pd.name and pd.name ~= "" then return pd end
  return nil
end

-- pick up weapon models that appeared (drawn, swapped), follow mount changes
-- (drawn <-> stowed) and drop ones that went away
function Follower:Refresh()
  local list, err = call(self.io, "weapons", self.char)
  if not list then
    if err and not self.listErr then self.listErr = true; log(self, "weapons: can't list weapons: %s", tostring(err)) end
    list = {}
  end
  local seen = {}
  for _, e in ipairs(list) do
    local w = e.model
    seen[w] = true
    -- a model we hid when it dropped out of the list is in use again: show it
    -- (VFX weapons reload their model, and the list can be empty meanwhile)
    if self.hidden and self.hidden[w] then
      self.hidden[w] = nil
      call(self.io, "setShown", w, true)
      log(self, "weapons: a weapon came back, shown again")
    end
    local h = self.held[w]
    local pd = self:Wanted(e)
    if pd and not (h and h.mountName == pd.name) then
      local mount = self.mounts[pd.name]
      if mount then
        if not h then
          local _, derr = call(self.io, "detach", w, pd)
          if derr then
            log(self, "weapons: can't unhook a weapon from %s: %s", tostring(pd.name), tostring(derr))
            goto continue
          end
          self.serial = (self.serial or 0) + 1
          h = {main = e.main, slot = slotOf(e.main), since = self.serial}
          self.held[w] = h
        elseif h.mountName then
          -- the game moved it (drawn <-> stowed) and hooked it on again: hook it
          -- where the game wants, then unhook it, so the change always goes
          -- through even if the game's own attach skipped the attribute
          log(self, "weapons: weapon moved %s -> %s", tostring(h.mountName), tostring(pd.name))
          call(self.io, "restore", w, pd)
          local _, derr = call(self.io, "detach", w, pd)
          if derr then log(self, "weapons: can't unhook a weapon from %s: %s", tostring(pd.name), tostring(derr)) end
        end
        h.parent, h.mount, h.mountName, h.rel = pd, mount, pd.name, localOf(pd)
      elseif not (self.unknown and self.unknown[pd.name]) then
        self.unknown = self.unknown or {}
        self.unknown[pd.name] = true
        log(self, "weapons: weapon on unknown mount point %s, left to the game", tostring(pd.name))
      end
    end
    ::continue::
  end
  -- the game replaced or removed a weapon we hold: left alone it would stay
  -- where we last put it (a second weapon in the hand), so hide it and hook
  -- it back on for the game to clean up
  local listedSlots = {}
  for _, e in ipairs(list) do listedSlots[slotOf(e.main)] = true end
  for w, h in pairs(self.held) do
    if seen[w] then
      h.missing = nil
    elseif listedSlots[h.slot] then
      self:Drop(w, h, "the game replaced it")  -- another model took its slot
    else
      h.missing = (h.missing or 0) + 1
      -- slot empty for two checks in a row (about a second): really removed,
      -- not a model reloading (VFX weapons)
      if h.missing >= 2 then self:Drop(w, h, "the game removed it") end
    end
  end
  -- one weapon per slot: if the game added another for a slot we hold, the
  -- one it doesn't list any more was dropped above; two listed is the game's
  local bySlot = {}
  for w, h in pairs(self.held) do
    local other = bySlot[h.slot]
    if other then
      log(self, "weapons: two %s weapons held, dropping the older one", h.slot)
      local older = (other.h.since or 0) <= (h.since or 0) and other or {w = w, h = h}
      self:Drop(older.w, older.h, "duplicate")
      if older.w == w then goto next end
    end
    bySlot[h.slot] = {w = w, h = h}
    ::next::
  end
  local sig = {}
  for _, e in ipairs(list) do
    local h = self.held[e.model]
    sig[#sig + 1] = slotOf(e.main) .. "=" .. tostring(h and h.mountName or "game")
  end
  sig = table.concat(sig, ", ")
  if sig ~= self.lastSig then
    self.lastSig = sig
    log(self, "weapons: %d weapon models (%s)", #list, sig ~= "" and sig or "none")
  end
end

-- stop holding a weapon: hidden if we unhooked it, then hooked back on
function Follower:Drop(w, h, why)
  self.held[w] = nil
  self.drops = (self.drops or 0) + 1
  call(self.io, "setShown", w, false)
  self.hidden = self.hidden or {}
  self.hidden[w] = true
  local _, err = call(self.io, "restore", w, h.parent)
  if self.drops <= 5 then
    log(self, "weapons: let go of a %s weapon on %s (%s)%s", tostring(h.slot), tostring(h.mountName), why,
      err and (", can't hook it back: " .. tostring(err)) or "")
  end
end

-- force a weapon shown or hidden (replays), remembering how it was
function Follower:Show(w, h, shown)
  if shown == nil then return end
  if h.origShown == nil then
    local cur = call(self.io, "shown", w)
    if cur == nil then return end
    h.origShown = cur
  end
  if h.lastShown ~= shown then
    h.lastShown = shown
    call(self.io, "setShown", w, shown)
    self.showLogs = (self.showLogs or 0) + 1
    if self.showLogs <= 6 then log(self, "weapons: replay %s the %s weapon", shown and "shows" or "hides", tostring(h.slot)) end
  end
end

-- every frame, after the pose is written. replay: recorded weapon states of
-- this frame ({slot, bone, rel, shown}), nil for live posing
-- the game hooked a held weapon on again (stowing, drawing, a skill): unhook it
function Follower:CheckHooked()
  for w, h in pairs(self.held) do
    local pd = call(self.io, "parent", w)
    if pd and pd.uuid ~= 0 then
      local want = self:Wanted({model = w, main = h.main}) or pd
      local mount = self.mounts[want.name]
      if mount then
        h.parent, h.mount, h.mountName, h.rel = want, mount, want.name, localOf(want)
      end
      local _, err = call(self.io, "detach", w, want)
      self.rehooks = (self.rehooks or 0) + 1
      if self.rehooks <= 5 then
        log(self, "weapons: the game hooked a weapon on %s again, unhooked it%s", tostring(pd.name), err and (": " .. tostring(err)) or "")
      end
    end
  end
end

function Follower:Apply(world, replay)
  self:CheckHooked()
  local bySlot
  if replay then
    bySlot = {}
    for _, s in ipairs(replay) do bySlot[s.slot] = s end
  end
  for w, h in pairs(self.held) do
    local p
    local rs = bySlot and bySlot[h.slot]
    if rs then
      local b = world(rs.bone)
      if b then p = compose(b, rs.rel) end
      self:Show(w, h, rs.shown)
    else
      if bySlot then self:Show(w, h, false) end  -- not in the recording: hidden
      local b = h.mount and world(h.mount.bone)
      if b and not bySlot then p = compose(compose(b, h.mount.rel), h.rel) end
      if not bySlot and h.origShown ~= nil then self:Show(w, h, h.origShown) end
    end
    if p then
      local _, err = call(self.io, "place", w, p.pos, p.rot)
      if err and not h.placeErr then
        h.placeErr = true
        log(self, "weapons: can't place a weapon: %s", tostring(err))
      end
    end
  end
end

-- hook every weapon back on where the game wants it, as visible as it was
function Follower:Release()
  -- models we hid that the game still lists come back
  if self.hidden then
    local list = call(self.io, "weapons", self.char) or {}
    for _, e in ipairs(list) do
      if self.hidden[e.model] and not self.held[e.model] then call(self.io, "setShown", e.model, true) end
    end
    self.hidden = nil
  end
  for w, h in pairs(self.held) do
    if h.origShown ~= nil and h.lastShown ~= h.origShown then call(self.io, "setShown", w, h.origShown) end
    local pd = self:Wanted({model = w, main = h.main}) or h.parent
    local _, err = call(self.io, "restore", w, pd)
    if err then log(self, "weapons: can't hook a weapon back on: %s", tostring(err)) end
  end
  self.held = {}
end

return M
