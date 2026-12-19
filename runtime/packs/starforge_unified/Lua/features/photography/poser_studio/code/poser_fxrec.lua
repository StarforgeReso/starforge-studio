-- Records the game's visual effects (skill particles etc.) next to a motion
-- recording, and replays them on the timeline.
--
-- While recording, the live effects (ZEffectManager.EffectDict) near your
-- character are polled. The first time an effect shows up, its GameObject is
-- cloned once as a template (into an inactive holder, with the game's effect
-- scripts removed, so the copy never runs game logic); after that only its
-- start/end time and world transform per frame are stored. On playback the
-- templates are copied, placed from the recorded transforms and their
-- particles fast-forwarded to the right age (ParticleSystem.Simulate), so
-- scrubbing works too. Everything stays client-side.
--
-- Saved timelines keep each effect's game address and its recorded times and
-- transforms. Loading one spawns each distinct effect once, out of sight,
-- through the game's effect manager, copies it as a template (as recording
-- does) and removes it again. Effects known only by name can't be reloaded.

local plog = require 'ext.camera.poser_log'

local M = {}

local IEnumerable_GetEnumerator, IEnumerator_MoveNext, IEnumerator_Current
local PS_Simulate, PS_T, MB_T
local emptyArray
pcall(function()
  local R = require 'ext.utils.reflection'
  emptyArray = tolua.toarray({}, typeof(System.Object))
  IEnumerable_GetEnumerator = R.GetPublicMethod(typeof('System.Collections.IEnumerable'), 'GetEnumerator')
  IEnumerator_MoveNext = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'MoveNext')
  IEnumerator_Current = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'get_Current')
end)
pcall(function()
  PS_T = typeof('UnityEngine.ParticleSystem')
  PS_Simulate = tolua.getmethod(PS_T, 'Simulate', typeof('System.Single'), typeof('System.Boolean'),
    typeof('System.Boolean'), typeof('System.Boolean'))
  MB_T = typeof('UnityEngine.MonoBehaviour')
end)

local function effectManager()
  local ok, mgr = pcall(function() return Panda.ZEffect.ZEffectManager.Instance end)
  if ok then return mgr end
end

-- the manager's uid -> ZEffect dictionary (direct, else through reflection)
local function effectDict(mgr)
  local ok, dict = pcall(function() return mgr.EffectDict end)
  if ok and dict ~= nil then return dict, "direct" end
  local rok, rdict = pcall(function()
    return tolua.getproperty(typeof('Panda.ZEffect.ZEffectManager'), 'EffectDict'):Get(mgr, nil)
  end)
  if rok and rdict ~= nil then return rdict, "reflection" end
  return nil, tostring(ok and "nil" or dict) .. " / " .. tostring(rok and "nil" or rdict)
end
M._effectDict = effectDict

-- KeyValuePair parts. The game's Lua bindings may expose .Key/.Value but not
-- GetType, so fall back to System.Object.GetType through reflection.
local Object_GetType
pcall(function() Object_GetType = tolua.getmethod(typeof('System.Object'), 'GetType') end)
local valuePropCache = {}
M.kvMethod = nil
local function kvParts(kv)
  local ok, k, v = pcall(function() return kv.Key, kv.Value end)
  if ok and v ~= nil then
    M.kvMethod = M.kvMethod or "fields"
    return k, v
  end
  local props = valuePropCache.kvp
  if not props then
    local t
    if Object_GetType then
      local tok, tt = pcall(function() return Object_GetType:Call(kv) end)
      if tok then t = tt end
    end
    if t == nil then
      -- the entry type by name: KeyValuePair<long, ZEffect>
      for _, n in ipairs({
        'System.Collections.Generic.KeyValuePair`2[System.Int64,Panda.ZEffect.ZEffect]',
        'System.Collections.Generic.KeyValuePair`2[[System.Int64, mscorlib],[Panda.ZEffect.ZEffect, Panda.Script]]',
      }) do
        local tok, tt = pcall(typeof, n)
        if tok and tt ~= nil then t = tt; break end
      end
    end
    if t == nil then error("can't get the effect entry type") end
    props = {key = tolua.getproperty(t, 'Key'), value = tolua.getproperty(t, 'Value')}
    valuePropCache.kvp = props
  end
  M.kvMethod = M.kvMethod or "reflection"
  return props.key:Get(kv, nil), props.value:Get(kv, nil)
end

-- ZEffect access: directly if bound for Lua, else through reflection
local ZEffectT, ZEffect_GetGo, ZEffect_Context, Context_Addr
pcall(function()
  ZEffectT = typeof('Panda.ZEffect.ZEffect')
  ZEffect_GetGo = tolua.getmethod(ZEffectT, 'GetGo')
  ZEffect_Context = tolua.getproperty(ZEffectT, 'Context')
  Context_Addr = tolua.getproperty(typeof('Panda.ZGame.EffectContext'), 'Addr')
end)
local function effectGo(eff)
  local ok, go = pcall(function() return eff:GetGo() end)
  if ok then return go end
  return ZEffect_GetGo:Call(eff)
end
local function effectAddr(eff)
  local ok, a = pcall(function() return eff.Context.Addr end)
  if ok and a ~= nil then return tostring(a) end
  local rok, ra = pcall(function() return Context_Addr:Get(ZEffect_Context:Get(eff, nil), nil) end)
  if rok and ra ~= nil then return tostring(ra) end
  return "?"
end
M._effectGo, M._effectAddr = effectGo, effectAddr

-- {uid = ZEffect} of all live effects
local function liveEffects()
  local out = {}
  local mgr = effectManager()
  if not mgr then error("no ZEffectManager.Instance") end
  local dict, how = effectDict(mgr)
  if dict == nil then error("EffectDict unavailable: " .. tostring(how)) end
  local en = IEnumerable_GetEnumerator:Invoke(dict, emptyArray)
  local n = 0
  while IEnumerator_MoveNext:Invoke(en, emptyArray) do
    local kv = IEnumerator_Current:Invoke(en, emptyArray)
    local k, v = kvParts(kv)
    out[tostring(k)] = v
    n = n + 1
    if n > 2000 then break end
  end
  return out
end
M._liveEffects = liveEffects

local function isAlive(go)
  return go ~= nil and (pcall(function() local _ = go.transform end))
end

local function readTransform(go)
  local t = go.transform
  local p, r, s = t.position, t.rotation, t.lossyScale
  return {p.x, p.y, p.z, r.x, r.y, r.z, r.w, s.x, s.y, s.z}
end

local FxRec = {}
FxRec.__index = FxRec
M.LOOK_DELAY = 0.25   -- seconds after an effect appears that its look is checked again

function M.New(opts)
  opts = opts or {}
  return setmetatable({
    radius = opts.radius or 40,
    copyTextures = opts.copyTextures ~= false,
    maxTemplates = opts.maxTemplates or 200,
    effects = {},      -- recorded: {uid, tpl, start, stop, keys = {{t, transform10}}}
    byUid = {},
    templates = {},    -- key -> template GameObject
    instances = {},    -- effect index -> {go, simT}
  }, FxRec)
end

function FxRec:Holder()
  if not (self.holder and isAlive(self.holder)) then
    self.holder = UnityEngine.GameObject.New("PoserFxTemplates")
    self.holder:SetActive(false)
    pcall(UnityEngine.Object.DontDestroyOnLoad, self.holder)
  end
  return self.holder
end

function FxRec:PlayRoot()
  if not (self.playRoot and isAlive(self.playRoot)) then
    self.playRoot = UnityEngine.GameObject.New("PoserFxPlayback")
    pcall(UnityEngine.Object.DontDestroyOnLoad, self.playRoot)
  end
  return self.playRoot
end

------------------------------------------------------------------------------
-- keeping a template's look: the game unloads an effect's assets once it's
-- gone (textures destroyed -> white quads) and sets some looks through
-- MaterialPropertyBlocks that Instantiate doesn't copy. So templates get their
-- own copies of materials and 2D textures, and the property blocks.
------------------------------------------------------------------------------

local RendererT, MaterialT, Texture2DT, MPB_T
local Graphics_CopyTexture, Tex2D_ctor, MPB_ctor, Material_ctor
local Graphics_Blit, RT_ctor
-- each lookup on its own, so one missing overload doesn't take the others down
local function try(f) local ok, v = pcall(f); if ok then return v end end
RendererT = try(function() return typeof('UnityEngine.Renderer') end)
MaterialT = try(function() return typeof('UnityEngine.Material') end)
Texture2DT = try(function() return typeof('UnityEngine.Texture2D') end)
MPB_T = try(function() return typeof('UnityEngine.MaterialPropertyBlock') end)
Graphics_CopyTexture = try(function() return tolua.getmethod(typeof('UnityEngine.Graphics'), 'CopyTexture', typeof('UnityEngine.Texture'), typeof('UnityEngine.Texture')) end)
Tex2D_ctor = try(function() return tolua.getconstructor(Texture2DT, typeof('System.Int32'), typeof('System.Int32'),
  typeof('UnityEngine.TextureFormat'), typeof('System.Int32'), typeof('System.Boolean')) end)
MPB_ctor = try(function() return tolua.getconstructor(MPB_T) end)
Material_ctor = try(function() return tolua.getconstructor(MaterialT, MaterialT) end)
Graphics_Blit = try(function() return tolua.getmethod(typeof('UnityEngine.Graphics'), 'Blit', typeof('UnityEngine.Texture'), typeof('UnityEngine.RenderTexture')) end)
RT_ctor = try(function() return tolua.getconstructor(typeof('UnityEngine.RenderTexture'), typeof('System.Int32'), typeof('System.Int32'), typeof('System.Int32')) end)

local function newMPB()
  if MPB_ctor then
    local ok, v = pcall(function() return MPB_ctor:Call() end)
    if ok and v then return v end
  end
  return UnityEngine.MaterialPropertyBlock.New()
end
local function copyMaterial(mat)
  -- Instantiate copies a Material; the constructor is the fallback
  local ok, v = pcall(function() return UnityEngine.Object.Instantiate(mat) end)
  if ok and v ~= nil then return v end
  if Material_ctor then return Material_ctor:Call(mat) end
  return UnityEngine.Material.New(mat)
end
local function newTexture2D(w, h, format, mips)
  if Tex2D_ctor then
    local ok, v = pcall(function() return Tex2D_ctor:Call(w, h, format, mips, false) end)
    if ok and v then return v end
  end
  return UnityEngine.Texture2D.New(w, h, format, mips > 1)
end
local function newRenderTexture(w, h)
  if RT_ctor then
    local ok, v = pcall(function() return RT_ctor:Call(w, h, 0) end)
    if ok and v then return v end
  end
  return UnityEngine.RenderTexture.New(w, h, 0)
end
local function copyGpu(src, dst)
  if Graphics_CopyTexture then return Graphics_CopyTexture:Call(src, dst) end
  return UnityEngine.Graphics.CopyTexture(src, dst)
end
local function blit(src, dst)
  if Graphics_Blit then return Graphics_Blit:Call(src, dst) end
  return UnityEngine.Graphics.Blit(src, dst)
end

local texCopies = {}   -- texture instance id -> copy (shared between templates)

local function copyTexture(tex, stats)
  local id = tostring(tex:GetInstanceID())
  if texCopies[id] then return texCopies[id] end
  local isTex2D = false
  pcall(function() isTex2D = tostring(tex:GetType().FullName) == "UnityEngine.Texture2D" end)
  if not isTex2D then
    -- GetType may not be bound: Texture2D has `format`, other textures don't
    pcall(function() local _ = tex.format; isTex2D = tex.mipmapCount ~= nil end)
  end
  if not isTex2D then return nil end
  -- exact GPU copy; never Apply() it: that would re-upload the (empty) CPU side
  local ok, copy = pcall(function()
    local c = newTexture2D(tex.width, tex.height, tex.format, tex.mipmapCount)
    copyGpu(tex, c)
    c.name = tostring(tex.name) .. " (poser copy)"
    c.wrapMode = tex.wrapMode
    c.filterMode = tex.filterMode
    return c
  end)
  if ok and copy then
    texCopies[id] = copy
    stats.textures = stats.textures + 1
    return copy
  end
  -- format the GPU copy can't do: render it into a GPU-only texture instead
  local bok, rt = pcall(function()
    local r = newRenderTexture(tex.width, tex.height)
    r.name = tostring(tex.name) .. " (poser blit)"
    r.wrapMode = tex.wrapMode
    r.filterMode = tex.filterMode
    blit(tex, r)
    return r
  end)
  if bok and rt then
    texCopies[id] = rt
    stats.textures = stats.textures + 1
    stats.blits = (stats.blits or 0) + 1
    return rt
  end
  stats.texFail = stats.texFail + 1
  stats.texErr = stats.texErr or (tostring(copy) .. " / " .. tostring(rt))
end

-- own material + texture copies for one material
local function pinMaterial(mat, stats)
  local ok, nm = pcall(copyMaterial, mat)
  if not ok or nm == nil then stats.matFail = stats.matFail + 1; stats.matErr = stats.matErr or tostring(nm); return mat end
  stats.materials = stats.materials + 1
  pcall(function()
    local names = mat:GetTexturePropertyNames()
    for k = 0, names.Length - 1 do
      local tex = mat:GetTexture(names[k])
      if tex ~= nil then
        local c = copyTexture(tex, stats)
        if c then nm:SetTexture(names[k], c) end
      end
    end
  end)
  return nm
end

-- src: the live effect, dst: its fresh clone (same hierarchy, same order)
local function pinLook(src, dst, copyTextures)
  local stats = {renderers = 0, materials = 0, textures = 0, mpb = 0, texFail = 0, matFail = 0}
  local ok, err = pcall(function()
    local a = src:GetComponentsInChildren(RendererT, true)
    local b = dst:GetComponentsInChildren(RendererT, true)
    for k = 0, math.min(a.Length, b.Length) - 1 do
      local ra, rb = a[k], b[k]
      stats.renderers = stats.renderers + 1
      -- property block (textures/colours set at runtime). Its textures are the
      -- game's own and get unloaded later, so they're swapped for copies too.
      pcall(function()
        local mpb = newMPB()
        ra:GetPropertyBlock(mpb)
        if mpb.isEmpty then return end
        if copyTextures then
          local names = {}
          pcall(function()
            local mats = ra.sharedMaterials
            for m = 0, mats.Length - 1 do
              local mat = mats[m]
              if mat ~= nil then
                local pn = mat:GetTexturePropertyNames()
                for k = 0, pn.Length - 1 do names[tostring(pn[k])] = true end
              end
            end
          end)
          for name in pairs(names) do
            pcall(function()
              local has = true
              pcall(function() has = mpb:HasTexture(name) end)
              if not has then return end
              local tex = mpb:GetTexture(name)
              if tex ~= nil then
                local c = copyTexture(tex, stats)
                if c then mpb:SetTexture(name, c); stats.mpbTex = (stats.mpbTex or 0) + 1 end
              end
            end)
          end
        end
        rb:SetPropertyBlock(mpb)
        stats.mpb = stats.mpb + 1
      end)
      -- sprite-sheet particles point into the game's atlases (not copied)
      pcall(function()
        if tostring(ra:GetType().Name) == "ParticleSystemRenderer" then stats.psr = (stats.psr or 0) + 1 end
      end)
      if copyTextures then
        local mats = rb.sharedMaterials
        local out = {}
        for m = 0, mats.Length - 1 do
          local mat = mats[m]
          out[m + 1] = mat ~= nil and pinMaterial(mat, stats) or mat
        end
        rb.sharedMaterials = tolua.toarray(out, MaterialT)
      end
    end
  end)
  if not ok then stats.err = tostring(err) end
  pcall(function()
    local systems = src:GetComponentsInChildren(PS_T, true)
    for k = 0, systems.Length - 1 do
      local tsa = systems[k].textureSheetAnimation
      -- mode 1 = Sprites
      if tsa.enabled and tostring(tsa.mode) == "Sprites" or (tsa.enabled and tonumber(tsa.mode) == 1) then
        stats.sprites = (stats.sprites or 0) + 1
      end
    end
  end)
  return stats
end

-- a short fingerprint of an effect's look right now: its renderers'
-- materials and textures, property blocks and particle start colours. A skill
-- skin can use the same effect file with other materials or colours, and set
-- them a little after the effect appears.
local function lookOf(go)
  local parts = {}
  pcall(function()
    local rs = go:GetComponentsInChildren(RendererT, true)
    parts[#parts + 1] = "r" .. rs.Length
    for k = 0, math.min(rs.Length, 64) - 1 do
      local r = rs[k]
      pcall(function()
        local mats = r.sharedMaterials
        for m = 0, mats.Length - 1 do
          local mat = mats[m]
          if mat ~= nil then
            parts[#parts + 1] = tostring(mat:GetInstanceID())
            pcall(function() local t = mat.mainTexture; if t ~= nil then parts[#parts + 1] = "t" .. t:GetInstanceID() end end)
          end
        end
      end)
      pcall(function()
        local mpb = newMPB()
        r:GetPropertyBlock(mpb)
        if not mpb.isEmpty then
          parts[#parts + 1] = "b"
          for _, n in ipairs({"_Color", "_TintColor", "_BaseColor", "_MainColor"}) do
            pcall(function()
              local c = mpb:GetColor(n)
              parts[#parts + 1] = string.format("%.2f,%.2f,%.2f", c.r, c.g, c.b)
            end)
          end
          pcall(function() local t = mpb:GetTexture("_MainTex"); if t ~= nil then parts[#parts + 1] = "t" .. t:GetInstanceID() end end)
        end
      end)
    end
  end)
  pcall(function()
    local ps = go:GetComponentsInChildren(PS_T, true)
    for k = 0, math.min(ps.Length, 64) - 1 do
      pcall(function()
        local c = ps[k].main.startColor.color
        parts[#parts + 1] = string.format("c%.2f,%.2f,%.2f", c.r, c.g, c.b)
      end)
    end
  end)
  -- short: a hash of the whole list
  local h = 5381
  local str = table.concat(parts, "|")
  for i = 1, #str do h = (h * 33 + str:byte(i)) % 4294967296 end
  return string.format("%08x", h)
end
M._lookOf = lookOf

-- clone an effect's GameObject into the inactive holder and strip game scripts
function FxRec:MakeTemplate(go)
  local holder = self:Holder()
  local ok, tpl = pcall(function() return UnityEngine.Object.Instantiate(go, holder.transform) end)
  if not ok or tpl == nil then return nil, tpl end
  local st = pinLook(go, tpl, self.copyTextures)
  self.templateLogs = (self.templateLogs or 0) + 1
  if self.templateLogs <= 5 or st.err or st.texFail > 0 or st.matFail > 0 then
    plog.log("effects recording: template %s: %d renderers, %d property blocks (%d textures), %d materials, %d textures copied (%d rendered)%s%s%s%s",
      tostring(go.name), st.renderers, st.mpb, st.mpbTex or 0, st.materials, st.textures, st.blits or 0,
      (st.sprites or 0) > 0 and string.format(", %d sprite-sheet particle systems (use game atlases, may go white later)", st.sprites) or "",
      st.texFail > 0 and string.format(", %d texture copies failed (%s)", st.texFail, tostring(st.texErr)) or "",
      st.matFail > 0 and string.format(", %d material copies failed (%s)", st.matFail, tostring(st.matErr)) or "",
      st.err and (", error: " .. st.err) or "")
  end
  pcall(function()
    local comps = tpl:GetComponentsInChildren(MB_T, true)
    for k = 0, comps.Length - 1 do
      pcall(UnityEngine.Object.DestroyImmediate, comps[k])
    end
  end)
  return tpl
end

function FxRec:Begin()
  self:Clear()
  self.recording = true
  self.lookChanges = 0
  self.lastLog = nil
  self.failed = 0
  self.pollWarned = false
  -- what happened at each stage, for poser.log
  self.stats = {polls = 0, live = 0, withGo = 0, far = 0, maxLive = 0}
  local mgr = effectManager()
  local dict, how = nil, "no manager"
  if mgr then dict, how = effectDict(mgr) end
  plog.log("effects recording: started (manager %s, EffectDict %s)", tostring(mgr ~= nil), dict and how or ("missing: " .. tostring(how)))
end

-- poll the live effects at recorder time t; center = your character's position
function FxRec:Sample(t, center)
  if not self.recording then return end
  local ok, live = pcall(liveEffects)
  if not ok then
    if not self.pollWarned then self.pollWarned = true; plog.log("effects recording: can't read effects: %s", tostring(live)) end
    return
  end
  local st = self.stats or {polls = 0, live = 0, withGo = 0, far = 0, maxLive = 0}
  self.stats = st
  st.polls = st.polls + 1
  local seen = {}
  local nlive = 0
  for uid, eff in pairs(live) do
    nlive = nlive + 1
    local rec = self.byUid[uid]
    local gok, go = pcall(effectGo, eff)
    if not gok and not self.goWarned then
      self.goWarned = true
      plog.log("effects recording: GetGo failed: %s", tostring(go))
    end
    if gok and go ~= nil and isAlive(go) then
      st.withGo = st.withGo + 1
      local tok, tr = pcall(readTransform, go)
      if tok then
        if not rec then
          local dx, dy, dz = tr[1] - center.x, tr[2] - center.y, tr[3] - center.z
          local near = dx * dx + dy * dy + dz * dz <= self.radius * self.radius
          if not near then st.far = st.far + 1 end
          if near and #self.effects < self.maxTemplates then
            local addr = effectAddr(eff)
            local tkey = addr
            if tkey == "?" then
              -- same effect type = same prefab name ("x(Clone)", "x (Clone)")
              local nok, nm = pcall(function() return tostring(go.name) end)
              tkey = nok and ("name:" .. nm:gsub("%s*%(Clone%)%s*$", "")) or uid
            end
            local addrKey = tkey
            local look = lookOf(go)
            tkey = addrKey .. "#" .. look
            local tpl = self.templates[tkey]
            if not tpl then
              local err
              tpl, err = self:MakeTemplate(go)
              if tpl then self.templates[tkey] = tpl
              else self.failed = self.failed + 1; if self.failed <= 3 then plog.log("effects recording: can't copy effect: %s", tostring(err)) end end
            end
            if tpl then
              rec = {uid = uid, tkey = tkey, addr = addrKey, look = look, start = t, stop = t, keys = {}}
              self.effects[#self.effects + 1] = rec
              self.byUid[uid] = rec
            end
          end
        end
        if rec and rec.addr and not rec.lookChecked and t - rec.start >= M.LOOK_DELAY then
          -- the look a little later (a skin's materials/colours set after it appeared)
          rec.lookChecked = true
          local look = lookOf(go)
          if look ~= rec.look then
            local key = rec.addr .. "#" .. look
            local tpl = self.templates[key]
            if not tpl then
              tpl = self:MakeTemplate(go)
              if tpl then self.templates[key] = tpl end
            end
            if tpl then
              self.lookChanges = (self.lookChanges or 0) + 1
              if self.lookChanges <= 5 then
                plog.log("effects recording: %s changed its look %.2fs after it appeared: copied again", tostring(go.name), t - rec.start)
              end
              rec.tkey, rec.look = key, look
            end
          end
        end
        if rec then
          rec.keys[#rec.keys + 1] = {t, tr}
          rec.stop = t
          seen[uid] = true
        end
      end
    end
  end
  -- effects that went away end here
  for uid, rec in pairs(self.byUid) do
    if not seen[uid] then self.byUid[uid] = nil end
  end
  st.live = st.live + nlive
  st.maxLive = math.max(st.maxLive, nlive)
  -- a progress line every ~2 s for the first few seconds
  if st.polls % 60 == 1 and st.polls <= 181 then
    plog.log("effects recording: poll %d: %d live effects (%d near you recorded so far, %d copies failed, entries read via %s)",
      st.polls, nlive, #self.effects, self.failed or 0, tostring(M.kvMethod))
  end
end

function FxRec:End()
  self.recording = false
  self.byUid = {}
  local n = 0
  local perAddr, multi = {}, 0
  for key in pairs(self.templates) do
    n = n + 1
    local addr = tostring(key):match("^(.-)#") or key
    perAddr[addr] = (perAddr[addr] or 0) + 1
    if perAddr[addr] == 2 then multi = multi + 1 end
  end
  plog.log("effects recording: %d effects changed their look after appearing, %d effect files seen with more than one look",
    self.lookChanges or 0, multi)
  local st = self.stats or {}
  plog.log("effects recording: %d effects, %d distinct (polls %s, most live at once %s, samples with a GameObject %s, too far %s, copy failures %s)",
    #self.effects, n, tostring(st.polls), tostring(st.maxLive), tostring(st.withGo), tostring(st.far), tostring(self.failed))
end

local function lerpTr(a, b, u)
  local out = {}
  for k = 1, 10 do out[k] = a[k] + (b[k] - a[k]) * u end
  -- rotation: keep the shortest path and normalize
  local d = a[4] * b[4] + a[5] * b[5] + a[6] * b[6] + a[7] * b[7]
  if d < 0 then for k = 4, 7 do out[k] = a[k] - (b[k] + a[k]) * u end end
  local l = math.sqrt(out[4] ^ 2 + out[5] ^ 2 + out[6] ^ 2 + out[7] ^ 2)
  if l > 1e-9 then for k = 4, 7 do out[k] = out[k] / l end end
  return out
end

local function sampleKeys(keys, t)
  local n = #keys
  if n == 0 then return nil end
  if t <= keys[1][1] then return keys[1][2] end
  if t >= keys[n][1] then return keys[n][2] end
  local lo, hi = 1, n
  while hi - lo > 1 do
    local mid = math.floor((lo + hi) / 2)
    if keys[mid][1] <= t then lo = mid else hi = mid end
  end
  local a, b = keys[lo], keys[hi]
  local u = (b[1] > a[1]) and (t - a[1]) / (b[1] - a[1]) or 0
  return lerpTr(a[2], b[2], u)
end
M._sampleKeys = sampleKeys

-- advance an instance's particles to `age` seconds
local function simulateTo(inst, age, playing)
  local systems = inst.systems
  if not systems then
    systems = {}
    pcall(function()
      local arr = inst.go:GetComponentsInChildren(PS_T, true)
      for k = 0, arr.Length - 1 do systems[#systems + 1] = arr[k] end
    end)
    inst.systems = systems
  end
  local incremental = playing and inst.simT and age >= inst.simT and age - inst.simT < 0.5
  local step = incremental and (age - inst.simT) or age
  for _, ps in ipairs(systems) do
    pcall(function() PS_Simulate:Call(ps, step, false, not incremental, true) end)
  end
  inst.simT = age
end

-- show the effects active at recording time t. place(p, q) -> p, q moves
-- them with their track (a take played somewhere else)
function FxRec:Apply(t, playing, place)
  local root
  for idx, rec in ipairs(self.effects) do
    local inst = self.instances[idx]
    local active = t >= rec.start and t <= rec.stop + 0.05
    if active then
      local tpl = self.templates[rec.tkey]
      if not inst and tpl and isAlive(tpl) then
        root = root or self:PlayRoot()
        local ok, go = pcall(function() return UnityEngine.Object.Instantiate(tpl, root.transform) end)
        if ok and go then
          inst = {go = go}
          self.instances[idx] = inst
        elseif not self.playWarned then
          self.playWarned = true
          plog.log("effects playback: can't copy template: %s", tostring(go))
        end
      end
      if inst and isAlive(inst.go) then
        local tr = sampleKeys(rec.keys, t)
        if tr then
          pcall(function()
            local tf = inst.go.transform
            local p, q = {x = tr[1], y = tr[2], z = tr[3]}, {x = tr[4], y = tr[5], z = tr[6], w = tr[7]}
            if place then p, q = place(p, q) end
            tf.position = Vector3.New(p.x, p.y, p.z)
            tf.rotation = Quaternion.New(q.x, q.y, q.z, q.w)
            tf.localScale = Vector3.New(tr[8], tr[9], tr[10])
          end)
        end
        if not inst.shown then inst.go:SetActive(true); inst.shown = true end
        simulateTo(inst, t - rec.start, playing)
      end
    elseif inst and inst.shown and isAlive(inst.go) then
      inst.go:SetActive(false)
      inst.shown = false
      inst.simT = nil
    end
  end
end

function FxRec:Hide()
  for _, inst in pairs(self.instances) do
    if inst.shown and isAlive(inst.go) then inst.go:SetActive(false) end
    inst.shown = false
    inst.simT = nil
  end
end

function FxRec:Count() return #self.effects end

------------------------------------------------------------------------------
-- saving and loading
------------------------------------------------------------------------------

local function round(v) return math.floor(v * 10000 + 0.5) / 10000 end

function FxRec:Serialize()
  local out = {}
  for _, rec in ipairs(self.effects) do
    if tonumber(rec.addr or rec.tkey) then  -- effects known only by name can't be reloaded
      local keys = {}
      for i, k in ipairs(rec.keys) do
        local tr = {}
        for j = 1, 10 do tr[j] = round(k[2][j]) end
        keys[i] = {round(k[1]), tr}
      end
      out[#out + 1] = {addr = rec.addr or rec.tkey, start = rec.start, stop = rec.stop, keys = keys}
    end
  end
  return {version = 1, effects = out}
end

function FxRec:Deserialize(data)
  self:Clear()
  if type(data) ~= "table" or type(data.effects) ~= "table" then return 0 end
  local pending = {}
  for _, e in ipairs(data.effects) do
    if type(e) == "table" and tonumber(e.addr) and type(e.start) == "number" and type(e.stop) == "number" and type(e.keys) == "table" then
      local keys = {}
      for _, k in ipairs(e.keys) do
        if type(k) == "table" and type(k[1]) == "number" and type(k[2]) == "table" and #k[2] == 10 then keys[#keys + 1] = k end
      end
      if #keys > 0 then
        local tkey = tostring(e.addr)
        self.effects[#self.effects + 1] = {tkey = tkey, start = e.start, stop = e.stop, keys = keys}
        pending[tkey] = true
      end
    end
  end
  self.toLoad = {}
  for tkey in pairs(pending) do self.toLoad[#self.toLoad + 1] = {tkey = tkey} end
  self.loadStats = {ok = 0, failed = 0, total = #self.toLoad}
  return #self.effects
end

-- game calls for spawning an effect by address
local Spawn
local function spawner()
  if Spawn ~= nil then return Spawn or nil end
  local ok, r = pcall(function()
    local CtxT = typeof('Panda.ZGame.EffectContext')
    local MgrT = typeof('Panda.ZEffect.ZEffectManager')
    return {
      rent = tolua.getmethod(CtxT, 'Rent', typeof('System.UInt32'), typeof('Panda.ZGame.EffectContext+EEffectType'), typeof('Panda.ZGame.EShowInfoType')),
      t0 = System.Enum.ToObject(typeof('Panda.ZGame.EffectContext+EEffectType'), 0),
      s0 = System.Enum.ToObject(typeof('Panda.ZGame.EShowInfoType'), 0),
      pos = tolua.getproperty(CtxT, 'Position'),
      add = tolua.getmethod(MgrT, 'AddEffect', CtxT),
      get = tolua.getmethod(MgrT, 'GetEffect', typeof('System.Int64')),
      remove = tolua.getmethod(MgrT, 'RemoveEffect', typeof('System.Int64')),
    }
  end)
  if not ok then plog.log("effects loading: can't spawn effects in this build: %s", tostring(r)) end
  Spawn = ok and r or false
  return Spawn or nil
end

M._setSpawner = function(sp) Spawn = sp end  -- tests

-- call every frame after Deserialize until it returns false: spawns the saved
-- effects a few at a time and turns them into templates
local LOAD_AT_ONCE, LOAD_TIMEOUT, SETTLE_FRAMES = 4, 10, 2
function FxRec:TickLoad(now)
  local list = self.toLoad
  if not list or #list == 0 then return false end
  local sp = spawner()
  local mgr = effectManager()
  if not (sp and mgr) then
    plog.log("effects loading: skipped (%d effects)", #list)
    self.toLoad = nil
    return false
  end
  local active = 0
  for i = #list, 1, -1 do
    local job = list[i]
    if job.uid then
      local done, why
      local go
      local gok, eff = pcall(sp.get.Call, sp.get, mgr, job.uid)
      if gok and eff ~= nil then
        local ok2, g = pcall(effectGo, eff)
        if ok2 and (type(g) == "userdata" or type(g) == "table") then go = g end
      end
      if go ~= nil and isAlive(go) then
        job.frames = (job.frames or 0) + 1
        if job.frames >= SETTLE_FRAMES then
          local tpl, err = self:MakeTemplate(go)
          if tpl then self.templates[job.tkey] = tpl; done = true else why = tostring(err) end
        end
      elseif now - job.t0 > LOAD_TIMEOUT then
        why = "didn't load"
      end
      if done or why then
        pcall(sp.remove.Call, sp.remove, mgr, job.uid)
        table.remove(list, i)
        if done then self.loadStats.ok = self.loadStats.ok + 1
        else
          self.loadStats.failed = self.loadStats.failed + 1
          if self.loadStats.failed <= 3 then plog.log("effects loading: effect %s: %s", job.tkey, why) end
        end
      else
        active = active + 1
      end
    end
  end
  for _, job in ipairs(list) do
    if active >= LOAD_AT_ONCE then break end
    if not job.uid then
      local ok, err = pcall(function()
        local ctx = sp.rent:Call(tonumber(job.tkey), sp.t0, sp.s0)
        sp.pos:Set(ctx, Vector3.New(0, -10000, 0), nil)  -- out of sight
        job.uid = sp.add:Call(mgr, ctx)
      end)
      job.t0 = now
      if not ok then
        job.uid = nil
        job.failedSpawn = true
        if not self.spawnWarned then self.spawnWarned = true; plog.log("effects loading: can't spawn effect %s: %s", job.tkey, tostring(err)) end
      else
        active = active + 1
      end
    end
  end
  -- jobs that couldn't even be spawned
  for i = #list, 1, -1 do
    if list[i].failedSpawn then table.remove(list, i); self.loadStats.failed = self.loadStats.failed + 1 end
  end
  if #list == 0 then
    local st = self.loadStats
    plog.log("effects loading: %d of %d effects ready (%d failed)", st.ok, st.total, st.failed)
    self.toLoad = nil
    return false
  end
  return true
end

function FxRec:Loading()
  return self.toLoad ~= nil and #self.toLoad > 0
end

function FxRec:Clear()
  for id, tex in pairs(texCopies) do pcall(UnityEngine.Object.Destroy, tex); texCopies[id] = nil end
  for _, inst in pairs(self.instances) do pcall(UnityEngine.Object.Destroy, inst.go) end
  for _, tpl in pairs(self.templates) do pcall(UnityEngine.Object.Destroy, tpl) end
  self.instances, self.templates, self.effects, self.byUid = {}, {}, {}, {}
  self.toLoad = nil
end

return M
