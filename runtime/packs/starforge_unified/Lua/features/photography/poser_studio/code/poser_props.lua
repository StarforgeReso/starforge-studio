-- Local-only homestead furniture for photo mode.
--
-- The catalog comes from the game's HousingItems table (id, name, type,
-- ModelID). Pieces are plain client-side models made with
-- Z.ModelManager:GenerateNormalModelByLua and released with
-- RecycleModelByLua: no homestead / build request is ever sent, nothing is
-- saved, and only this client sees them. They're removed when the poser shuts
-- down (leaving photo mode or reloading).

local plog = require 'ext.camera.poser_log'

local M = {}

-- the game's Lua table names follow its file names; try the likely spellings
local ITEM_TABLES = {"HousingItemsMgr", "HousingItemsTableMgr"}
local TYPE_TABLES = {"HousingItemsTypeMgr", "HousingItemsTypeTableMgr"}

local function getTable(names)
  for _, n in ipairs(names) do
    local ok, t = pcall(function() return Z.TableMgr.GetTable(n) end)
    if ok and t then return t, n end
  end
end

local function rows(tbl)
  local ok, datas = pcall(function() return tbl.GetDatas() end)
  if not ok or datas == nil then return {} end
  local out = {}
  pcall(function() for _, v in pairs(datas) do out[#out + 1] = v end end)
  return out
end

local function field(row, name)
  local ok, v = pcall(function() return row[name] end)
  if ok then return v end
end

-- The furniture table's own Name is an internal (Chinese) name; the item table
-- has the localized name and the icon the game's UI shows, under the same id.
local itemTbl
local function itemRow(id)
  if itemTbl == nil then itemTbl = getTable({"ItemTableMgr"}) or false end
  if not itemTbl then return nil end
  local ok, row = pcall(function() return itemTbl.GetRow(id, true) end)
  if ok and row then return row end
end

local function nonEmpty(v) if v ~= nil and v ~= "" then return tostring(v) end end

-- {categories = {{id, name, items = {{id, name, modelId}}}}, count}
function M.LoadCatalog()
  local itemTbl, itemName = getTable(ITEM_TABLES)
  if not itemTbl then
    plog.log("furniture: no HousingItems table found (tried %s)", table.concat(ITEM_TABLES, ", "))
    return nil
  end
  local typeNames, typeSort = {}, {}
  local typeTbl = getTable(TYPE_TABLES)
  if typeTbl then
    for _, r in ipairs(rows(typeTbl)) do
      local id = field(r, "Id")
      if id then
        typeNames[id] = field(r, "Name")
        typeSort[id] = field(r, "Sort") or id
      end
    end
  end

  local byType, cats, count = {}, {}, 0
  for _, r in ipairs(rows(itemTbl)) do
    local id, modelId = field(r, "Id"), field(r, "ModelID")
    if id and type(modelId) == "number" and modelId > 0 then
      local t = field(r, "Type") or 0
      local cat = byType[t]
      if not cat then
        local tn = typeNames[t]
        cat = {id = t, name = (tn and tn ~= "") and tostring(tn) or ("Type " .. tostring(t)), sort = typeSort[t] or t, items = {}}
        byType[t] = cat
        cats[#cats + 1] = cat
      end
      local ir = itemRow(id)
      cat.items[#cat.items + 1] = {
        id = id, modelId = modelId, sort = field(r, "SortId") or id,
        name = nonEmpty(ir and field(ir, "Name")) or nonEmpty(field(r, "Name")) or ("#" .. tostring(id)),
        icon = ir and nonEmpty(field(ir, "Icon")) or nil,
      }
      count = count + 1
    end
  end
  table.sort(cats, function(a, b) if a.sort ~= b.sort then return a.sort < b.sort end return a.id < b.id end)
  for _, c in ipairs(cats) do
    table.sort(c.items, function(a, b) if a.sort ~= b.sort then return a.sort < b.sort end return a.id < b.id end)
  end
  local withIcon, sample = 0, nil
  for _, c in ipairs(cats) do
    for _, it in ipairs(c.items) do
      if it.icon then withIcon = withIcon + 1; sample = sample or it.icon end
    end
  end
  plog.log("furniture: %d items in %d categories (table %s), %d with item names/icons, e.g. icon %s",
    count, #cats, itemName, withIcon, tostring(sample))
  return {categories = cats, count = count}
end

-- The icon to show for an item: what the game's own UI passes to its raw
-- images (rimg_icon:SetImage(itemsVM.GetItemIcon(id)), e.g. home_show_grid_item):
-- a bare asset name, no folder. GetItemIcon also picks gender/localized icons.
local itemsVM
function M.IconName(item)
  if item.iconName ~= nil then return item.iconName or nil end
  if itemsVM == nil then
    local ok, vm = pcall(function() return Z.VMMgr.GetVM("items") end)
    itemsVM = ok and vm or false
  end
  local name
  if itemsVM and type(itemsVM.GetItemIcon) == "function" then
    local ok, v = pcall(itemsVM.GetItemIcon, item.id)
    if ok and type(v) == "string" and v ~= "" then name = v end
  end
  name = name or item.icon
  item.iconName = name or false
  return name
end

------------------------------------------------------------------------------
-- wallpapers: housing items of type 301 (partition wallpaper) and 102 (house
-- wallpaper); their TextureId points at HomeTextureTable, whose Texture is a
-- material asset name (e.g. mi_home_wall_3m_stone01)
------------------------------------------------------------------------------

local WALLPAPER_TYPES = {
  {id = 301, name = "Partition wallpaper"},
  {id = 102, name = "Wallpaper"},
  {id = 101, name = "Floor"},
}

function M.LoadWallpapers()
  local itemTblW = getTable(ITEM_TABLES)
  local texTbl = getTable({"HomeTextureTableMgr"})
  if not (itemTblW and texTbl) then
    plog.log("wallpaper: tables not found (items %s, textures %s)", tostring(itemTblW ~= nil), tostring(texTbl ~= nil))
    return nil
  end
  local typeNames = {}
  local typeTbl = getTable(TYPE_TABLES)
  if typeTbl then
    for _, r in ipairs(rows(typeTbl)) do
      local id = field(r, "Id")
      if id then typeNames[id] = field(r, "Name") end
    end
  end
  local cats, byType = {}, {}
  for _, wt in ipairs(WALLPAPER_TYPES) do
    local tn = typeNames[wt.id]
    local cat = {id = wt.id, name = (tn and tn ~= "") and tostring(tn) or wt.name, sort = #cats,
      items = {{id = 0, name = "Original", reset = true, sort = -1}}}
    byType[wt.id] = cat
    cats[#cats + 1] = cat
  end
  local count = 0
  for _, r in ipairs(rows(itemTblW)) do
    local cat = byType[field(r, "Type")]
    local texId = field(r, "TextureId")
    if cat and texId and texId ~= 0 then
      local trow
      pcall(function() trow = texTbl.GetRow(texId, true) end)
      local mat = trow and field(trow, "Texture")
      if mat and mat ~= "" then
        local id = field(r, "Id")
        local ir = itemRow(id)
        cat.items[#cat.items + 1] = {
          id = id, material = tostring(mat), isWallpaper = true, sort = field(r, "SortId") or id,
          name = nonEmpty(ir and field(ir, "Name")) or nonEmpty(field(r, "Name")) or tostring(mat),
          icon = ir and nonEmpty(field(ir, "Icon")) or nil,
        }
        count = count + 1
      end
    end
  end
  for _, c in ipairs(cats) do
    table.sort(c.items, function(a, b) if a.sort ~= b.sort then return a.sort < b.sort end return a.id < b.id end)
  end
  plog.log("wallpaper: %d wallpapers/floors", count)
  return {categories = cats, count = count}
end

local RenderCompT, RenderMatT, RC_Switch, RC_Reset, RC_Renderers, RM_Mats, RC_get
pcall(function()
  RenderCompT = typeof('Panda.ZGame.RenderCompBase')
  RenderMatT = typeof('Panda.ZGame.ZModelRenderMatBase')
  RC_Switch = tolua.getmethod(RenderCompT, 'SwitchMaterials', typeof('System.UInt32'), typeof('System.Int32'), typeof('System.String'))
  RC_Reset = tolua.getmethod(RenderCompT, 'ResetMaterials', typeof('System.UInt32'), typeof('System.Boolean'))
  RC_Renderers = tolua.getproperty(RenderCompT, 'Renderers')
  RM_Mats = tolua.getproperty(RenderMatT, 'RenderSharedMaterials')
end)
local ALL_PARTS = 4294967295  -- render-part mask: every part

------------------------------------------------------------------------------
-- a spawned piece; same interface as the poser's lights (GetPos/SetPos/...)
------------------------------------------------------------------------------

local Prop = {}
Prop.__index = Prop
local propCount = 0

local function v3(p) return Vector3.New(p.x, p.y, p.z) end
local function q4(q) return Quaternion.New(q.x, q.y, q.z, q.w) end

function M.Spawn(item, pos, rot)
  propCount = propCount + 1
  local self = setmetatable({
    item = item, name = item.name, isProp = true, serial = propCount,
    pos = {x = pos.x, y = pos.y, z = pos.z}, rot = {x = rot.x, y = rot.y, z = rot.z, w = rot.w},
  }, Prop)
  local pre = System.Action_Panda_ZGame_ZModel(function(model)
    model:SetAttrGoPosition(v3(self.pos))
    model:SetAttrGoRotation(q4(self.rot))
  end)
  local ok, model = pcall(function() return Z.ModelManager:GenerateNormalModelByLua(item.modelId, pre) end)
  if not ok or model == nil then
    plog.log("furniture: can't create model %s for %s: %s", tostring(item.modelId), item.name, tostring(model))
    return nil
  end
  self.model = model
  self:Place()
  self:NoCollide()
  plog.log("furniture: spawned %s (item %s, model %s)", item.name, tostring(item.id), tostring(item.modelId))
  return self
end

-- spawned pieces don't collide: you, the camera and NPCs go through them.
-- A furniture model's collision is ColliderProxy components (ZPhysx.Unity) on
-- its GameObject (ModelGoComp -> ModelGameObject -> Go); each is switched off,
-- with its PhysX collider, and so is any plain Unity collider. Models load
-- after Spawn and the game may switch them back on, so Tick checks again every
-- half second. What was switched off is switched back on before the model goes
-- back to the game's pool (Destroy): a real house item may get it next.
local offCache = {}
local function method(T, name, argT)
  local key = tostring(T) .. "." .. name
  local m = offCache[key]
  if m == nil then
    local ok, r = pcall(function()
      if argT then return tolua.getmethod(T, name, typeof(argT)) end
      return tolua.getmethod(T, name)
    end)
    m = ok and r or false
    offCache[key] = m
  end
  return m or nil
end
local function setOn(obj, on)
  -- a component (Behaviour.enabled), else a PhysX collider (Enabled)
  local m = method(obj:GetType(), 'set_enabled', 'System.Boolean') or method(obj:GetType(), 'set_Enabled', 'System.Boolean')
  if not m then return false end
  return (pcall(function() m:Call(obj, on) end))
end

function Prop:GameObject()
  local ok, go = pcall(function()
    local comp = tolua.getmethod(self.model:GetType(), 'get_ModelGoComp'):Call(self.model)
    local mgo = tolua.getmethod(comp:GetType(), 'get_ModelGameObject'):Call(comp)
    return tolua.getmethod(mgo:GetType(), 'get_Go'):Call(mgo)
  end)
  return ok and go or nil
end

-- What lights a piece carries, for the log: component kinds, and every
-- Light / MultiLight with its settings (furniture lamps light characters
-- differently from the poser's lights; this shows how they're set up)
local LIGHT_PROPS = {"type", "color", "intensity", "range", "spotAngle", "shadows", "cullingMask",
  "renderingLayerMask", "bounceIntensity", "renderMode", "lightmapBakeType", "colorTemperature", "useColorTemperature"}
local MULTI_FIELDS = {"lightLayer", "isGridLow", "isCastShadow", "type", "maxDistance", "falloffExponent",
  "specularScale", "inverseSquared", "IsReflection"}
function M.LightInfo(go)
  local out = {}
  local kinds, order = {}, {}
  pcall(function()
    local arr = go:GetComponentsInChildren(typeof('UnityEngine.Component'), true)
    for k = 0, arr.Length - 1 do
      local n = tostring(arr[k]:GetType():ToString())
      if not kinds[n] then order[#order + 1] = n end
      kinds[n] = (kinds[n] or 0) + 1
    end
  end)
  local parts = {}
  for _, n in ipairs(order) do parts[#parts + 1] = kinds[n] > 1 and (n .. " x" .. kinds[n]) or n end
  out[#out + 1] = "components: " .. table.concat(parts, ", ")
  local function show(v)
    if type(v) == "userdata" or type(v) == "table" then
      local ok, r = pcall(function() return string.format("(%.2f,%.2f,%.2f,%.2f)", v.r, v.g, v.b, v.a) end)
      if ok then return r end
    end
    return tostring(v)
  end
  pcall(function()
    local arr = go:GetComponentsInChildren(typeof('UnityEngine.Light'), true)
    for k = 0, arr.Length - 1 do
      local l, vals = arr[k], {}
      for _, name in ipairs(LIGHT_PROPS) do
        local ok, v = pcall(function() return tolua.getproperty(typeof('UnityEngine.Light'), name):Get(l, nil) end)
        if ok then vals[#vals + 1] = name .. "=" .. show(v) end
      end
      local okn, nm = pcall(function() return l.gameObject.name end)
      out[#out + 1] = string.format("Light %s: %s", okn and tostring(nm) or "?", table.concat(vals, " "))
    end
  end)
  pcall(function()
    local T = typeof('Bokura.Rendering.MultiLight')
    local arr = go:GetComponentsInChildren(T, true)
    for k = 0, arr.Length - 1 do
      local m, vals = arr[k], {}
      for _, name in ipairs(MULTI_FIELDS) do
        local ok, v = pcall(function() return tolua.getfield(T, name):Get(m) end)
        if ok then vals[#vals + 1] = name .. "=" .. show(v) end
      end
      out[#out + 1] = "MultiLight: " .. table.concat(vals, " ")
    end
  end)
  pcall(function()
    local T = typeof('VolumeLightObject')
    local arr = go:GetComponentsInChildren(T, true)
    for k = 0, arr.Length - 1 do
      local m, vals = arr[k], {}
      for _, name in ipairs({"Resolution", "IsEssential", "IsBakeLight", "FalloffExponent", "MaxDistance", "ShadowStrength",
          "Type", "UpdateRealtimeShadow", "VisibleLightIndex", "drawLightSwitch"}) do
        local ok, v = pcall(function() return tolua.getfield(T, name):Get(m) end)
        if ok then vals[#vals + 1] = name .. "=" .. show(v) end
      end
      out[#out + 1] = "VolumeLightObject: " .. table.concat(vals, " ")
    end
  end)
  return out
end

local loggedLights = {}
function Prop:LogLights(go)
  if self.lightsLogged then return end
  self.lightsLogged = true
  local id = tostring(self.item.id)
  if loggedLights[id] then return end
  loggedLights[id] = true
  for _, line in ipairs(M.LightInfo(go)) do plog.log("furniture: %s: %s", self.name, line) end
end

-- switches off what collides; returns how many things are off now
function Prop:NoCollide()
  self.offList = self.offList or {}
  local seen, proxies, unity = {}, 0, 0
  for _, o in ipairs(self.offList) do seen[o] = true end
  local function off(o)
    if o == nil then return false end
    if setOn(o, false) then
      if not seen[o] then seen[o] = true; table.insert(self.offList, o) end
      return true
    end
    return false
  end
  local go = self:GameObject()
  -- (its lights go in the log once it has loaded: a second after it appears)
  if go and self.spawnedAt and self.lastTick and self.lastTick - self.spawnedAt > 1 then self:LogLights(go) end
  if go then
    pcall(function()
      local arr = go:GetComponentsInChildren(typeof('ZPhysx.Unity.ColliderProxy'), true)
      for k = 0, arr.Length - 1 do
        local p = arr[k]
        if off(p) then proxies = proxies + 1 end
        local okc, c = pcall(function() return tolua.getmethod(p:GetType(), 'get_Collider'):Call(p) end)
        if okc then off(c) end
      end
    end)
    pcall(function()
      local arr = go:GetComponentsInChildren(typeof('UnityEngine.Collider'), true)
      for k = 0, arr.Length - 1 do if off(arr[k]) then unity = unity + 1 end end
    end)
  end
  -- (the model's own collider, for models that have one)
  pcall(function()
    local comp = tolua.getmethod(self.model:GetType(), 'get_ModelGoComp'):Call(self.model)
    off(tolua.getmethod(comp:GetType(), 'get_Collider'):Call(comp))
  end)
  local n = proxies + unity
  if n > (self.offCount or 0) then
    plog.log("furniture: %s doesn't collide (%d collider proxies, %d Unity colliders off%s)", self.name, proxies, unity,
      go and "" or ", no GameObject found")
    self.offCount = n
    self.collideOff = true
  end
  -- (not at once: the model loads a moment after Spawn)
  if not go and not self.noGoLogged and self.spawnedAt and self.lastTick and self.lastTick - self.spawnedAt > 10 then
    self.noGoLogged = true
    plog.log("furniture: %s: its GameObject can't be found", self.name)
  end
  return n > 0
end

function Prop:Tick(t)
  if self.released or not self.model then return end
  if t < (self.nextCollide or 0) then return end
  self.nextCollide = t + 0.5
  self.spawnedAt = self.spawnedAt or t
  self.lastTick = t
  if not self:NoCollide() and not self.collideOff and not self.collideWarned and t - self.spawnedAt > 10 then
    self.collideWarned = true
    plog.log("furniture: %s: no collider found after 10 s (it may not have one)", self.name)
  end
end

function Prop:Place()
  pcall(function()
    self.model:SetAttrGoPosition(v3(self.pos))
    self.model:SetAttrGoRotation(q4(self.rot))
  end)
end

-- a recycled model may be reused by the game for something else, so only our
-- own flag says whether this piece still exists
function Prop:Alive() return self.model ~= nil and not self.released end
function Prop:GetPos() return {x = self.pos.x, y = self.pos.y, z = self.pos.z} end
function Prop:GetRot() return {x = self.rot.x, y = self.rot.y, z = self.rot.z, w = self.rot.w} end
function Prop:SetPos(p) self.pos = {x = p.x, y = p.y, z = p.z}; self:Place() end
function Prop:SetRot(q)
  local l = math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w)
  if l < 1e-8 then return end
  self.rot = {x = q.x / l, y = q.y / l, z = q.z / l, w = q.w / l}
  self:Place()
end
function Prop:Rotatable() return true end
function Prop:Describe() return string.format("furniture  #%s  (local only)", tostring(self.item.id)) end
function Prop:MarkerLabel(selected)
  if selected then return "<color=#ffd54a><size=32>■</size></color>" end
  return "<color=#c9a26b><size=24>■</size></color>"
end

function Prop:RenderComp()
  return tolua.getmethod(self.model:GetType(), 'get_RenderComp'):Call(self.model)
end

-- the material slot to wallpaper: one whose current material is a wall/floor
-- material, else the first
function Prop:WallpaperSlot(rc)
  local slot, names = 0, {}
  pcall(function()
    local rs = RC_Renderers:Get(rc, nil)
    for k = 0, rs.Length - 1 do
      local mats = RM_Mats:Get(rs[k], nil)
      for m = 0, mats.Length - 1 do
        local mat = mats[m]
        local n = mat ~= nil and tostring(mat.name) or "nil"
        names[#names + 1] = n
        local ln = n:lower()
        if slot == 0 and (ln:find("wall") or ln:find("floor") or ln:find("ground")) then slot = m end
      end
    end
  end)
  return slot, names
end

-- apply a wallpaper item (nil or item.reset = original materials)
function Prop:SetWallpaper(item)
  local ok, err = pcall(function()
    local rc = self:RenderComp()
    if item == nil or item.reset then
      RC_Reset:Call(rc, ALL_PARTS, true)
      self.wallpaper = nil
      return
    end
    local slot, names = self:WallpaperSlot(rc)
    RC_Switch:Call(rc, ALL_PARTS, slot, item.material)
    self.wallpaper = item
    plog.log("wallpaper: %s on %s, slot %d (materials: %s)", item.material, self.name, slot, table.concat(names, ", "))
  end)
  if not ok then plog.log("wallpaper: can't apply to %s: %s", tostring(self.name), tostring(err)) end
  return ok
end

-- apply once the model has loaded (presets)
function Prop:ApplyPendingWallpaper()
  local item = self.pendingWallpaper
  if not item then return end
  local loaded = false
  pcall(function() loaded = self.model.Loaded end)
  if loaded then
    self.pendingWallpaper = nil
    self:SetWallpaper(item)
  end
end

function Prop:Destroy()
  if self.released or not self.model then return end
  self.released = true
  for _, o in ipairs(self.offList or {}) do pcall(setOn, o, true) end
  self.offList = nil
  local ok, err = pcall(function() Z.ModelManager:RecycleModelByLua(self.model) end)
  if not ok then plog.log("furniture: release failed: %s", tostring(err)) end
end

return M
