-- The game's actions (emote-wheel animations and the rest of the action
-- table), for inserting into a track: the poser plays one on the character,
-- records it and adds it as a clip.
--
-- Names: the emote table has the translated names the game's own menus show
-- (Type 1 = action, its id is the action id); the action table has every
-- action's internal name (ActionEffect, e.g. "good", "sit", "wave").

local M = {}

local function rows(name)
  local ok, tbl = pcall(function() return Z.TableMgr.GetTable(name) end)
  if not ok or tbl == nil then return {} end
  local dok, datas = pcall(function() return tbl.GetDatas() end)
  if not dok or datas == nil then return {} end
  local out = {}
  pcall(function() for _, v in pairs(datas) do out[#out + 1] = v end end)
  return out
end

local function field(row, name)
  local ok, v = pcall(function() return row[name] end)
  if ok then return v end
end

-- {{id, name, internal}} sorted by name; actionRows / emoteRows for tests
function M.Build(actionRows, emoteRows)
  local byId = {}
  for _, r in ipairs(actionRows or {}) do
    local id = tonumber(field(r, "Id"))
    if id then
      local internal = field(r, "ActionEffect")
      byId[id] = {id = id, internal = type(internal) == "string" and internal or nil}
    end
  end
  for _, r in ipairs(emoteRows or {}) do
    local id = tonumber(field(r, "Id"))
    local name = field(r, "Name")
    if id and field(r, "Type") == 1 and type(name) == "string" and name ~= "" and not name:find("/") then
      byId[id] = byId[id] or {id = id}
      byId[id].name = name
      byId[id].menu = true  -- in the game's emote menu
    end
  end
  local list = {}
  for _, e in pairs(byId) do
    e.name = e.name or e.internal or ("action " .. e.id)
    list[#list + 1] = e
  end
  table.sort(list, function(a, b)
    if a.name:lower() == b.name:lower() then return a.id < b.id end
    return a.name:lower() < b.name:lower()
  end)
  return list
end

function M.Load()
  return M.Build(rows("ActionTableMgr"), rows("EmoteTableMgr"))
end

-- animation clips by name (played straight on the character's animator)
function M.Clips(text)
  if text == nil then
    local ok, t = pcall(require, 'ext.camera.poser_clips')
    text = ok and t or ""
  end
  local list = {}
  for name in text:gmatch("[^\r\n]+") do list[#list + 1] = {clip = name, name = name} end
  return list
end

-- a typed clip name not in the list can still be tried
function M.LooksLikeClip(query)
  return #query >= 6 and query:find("_", 1, true) ~= nil and query:match("^[a-z][a-z0-9_%-]+$") ~= nil
end

-- entries whose name, internal name or id contain the query (any case);
-- menuOnly: just the ones in the game's emote menu
function M.Filter(list, query, menuOnly)
  query = (query or ""):lower()
  if query == "" and not menuOnly then return list end
  local out = {}
  for _, e in ipairs(list) do
    if (not menuOnly or e.menu) and (query == "" or e.name:lower():find(query, 1, true)
        or (e.internal and e.internal:lower():find(query, 1, true)) or tostring(e.id) == query) then
      out[#out + 1] = e
    end
  end
  return out
end

-- picker list for a mode ("menu", "actions", "clips") and query; a typed
-- clip name that isn't listed comes first so it can be tried
function M.Pick(actions, clips, mode, query)
  local list
  if mode == "clips" then list = M.Filter(clips, query, false)
  else list = M.Filter(actions, query, mode == "menu") end
  local q = (query or ""):lower()
  if M.LooksLikeClip(q) then
    local exact = false
    for _, e in ipairs(list) do if e.clip == q then exact = true; break end end
    if not exact then table.insert(list, 1, {clip = q, name = q, typed = true}) end
  end
  return list
end

-- typed text: apply Input.inputString (backspace = "\b") to a query
function M.Type(query, typed)
  for ch in (typed or ""):gmatch(".") do
    if ch == "\b" then
      query = query:sub(1, -2)
    elseif ch:match("[%w _%-]") then
      query = query .. ch:lower()
    end
  end
  return query
end

-- keys read directly when the game's typed text doesn't reach the mod:
-- {{keycode name, character}}
M.KEYS = {{"Backspace", "\b"}, {"Space", " "}, {"Minus", "-"}}
for c = string.byte("a"), string.byte("z") do M.KEYS[#M.KEYS + 1] = {string.char(c):upper(), string.char(c)} end
for d = 0, 9 do M.KEYS[#M.KEYS + 1] = {"Alpha" .. d, tostring(d)} end

return M
