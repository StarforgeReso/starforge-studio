-- StarForge Scene & Character Hides (`ext.reflection.scene_hides`)
-- Direct pure-reflection port of JP/SEA StellarResonanceModSystem (`GameCharacterHides.Game.cs`):
--   * Uses private EVisibleSource bit 28 on `ZEntityHelper.SetModelRenderVisible` so hides
--     compose cleanly with the game's own Photo Mode sources (0..15) and never collide.
--   * Hides any player's weapon via `ZModelHelper.SetVisilbe(model, visible, 0x6000, EPhoto=1)`.
--   * Supports category hides (Self, Other Players, Friends, Party, Guild, NPCs, Enemies, Weapons)
--     plus per-UID hides. Zero raw memory offsets.

local interop = require("ext.reflection.interop")
local unload = require("ext.utils.unload")

local M = {}

local PRIVATE_VISIBLE_SOURCE = 28
local PHOTO_ALPHA_SOURCE = 1
local WEAPON_RENDER_MASK = 24576 -- 0x6000
local REFRESH_INTERVAL = 0.50

local bound = false
local bindTried = false
local bindError = nil

local fnSetModelRenderVisible = nil
local fnSetVisilbe = nil
local enumSourceType = nil
local enumAlphaType = nil

local CATEGORIES = {
  "me", "other_players", "friends", "party", "guild", "npcs", "enemies", "weapons"
}

local state = {
  categories = {
    me = false,
    other_players = false,
    friends = false,
    party = false,
    guild = false,
    npcs = false,
    enemies = false,
    weapons = false,
  },
  hiddenUids = {},       -- [charIdStr] = true
  appliedBody = {},      -- [uuidStr] = entity
  appliedWeapon = {},    -- [uuidStr] = model
  listener = nil,
  lastTick = 0,
  lastCount = 0,
}

local function nowSec()
  local ok, t = pcall(function() return UnityEngine.Time.realtimeSinceStartup end)
  return (ok and type(t) == "number") and t or os.clock()
end

local function bindOnce()
  if bound then return true end
  if bindTried then return false end
  bindTried = true
  local ok, err = pcall(function()
    local helper = interop.FindType("Panda.ZGame.ZEntityHelper")
    local modelHelper = interop.FindType("Panda.ZGame.ZModelHelper")
    assert(helper ~= nil, "ZEntityHelper not found")
    assert(modelHelper ~= nil, "ZModelHelper not found")

    fnSetModelRenderVisible = interop.FindMethodByArity(helper, "SetModelRenderVisible", 6)
    fnSetVisilbe = interop.FindMethodByArity(modelHelper, "SetVisilbe", 5)

    enumSourceType = interop.FindType("Panda.ZGame.EVisibleSource")
      or interop.FindType("ZGame.EVisibleSource")
    enumAlphaType = interop.FindType("Panda.ZGame.EModelAlphaSourceType")
      or interop.FindType("ZGame.EModelAlphaSourceType")
  end)
  if not ok then
    bindError = tostring(err)
    return false
  end
  bound = (fnSetModelRenderVisible ~= nil or fnSetVisilbe ~= nil)
  return bound
end

local function setEntityBodyVisible(ent, visible)
  if ent == nil or fnSetModelRenderVisible == nil then return false end
  local srcArg = enumSourceType and interop.EnumValue(enumSourceType, PRIVATE_VISIBLE_SOURCE) or PRIVATE_VISIBLE_SOURCE
  local ok = pcall(function()
    fnSetModelRenderVisible:Invoke(nil, tolua.toarray({
      ent, visible == true, srcArg, false, false, false
    }, typeof(System.Object)))
  end)
  return ok
end

local function setModelWeaponVisible(model, visible)
  if model == nil or fnSetVisilbe == nil then return false end
  local alphaArg = enumAlphaType and interop.EnumValue(enumAlphaType, PHOTO_ALPHA_SOURCE) or PHOTO_ALPHA_SOURCE
  local ok = pcall(function()
    fnSetVisilbe:Invoke(nil, tolua.toarray({
      model, visible == true, WEAPON_RENDER_MASK, alphaArg, false
    }, typeof(System.Object)))
  end)
  return ok
end

local function isAnyHideActive()
  for _, cat in ipairs(CATEGORIES) do
    if state.categories[cat] then return true end
  end
  return next(state.hiddenUids) ~= nil
end

local function buildSocialSets()
  local friends, party, guild = {}, {}, {}
  pcall(function()
    local fd = Z and Z.DataMgr and Z.DataMgr.Get("friend_main_data")
    if fd and type(fd.AllList) == "table" then
      for _, f in pairs(fd.AllList) do
        local id = f and (f.charId or f.CharId)
        if id then friends[tostring(id)] = true end
      end
    end
  end)
  pcall(function()
    local ud = Z and Z.DataMgr and Z.DataMgr.Get("union_data")
    if ud and type(ud.MemberDict) == "table" then
      for k, m in pairs(ud.MemberDict) do
        local id = (type(m) == "table" and (m.charId or (m.baseData and m.baseData.charId))) or k
        if id then guild[tostring(id)] = true end
      end
    end
  end)
  pcall(function()
    local td = Z and Z.DataMgr and Z.DataMgr.Get("team_data")
    if td and type(td.TeamInfo) == "table" and type(td.TeamInfo.members) == "table" then
      for k, m in pairs(td.TeamInfo.members) do
        local id = (type(m) == "table" and m.charId) or k
        if id then party[tostring(id)] = true end
      end
    end
  end)
  return friends, party, guild
end

local function iterSceneEntities(fn)
  if not (Z and Z.EntityMgr) then return end
  local playerEnt = Z.EntityMgr.PlayerEnt
  if playerEnt ~= nil then
    fn(playerEnt, true)
  end
  pcall(function()
    local dic = Z.EntityMgr.EntDic or Z.EntityMgr.CharEntDic
    if dic ~= nil and type(dic.GetEnumerator) == "function" then
      local iter = dic:GetEnumerator()
      while iter:MoveNext() do
        local ent = iter.Current.Value
        if ent ~= nil and ent ~= playerEnt then
          fn(ent, false)
        end
      end
    end
  end)
end

function M.RefreshNow()
  if not bindOnce() then return 0 end
  local friends, party, guild = buildSocialSets()
  local cats = state.categories
  local wantBody = {}
  local wantWeapon = {}
  local hiddenCount = 0

  iterSceneEntities(function(ent, isSelf)
    local uuid = tostring(interop.GetMember(ent, "Uuid") or tostring(ent))
    local charId = interop.GetMember(ent, "CharId")
    local charIdStr = charId and tostring(math.floor(tonumber(charId) or 0)) or ""
    local entType = interop.GetMember(ent, "EntType")
    local entTypeNum = tonumber(entType) or -1

    local hideBody = false
    if isSelf then
      hideBody = cats.me or (charIdStr ~= "" and state.hiddenUids[charIdStr] == true)
    else
      local isPlayer = (charId ~= nil and tonumber(charId) and tonumber(charId) > 0) or entTypeNum == 2
      if isPlayer then
        if charIdStr ~= "" and state.hiddenUids[charIdStr] then
          hideBody = true
        elseif party[charIdStr] then
          hideBody = cats.party
        elseif friends[charIdStr] then
          hideBody = cats.friends or cats.other_players
        elseif guild[charIdStr] then
          hideBody = cats.guild or cats.other_players
        else
          hideBody = cats.other_players
        end
      else
        -- Non-player: Monster/Enemy (1) vs NPC (3/other)
        if entTypeNum == 1 then
          hideBody = cats.enemies
        else
          hideBody = cats.npcs
        end
      end
    end

    if hideBody then
      wantBody[uuid] = ent
      if state.appliedBody[uuid] == nil then
        setEntityBodyVisible(ent, false)
        state.appliedBody[uuid] = ent
      end
      hiddenCount = hiddenCount + 1
    end

    if cats.weapons then
      local okM, model = pcall(function() return ent.Model end)
      if okM and model ~= nil then
        wantWeapon[uuid] = model
        if state.appliedWeapon[uuid] == nil then
          setModelWeaponVisible(model, false)
          state.appliedWeapon[uuid] = model
        end
      end
    end
  end)

  -- Restore any entities that should no longer be hidden
  for uuid, ent in pairs(state.appliedBody) do
    if wantBody[uuid] == nil then
      pcall(setEntityBodyVisible, ent, true)
      state.appliedBody[uuid] = nil
    end
  end
  for uuid, model in pairs(state.appliedWeapon) do
    if wantWeapon[uuid] == nil then
      pcall(setModelWeaponVisible, model, true)
      state.appliedWeapon[uuid] = nil
    end
  end

  state.lastCount = hiddenCount
  return hiddenCount
end

local function ensureTicker()
  if state.listener ~= nil or UpdateBeat == nil then return end
  state.listener = UpdateBeat:CreateListener(function()
    if not isAnyHideActive() then return end
    local t = nowSec()
    if (t - state.lastTick) >= REFRESH_INTERVAL then
      state.lastTick = t
      pcall(M.RefreshNow)
    end
  end, nil)
  UpdateBeat:AddListener(state.listener)
end

function M.SetCategory(name, hidden)
  if state.categories[name] == nil then return false, "unknown category: " .. tostring(name) end
  state.categories[name] = hidden == true
  if isAnyHideActive() then ensureTicker() end
  M.RefreshNow()
  return true
end

function M.ToggleCategory(name)
  if state.categories[name] == nil then return false end
  return M.SetCategory(name, not state.categories[name])
end

function M.HideUid(uid)
  local k = tostring(uid or ""):gsub("%s+", "")
  if k == "" then return false end
  state.hiddenUids[k] = true
  ensureTicker()
  M.RefreshNow()
  return true
end

function M.ShowUid(uid)
  local k = tostring(uid or ""):gsub("%s+", "")
  state.hiddenUids[k] = nil
  M.RefreshNow()
  return true
end

function M.ResetAll()
  for _, cat in ipairs(CATEGORIES) do
    state.categories[cat] = false
  end
  state.hiddenUids = {}
  for uuid, ent in pairs(state.appliedBody) do
    pcall(setEntityBodyVisible, ent, true)
    state.appliedBody[uuid] = nil
  end
  for uuid, model in pairs(state.appliedWeapon) do
    pcall(setModelWeaponVisible, model, true)
    state.appliedWeapon[uuid] = nil
  end
  state.lastCount = 0
  return true
end

function M.GetStatus()
  local catsCopy = {}
  for _, cat in ipairs(CATEGORIES) do catsCopy[cat] = state.categories[cat] end
  local uids = {}
  for k in pairs(state.hiddenUids) do uids[#uids + 1] = k end
  table.sort(uids)
  return {
    bound = bound,
    bindError = bindError,
    categories = catsCopy,
    hiddenUids = uids,
    hiddenCount = state.lastCount,
  }
end

unload.AddUnloadHook(function()
  pcall(M.ResetAll)
  if state.listener ~= nil and UpdateBeat ~= nil then
    pcall(function() UpdateBeat:RemoveListener(state.listener) end)
    state.listener = nil
  end
end, "ext.reflection.scene_hides")

return M
