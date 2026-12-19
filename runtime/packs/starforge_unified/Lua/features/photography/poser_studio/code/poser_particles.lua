-- Game particle effects placed like lights (bubbles, butterflies, fireworks...).
--
-- An effect is spawned by its path through the game's effect manager
-- (ZEffectManager.AddIndicatorEffect) under a GameObject of ours and removed
-- with RemoveEffect. Nothing is sent to the server: only this client sees it.
-- Loading takes a moment, so settings are applied in Tick once it's there.

local plog = require 'ext.camera.poser_log'

local List = require 'ext.camera.poser_fxlist'

local M = {}

------------------------------------------------------------------------------
-- catalog: a hand-picked list with readable names, then the game's whole
-- effect list (poser_fxlist.lua, ~3000 paths) by folder
------------------------------------------------------------------------------

local ENV = "effect/common_new/env/p_fx_"
local SCENE = "effect/common/changjing/p_fx_"
local HUDIE = "effect/env/common/p_fx_"
M.PICKS = {
  {name = "Bubbles", {"Bubble machine", "effect/common_new/p_fx_bubble_machine"}, {"Toy bubbles", "effect/common_new/p_fx_toy_bubble"}, {"Green bubbles", "effect/common_new/env/p_fx_toy_bubble_green"}, {"Big bubble", "effect/common_new/p_fx_toy_bubble_big_loop"}, {"Bubbles 1", ENV .. "scene_qipao_01"}, {"Bubbles 2", ENV .. "scene_qipao_02"},
    {"Bubbles 3", ENV .. "scene_qipao_03"}, {"Golden bubbles", "effect/env/dng1301/p_fx_scence_jinsepaopao"},
    {"Golden bubbles pop", "effect/env/dng1301/p_fx_scence_jinsepaopao_end"},
    {"Memory bubble", "effect/env/p_fx_jiyipaopao"}, {"Memory bubble pop", "effect/env/p_fx_jiyipaopao_broken"},
    {"Whale bubble", "effect/env/union/p_fx_env_union_whale_bubble"}},
  {name = "Butterflies & bugs", {"Butterflies pink", HUDIE .. "hudie_pink"}, {"Butterflies blue", HUDIE .. "hudie_blue"},
    {"Butterflies yellow", HUDIE .. "hudie_yellow"}, {"Butterflies white", HUDIE .. "hudie_witer"},
    {"Butterflies black", HUDIE .. "hudie_black"}, {"Insects pink", HUDIE .. "kunchong_pink"},
    {"Insects blue", HUDIE .. "kunchong_blue"}, {"Insects cyan", HUDIE .. "kunchong_cyan"},
    {"Insects yellow", HUDIE .. "kunchong_yellow"}, {"Fireflies", ENV .. "firefly"},
    {"Fireflies 2", HUDIE .. "yinghuochong_loop"}, {"Fireflies 3", SCENE .. "fld001_yinghuocong001"},
    {"Birds 1", SCENE .. "fld001_bird001"}, {"Birds 2", SCENE .. "fld001_bird002"}, {"Birds 3", "effect/common_new/env/animal/p_fx_fld001_bird010"}, {"Insects red", "effect/common_new/env/animal/p_fx_kunchong_red"}},
  {name = "Nature", {"Leaves 3", "effect/env/fld001/p_fx_yezi_qy"}, {"Grass", "effect/common_new/env/atmosphere/p_fx_cao_jh"}, {"Flowers", "effect/common_new/env/atmosphere/p_fx_scene_flower_001"}, {"Leaves red", "effect/common_new/env/p_fx_scene_yezi_hong"}, {"Leaves yellow", "effect/common_new/env/p_fx_scene_yezi_huang"}, {"Leaves purple", "effect/common_new/env/p_fx_scene_yezi_zi"}, {"Heavy rain", "effect/common_new/env/atmosphere/p_fx_scene_heavyrain_east"}, {"Snow 2", "effect/common_new/env/p_fx_dragonice_snow"}, {"Snow", "effect/env/cty001/p_fx_env_christmas_snow"}, {"Leaves 1", SCENE .. "fld001_yezi001"},
    {"Leaves 2", SCENE .. "fld001_yezi002"}, {"Flowers 1", "effect/env/fld001/p_fx_hauhua_qy"},
    {"Flowers 2", "effect/env/fld001/p_fx_xiaohuahua_qy"}, {"Scattered flowers", "effect/xuniui/p_fx_scattersflower_hpy"},
    {"Falling dust", "effect/env/dng1301/p_fx_scence_xiachen"}, {"Wind", SCENE .. "fld001_feng001"},
    {"Wind swirl", ENV .. "scene_wind_small"}, {"Snowstorm", "effect/env/yzyj/p_fx_yzyj_xuebao"}},
  {name = "Sparkles & light", {"Pink motes", "effect/common_new/env/p_fx_scene_fenwei_lizi_pink"}, {"Hearts", "effect/common_new/p_fx_qingrenjie_love_01"}, {"Confetti", "effect/common_new/vehicle/p_fx_vehicle_moonboat02_caidai_loop"}, {"Dream motes", "effect/common_new/screen/p_fx_mitu_dream_lizi"}, {"Music notes", "effect/common_new/vehicle/p_fx_vehicle_dancestage_note"}, {"Sparkles", "effect/common/p_fx_puppet_lizi"}, {"Fire sparks", ENV .. "scene_fire_lizi"},
    {"Sparks", "effect/common/p_fx_spark"}, {"Crystal glow", SCENE .. "scene_fld001_shuijing_glow"},
    {"Glint 1", ENV .. "jiaohuishanguang"}, {"Glint 2", ENV .. "jiaohuishanguang_01"},
    {"Light 1", "effect/env/p_fx_env_light_hpy_01"}, {"Light 2", "effect/env/p_fx_env_light_hpy_02"},
    {"Light 3", "effect/env/p_fx_env_light_hpy_03"}, {"Spotlight", SCENE .. "fld001_juguangdeng001"},
    {"Flowing light", ENV:gsub("p_fx_$", "knm/p_fx_") .. "knm_xinyuanquan_liuguang"}, {"Imagine motes", ENV .. "scene_xushi_lizi"},
    {"Light pillar", ENV .. "scene_chuanson_loop_guangzhu"}, {"Memory glow", HUDIE .. "scene_engram"}},
  {name = "Fireworks", {"Firework", ENV .. "scene_fireworks"}, {"Fireworks show", ENV .. "scene_fireworksshow"},
    {"Firework blue", ENV .. "scene_fireworks_02_blue"}, {"Firework green", ENV .. "scene_fireworks_02_green"},
    {"Firework purple", ENV .. "scene_fireworks_02_purple"}, {"Firework red", ENV .. "scene_fireworks_02_red"},
    {"Firework yellow", ENV .. "scene_fireworks_02_yellow"}, {"Firework colours 1", ENV .. "scene_fireworks_02_colorful_1"},
    {"Firework colours 2", ENV .. "scene_fireworks_02_colorful_2"}, {"Big blue", ENV .. "scene_fireworks_06_blue"},
    {"Big red", ENV .. "scene_fireworks_06_red"}, {"Fountain", ENV .. "scene_fireworks_01_earth"},
    {"Firework 4", ENV .. "scene_fireworks_04"}, {"Firework 5", ENV .. "scene_fireworks_05"},
    {"Firework 9", ENV .. "scene_fireworks_09"}},
  {name = "Fire & smoke", {"Fire", "effect/common_new/env/fire/p_fx_common_fire_01"}, {"Fire big", "effect/common_new/env/fire/p_fx_common_fire_02"}, {"Embers", "effect/common_new/env/atmosphere/p_fx_dina01_huoxinhuijin_01"}, {"Fire 1", SCENE .. "scene_fire001"}, {"Fire 2", SCENE .. "scene_fire_002"},
    {"Fire 3", SCENE .. "scene_fire_003"}, {"Torch", ENV .. "scene_fire_huoba"}, {"Fire field", ENV .. "scene_fire_huochang"},
    {"Small fire", "effect/common/p_fx_fire"}, {"Smoke", "effect/common/p_fx_common_smoke"},
    {"Smoke 2", HUDIE .. "scene_smoke"}, {"Dark mist", HUDIE .. "dina01_blackmist_01"}},
  {name = "Water", {"Wave", "effect/env/dragon001_new/p_fx_scene_water_wave"}, {"Water hit", "effect/env/dragon001_new/p_fx_scene_water_hit"}, {"Water 1", SCENE .. "scene_fld001_water_001"}, {"Water 2", SCENE .. "scene_fld001_water_002"},
    {"Water 3", SCENE .. "scene_fld001_water_003"}, {"Splash", "effect/common/fish/p_fx_fish_la_shuihua"},
    {"Splash 2", "effect/common/fish/p_fx_fish_pao_shuihua"}, {"Ripples", ENV .. "scene_water_footpoint"}},
}

-- what the folders are called in the list
local FOLDERS = {
  env = "Scenes", common = "General", common_new = "General (new)", character = "Characters", skill = "Skills",
  boss = "Bosses", monster = "Monsters", cut = "Cutscenes", s1_entry = "Season", xuniui = "Emotes / UI",
}
local ORDER = {env = 1, common_new = 2, common = 3, character = 4, xuniui = 5, skill = 6, cut = 7, boss = 8, monster = 9}

local function cleanPath(p)
  return (tostring(p):gsub("\\", "/"):gsub("%.prefab$", ""))
end
M._cleanPath = cleanPath

local function niceName(path)
  local n = path:match("([^/]+)$") or path
  n = n:gsub("^p_fx_", ""):gsub("^scene_", ""):gsub("^scence_", ""):gsub("^common_", ""):gsub("_", " ")
  return n
end
M._niceName = niceName

-- paths checked against the game's file catalogue (the game's own effect
-- table lists ~1400 that are gone or moved)
local byPath, byName
local function index()
  if byPath then return end
  byPath, byName = {}, {}
  for _, p in ipairs(List.paths) do
    byPath[p:lower()] = p
    local n = p:lower():match("([^/]+)$")
    if byName[n] == nil then byName[n] = p else byName[n] = false end  -- false: more than one
  end
end
-- where an effect is now; nil if it's gone
function M.Resolve(path)
  index()
  path = cleanPath(path):lower()
  if byPath[path] then return byPath[path] end
  if List.moved[path] then return List.moved[path] end
  return byName[path:match("([^/]+)$")] or nil
end

-- {categories = {{name, items = {{id, name, path}}}}, count}
function M.LoadCatalog(paths)
  paths = paths or List.paths
  local cats, count = {}, 0
  for _, p in ipairs(M.PICKS) do
    local c = {name = p.name, items = {}}
    for _, e in ipairs(p) do
      local at = M.Resolve(e[2])
      if at then c.items[#c.items + 1] = {id = at:match("([^/]+)$"), name = e[1], path = at, particle = true} end
    end
    cats[#cats + 1] = c
  end
  -- folder = first level; big ones are split by their second level
  local groups, seen = {}, {}
  for _, p in ipairs(paths) do
    if not seen[p] then
      seen[p] = true
      local a, b = p:match("^effect/([^/]+)/([^/]+)/")
      a = a or p:match("^effect/([^/]+)/") or "other"
      local g = groups[a]
      if not g then g = {key = a, n = 0, subs = {}}; groups[a] = g end
      b = b or ""
      g.subs[b] = g.subs[b] or {}
      table.insert(g.subs[b], p)
      g.n = g.n + 1
      count = count + 1
    end
  end
  local list = {}
  for _, g in pairs(groups) do list[#list + 1] = g end
  table.sort(list, function(x, y)
    local ox, oy = ORDER[x.key] or 50, ORDER[y.key] or 50
    if ox ~= oy then return ox < oy end
    return x.key < y.key
  end)
  for _, g in ipairs(list) do
    local title = FOLDERS[g.key] or g.key
    local rest, names = {}, {}
    for sub, ps in pairs(g.subs) do
      if sub ~= "" and #ps >= 24 then names[#names + 1] = sub
      else for _, p in ipairs(ps) do rest[#rest + 1] = p end end
    end
    table.sort(names)
    local function add(name, ps)
      table.sort(ps)
      local c = {name = name, items = {}}
      for _, p in ipairs(ps) do c.items[#c.items + 1] = {id = p:gsub("^effect/", ""), name = niceName(p), path = p, particle = true} end
      if #c.items > 0 then cats[#cats + 1] = c end
    end
    add("All: " .. title, rest)
    for _, s in ipairs(names) do add("All: " .. title .. " / " .. s:gsub("_", " "), g.subs[s]) end
  end
  plog.log("particles: %d effects in the game's list, %d categories", count, #cats)
  return {categories = cats, count = count}
end

------------------------------------------------------------------------------
-- game calls (M.UnityIO; tests pass their own)
------------------------------------------------------------------------------

function M.UnityIO()
  pcall(tolua.loadassembly, "UnityEngine.ParticleSystemModule")
  local MgrT, CtxT = typeof('Panda.ZEffect.ZEffectManager'), typeof('Panda.ZGame.EffectContext')
  local PS = typeof('UnityEngine.ParticleSystem')
  local I64, BOOL, F32 = typeof('System.Int64'), typeof('System.Boolean'), typeof('System.Single')
  local warned = {}
  local function warn(what, err)
    if not warned[what] then warned[what] = true; plog.log("particles: %s: %s", what, tostring(err)) end
  end
  local function method(t, name, ...)
    local ok, m = pcall(tolua.getmethod, t, name, ...)
    if ok and m ~= nil then return m end
    warn("no " .. name, m)
  end
  local add = method(MgrT, 'AddIndicatorEffect', typeof('System.String'), typeof('UnityEngine.Transform'))
  local get = method(MgrT, 'GetEffect', I64)
  local remove = method(MgrT, 'RemoveEffect', I64)
  local ctxOf = method(MgrT, 'GetEffectContext', I64)
  local setVisible = method(MgrT, 'SetEffectVisible', I64, BOOL)
  local setSpeed = method(MgrT, 'SetEffectSpeed', I64, F32)
  local setFreeze = method(MgrT, 'SetEffectFreeze', I64, BOOL)
  local getGo = method(typeof('Panda.ZEffect.ZEffect'), 'GetGo')
  local isAlivePs = method(PS, 'IsAlive', BOOL)
  local emission = method(PS, 'get_emission')
  local mainOf = method(PS, 'get_main')
  local EM, MAIN = typeof('UnityEngine.ParticleSystem+EmissionModule'), typeof('UnityEngine.ParticleSystem+MainModule')
  local rate, setRate = method(EM, 'get_rateOverTimeMultiplier'), method(EM, 'set_rateOverTimeMultiplier', F32)
  local dist, setDist = method(EM, 'get_rateOverDistanceMultiplier'), method(EM, 'set_rateOverDistanceMultiplier', F32)
  local maxP, setMaxP = method(MAIN, 'get_maxParticles'), method(MAIN, 'set_maxParticles', typeof('System.Int32'))

  local function mgr() return Panda.ZEffect.ZEffectManager.Instance end
  local io = {}
  function io.root(name)
    local go = UnityEngine.GameObject.New(name)
    return go
  end
  function io.rootAlive(go) return go ~= nil and (pcall(function() local _ = go.transform end)) end
  function io.destroyRoot(go) UnityEngine.Object.Destroy(go) end
  function io.place(go, p, q)
    local t = go.transform
    t.position = Vector3.New(p.x, p.y, p.z)
    t.rotation = Quaternion.New(q.x, q.y, q.z, q.w)
  end
  function io.scale(go, s) go.transform.localScale = Vector3.New(s, s, s) end
  function io.baseScale(go) return go.transform.localScale.x end
  function io.add(path, root)
    local uid = add:Call(mgr(), path, root.transform)
    if uid == nil or tostring(uid) == "0" or tostring(uid) == "-1" then return nil end
    return uid
  end
  function io.remove(uid)
    if setVisible then pcall(setVisible.Call, setVisible, mgr(), uid, false) end
    remove:Call(mgr(), uid)
  end
  function io.exists(uid) return get:Call(mgr(), uid) ~= nil end
  function io.go(uid)
    local eff = get:Call(mgr(), uid)
    if eff == nil then return nil end
    local go = getGo:Call(eff)
    if go ~= nil and io.rootAlive(go) then return go end
  end
  -- keep it: no timed removal, not culled when the screen is busy
  function io.hold(uid)
    local ok, ctx = pcall(ctxOf.Call, ctxOf, mgr(), uid)
    if not ok or ctx == nil then warn("no effect context", ctx); return end
    for name, v in pairs({DestroyTime = -1, IgnoreCullingLimit = true, IsImportant = true}) do
      local sok, err = pcall(function() tolua.getproperty(CtxT, name):Set(ctx, v, nil) end)
      if not sok then warn(name, err) end
    end
  end
  function io.setScale(uid, s)
    pcall(function()
      tolua.getproperty(CtxT, 'Scale'):Set(ctxOf:Call(mgr(), uid), Vector3.New(s, s, s), nil)
    end)
  end
  function io.setSpeed(uid, v) setSpeed:Call(mgr(), uid, v) end
  function io.setFreeze(uid, v) setFreeze:Call(mgr(), uid, v) end
  function io.setVisible(uid, v) setVisible:Call(mgr(), uid, v) end
  -- every particle system of the effect, with its own amounts
  function io.systems(go)
    local out = {}
    local arr = go:GetComponentsInChildren(PS, true)
    for k = 0, arr.Length - 1 do
      local ps = arr[k]
      local s = {ps = ps}
      local ok, err = pcall(function()
        local em, mm = emission:Call(ps), mainOf:Call(ps)
        s.rate, s.dist = tonumber(rate:Call(em)), tonumber(dist:Call(em))
        s.max = tonumber(maxP:Call(mm))
      end)
      if not ok then warn("can't read particle amounts", err) end
      out[#out + 1] = s
    end
    return out
  end
  function io.setAmount(s, f)
    if not (s.rate and s.max) then return end
    local ok, err = pcall(function()
      local em = emission:Call(s.ps)
      setRate:Call(em, s.rate * f)
      setDist:Call(em, (s.dist or 0) * f)
      setMaxP:Call(mainOf:Call(s.ps), f > 1 and math.ceil(s.max * f) or s.max)
    end)
    if not ok then warn("can't set particle amounts", err) end
  end
  -- quality groups: if the game shows none of them, switch on the best one
  function io.wake(go)
    local shown, best
    for _, n in ipairs({"verylow", "low", "middle", "high", "veryhigh"}) do
      local t = go.transform:Find(n)
      if t ~= nil then
        best = t.gameObject
        if best.activeInHierarchy then shown = true end
      end
    end
    if best and not shown then best:SetActive(true); return true end
  end
  function io.playing(s) return isAlivePs:Call(s.ps, false) == true end
  return io
end

-- Leave out a category's effects this build doesn't have (checked when the
-- category is first shown). M.missing: paths that failed to start.
M.missing = {}
local KNOWN = "effect/common_new/env/p_fx_scene_qipao_01"
function M.CanCheck(io)
  if io.canCheck == nil then
    -- trust the check only if it knows a good path from a bad one
    local a, b = io.exist and io.exist(KNOWN), io.exist and io.exist("effect/none/p_fx_poser_no_such")
    io.canCheck = a == true and b == false
    plog.log("particles: file check %s (known %s, made-up %s)", io.canCheck and "works" or "not usable", tostring(a), tostring(b))
  end
  return io.canCheck
end
function M.Clean(cat, io)
  io = io or M.IO()
  if not io or not cat then return end
  local check = io.exist ~= nil and not cat.checked and M.CanCheck(io)
  local keep, dropped = {}, 0
  for _, it in ipairs(cat.items) do
    local gone = M.missing[it.path] or (check and io.exist(it.path) == false)
    if gone then dropped = dropped + 1 else keep[#keep + 1] = it end
  end
  cat.checked, cat.items = true, keep
  if dropped > 0 then plog.log("particles: %s: %d effects aren't in this game version", cat.name, dropped) end
end

local sharedIO
function M.IO()
  if sharedIO == nil then
    local ok, io = pcall(M.UnityIO)
    if not ok then plog.log("particles: not available: %s", tostring(io)) end
    sharedIO = ok and io or false
  end
  return sharedIO or nil
end

------------------------------------------------------------------------------
-- one placed effect (same methods as a light / furniture piece)
------------------------------------------------------------------------------

local LOAD_TIMEOUT, CHECK_EVERY, MIN_REPEAT = 10, 0.25, 0.6

local Particle = {}
Particle.__index = Particle
local count = 0

local function copyV(v) return {x = v.x, y = v.y, z = v.z} end
local function copyQ(q) return {x = q.x, y = q.y, z = q.z, w = q.w} end

-- nil if the game's effect system can't be reached
function M.Spawn(item, pos, rot, io)
  io = io or M.IO()
  if not io then return nil end
  -- saved scenes may have the old path
  local at = M.Resolve(item.path)
  if at and at ~= item.path then item = {id = item.id, name = item.name, path = at, particle = true} end
  count = count + 1
  local self = setmetatable({
    name = item.name .. " " .. count, isParticle = true, item = item, io = io,
    pos = copyV(pos), rot = copyQ(rot),
    size = 1, speed = 1, amount = 1, freeze = false, loop = true,
  }, Particle)
  local ok, err = pcall(function()
    self.root = io.root("PoserParticle" .. count)
    io.place(self.root, self.pos, self.rot)
  end)
  if not ok then plog.log("particles: can't create %s: %s", item.path, tostring(err)); return nil end
  if not self:Start() then
    pcall(io.destroyRoot, self.root)
    return nil
  end
  return self
end

function Particle:Start()
  local ok, uid = pcall(self.io.add, self.item.path, self.root)
  if not ok or uid == nil then
    plog.log("particles: can't start %s: %s", self.item.path, tostring(uid))
    self.state = "failed"
    M.missing[self.item.path] = true
    return false
  end
  self.uid, self.state, self.t0 = uid, "loading", nil
  self.go, self.systems = nil, nil
  pcall(self.io.hold, uid)
  return true
end

-- amounts back to the game's (its objects are pooled and reused), then remove
function Particle:Stop()
  if self.systems and self.applied and self.applied.amount ~= 1 then
    for _, s in ipairs(self.systems) do pcall(self.io.setAmount, s, 1) end
  end
  if self.uid ~= nil then
    local uid = self.uid
    if self.applied then
      if self.applied.freeze then pcall(self.io.setFreeze, uid, false) end
      if self.applied.speed ~= 1 then pcall(self.io.setSpeed, uid, 1) end
      if self.applied.size ~= 1 and self.go and self.base then pcall(self.io.scale, self.go, self.base) end
    end
    local ok, err = pcall(self.io.remove, uid)
    if not ok then plog.log("particles: can't remove %s: %s", self.name, tostring(err)) end
  end
  self.uid, self.go, self.systems, self.applied = nil, nil, nil, nil
end

function Particle:Restart() self:Stop(); return self:Start() end

function Particle:Apply()
  local io, uid, a = self.io, self.uid, self.applied
  if not (self.go and a) then return end
  if a.size ~= self.size then
    a.size = self.size
    pcall(io.setScale, uid, self.base * self.size)
  end
  if a.speed ~= self.speed then
    a.speed = self.speed
    pcall(io.setSpeed, uid, self.speed)
  end
  if a.amount ~= self.amount then
    a.amount = self.amount
    for _, s in ipairs(self.systems) do io.setAmount(s, self.amount) end
  end
  if a.freeze ~= self.freeze then
    a.freeze = self.freeze
    pcall(io.setFreeze, uid, self.freeze)
  end
  -- the game may place it itself each frame: keep it on our point
  pcall(io.place, self.go, self.pos, self.rot)
  if self.size ~= 1 or a.scaled then
    a.scaled = true
    pcall(io.scale, self.go, self.base * self.size)
  end
end

-- every frame
function Particle:Tick(now)
  if not self:Alive() or self.uid == nil then return end
  self.t0 = self.t0 or now
  if self.state == "loading" then
    local ok, go = pcall(self.io.go, self.uid)
    if ok and go ~= nil then
      self.go, self.state, self.t0 = go, "on", now
      local bok, b = pcall(self.io.baseScale, go)
      self.base = bok and type(b) == "number" and b ~= 0 and b or 1
      local sok, list = pcall(self.io.systems, go)
      self.systems = sok and list or {}
      if not sok then plog.log("particles: %s: %s", self.item.path, tostring(list)) end
      self.applied = {size = 1, speed = 1, amount = 1, freeze = false}
      pcall(self.io.setVisible, self.uid, true)
      pcall(self.io.wake, go)
      if self.logged ~= self.item.path then
        self.logged = self.item.path
        plog.log("particles: %s loaded (%d particle systems)", self.item.path, #self.systems)
      end
      self:Apply()
    elseif now - self.t0 > LOAD_TIMEOUT then
      plog.log("particles: %s didn't load%s", self.item.path, ok and "" or (": " .. tostring(go)))
      self:Stop()
      self.state = "failed"
    end
    return
  end
  if self.state ~= "on" then return end
  self:Apply()
  if now < (self.nextCheck or 0) then return end
  self.nextCheck = now + CHECK_EVERY
  -- over? (one-shot effects: fireworks, splashes)
  local over = false
  local ok, there = pcall(self.io.go, self.uid)
  if ok and there == nil then over = true
  elseif not self.freeze and #self.systems > 0 then
    over = true
    for _, s in ipairs(self.systems) do
      local pok, p = pcall(self.io.playing, s)
      if not pok or p then over = false; break end
    end
  end
  if over and now - self.t0 > MIN_REPEAT then
    if self.loop then self:Restart() else self:Stop(); self.state = "ended" end
  end
end

-- swap to another effect, keeping the place and settings
function Particle:SetItem(item)
  self.item = item
  count = count + 1
  self.name = item.name .. " " .. count
  return self:Restart()
end

local FIELDS = {"size", "speed", "amount", "freeze", "loop"}
function Particle:CopyFrom(o)
  for _, f in ipairs(FIELDS) do
    if type(o[f]) == type(self[f]) then self[f] = o[f] end
  end
end
function Particle:Serialize()
  local out = {name = self.item.name, path = self.item.path, pos = copyV(self.pos), rot = copyQ(self.rot)}
  for _, f in ipairs(FIELDS) do out[f] = self[f] end
  return out
end

-- panel: switches are "on"/"off" there
function Particle:Value(id)
  local v = self[id]
  if type(v) == "boolean" then return v and "on" or "off" end
  return v
end
function Particle:SetValue(id, v)
  if v == "on" then v = true elseif v == "off" then v = false end
  self[id] = v
  if id == "loop" and v and self.state == "ended" then self:Start() end
end

function Particle:Alive() return self.root ~= nil and not self.released and self.io.rootAlive(self.root) end
function Particle:GetPos() return copyV(self.pos) end
function Particle:GetRot() return copyQ(self.rot) end
function Particle:Moved()
  pcall(self.io.place, self.root, self.pos, self.rot)
  if self.go then pcall(self.io.place, self.go, self.pos, self.rot) end
end
function Particle:SetPos(p) self.pos = copyV(p); self:Moved() end
function Particle:SetRot(q)
  local l = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
  if l < 1e-9 then return end
  self.rot = {x = q.x / l, y = q.y / l, z = q.z / l, w = q.w / l}
  self:Moved()
end
function Particle:Rotatable() return true end
function Particle:MarkerLabel(selected)
  if selected then return "<color=#ffd54a><size=32>★</size></color>" end
  return "<color=#ff9ae0><size=26>★</size></color>"
end
local STATES = {loading = "loading…", failed = "didn't load", ended = "finished (Again plays it)"}
function Particle:StateText() return STATES[self.state] or "" end
function Particle:Describe()
  local st = self:StateText()
  return string.format("particles   size %.2f   speed %.2f   amount %.2f%s", self.size, self.speed, self.amount,
    st ~= "" and ("   <color=#ffb060>" .. st .. "</color>") or "")
end
function Particle:Destroy()
  if self.released then return end
  self.released = true
  self:Stop()
  pcall(self.io.destroyRoot, self.root)
end

return M
