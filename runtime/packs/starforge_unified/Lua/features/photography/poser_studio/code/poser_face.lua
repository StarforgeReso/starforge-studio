-- Face posing.
--
-- The game's faces are bones (jaw, lids, brows, lips...) on the head, posed by
-- face animation clips per region (brows, eyes, mouth) on top of the face
-- shape from character creation. Here:
--   * the face bones are found from the face mesh's bone list (the game's mesh
--     cache), checked to be on the model and under the head, and their
--     parents asked from the ECS model manager;
--   * while the face is "held" the game's face layers are stopped and every
--     face bone's local rotation/position is written each frame, like the
--     body: hand edits per bone, keys, undo;
--   * expressions: each of the game's expression clips is played once, the
--     face read, and its change from neutral kept per bone (cached per face
--     type in a file). Sliders then add those changes with a weight each, so
--     they mix freely (blendshape style), several per region too.
--
-- The Unity side goes through an io table (M.UnityIO) so the rest can be
-- tested offline.

local M = {}

-- regions: PlayManualClip layer (EAnimHeadLayerBase) and the clip prefix
M.PARTS = {
  {id = "brows", label = "Brows", token = "b", layer = 1},
  {id = "eyes", label = "Eyes", token = "e", layer = 2},
  {id = "mouth", label = "Mouth", token = "m", layer = 3},
}
M.MANUAL_LAYER_OFFSET = 3   -- ECSAnimHeadController: manual layers 3..7
M.HEAD_LAYERS = 16          -- 0..15: base, manual, face shape (adj, dfm)

-- the game's expression clips (EmoClipsTable; the same for every face type)
M.CLIPS = {
  brows = {"b_ang_01", "b_ang_02", "b_ang_03", "b_ang_04", "b_ang_05", "b_ang_06_l", "b_ang_06_r",
    "b_sad_01", "b_sad_02", "b_sad_03", "b_sad_04", "b_sad_05", "b_sad_06", "b_sad_07", "b_sad_08", "b_sad_09",
    "b_up_01", "b_up_02", "b_up_03", "b_up_04"},
  eyes = {"e_close_01", "e_close_01_l", "e_close_01_r", "e_close_02", "e_close_02_l", "e_close_02_r",
    "e_close_03", "e_close_03_l", "e_close_03_r", "e_open_01", "e_open_02", "e_open_03_l", "e_open_03_r", "e_open_04",
    "e_sharp_01", "e_sharp_01_l", "e_sharp_01_r", "e_sharp_02", "e_sharp_02_l", "e_sharp_02_r", "e_sharp_03",
    "e_sharp_04", "e_sharp_05", "e_ang_01", "e_ang_02", "e_ang_03", "e_ang_04", "e_ang_05", "e_ang_06",
    "e_sad_01", "e_sad_02", "e_sad_03", "e_sad_04", "e_sad_05"},
  mouth = {"m_smile_01", "m_smile_02", "m_smile_03", "m_smile_04", "m_smile_05", "m_smile_06", "m_smile_07",
    "m_smile_08", "m_smile_09", "m_smile_10", "m_laugh_01", "m_laugh_02", "m_laugh_03", "m_laugh_04", "m_laugh_05",
    "m_laugh_06", "m_laugh_07_l", "m_laugh_07_r", "m_laugh_08", "m_open_01", "m_open_02", "m_open_03", "m_open_04",
    "m_open_05", "m_open_06", "m_open_07", "m_open_08", "m_open_09", "m_ha_01", "m_ha_02", "m_ha_03", "m_ha_04",
    "m_ha_05", "m_ha_06_l", "m_ha_06_r", "m_ha_07_l", "m_ha_07_r", "m_shout_01", "m_shout_02", "m_shout_03",
    "m_shout_04", "m_shout_05", "m_shout_06", "m_shout_07", "m_shout_08", "m_shout_09", "m_shout_10",
    "m_ang_01", "m_ang_02", "m_ang_03", "m_ang_04", "m_ang_05_l", "m_ang_05_r", "m_ang_06", "m_neko_01"},
}

-- adjustment shapes: one small movement each, shared by every face type
-- (as_f_emo_adj_* / as_f_emo_dfm_* in the game's file index)
M.ADJ = {}
for s in ([[adj_b_ang_l adj_b_ang_r adj_b_lar_l adj_b_lar_r adj_b_sad_l adj_b_sad_r adj_b_tilt adj_bmiken_b adj_c_inside_moveb_l adj_c_inside_moveb_r adj_c_pout adj_e_close_form_straight_l adj_e_close_form_straight_r adj_e_inside_short_l adj_e_inside_short_r adj_e_moveb adj_e_moved adj_e_movel adj_e_mover adj_e_moveu adj_e_open01_l adj_e_open01_r adj_eh_move_d adj_eh_move_l adj_eh_move_r adj_eh_move_u adj_eh_movel_d adj_eh_movel_l adj_eh_movel_r adj_eh_movel_u adj_eh_mover_d adj_eh_mover_l adj_eh_mover_r adj_eh_mover_u adj_ei_movec adj_ei_moved adj_ei_movel adj_ei_mover adj_ei_moveu adj_ei_sizel adj_ei_sizel_long adj_ei_sizel_wide adj_ei_sizel_width adj_ei_sizes adj_ei_sizes_long adj_ei_sizes_short adj_ei_sizes_wide adj_el_moved_l adj_el_moved_r adj_el_movel_l adj_el_movel_r adj_el_mover_l adj_el_mover_r adj_el_moveu_l adj_el_moveu_r adj_ep_sizel adj_ep_sizes adj_h_lower_form_inverseu adj_h_lower_formu adj_h_lower_moved adj_h_lower_rotate adj_h_lower_wide adj_h_upper_form_inverseu adj_h_upper_formu adj_h_upper_moveu adj_h_upper_wide adj_j_moveb adj_j_moved adj_j_movel adj_j_mover adj_j_tilt adj_m_close_all_teeth adj_m_close_all_teeth_jaw adj_m_close_lip adj_m_corner_moved_l adj_m_corner_moved_r adj_m_corner_moveu_l adj_m_corner_moveu_r adj_m_lower_inside_moveu adj_m_lower_moved_formu adj_m_lower_moved_straight adj_m_lower_moveu_inverseu adj_m_lower_moveu_straight adj_m_lower_narrow adj_m_lower_rolll adj_m_lower_rollr adj_m_lower_wide adj_m_movel adj_m_mover adj_m_narrow_strong adj_m_open_all_teeth adj_m_open_lip adj_m_outside_moved adj_m_outside_moveu adj_m_tilt adj_m_upper_inside_moved adj_m_upper_moved_formu adj_m_upper_moved_straight adj_m_upper_moveu_inverseu adj_m_upper_moveu_straight adj_m_upper_narrow adj_m_upper_rolll adj_m_upper_rollr adj_m_upper_wide adj_m_wide adj_n_movel adj_n_mover adj_n_moveu adj_n_under_moveu adj_nm_move_tilt adj_t_moved adj_t_moveu adj_t_tip_moved adj_t_tip_moveu adj_t_wide dfm_b_tare dfm_b_turi dfm_e_tare dfm_e_turi]]):gmatch("%S+") do M.ADJ[#M.ADJ + 1] = s end

-- which tab and which clip layer a shape belongs to
function M.AdjPart(short)
  local head = short:gsub("^adj_", ""):gsub("^dfm_", ""):match("^(%a+)")
  if head == "e" or head == "eh" or head == "ei" or head == "el" or head == "ep" then return "adjeyes", 2 end
  if head == "m" or head == "j" or head == "t" then return "adjmouth", 3 end
  if head == "b" or head == "bmiken" then return "adjmore", 1 end
  if head == "n" or head == "nm" then return "adjmore", 4 end
  return "adjmore", 0
end
local ADJ_HEAD = {e = "Eye", eh = "Highlight", ei = "Iris", el = "Lid", ep = "Pupil", m = "Mouth", j = "Jaw", t = "Tongue",
  b = "Brow", bmiken = "Frown", n = "Nose", nm = "Nose+mouth", c = "Cheek", h = "Head"}
local ADJ_WORD = {moveu = "up", moved = "down", movel = "left", mover = "right", moveb = "back", movec = "centre", sizel = "bigger",
  sizes = "smaller", l = "L", r = "R", u = "up", d = "down", ang = "angry", lar = "large", sad = "sad", tare = "droopy", turi = "slanted",
  form = "shape", formu = "U shape", inverseu = "arch", rolll = "roll left", rollr = "roll right"}
function M.AdjLabel(short)
  local words = {}
  for w in short:gmatch("[^_]+") do words[#words + 1] = w end
  table.remove(words, 1)
  local out = {ADJ_HEAD[words[1]] or words[1]}
  for k = 2, #words do
    if not (words[k] == "move") then out[#out + 1] = ADJ_WORD[words[k]] or words[k] end
  end
  return table.concat(out, " ")
end

local WORDS = {b = "", e = "", m = "", ang = "Angry", sad = "Sad", up = "Raised", close = "Closed", open = "Open",
  sharp = "Sharp", smile = "Smile", laugh = "Laugh", ha = "Ha", shout = "Shout", neko = "Cat"}

-- "m_smile_03" -> "Smile 3", "e_close_01_l" -> "Closed 1 L"
function M.Label(short)
  local out = {}
  for w in tostring(short):gmatch("[^_]+") do
    if WORDS[w] ~= nil then
      if WORDS[w] ~= "" then out[#out + 1] = WORDS[w] end
    elseif w:match("^%d+$") then out[#out + 1] = tostring(tonumber(w))
    else out[#out + 1] = w:upper() end
  end
  return table.concat(out, " ")
end

-- face type ("f200-00") in a text (a clip prefix, a material name)
function M.FamilyIn(text)
  local f = tostring(text or ""):lower():match("[^%w]?([fm]%d%d%d[_%-]%d%d)[^%w]?")
  if not f then f = tostring(text or ""):lower():match("([fm]%d%d%d[_%-]%d%d)") end
  return f and (f:gsub("_", "-")) or nil
end

function M.ClipName(family, short)
  return "as_" .. family:sub(1, 1) .. "_emo_" .. family .. "_" .. short
end

-- all expressions: {{part, short, clip, label}} in region order
-- parts: the clip set per region, when the face mixes several (eye styles)
function M.Catalog(family, parts)
  local list = {}
  for _, p in ipairs(M.PARTS) do
    for _, short in ipairs(M.CLIPS[p.id]) do
      list[#list + 1] = {part = p.id, layer = p.layer, short = short, clip = family and M.ClipName(parts and parts[p.id] or family, short) or short,
        label = M.Label(short)}
    end
  end
  for _, short in ipairs(M.ADJ) do
    local part, layer = M.AdjPart(short)
    list[#list + 1] = {part = part, layer = layer, short = short, adj = true, clip = "as_f_emo_" .. short, label = M.AdjLabel(short)}
  end
  return list
end

-- The game stores an adjustment shape as a whole pose (of its area) of a
-- standard face. Read on this face it is: the step from this face to the
-- standard one (the same in every shape of the area) + the shape itself.
-- The step is what most shapes of the area agree on, per bone and axis.
-- raw: clip -> change from neutral; returns clip -> the shape alone.
local ADJ_AREA = {e = "eye", eh = "eye", ei = "eye", el = "eye", ep = "eye", m = "mouth", t = "mouth", j = "jaw", n = "nose", nm = "nose",
  c = "cheek", b = "brow", bmiken = "brow", h = "head"}
function M.AdjClean(raw)
  local function area(clip)
    local h = clip:match("_adj_(%a+)") or clip:match("_dfm_(%a+)") or ""
    -- dfm shapes are read with the area they're named after
    return ADJ_AREA[h] or h
  end
  local function vec(e) local p = e and e.pos; return p and {p.x, p.y, p.z} or {0, 0, 0} end
  -- the value most of the list is at (within 0.4 mm): mean of them, how many
  local function mode(list)
    local best, bn = 0, 0
    for _, v in ipairs(list) do
      local sum, n = 0, 0
      for _, w in ipairs(list) do if math.abs(v - w) < 4e-4 then sum, n = sum + w, n + 1 end end
      if n > bn then best, bn = sum / n, n end
    end
    return best, bn
  end
  -- per area: its shapes, big ones (a whole area's pose) vote "no step" for bones they leave alone
  local byArea, bones = {}, {}
  for clip, d in pairs(raw) do
    local ar = area(clip)
    local A = byArea[ar]
    if not A then A = {}; byArea[ar] = A end
    local n = 0
    for b in pairs(d) do n = n + 1; bones[b] = true end
    A[#A + 1] = {clip = clip, d = d, big = n >= 20}
  end
  local step = {}   -- area -> bone -> {x, y, z}
  for ar, A in pairs(byArea) do
    step[ar] = {}
    for b in pairs(bones) do
      local lists, present = {{}, {}, {}}, 0
      for _, c in ipairs(A) do
        if c.d[b] then present = present + 1 end
        if c.d[b] or c.big then
          local v = vec(c.d[b])
          for k = 1, 3 do table.insert(lists[k], v[k]) end
        end
      end
      if present > 0 then
        local r, ok = {}, true
        for k = 1, 3 do
          local v, n = mode(lists[k])
          if n < 2 then ok = false end
          r[k] = v
        end
        -- too few in this area: what most shapes anywhere agree on
        if not ok then
          local all = {{}, {}, {}}
          for _, d in pairs(raw) do
            if d[b] then local v = vec(d[b]); for k = 1, 3 do table.insert(all[k], v[k]) end end
          end
          ok = true
          for k = 1, 3 do
            local v, n = mode(all[k])
            if n < 3 then ok = false end
            r[k] = v
          end
        end
        if ok then step[ar][b] = r end
      end
    end
  end
  local out = {}
  for clip, d in pairs(raw) do
    local o, ar = {}, area(clip)
    for b, e in pairs(d) do
      local r, v = step[ar][b] or {0, 0, 0}, vec(e)
      local p = {x = v[1] - r[1], y = v[2] - r[2], z = v[3] - r[3]}
      if not e.pos then p = {x = 0, y = 0, z = 0} end  -- only resized or turned: no step in it
      if math.abs(p.x) + math.abs(p.y) + math.abs(p.z) < 5e-4 then p = nil end
      if p or e.rot or e.scale then o[b] = {rot = e.rot, pos = p, scale = e.scale} end
    end
    out[clip] = next(o) and o or nil
  end
  return out
end

-- does a clip name belong to an adjustment shape?
function M.IsAdj(clip) return clip:find("_emo_adj_", 1, true) ~= nil or clip:find("_emo_dfm_", 1, true) ~= nil end

------------------------------------------------------------------------------
-- quaternion / vector math (plain tables)
------------------------------------------------------------------------------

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
local IDQ = {x = 0, y = 0, z = 0, w = 1}
local function qpow(d, w)
  -- d scaled by weight w (0..1, or more: an exaggerated expression)
  if d.w < 0 then d = {x = -d.x, y = -d.y, z = -d.z, w = -d.w} end
  local ang = 2 * math.acos(math.max(-1, math.min(1, d.w)))
  local s = math.sqrt(math.max(0, 1 - d.w * d.w))
  if s < 1e-7 then return IDQ end
  local h = ang * w / 2
  local k = math.sin(h) / s
  return {x = d.x * k, y = d.y * k, z = d.z * k, w = math.cos(h)}
end
local function copyQ(q) return q and {x = q.x, y = q.y, z = q.z, w = q.w} end
local function copy3(v) return v and {x = v.x, y = v.y, z = v.z} end
M.qmul, M.qconj, M.qnorm, M.qpow = qmul, qconj, qnorm, qpow

-- local rotation/position of a bone from world values and its parent's
function M.Local(w, pw)
  if not (w and pw) then return nil end
  local inv = qconj(pw.rot)
  local rot = qnorm(qmul(inv, w.rot))
  local d = qrot(inv, {x = w.pos.x - pw.pos.x, y = w.pos.y - pw.pos.y, z = w.pos.z - pw.pos.z})
  local s = pw.scale or {x = 1, y = 1, z = 1}
  local function div(a, b) if math.abs(b) < 1e-6 then return a end return a / b end
  return {rot = rot, pos = {x = div(d.x, s.x), y = div(d.y, s.y), z = div(d.z, s.z)}}
end

-- change from neutral to a captured pose, only bones that moved
local ROT_EPS, POS_EPS = 1e-6, 1e-5   -- ~0.1 degrees, 0.01 mm
function M.Delta(neutral, pose)
  local d = {}
  for name, p in pairs(pose) do
    local n = neutral[name]
    if n then
      local r = qnorm(qmul(qconj(n.rot), p.rot))
      if r.w < 0 then r = {x = -r.x, y = -r.y, z = -r.z, w = -r.w} end
      local dp = {x = p.pos.x - n.pos.x, y = p.pos.y - n.pos.y, z = p.pos.z - n.pos.z}
      local moved = 1 - r.w > ROT_EPS
      local shifted = math.abs(dp.x) + math.abs(dp.y) + math.abs(dp.z) > POS_EPS
      local ds
      if p.scale and n.scale then
        ds = {x = p.scale.x - n.scale.x, y = p.scale.y - n.scale.y, z = p.scale.z - n.scale.z}
        if math.abs(ds.x) + math.abs(ds.y) + math.abs(ds.z) < 1e-3 then ds = nil end
      end
      if moved or shifted or ds then d[name] = {rot = moved and r or nil, pos = shifted and dp or nil, scale = ds} end
    end
  end
  return d
end

-- the smaller of two samples' changes per bone (a blink in one of them drops out)
function M.Steadier(a, b)
  local out = {}
  local function size(e)
    if not e then return 0 end
    local s = 0
    if e.rot then s = s + (1 - math.abs(e.rot.w)) * 1000 end
    if e.pos then s = s + (math.abs(e.pos.x) + math.abs(e.pos.y) + math.abs(e.pos.z)) * 100 end
    if e.scale then s = s + math.abs(e.scale.x) + math.abs(e.scale.y) + math.abs(e.scale.z) end
    return s
  end
  for name, e in pairs(a) do
    local o = b[name]
    if o then out[name] = size(o) < size(e) and o or e end  -- moved in both: keep the smaller
  end
  return out
end

-- base (name -> {rot, pos}) with expression deltas added by weight
function M.Mix(base, deltas, weights)
  local out = {}
  for name, b in pairs(base) do out[name] = {rot = b.rot, pos = b.pos, scale = b.scale} end
  for clip, w in pairs(weights) do
    local d = deltas[clip]
    if d and w ~= 0 then
      for name, e in pairs(d) do
        local o = out[name]
        if o then
          local rot, pos = o.rot, o.pos
          if e.rot then rot = qnorm(qmul(rot, qpow(e.rot, w))) end
          if e.pos then pos = {x = pos.x + e.pos.x * w, y = pos.y + e.pos.y * w, z = pos.z + e.pos.z * w} end
          local sc = o.scale
          if e.scale and sc then sc = {x = sc.x + e.scale.x * w, y = sc.y + e.scale.y * w, z = sc.z + e.scale.z * w} end
          out[name] = {rot = rot, pos = pos, scale = sc}
        end
      end
    end
  end
  return out
end

------------------------------------------------------------------------------
-- finding the face bones
------------------------------------------------------------------------------

local SKIP = {"hair", "_db", "db_", "dyn", "phys", "skirt", "cloth", "ribbon", "tail", "hat", "acc", "wpn", "weapon",
  "cape", "coat", "bag", "ear_", "_opt"}
local function skipped(name)
  local l = name:lower()
  -- clothes, body helpers
  if l:find("^bo_") or l:find("^crt_") or l:find("^hlp_") then return true end
  if l:find("__offset", 1, true) and l ~= "head_j__offset" then return true end
  for _, s in ipairs(SKIP) do if l:find(s, 1, true) then return true end end
  return false
end

local FACE = {"eyelid", "eyeblow", "iris", "mouth_", "teeth", "tongue", "jaw", "cheek"}
function M.FaceLike(name)
  local l = name:lower()
  for _, s in ipairs(FACE) do if l:find(s, 1, true) then return true end end
  return false
end

-- candidate face bones: mesh bone names that aren't body bones and don't look
-- like hair / cloth physics
function M.Candidates(names, bodySet)
  local out, seen = {}, {}
  for _, n in ipairs(names) do
    if type(n) == "string" and n ~= "" and not bodySet[n] and not seen[n] and not skipped(n) then
      seen[n] = true
      out[#out + 1] = n
    end
  end
  table.sort(out)
  return out
end

-- parents among the candidates (+ the head): isParent(name, parent) -> bool.
-- Returns {name = parent} for the bones under the head, in an order where
-- every parent comes before its children.
function M.Tree(cands, isParent, head)
  head = head or "Head_J"
  -- isParent may mean "is an ancestor": of the bones it accepts, the parent
  -- is the one below all the others
  local parent = {}
  for _, n in ipairs(cands) do
    local matches = {}
    for _, p in ipairs(cands) do
      if p ~= n and isParent(n, p) then matches[#matches + 1] = p end
    end
    if #matches == 0 then
      if isParent(n, head) then parent[n] = head end
    elseif #matches == 1 then parent[n] = matches[1]
    else
      local best, bestN = nil, -1
      for _, p in ipairs(matches) do
        local k = 0
        for _, q in ipairs(matches) do if q ~= p and isParent(p, q) then k = k + 1 end end
        if k > bestN then best, bestN = p, k end
      end
      parent[n] = best
    end
  end
  -- keep those whose chain reaches the head
  local under = {}
  local function reaches(n, depth)
    if depth > 64 then return false end
    local p = parent[n]
    if p == head then return true end
    if not p then return false end
    return reaches(p, depth + 1)
  end
  local order = {}
  local depthOf = {}
  for _, n in ipairs(cands) do
    if reaches(n, 0) then
      under[n] = parent[n]
      local d, p = 0, n
      while p and p ~= head do d = d + 1; p = parent[p] end
      depthOf[n] = d
      order[#order + 1] = n
    end
  end
  table.sort(order, function(a, b)
    if depthOf[a] ~= depthOf[b] then return depthOf[a] < depthOf[b] end
    return a < b
  end)
  return under, order
end

-- the candidates under the head plus the bones linking them to it:
-- (parent, order) of M.Tree narrowed to those
function M.Keep(parent, order, isCand, head)
  head = head or "Head_J"
  local keep = {}
  for _, n in ipairs(order) do
    if isCand[n] then
      local p, guard = n, 0
      while p and p ~= head and not keep[p] and guard < 64 do keep[p] = true; p = parent[p]; guard = guard + 1 end
    end
  end
  local outP, outO = {}, {}
  for _, n in ipairs(order) do
    if keep[n] then outP[n] = parent[n]; outO[#outO + 1] = n end
  end
  return outP, outO
end

------------------------------------------------------------------------------
-- a face
------------------------------------------------------------------------------

local Face = {}
Face.__index = Face

-- io: see M.UnityIO; opts.log(fmt, ...), opts.bodySet = {name = true},
-- opts.path(family) -> file for learned expressions, opts.readFile/writeFile
M.DEFAULT_FRAMES = 15  -- frames the default face gets to settle before it's read

function M.New(io, opts)
  opts = opts or {}
  return setmetatable({io = io, log = opts.log or function() end, bodySet = opts.bodySet or {},
    path = opts.path, readFile = opts.readFile, writeFile = opts.writeFile,
    status = "new", names = {}, parent = {}, binders = {}, base = {}, orig = {}, weights = {},
    deltas = {}, held = false, frames = 0}, Face)
end

-- find and bind the face bones (call every frame until it says ready / failed)
function Face:Setup()
  if self.status == "ready" or self.status == "failed" then return self.status end
  local io = self.io
  if self.status == "new" then
    local ok, err = pcall(function()
      local names = io.meshBoneNames()
      local cands = M.Candidates(names, self.bodySet)
      self.log("face: %d mesh bone names, %d candidates", #names, #cands)
      -- the model entity that has them: the body's, or the head's own
      -- (by face bones: a dress can have more bones than a face)
      local best, bestN, bestF = nil, 0, -1
      for _, uid in ipairs(io.uids()) do
        local n, f = 0, 0
        for _, c in ipairs(cands) do
          if io.has(uid, c) then
            n = n + 1
            if M.FaceLike(c) then f = f + 1 end
          end
        end
        self.log("face: entity %s has %d of them, %d named like a face", tostring(uid), n, f)
        if n > 0 and (f > bestF or (f == bestF and n > bestN)) then best, bestN, bestF = uid, n, f end
      end
      if not best then error("no face bones on this character") end
      self.uid = best
      -- every bone of that entity can be a link in a chain (a filtered-out
      -- bone between the head and an eyelid must not cut it off)
      local all, isCand = {}, {}
      for _, c in ipairs(cands) do isCand[c] = true end
      for _, n in ipairs(names) do
        if n ~= "Head_J" and (isCand[n] or not self.bodySet[n]) and io.has(best, n) then all[#all + 1] = n end
      end
      for _, n in ipairs(names) do
        if n ~= "Head_J" and self.bodySet[n] and not isCand[n] and io.has(best, n) then all[#all + 1] = n end
      end
      -- eyes, brows and lips hang on bones no mesh uses, so their parents have
      -- no known name: they're listed under the head here and the place of the
      -- unknown parent is measured below
      self.hidden = {}
      local parent, order = M.Tree(all, function(n, p)
        if p ~= "Head_J" then return io.isParent(best, n, p) end
        if io.isParent(best, n, p) then return true end
        if isCand[n] then self.hidden[n] = true; return true end
        return false
      end, "Head_J")
      local parentOut, orderOut = M.Keep(parent, order, isCand, "Head_J")
      if #orderOut == 0 then error("none of them is under the head") end
      self.parent, self.names = parentOut, orderOut
      local nh = 0
      for n in pairs(self.hidden) do
        if parentOut[n] == "Head_J" then nh = nh + 1 else self.hidden[n] = nil end
      end
      self.log("face: %d of them hang on a bone with no known name", nh)
      self.log("face: %d bones under the head: %s", #orderOut, table.concat(orderOut, ", "))
      local loose = {}
      for _, c in ipairs(cands) do if io.has(best, c) and not parentOut[c] then loose[#loose + 1] = c end end
      if #loose > 0 then
        self.log("face: %d not under the head: %s", #loose, table.concat(loose, ", ", 1, math.min(#loose, 60)))
      end
      self.binders = {Head_J = io.bind("Head_J", best)}
      for _, n in ipairs(orderOut) do self.binders[n] = io.bind(n, best) end
      self.family = io.family()
      self.parts = io.parts and io.parts(self.family) or {}
      self.famId = tostring(self.family)
      for _, p in ipairs(M.PARTS) do
        local f = self.parts[p.id]
        if f and f ~= self.family then self.famId = self.famId .. "_" .. p.token .. f end
      end
      self.log("face: face type %s (brows %s, eyes %s, mouth %s)", tostring(self.family), tostring(self.parts.brows or self.family),
        tostring(self.parts.eyes or self.family), tostring(self.parts.mouth or self.family))
    end)
    if not ok then
      self.status, self.why = "failed", tostring(err)
      self.log("face: %s", self.why)
      return self.status
    end
    self.status = "binding"
  end
  if self.status == "binding" then
    self.frames = self.frames + 1
    -- the face goes back to the game's default (no emote expression) before
    -- it's read: what's read now is the face every change starts from
    if self.frames == 1 and io.playDefault then
      local ok, err = pcall(io.playDefault)
      self.log("face: back to the default face%s", ok and "" or (": " .. tostring(err)))
      self.defaulted = ok
    end
    if self.defaulted and self.frames < M.DEFAULT_FRAMES then return self.status end
    local missing = 0
    for _, n in ipairs(self.names) do if not io.bound(self.binders[n]) then missing = missing + 1 end end
    if not io.bound(self.binders.Head_J) then missing = missing + 1 end
    if missing > 0 and self.frames < 60 then return self.status end
    if missing > 0 then self.log("face: %d bones did not bind", missing) end
    self.hashes = {}
    for _, n in ipairs(self.names) do self.hashes[n] = io.hash(n) end
    self.frames = 0
    self.status = next(self.hidden) and "measuring" or "reading"
  end
  if self.status == "measuring" then
    self:Measure()
    return self.status
  end
  if self.status == "reading" then
    local pose = self:Read()
    if not next(pose) then self.status, self.why = "failed", "face bones can't be read"; return self.status end
    self.orig = pose
    self.base = {}
    for n, p in pairs(pose) do self.base[n] = {rot = copyQ(p.rot), pos = copy3(p.pos), scale = copy3(p.scale)} end
    self:LoadLearned()
    if io.emotes and self.path and self.writeFile then pcall(self.SaveEmotes, self) end
    self.status = "ready"
  end
  return self.status
end

-- Hidden parents (bones with no known name), in two stages, with the game's
-- face stopped:
--   1. which hidden bones hang on which others: push them one by one and see
--      what comes along (same for every face of this type, so it's saved)
--   2. put each bone at local zero: it then sits on its parent. Pushed along
--      each axis it shows the parent's scale too. Outer bones only after the
--      ones they hang on are back in place.
local ONE, PUSH = {x = 1, y = 1, z = 1}, 0.02
local ZERO = {rot = IDQ, pos = {x = 0, y = 0, z = 0}, scale = ONE}
local PUSHED = {rot = IDQ, pos = {x = PUSH, y = PUSH, z = PUSH}, scale = ONE}
-- pushed, turned by 20 degrees and 1.5 times as big: do turns and sizes show in reads?
local TURN = {x = math.sin(math.rad(10)), y = 0, z = 0, w = math.cos(math.rad(10))}
local TRIED = {rot = TURN, pos = PUSHED.pos, scale = {x = 1.5, y = 1.5, z = 1.5}}
local PUSHED2 = {rot = IDQ, pos = {x = -PUSH, y = PUSH, z = 2 * PUSH}, scale = ONE}
local function vdiv(a, b)
  local function d(x, y) if math.abs(y) < 1e-6 then return x end return x / y end
  return {x = d(a.x, b.x), y = d(a.y, b.y), z = d(a.z, b.z)}
end
local function vmul(a, b) return {x = a.x * b.x, y = a.y * b.y, z = a.z * b.z} end
-- P: {rot, pos, probe (what positions below it are scaled by), scale}
local function under(P, c)
  local d = qrot(P.rot, vmul(P.probe or ONE, c.pos))
  return {rot = qnorm(qmul(P.rot, c.rot)), pos = {x = P.pos.x + d.x, y = P.pos.y + d.y, z = P.pos.z + d.z}}
end
local function localIn(P, w)
  local inv = qconj(P.rot)
  local d = qrot(inv, {x = w.pos.x - P.pos.x, y = w.pos.y - P.pos.y, z = w.pos.z - P.pos.z})
  return {rot = qnorm(qmul(inv, w.rot)), pos = vdiv(d, P.probe or ONE),
    scale = (P.scale and w.scale) and vdiv(w.scale, P.scale) or nil}
end
M._under, M._localIn = under, localIn

-- a hidden bone's world, seen from the head
function Face:HiddenRel()
  local io = self.io
  local h = io.world(self.binders.Head_J)
  local H = {rot = h.rot, pos = h.pos}
  local out = {}
  for n in pairs(self.hidden) do
    local b = self.binders[n]
    if b and io.bound(b) then
      local w = io.world(b)
      out[n] = localIn(H, w)
      out[n].scale = w.scale
    end
  end
  return out
end

local function shifted(a, b)
  return math.abs(a.pos.x - b.pos.x) + math.abs(a.pos.y - b.pos.y) + math.abs(a.pos.z - b.pos.z) > 1e-3
end

-- anc: bone -> {hidden bones it hangs on}; sets depth and nearest
function Face:SetAncestors(anc)
  self.anc, self.near, self.levels = anc, {}, {}
  local depth = {}
  for n in pairs(self.hidden) do
    local k = 0
    for _ in pairs(anc[n] or {}) do k = k + 1 end
    depth[n] = k
  end
  for n in pairs(self.hidden) do
    local best
    for a in pairs(anc[n] or {}) do
      if depth[a] and depth[a] < depth[n] and (not best or depth[a] > depth[best]) then best = a end
    end
    self.near[n] = best
  end
  -- levels follow the nearest chain
  for n in pairs(self.hidden) do
    local d, p = 1, self.near[n]
    while p do d = d + 1; p = self.near[p] end
    self.levels[d] = self.levels[d] or {}
    table.insert(self.levels[d], n)
  end
  self.hiddenDepth = {}
  for d, list in ipairs(self.levels) do for _, n in ipairs(list) do self.hiddenDepth[n] = d end end
end

local SETTLE_F, STEP_F, LEVEL_F, BACK_F = 8, 4, 8, 15
function Face:Measure()
  self:KeepBlinkOff()
  local io = self.io
  local S = self.ms
  if not S then
    S = {stage = "live", k = 0, t0 = self:Now()}
    self.ms = S
    -- saved dependencies for this face type: by bone name, so another outfit
    -- or hairstyle with a bone more or less doesn't mean measuring again
    if self.path and self.readFile then
      local ok, data = pcall(self.readFile, self.path(tostring(self.family) .. "_rig"))
      if ok and type(data) == "table" then S.saved, S.savedRig = M.RigFor(data, self.hidden, self:HiddenCount()), data end
    end
  end
  S.k = S.k + 1
  if S.k % 30 == 1 and S.stage ~= "live" and S.stage ~= "end" then pcall(io.stopHead, self.uid) end
  local function go(stage) S.stage, S.k = stage, 0; pcall(io.stopHead, self.uid) end

  -- first of all: the normal face, untouched, once it stands still (a blink
  -- already running is over by then). Every bone is put back from this.
  if S.stage == "live" then
    local age = self:Now() - S.t0
    if age < 0.6 and S.k < 300 then return end
    local cur = self:HiddenRel()
    local still = S.prevLive ~= nil
    if still then
      for n, w in pairs(cur) do
        local o = S.prevLive[n]
        if o and shifted(o, w) then still = false end
      end
    end
    S.same = still and (S.same or 0) + 1 or 0
    S.prevLive = cur
    if S.same < 10 and S.k < 600 then return end
    S.w0 = cur
    go("settle")
    return
  end

  if S.stage == "settle" then
    if S.k >= SETTLE_F then
      if S.saved then self:SetAncestors(S.saved); go("level"); S.d, S.part, S.frame = 1, 1, {}
      else
        S.list, S.i, S.anc = {}, 1, {}
        for n in pairs(self.hidden) do S.list[#S.list + 1] = n end
        table.sort(S.list)
        go("deps")
      end
    end
    return
  end

  if S.stage == "deps" then
    local b = S.list[S.i]
    -- first to one place, then to another: between the two the bone only
    -- slides, so whatever hangs on it slides by the very same amount. Anything
    -- that moves differently (a blink, a glance) isn't hanging on it.
    self:Write(b, S.k <= STEP_F and PUSHED or PUSHED2)
    if S.k == STEP_F then S.at1 = self:HiddenRel() end
    if S.k >= 2 * STEP_F then
      local cur = self:HiddenRel()
      local p0, p1 = S.at1[b], cur[b]
      if p0 and p1 and shifted(p0, p1) then
        S.moved = (S.moved or 0) + 1
        local d = {x = p1.pos.x - p0.pos.x, y = p1.pos.y - p0.pos.y, z = p1.pos.z - p0.pos.z}
        local len = math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
        for n, w in pairs(cur) do
          local w0 = S.at1[n]
          if n ~= b and w0 then
            local ex, ey, ez = w.pos.x - w0.pos.x - d.x, w.pos.y - w0.pos.y - d.y, w.pos.z - w0.pos.z - d.z
            if math.sqrt(ex * ex + ey * ey + ez * ez) < len * 0.1 then
              S.anc[n] = S.anc[n] or {}
              S.anc[n][b] = true
            end
          end
        end
      end
      S.i, S.k = S.i + 1, 0
      if S.i == math.min(6, #S.list + 1) and not S.moved then
        if not self.full and io.setAll then
          self.full = true; self.ms = nil
          self.log("face: SetRotation/SetPosition do nothing here, trying SetTransform")
        else
          self.log("face: the game ignores writes to this face")
          self.writesIgnored = true
          local names = {}
          for _, n in ipairs(self.names) do if not self:UnderHidden(n) then names[#names + 1] = n end end
          self.names, self.frame = names, {}
          pcall(io.restartHead)
          self.status = "reading"
        end
        return
      end
      if S.i > #S.list then
        self:SetAncestors(S.anc)
        local nested = 0
        for _ in pairs(self.near) do nested = nested + 1 end
        self.log("face: %d of %d hidden-parent bones moved when pushed; %d hang on another one, %d levels",
          S.moved or 0, #S.list, nested, #self.levels)
        if self.path and self.writeFile then
          pcall(self.writeFile, self.path(tostring(self.family) .. "_rig"), M.RigMerge(S.savedRig, S.list, S.anc))
        end
        go("level")
        S.d, S.part, S.frame = 1, 1, {}
      end
    end
    return
  end

  if S.stage == "level" then
    local list = self.levels[S.d]
    if not list then
      self.frame = {}
      for n, F in pairs(S.frame) do
        local near = self.near[n]
        if near and S.w0[near] then
          -- kept relative to the bone it hangs on
          local r = localIn({rot = S.w0[near].rot, pos = S.w0[near].pos}, F)
          self.frame[n] = {rot = r.rot, pos = r.pos, probe = F.probe, scale = F.scale}
        else
          self.frame[n] = F
        end
      end
      local k = S.kinds or {}
      if (S.sizes or 0) > (S.total or 0) / 2 then
        self.sizeKind = (k.world or 0) > (k.own or 0) and "world" or "own"
      end
      self.log("face: %d hidden parents measured; turns read back %d of %d, sizes %d of %d (%s)", self:HiddenCount(),
        S.turns or 0, S.total or 0, S.sizes or 0, S.total or 0, self.sizeKind or "not readable")
      -- faces are symmetric: parents that aren't were caught at a bad moment
      local lop, worst, wd = M.Lopsided(S.frame)
      self.measureTries = (self.measureTries or 0) + 1
      if lop > 3 then
        self.log("face: measurement is lopsided for %d bone pairs (worst %s by %.1f mm)%s", lop, worst, wd * 1000,
          self.measureTries < 3 and ", measuring again" or ", keeping it")
        if self.measureTries < 3 then
          self.ms = nil
          pcall(io.restartHead)
          return
        end
      end
      self.ms = {stage = "end", k = 0}
      pcall(io.restartHead)
      return
    end
    -- bones of earlier levels stay put
    for d = 1, S.d - 1 do for _, n in ipairs(self.levels[d]) do if S.back and S.back[n] then self:Write(n, S.back[n]) end end end
    if S.part == 1 then for _, n in ipairs(list) do self:Write(n, ZERO) end
    elseif S.part == 2 then for _, n in ipairs(list) do self:Write(n, TRIED) end
    else for _, n in ipairs(list) do if S.back[n] then self:Write(n, S.back[n]) end end end
    if S.k < LEVEL_F then return end
    S.k = 0
    local cur = self:HiddenRel()
    S.back = S.back or {}
    -- sizes of the known bones hanging on this level's bones
    local function childSizes()
      local out = {}
      for _, n in ipairs(self.names) do
        local p = self.parent[n]
        if p and self.hidden[p] and self.hiddenDepth[p] == S.d and io.bound(self.binders[n]) then
          local w = io.world(self.binders[n])
          out[n] = w.scale and w.scale.x or nil
        end
      end
      return out
    end
    if S.part == 1 then
      S.kid = childSizes()
      for _, n in ipairs(list) do if cur[n] then S.frame[n] = {rot = cur[n].rot, pos = cur[n].pos, scale = cur[n].scale} end end
    elseif S.part == 2 then
      for _, n in ipairs(list) do
        local F, w = S.frame[n], cur[n]
        if F and w then
          local d = qrot(qconj(F.rot), {x = w.pos.x - F.pos.x, y = w.pos.y - F.pos.y, z = w.pos.z - F.pos.z})
          local p = {x = d.x / PUSH, y = d.y / PUSH, z = d.z / PUSH}
          local okp = true
          for _, v in pairs(p) do if v ~= v or v < 0.05 or v > 20 then okp = false end end
          F.probe = okp and p or ONE
          S.back[n] = localIn(F, S.w0[n])
          S.total = (S.total or 0) + 1
          local t = qmul(qconj(F.rot), w.rot)
          if math.abs(math.abs(t.w) - TURN.w) < 0.005 then S.turns = (S.turns or 0) + 1 end
          if F.scale and w.scale and math.abs(w.scale.x / F.scale.x - 1.5) < 0.05 then S.sizes = (S.sizes or 0) + 1 end
        end
      end
      -- does a bone's size read include its parent's?
      for n, v in pairs(childSizes()) do
        local o = S.kid[n]
        if o and o ~= 0 then
          local k = math.abs(v / o - 1.5) < 0.05 and "world" or math.abs(v / o - 1) < 0.05 and "own" or nil
          if k then S.kinds = S.kinds or {}; S.kinds[k] = (S.kinds[k] or 0) + 1 end
        end
      end
    else
      S.d = S.d + 1
    end
    S.part = S.part % 3 + 1
    return
  end

  if S.k >= BACK_F then self.ms = nil; self.status = "reading" end
end

-- L_/R_ pairs whose places (seen from the head, whose z points sideways)
-- aren't mirror images: how many, the worst, by how much
function M.Lopsided(frame)
  local k, worst, wd = 0, nil, 0
  for n, a in pairs(frame) do
    local b = n:sub(1, 2) == "L_" and frame["R_" .. n:sub(3)]
    if b then
      local d = math.max(math.abs(a.pos.x - b.pos.x), math.abs(a.pos.y - b.pos.y), math.abs(a.pos.z + b.pos.z))
      if d > 0.008 then k = k + 1 end
      if d > wd then worst, wd = n, d end
    end
  end
  return k, worst, wd
end

-- the saved rig file -> anc for the hidden bones now, or nil if one of them
-- was never measured. version 3: {list = names measured, anc}; version 2
-- (before): {anc, bones = count}, only good for the same count
function M.RigFor(data, hidden, count)
  if type(data.anc) ~= "table" then return nil end
  if data.version == 2 then return data.bones == count and data.anc or nil end
  if data.version ~= 3 or type(data.list) ~= "table" then return nil end
  local known = {}
  for _, n in ipairs(data.list) do known[n] = true end
  local anc = {}
  for n in pairs(hidden) do
    if not known[n] then return nil end
    local a = data.anc[n]
    if type(a) == "table" then
      for p in pairs(a) do
        if hidden[p] then anc[n] = anc[n] or {}; anc[n][p] = true end
      end
    end
  end
  return anc
end

-- what's saved after measuring `list`: these bones as measured now, others
-- from before kept
function M.RigMerge(old, list, anc)
  local out = {version = 3, list = {}, anc = {}}
  local now = {}
  for _, n in ipairs(list) do now[n] = true end
  if type(old) == "table" and old.version == 3 and type(old.list) == "table" and type(old.anc) == "table" then
    for _, n in ipairs(old.list) do
      if not now[n] then
        out.list[#out.list + 1] = n
        if type(old.anc[n]) == "table" then out.anc[n] = old.anc[n] end
      end
    end
  end
  for _, n in ipairs(list) do
    out.list[#out.list + 1] = n
    if anc[n] then out.anc[n] = anc[n] end
  end
  table.sort(out.list)
  return out
end

-- while measuring: the stage for the face page, and how far it is (0..1)
function Face:MeasureProgress()
  local S = self.ms
  if not S then return nil end
  if S.stage == "deps" and S.list then return "first time for this face type", (S.i - 1) / math.max(1, #S.list) end
  if S.stage == "level" and self.levels then return nil, (S.d - 1) / math.max(1, #self.levels) end
  return nil, 0
end

function Face:HiddenCount()
  local k = 0
  for _ in pairs(self.hidden or {}) do k = k + 1 end
  return k
end

-- does this bone hang on a hidden one (or is it one)?
function Face:UnderHidden(n)
  local guard = 0
  while n and n ~= "Head_J" and guard < 64 do
    if self.hidden[n] then return true end
    n = self.parent[n]; guard = guard + 1
  end
  return false
end

function Face:Write(n, p)
  local io = self.io
  -- where the hidden parent really is while held (see Refine)
  local fix, f = self.fix and self.fix[n], self.frame and self.frame[n]
  if fix and f then
    local l = localIn(fix, under(f, p))
    p = {rot = l.rot, pos = l.pos, scale = p.scale}
  end
  if self.sent then self.sent[n] = p end
  if self.full then io.setAll(self.uid, self.hashes[n], p)
  else
    io.setRot(self.uid, self.hashes[n], p.rot)
    io.setPos(self.uid, self.hashes[n], p.pos)
    if p.scale and io.setScale then io.setScale(self.uid, self.hashes[n], p.scale) end
  end
end

-- The hidden parents may stand elsewhere once the game's face is stopped. We
-- know what was written and can see where it ended up, so that gives their
-- real place; the bones are then written relative to that.
function Face:Refine()
  local io = self.io
  local h = io.world(self.binders.Head_J)
  local fix, n0 = {}, 0
  local prev = self.fix
  for n in pairs(self.hidden or {}) do
    local f, p, b = self.frame and self.frame[n], self.sent and self.sent[n], self.binders[n]
    if f and p and io.bound(b) then
      local near = self.near and self.near[n]
      local par = (near and self.binders[near]) and io.world(self.binders[near]) or h
      local w = localIn({rot = par.rot, pos = par.pos}, io.world(b))
      local rot = qnorm(qmul(w.rot, qconj(p.rot)))
      local d = qrot(rot, vmul(f.probe or ONE, p.pos))
      local F = {rot = rot, pos = {x = w.pos.x - d.x, y = w.pos.y - d.y, z = w.pos.z - d.z}, probe = f.probe}
      local off = math.abs(F.pos.x - f.pos.x) + math.abs(F.pos.y - f.pos.y) + math.abs(F.pos.z - f.pos.z)
      if off < 0.15 then fix[n] = F; if off > 1e-3 then n0 = n0 + 1 end elseif prev then fix[n] = prev[n] end
    end
  end
  self.fix = fix
  self.log("face: %d hidden parents stand elsewhere while held, corrected", n0)
end

-- the face bones' local rotations/positions as they are now
function Face:Read()
  local io = self.io
  local world = {}
  local function w(n)
    if world[n] == nil then
      local b = self.binders[n]
      world[n] = (b and io.bound(b)) and io.world(b) or false
    end
    return world[n] or nil
  end
  local out = {}
  for _, n in ipairs(self.names) do
    local pw = w(self.parent[n])
    local f = self.hidden and self.hidden[n] and self.frame and self.frame[n]
    local l
    if f then
      local par = w((self.near and self.near[n]) or "Head_J")
      local bw = w(n)
      if par and bw then
        local P = under({rot = par.rot, pos = par.pos}, {rot = f.rot, pos = f.pos})
        l = localIn({rot = P.rot, pos = P.pos, probe = f.probe, scale = f.scale}, bw)
      end
    else
      local bw = w(n)
      l = M.Local(bw, pw)
      if l and self.sizeKind and bw.scale then
        l.scale = self.sizeKind == "world" and pw.scale and vdiv(bw.scale, pw.scale) or copy3(bw.scale)
      end
    end
    if l then out[n] = l end
  end
  return out
end

-- hold the face: the game's face animation stops, ours is written
function Face:Hold(on)
  if on == self.held or self.status ~= "ready" then return end
  self.held = on
  self.checkAt = nil
  if on then self.fix, self.sent = nil, {} end
  local io = self.io
  if on then
    pcall(io.stopHead, self.uid)
    self.log("face: held")
  else
    -- bones the game doesn't move itself would stay where they were put
    for _, n in ipairs(self.names) do
      local o = self.orig[n]
      if o then pcall(self.Write, self, n, o) end
    end
    pcall(io.restartHead)
    self.fix, self.sent = nil, nil
    self.log("face: given back to the game")
  end
end

-- show the game's own version of what's set (or of the last expression used),
-- and log how far ours is from it
function Face:Preview(on)
  if on == (self.preview ~= nil) or self.status ~= "ready" or self.learn then return false end
  local io = self.io
  if not on then
    local P = self.preview
    self.preview = nil
    for l = 0, 4 do pcall(io.stopManual, self.uid, l) end
    if P.wasHeld then self:Hold(true) end
    return true
  end
  -- the strongest expression per region
  local best, part = {}, {}
  for _, e in ipairs(M.Catalog(self.family, self.parts)) do
    part[e.clip] = e
    local w = self.weights[e.clip] or 0
    if w > 0 and (not best[e.layer] or w > best[e.layer].w) then best[e.layer] = {w = w, e = e} end
  end
  local list = {}
  for _, b in pairs(best) do list[#list + 1] = b.e end
  if #list == 0 and self.lastClip and part[self.lastClip] then list[1] = part[self.lastClip] end
  if #list == 0 then return false end
  local P = {wasHeld = self.held, list = list, t0 = self:Now(), stage = "back"}
  self.preview = P
  self:Hold(false)
  return true
end

function Face:PreviewNames()
  local out = {}
  for _, e in ipairs(self.preview and self.preview.list or {}) do out[#out + 1] = e.label end
  return table.concat(out, " + ")
end

function Face:TickPreview()
  local P = self.preview
  if not P then return end
  local io, now = self.io, self:Now()
  if P.stage == "back" then
    if now - P.t0 < 0.4 then return end
    for _, e in ipairs(P.list) do pcall(io.playClip, e.clip, e.layer) end
    P.stage, P.t0 = "play", now
  elseif P.stage == "play" and now - P.t0 > 1 then
    P.stage = "shown"
    -- ours, at full strength, against what the game shows now
    local weights = {}
    for _, e in ipairs(P.list) do weights[e.clip] = 1 end
    local want, got = M.Mix(self.orig, self.deltas, weights), self:Read()
    if self.neutralNow then want = M.Mix(self.neutralNow, self.deltas, weights) end
    local rows = {}
    for n, a in pairs(want) do
      local b = got[n]
      if b then
        local d = math.max(math.abs(a.pos.x - b.pos.x), math.abs(a.pos.y - b.pos.y), math.abs(a.pos.z - b.pos.z)) * 1000
        local t = math.deg(2 * math.acos(math.min(1, math.abs(a.rot.x * b.rot.x + a.rot.y * b.rot.y + a.rot.z * b.rot.z + a.rot.w * b.rot.w))))
        local z = (a.scale and b.scale) and math.max(math.abs(a.scale.x - b.scale.x), math.abs(a.scale.y - b.scale.y), math.abs(a.scale.z - b.scale.z)) or 0
        if d > 0.5 or t > 1 or z > 0.02 then rows[#rows + 1] = {d + t + z * 10, string.format("%s %.1fmm %.0fdeg size %.2f", n, d, t, z)} end
      end
    end
    table.sort(rows, function(x, y) return x[1] > y[1] end)
    local out = {}
    for k = 1, math.min(12, #rows) do out[k] = rows[k][2] end
    self.log("face: game version of %s: %d bones differ from ours%s", self:PreviewNames(), #rows, #out > 0 and (": " .. table.concat(out, ", ")) or "")
  end
end

function Face:Pose()
  local pose = M.Mix(self.base, self.deltas, self.weights)
  if self.groupsOn then self:ApplyGroups(pose) end
  return pose
end

------------------------------------------------------------------------------
-- groups: parts of the face moved, turned and resized as one (off until
-- groupsOn). Seen from the head: -x is up, -y forward, -z the character's left.
-- A paired group works on both sides, mirrored.
------------------------------------------------------------------------------

local function has(...)
  local words = {...}
  return function(n)
    for _, w in ipairs(words) do if n:find(w, 1, true) then return true end end
    return false
  end
end
local isBrow, isLidUp, isLidDown = has("eyeblow"), has("eyelid_up", "eyelash_up"), has("eyelid_down")
local function isEye(n) return M.IsEyeBone(n) end
local isIris = has("iris", "pupil", "eye_highlight")
local isMouth = has("mouth_")
local function both(f, g) return function(n) return f(n) and g(n) end end
local function left(n) return n:sub(1, 2) == "L_" end
local function right(n) return n:sub(1, 2) == "R_" end
local isCheek = has("cheek", "chobo")
local isJaw = has("jaw")
M.GROUPS = {
  {id = "eyes", label = "Both eyes", pair = isEye},
  {id = "eyeL", label = "Left eye", test = both(isEye, left)},
  {id = "eyeR", label = "Right eye", test = both(isEye, right)},
  {id = "iris", label = "Both irises", pair = isIris},
  {id = "lidUp", label = "Upper lids", pair = isLidUp},
  {id = "lidDown", label = "Lower lids", pair = isLidDown},
  {id = "brows", label = "Both brows", pair = both(isBrow, function(n) return n ~= "eyeblow_center" end)},
  {id = "browL", label = "Left brow", test = both(isBrow, left)},
  {id = "browR", label = "Right brow", test = both(isBrow, right)},
  {id = "mouth", label = "Mouth (lips)", test = isMouth},
  {id = "mouthAll", label = "Mouth with teeth, tongue", test = has("mouth_", "teeth_", "tongue")},
  {id = "lipUp", label = "Upper lip", test = both(isMouth, has("_up"))},
  {id = "lipDown", label = "Lower lip", test = both(isMouth, has("_down"))},
  {id = "corners", label = "Mouth corners", pair = has("mouth_side", "mouth_inner_side")},
  {id = "teethUp", label = "Upper teeth", test = has("teeth_up")},
  {id = "teethDown", label = "Lower teeth", test = has("teeth_down")},
  {id = "tongue", label = "Tongue", test = has("tongue")},
  {id = "jaw", label = "Jaw", test = isJaw},
  {id = "cheeks", label = "Cheeks", pair = isCheek},
  {id = "nose", label = "Nose", test = has("nose_")},
}
-- range: value at either end of the slider
M.GROUP_FIELDS = {
  {id = "up", label = "Up / down", range = 20, fmt = "%.1f mm"},
  {id = "side", label = "Sideways", range = 20, fmt = "%.1f mm"},
  {id = "fwd", label = "Forward / back", range = 20, fmt = "%.1f mm"},
  {id = "roll", label = "Tilt", range = 45, fmt = "%.0f°"},
  {id = "yaw", label = "Turn", range = 45, fmt = "%.0f°"},
  {id = "pitch", label = "Nod", range = 45, fmt = "%.0f°"},
  {id = "size", label = "Size", range = 1, fmt = "%.2fx", show = function(v) return 2 ^ v end},
}

local function axisQ(x, y, z, deg)
  local h = math.rad(deg) / 2
  local k = math.sin(h)
  return {x = x * k, y = y * k, z = z * k, w = math.cos(h)}
end

function Face:GroupValue(id, field)
  local g = self.groups and self.groups[id]
  return g and g[field] or 0
end
function Face:SetGroup(id, field, v)
  self:Preview(false)
  self.groups = self.groups or {}
  local g = self.groups[id] or {}
  g[field] = v ~= 0 and v or nil
  self.groups[id] = next(g) and g or nil
  self.recheck = 40
  self:Hold(true)
end
function Face:SetGroupsOn(on)
  self:Preview(false)
  self.groupsOn = on and true or nil
  self.recheck = 40
end

-- the groups this face has bones for
function Face:GroupList()
  if self.groupCache and self.groupNames == self.names then return self.groupCache end
  local out = {}
  for _, g in ipairs(M.GROUPS) do
    local test = g.test or g.pair
    for _, n in ipairs(self.names) do if test(n) then out[#out + 1] = g; break end end
  end
  self.groupCache, self.groupNames = out, self.names
  return out
end

-- change the pose by every group that's set, in list order
function Face:ApplyGroups(pose)
  if not (self.groups and next(self.groups)) then return end
  for _, g in ipairs(M.GROUPS) do
    local v = self.groups[g.id]
    if v then
      if g.pair then
        self:MoveGroup(pose, both(g.pair, left), v, 1)
        self:MoveGroup(pose, both(g.pair, right), v, -1)
      else
        self:MoveGroup(pose, g.test, v, 1)
      end
    end
  end
end

-- how a group's values turn it, seen from the head, and back
function M.GroupTurn(v, side)
  return qmul(axisQ(0, -1, 0, (v.roll or 0) * side), qmul(axisQ(-1, 0, 0, (v.yaw or 0) * side), axisQ(0, 0, -1, v.pitch or 0)))
end
local atan2 = math.atan2 or math.atan
function M.GroupAngles(q, side)
  local x, y, z, w = q.x, q.y, q.z, q.w
  local sb = math.max(-1, math.min(1, 2 * (w * x - y * z)))
  local a, g
  if math.abs(sb) < 0.9999 then
    a = atan2(2 * (x * z + w * y), 1 - 2 * (x * x + y * y))
    g = atan2(2 * (x * y + w * z), 1 - 2 * (x * x + z * z))
  else
    a, g = atan2(-2 * (x * z - w * y), 1 - 2 * (y * y + z * z)), 0
  end
  return -math.deg(a) * side, -math.deg(math.asin(sb)) * side, -math.deg(g)
end

-- where bones are, seen from the head: world(name), parentOf(name)
function Face:Space(pose)
  local ID = {rot = IDQ, pos = {x = 0, y = 0, z = 0}}
  local W = {}
  -- where a bone's parent is, seen from the head
  local world
  local function parentOf(n)
    local f = self.hidden and self.hidden[n] and self.frame and self.frame[n]
    if f then
      local near = self.near and self.near[n]
      local P = under(near and world(near) or ID, {rot = f.rot, pos = f.pos})
      return {rot = P.rot, pos = P.pos, probe = f.probe}
    end
    local p = self.parent[n]
    if not p or p == "Head_J" then return ID end
    local w = world(p)
    return {rot = w.rot, pos = w.pos, probe = pose[p] and pose[p].scale or nil}
  end
  function world(n)
    if W[n] then return W[n] end
    if n == "Head_J" or not pose[n] then return ID end
    W[n] = under(parentOf(n), pose[n])
    return W[n]
  end
  return world, parentOf
end

-- side: 1, or -1 for the mirrored (right) half of a pair. Returns the group's
-- middle (before the move), the move and the turn, all seen from the head.
-- v nil: only those, nothing is moved. turns: bone -> {rot, size} so far
function Face:MoveGroup(pose, test, v, side, turns)
  local still = v == nil
  v = v or {}
  local world, parentOf = self:Space(pose)
  -- the group's own top bones; what hangs on them comes along
  local tops, c, k = {}, {x = 0, y = 0, z = 0}, 0
  for _, n in ipairs(self.names) do
    if pose[n] and test(n) then
      local p, inside, guard = self.parent[n], false, 0
      while p and p ~= "Head_J" and guard < 64 do
        if test(p) then inside = true; break end
        p = self.parent[p]; guard = guard + 1
      end
      if not inside then
        local w = world(n)
        tops[#tops + 1] = n
        c.x, c.y, c.z, k = c.x + w.pos.x, c.y + w.pos.y, c.z + w.pos.z, k + 1
      end
    end
  end
  if k == 0 then return end
  c = {x = c.x / k, y = c.y / k, z = c.z / k}
  local s = 2 ^ (v.size or 0)
  local q = M.GroupTurn(v, side)
  local mv = {x = -(v.up or 0) / 1000, y = -(v.fwd or 0) / 1000, z = -(v.side or 0) / 1000 * side}
  if still then return c, mv, q end
  local new = {}
  for _, n in ipairs(tops) do
    if turns then
      local t = turns[n] or {rot = IDQ, size = 1}
      turns[n] = {rot = qmul(q, t.rot), size = t.size * s}
    end
    local w = world(n)
    local d = qrot(q, {x = (w.pos.x - c.x) * s, y = (w.pos.y - c.y) * s, z = (w.pos.z - c.z) * s})
    local l = localIn(parentOf(n), {rot = qnorm(qmul(q, w.rot)), pos = {x = c.x + d.x + mv.x, y = c.y + d.y + mv.y, z = c.z + d.z + mv.z}})
    local sc = pose[n].scale
    new[n] = {rot = l.rot, pos = l.pos, scale = sc and {x = sc.x * s, y = sc.y * s, z = sc.z * s} or nil}
  end
  for n, p in pairs(new) do pose[n] = p end
  return c, mv, q
end

-- for the gizmo: the handles of group g (one per side) and its bones, with
-- every group applied, seen from the head
function Face:GroupScene(g)
  local pose, turns = M.Mix(self.base, self.deltas, self.weights), {}
  local S = {handles = {}, bones = {}, order = {}}
  for _, o in ipairs(M.GROUPS) do
    local v = self.groups and self.groups[o.id]
    if v or o.id == g.id then
      for _, side in ipairs(o.pair and {1, -1} or {1}) do
        local test = o.pair and both(o.pair, side == 1 and left or right) or o.test
        local c, mv, q = self:MoveGroup(pose, test, v, side, turns)
        if c and o.id == g.id then
          S.handles[side] = {c = c, pos = {x = c.x + mv.x, y = c.y + mv.y, z = c.z + mv.z}, rot = q}
        end
      end
    end
  end
  local world, parentOf = self:Space(pose)
  local test = g.test or g.pair
  for _, n in ipairs(self.names) do
    if pose[n] and test(n) then
      local w = world(n)
      S.bones[n] = {pos = w.pos, rot = w.rot}
      S.order[#S.order + 1] = n
    end
  end
  S.pose, S.turns, S.parentOf = pose, turns, parentOf
  return S
end

-- put a handle somewhere / turn it (seen from the head)
function Face:PlaceGroup(g, side, pos, rot)
  local h = self:GroupScene(g).handles[side]
  if not h then return end
  if pos then
    self:SetGroup(g.id, "up", -(pos.x - h.c.x) * 1000)
    self:SetGroup(g.id, "fwd", -(pos.y - h.c.y) * 1000)
    self:SetGroup(g.id, "side", -(pos.z - h.c.z) * 1000 * side)
  end
  if rot then
    local roll, yaw, pitch = M.GroupAngles(qnorm(rot), side)
    self:SetGroup(g.id, "roll", roll)
    self:SetGroup(g.id, "yaw", yaw)
    self:SetGroup(g.id, "pitch", pitch)
  end
end

-- put one bone of a group somewhere / turn it (seen from the head). Only the
-- bone's own base changes, so expressions and groups stay on top of it.
function Face:PlaceBone(g, name, pos, rot)
  local b = self.base[name]
  if not b then return end
  self:Preview(false)
  -- a group's middle moves a little with the bone: a few rounds settle it
  for _ = 1, pos and 8 or 1 do
    local S = self:GroupScene(g)
    local w, P, t = S.bones[name], S.parentOf(name), S.turns[name] or {rot = IDQ, size = 1}
    if not w then return end
    if rot then
      local want = qnorm(qmul(qconj(P.rot), qmul(qconj(t.rot), rot)))
      -- what expressions add to the base's turn stays added
      local mixed = M.Mix({[name] = b}, self.deltas, self.weights)[name]
      b.rot = qnorm(qmul(want, qconj(qmul(qconj(b.rot), mixed.rot))))
      rot = nil
    end
    if pos then
      local e = {x = pos.x - w.pos.x, y = pos.y - w.pos.y, z = pos.z - w.pos.z}
      if math.abs(e.x) + math.abs(e.y) + math.abs(e.z) < 1e-7 then break end
      e = qrot(qconj(P.rot), qrot(qconj(t.rot), e))
      local k = vdiv({x = e.x / t.size, y = e.y / t.size, z = e.z / t.size}, P.probe or ONE)
      b.pos = {x = b.pos.x + k.x, y = b.pos.y + k.y, z = b.pos.z + k.z}
    end
  end
  self.recheck = 40
  self:Hold(true)
end

-- the head in the world, and between the two
function Face:HeadWorld() return self.io.world(self.binders.Head_J) end
function M.ToWorld(H, p)
  local d = qrot(H.rot, p)
  return {x = H.pos.x + d.x, y = H.pos.y + d.y, z = H.pos.z + d.z}
end
function M.ToHead(H, p)
  return qrot(qconj(H.rot), {x = p.x - H.pos.x, y = p.y - H.pos.y, z = p.z - H.pos.z})
end

-- every frame while held
function Face:Apply()
  if not (self.held and self.status == "ready") then return end
  local io = self.io
  -- the game can start a blink or an expression again: stop its face layers
  -- now and then (like the body's refreeze)
  self.applyN = (self.applyN or 0) + 1
  if self.applyN % 60 == 0 then pcall(io.stopHead, self.uid) end
  local pose = self:Pose()
  for _, n in ipairs(self.names) do
    local p = pose[n]
    if p then self:Write(n, p) end
  end
  -- is the face really following? (once per hold)
  if not self.checkAt then self.checkAt = self.applyN + 15 end
  if self.applyN == self.checkAt then self:Refine() end
  if self.applyN == self.checkAt + 15 then self:CheckFollows(pose) end
  -- and again once an expression has been set and left alone for a moment
  if self.recheck and self.applyN >= self.checkAt + 16 then
    self.recheck = self.recheck - 1
    if self.recheck <= 0 then self.recheck = nil; self:CheckFollows(pose) end
  end
end

function Face:CheckFollows(pose)
  local now = self:Read()
  local off, total, worst, worstD = 0, 0, nil, 0
  for n, p in pairs(pose) do
    local q = now[n]
    if q then
      total = total + 1
      local d = math.abs(p.pos.x - q.pos.x) + math.abs(p.pos.y - q.pos.y) + math.abs(p.pos.z - q.pos.z)
        + (1 - math.abs(p.rot.x * q.rot.x + p.rot.y * q.rot.y + p.rot.z * q.rot.z + p.rot.w * q.rot.w))
      if d > 1e-3 then off = off + 1 end
      if d > worstD then worst, worstD = n, d end
    end
  end
  self.log("face: check: %d of %d bones aren't where they were put (worst %s by %.4f)", off, total, tostring(worst), worstD)
end

-- hand edits: a bone's local rotation, relative to the captured face
function Face:SetRot(name, q)
  self:Preview(false)
  local b = self.base[name]
  if b then b.rot = qnorm(q); self:Hold(true) end
end

function Face:ResetBone(name)
  local o = self.orig[name]
  if o then self.base[name] = {rot = copyQ(o.rot), pos = copy3(o.pos), scale = copy3(o.scale)} end
end

function Face:SetWeight(clip, w)
  self.lastClip = clip
  self:Preview(false)
  if w == 0 then self.weights[clip] = nil else self.weights[clip] = w end
  self.recheck = 40
  self:Hold(true)
end

-- back to how the face was when it was found (and no expressions)
function Face:Neutral()
  for n, o in pairs(self.orig) do self.base[n] = {rot = copyQ(o.rot), pos = copy3(o.pos), scale = copy3(o.scale)} end
  -- a neutral face from an earlier session was measured against parents that
  -- may have been measured differently: only this session's counts
  if self.neutralNow then
    for n, o in pairs(self.neutralNow) do if self.base[n] then self.base[n] = {rot = copyQ(o.rot), pos = copy3(o.pos), scale = copy3(o.scale)} end end
  end
  self.weights, self.groups = {}, nil
end

-- for keys: the face as shown, bones by name
function Face:Snapshot()
  local pose = self:Pose()
  local rot, pos = {}, {}
  for n, p in pairs(pose) do rot[n] = copyQ(p.rot); pos[n] = copy3(p.pos) end
  return rot, pos
end

-- a key's face (bones by name): it becomes the base, sliders start from it
function Face:SetFromKey(rot, pos)
  local any = false
  for n, q in pairs(rot or {}) do
    local b = self.base[n]
    if b then b.rot = qnorm(q); any = true end
  end
  for n, v in pairs(pos or {}) do
    local b = self.base[n]
    if b then b.pos = copy3(v); any = true end
  end
  if any then self.weights, self.groups = {}, nil; self:Hold(true) end
  return any
end

-- undo
function Face:Snap()
  local s = {base = {}, weights = {}, held = self.held}
  for n, b in pairs(self.base) do s.base[n] = {rot = copyQ(b.rot), pos = copy3(b.pos), scale = copy3(b.scale)} end
  for c, w in pairs(self.weights) do s.weights[c] = w end
  if self.groups then
    s.groups = {}
    for id, g in pairs(self.groups) do
      s.groups[id] = {}
      for k, v in pairs(g) do s.groups[id][k] = v end
    end
  end
  s.groupsOn = self.groupsOn
  return s
end
function Face:Restore(s)
  if not s then return end
  self.base, self.weights = s.base, s.weights
  self.groups, self.groupsOn = s.groups, s.groupsOn
  if s.held then self:Hold(true) end
end

function Face:Release()
  self.learn, self.preview = nil, nil
  self:Hold(false)
  self:KeepBlinkOff()
end

------------------------------------------------------------------------------
-- learning the game's expressions
------------------------------------------------------------------------------

function Face:Learned() return self.neutral ~= nil and next(self.deltas) ~= nil end

function Face:LoadLearned()
  if not (self.family and self.path and self.readFile) then return end
  local ok, data = pcall(self.readFile, self.path(self.famId or self.family))
  -- version 7: older files lack the sizes of some bones
  if not (ok and type(data) == "table" and data.version == 7 and data.family == (self.famId or self.family)
      and type(data.clips) == "table" and next(data.clips)) then return end
  -- learned from a dress by mistake: no face bone in it
  local want, got = false, false
  for _, n in ipairs(self.names) do if M.FaceLike(n) then want = true; break end end
  for n in pairs(type(data.neutral) == "table" and data.neutral or {}) do if M.FaceLike(n) then got = true; break end end
  if want and not got then
    self.log("face: the learned file for %s has no face bones in it, not used: press Learn", tostring(self.famId or self.family))
    return
  end
  -- learned by the first fast Learn: some shapes are copies of the one before
  if type(data.adjRaw) == "table" and data.learn ~= 2 then
    self.log("face: the learned file for %s has wrong shapes in it, not used: press Learn", tostring(self.famId or self.family))
    return
  end
  self.neutral = data.neutral
  self.deltas = data.clips or {}
  self.adjRaw = type(data.adjRaw) == "table" and data.adjRaw or nil
  if not self.adjRaw then
    -- files from before: the shapes still have the step in them
    self.adjRaw = {}
    for clip, d in pairs(self.deltas) do if M.IsAdj(clip) then self.adjRaw[clip] = d end end
  end
  for clip in pairs(self.adjRaw) do self.deltas[clip] = nil end
  self:UseAdj()
  self.tried = type(data.tried) == "table" and data.tried or {}
  local n = 0
  for _ in pairs(self.deltas) do n = n + 1 end
  self.log("face: %d learned expressions loaded for %s", n, self.family)
end

-- the emotes as text: what each one uses, by slider name
local AREA = {EyeBrowLayer = "Brows", EyeLayer = "Eyes", MouthLayer = "Mouth", NoseLayer = "Nose", FaceLayer = "Face"}
local AREA_OF = {b = "Brows", e = "Eyes", m = "Mouth"}
function M.EmoteText(list)
  local known = {}
  for _, shorts in pairs(M.CLIPS) do for _, s in ipairs(shorts) do known[s] = true end end
  local T = {}
  local function add(fmt, ...) T[#T + 1] = select("#", ...) > 0 and string.format(fmt, ...) or fmt end
  local function r(v) return (string.format("%.3f", v):gsub("0+$", ""):gsub("%.$", "")) end
  local function nums(t, names)
    local out = {}
    for _, n in ipairs(names) do if t and t[n] then out[#out + 1] = n .. " " .. r(t[n]) end end
    return table.concat(out, ", ")
  end
  local function curve(c)
    local out = {}
    for k, v in ipairs(c) do out[k] = r(v) end
    return table.concat(out, " > ")
  end
  local function curves(t)
    local names = {}
    for k, v in pairs(t) do if type(k) == "string" and k:match("Curve$") and type(v) == "table" then names[#names + 1] = k end end
    table.sort(names)
    for _, k in ipairs(names) do add("             %s: %s", k, curve(t[k])) end
  end
  add("Star Resonance emotes: the face pieces each one uses")
  add("")
  add("Piece line: area, slider name, strength, stage, (game name) [face it was made for]")
  add("stage = the game's own number (AutoIndex). Eyes: 0 open, 1 half, 2 closed. Mouth: 0 closed, 1 half, 2 open.")
  add("        Those meanings are a guess from the game's names. Use one stage per area, not all together.")
  add("<- default = the stage the game marks as the default one.")
  add("auto = the game may blink or move the mouth by itself.")
  add("curve = the value over time, read at 0, 25, 50, 75 and 100% (a guess: the game's curve may use other times).")
  add("* = the poser has no slider with that name. Pieces with no shape are left out.")
  for _, e in ipairs(list) do
    add("")
    add("%s   [%s, id %s]", tostring(e.name), tostring(e.emote), tostring(e.id))
    for _, s in ipairs(e.sequences or {}) do
      if #e.sequences > 1 then add("  Version %s", tostring(s.id)) end
      for _, st in ipairs(s.steps or {}) do
        add("    Starts at %s s, lasts %s s", r(st.start or 0), r(st.duration or 0))
        if st.eyeDefault or st.mouthDefault then
          add("    Default stage: eyes %s, mouth %s.  Auto: eyes %s, mouth %s", tostring(st.eyeDefault), tostring(st.mouthDefault),
            st.eyeAuto and "yes" or "no", st.mouthAuto and "yes" or "no")
        end
        for _, p in ipairs(st.pieces or {}) do
          if p.clip ~= "" and p.clip ~= "nil" then
            local face, short = p.clip:match("_emo_([^_]+)_(.+)$")
            short = short or p.clip
            local area = AREA[p.layer] or p.layer
            local name = short == "def" and "Neutral" or (M.Label(short) .. (known[short] and "" or " *"))
            local own = short ~= "def" and AREA_OF[short:match("^(%a)_") or ""]
            if own and own ~= area then name = name .. " (" .. own:lower() .. " slider)" end
            local default = (p.layer == "EyeLayer" and st.eyeDefault) or (p.layer == "MouthLayer" and st.mouthDefault)
            add("      %-6s %-24s %4s%%  stage %s%s  (%s) [face %s]%s", area, name, string.format("%.0f", (p.weight or 0) * 100), tostring(p.index or "?"),
              default and p.index == default and " <- default" or "", short, tostring(face),
              p.curve and ("  curve " .. curve(p.curve)) or "")
          end
        end
        for _, q in ipairs(st.special or {}) do
          if q.vector then add("      %s: %s", q.layer, nums(q.vector, {"x", "y"})); curves(q) end
          if q.texture and q.texture.name ~= "" and q.texture.name ~= "nil" then
            add("      Picture %s: %s%s", q.texture.name, nums(q.texture, {"x", "y", "scale", "rotation"}), q.texture.flip and ", flipped" or "")
            add("             color: %s", nums(q.texture.color, {"r", "g", "b", "a"}))
            curves(q.texture)
          end
        end
      end
    end
  end
  return table.concat(T, "\r\n") .. "\r\n"
end

-- the game's face emotes and the pieces each is made of, as a file to read
function Face:SaveEmotes()
  if M.emotesSaved then return end
  M.emotesSaved = true
  -- a reference file only (nothing reads it back), and reading every emote
  -- takes a second or two: made once, not on every opening of the face page
  -- (delete face_emotes.json to make it again, e.g. after a game update)
  local okp, path = pcall(self.path, "emotes")
  local f = okp and io.open(tostring(path), "rb")
  if f then f:close(); return end
  local ok, list, note = pcall(self.io.emotes)
  if not ok then self.log("face: can't read the game's face emotes: %s", tostring(list)); return end
  local found = 0
  for _, e in ipairs(list) do if e.sequences and #e.sequences > 0 then found = found + 1 end end
  local wok, err = pcall(self.writeFile, self.path("emotes"), {version = 2, emotes = list})
  local tok, terr = pcall(function()
    local path = tostring(self.path("emotes")):gsub("[^/\\]*$", "emote_parts.txt")
    local file = assert(io.open(path, "wb"))
    file:write(M.EmoteText(list))
    file:close()
  end)
  if not tok then self.log("face: can't write emote_parts.txt: %s", tostring(terr)) end
  self.log("face: game face emotes: %d, pieces found for %d%s%s", #list, found, note and (" (" .. note .. ")") or "",
    wok and ", saved to face_emotes.json" or (", can't save: " .. tostring(err)))
end

-- the adjustment shapes as sliders use them, from what was read
function Face:UseAdj()
  if not (self.adjRaw and next(self.adjRaw)) then return end
  local k = 0
  for clip, d in pairs(M.AdjClean(self.adjRaw)) do self.deltas[clip] = d; k = k + 1 end
  for clip in pairs(self.deltas) do
    if M.IsAdj(clip) and not self.adjRaw[clip] then self.deltas[clip] = nil end
  end
  self.log("face: %d adjustment shapes, without the step to the standard face", k)
end

function Face:SaveLearned()
  if not (self.family and self.path and self.writeFile) or not next(self.deltas) then return end
  local ok, err = pcall(self.writeFile, self.path(self.famId or self.family),
    {version = 7, family = self.famId or self.family, neutral = self.neutral, clips = self.deltas, tried = self.tried, adjRaw = self.adjRaw, learn = 2})
  if not ok then self.log("face: can't save learned expressions: %s", tostring(err)) end
end

-- Learning plays every expression once and reads the face (Tick every frame).
-- The game's blinking is off meanwhile. A read only counts once the face has
-- stopped moving, so fades and half blinks don't get in, and brow and mouth
-- expressions never take over eye bones.
local EYE = {"eyelid", "eyelash", "iris", "pupil", "eye_highlight", "eyerush"}
function M.IsEyeBone(n)
  for _, e in ipairs(EYE) do if n:find(e, 1, true) then return true end end
  return false
end
M.SAME_MAX = 2.4   -- s a shape may look like the one before it until that's believed
local READ_EVERY, STABLE, STILL = 0.02, 3, 2e-4   -- s between reads, reads in a row, metres of movement allowed
local MIN_WAIT, MAX_WAIT, REST_MAX = 0.06, 1.0, 0.5

-- Brows, eyes and mouth are learned together, one expression of each at a
-- time: they move different bones. Which of the three a bone / expression is;
-- nil = an expression that's learned alone (jaw, nose, cheeks...).
function M.BoneRegion(n)
  if M.IsEyeBone(n) then return "eyes" end
  if n:find("eyeblow", 1, true) then return "brows" end
  return "mouth"
end
function M.ClipRegion(e)
  if not e.adj then return e.part end
  local h = e.short:match("^%a+_(%a+)")
  if h == "e" or h == "eh" or h == "ei" or h == "el" or h == "ep" then return "eyes" end
  if h == "b" then return "brows" end
  if h == "m" or h == "t" then return "mouth" end
end
function M.Rounds(list)
  local q, solo, rounds = {eyes = {}, brows = {}, mouth = {}}, {}, {}
  for _, e in ipairs(list) do
    local r = M.ClipRegion(e)
    table.insert(r and q[r] or solo, e)
  end
  for k = 1, math.max(#q.eyes, #q.brows, #q.mouth) do
    local round = {}
    for _, r in ipairs({"brows", "eyes", "mouth"}) do
      if q[r][k] then round[#round + 1] = {e = q[r][k], region = r} end
    end
    rounds[#rounds + 1] = round
  end
  for _, e in ipairs(solo) do rounds[#rounds + 1] = {{e = e}} end
  return rounds
end

-- biggest change of any bone between two reads
function M.PoseDist(a, b, only)
  local m = 0
  for n, p in pairs(a) do
    local q = b[n]
    if q and (not only or only(n)) then
      local d = math.max(math.abs(p.pos.x - q.pos.x), math.abs(p.pos.y - q.pos.y), math.abs(p.pos.z - q.pos.z))
      d = math.max(d, (1 - math.abs(p.rot.x * q.rot.x + p.rot.y * q.rot.y + p.rot.z * q.rot.z + p.rot.w * q.rot.w)) * 0.5)
      if p.scale and q.scale then d = math.max(d, math.abs(p.scale.x - q.scale.x) * 0.01, math.abs(p.scale.y - q.scale.y) * 0.01) end
      if d > m then m = d end
    end
  end
  return m
end

function Face:Now()
  return self.io.now and self.io.now() or os.clock()
end

function Face:StartLearning()
  if self.status ~= "ready" then return false, "face not ready" end
  if not self.family then return false, "face type unknown" end
  self:Preview(false)
  self.wasHeld = self.held
  self:Hold(false)
  local io = self.io
  for l = 0, 4 do pcall(io.stopManual, self.uid, l) end
  -- the neutral face is read first: the game's default one, not an emote's
  if io.playDefault then pcall(io.playDefault) end
  -- only what hasn't been learned yet; everything if nothing is missing
  local all, list = M.Catalog(self.family, self.parts), {}
  for _, e in ipairs(all) do
    if not (self.deltas[e.clip] or (self.tried and self.tried[e.clip])) then list[#list + 1] = e end
  end
  local again = #list == 0 or not self.neutral
  if again then list = all end
  self.learn = {again = again, poses = {}, tried = {}, list = list, i = 0, t0 = self:Now(), deltas = {}, failed = 0, unsteady = 0, started = self:Now(), stage = "neutral"}
  self.learn.rounds = M.Rounds(list)
  self:KeepBlinkOff()
  self.log("face: learning %d expressions for %s (blinking %s)", #self.learn.list, self.family,
    self.blinkOff and "off" or "can't be stopped")
  return true
end

function Face:Learning() return self.learn ~= nil end
function Face:LearnProgress()
  local L = self.learn
  if not L then return 1 end
  return L.i / math.max(1, #L.rounds)
end

-- no blinking while learning, measuring or held (every frame)
function Face:KeepBlinkOff()
  local io = self.io
  if not io.blink then return end
  local off = self.held or self.learn ~= nil or self.preview ~= nil or self.status == "measuring"
  if off then
    local ok, r = pcall(io.blink, false)
    if not ok and not self.blinkWarned then self.blinkWarned = true; self.log("face: can't stop blinking: %s", tostring(r)) end
    self.blinkOff = ok and r == true
  elseif self.blinkOff ~= nil then
    pcall(io.blink, true)
    self.blinkOff = nil
  end
end

-- a read every READ_EVERY; returns the pose once STABLE reads in a row agree
function Face:SteadyRead(L, now)
  if L.nextRead and now < L.nextRead then return nil end
  L.nextRead = now + READ_EVERY
  local p = self:Read()
  if L.prevRead and M.PoseDist(L.prevRead, p) < STILL then L.same = (L.same or 1) + 1 else L.same = 1 end
  L.prevRead = p
  if L.same >= STABLE then return p end
  return nil, p
end

function Face:NextStage(L, stage, now)
  L.stage, L.t0 = stage, now
  L.prevRead, L.same, L.nextRead = nil, nil, nil
end

function Face:Tick()
  self:KeepBlinkOff()
  self:TickPreview()
  local L = self.learn
  if not L then return end
  local io = self.io
  local now = self:Now()
  local age = now - L.t0

  if L.stage == "neutral" then
    -- a blink already running when blinking was switched off is over by then
    if age < 0.6 then return end
    local p, cur = self:SteadyRead(L, now)
    if not p and age > 3 then p = cur or L.prevRead; self.log("face: the neutral face never stood still") end
    if not p then return end
    L.neutral = p
    L.i = 1
    for _, it in ipairs(L.rounds[1]) do pcall(io.playClip, it.e.clip, it.e.layer) end
    self:NextStage(L, "play", now)
    return
  end

  local round = L.rounds[L.i]
  -- the bones an expression answers for: its region's; alone, all but the
  -- eyes (they can glance about by themselves)
  local function owns(it, n)
    if it.region then return #round > 1 and M.BoneRegion(n) == it.region or (#round == 1 and (it.region == "eyes" or not M.IsEyeBone(n))) end
    return not M.IsEyeBone(n)
  end
  if L.stage == "play" then
    if age < MIN_WAIT then return end
    local p, cur = self:SteadyRead(L, now)
    -- steady, but one of them still shows the normal face or the shape from the
    -- round before: its clip hasn't taken over yet. Wait, play it once more,
    -- and only then believe it (some shapes really are alike)
    if p and age < M.SAME_MAX then
      for _, it in ipairs(round) do
        local function mine(n) return owns(it, n) end
        local same = M.PoseDist(L.neutral, p, mine) < STILL
          or (L.before and M.PoseDist(L.before, p, mine) < STILL)
          or (L.lastPose and M.PoseDist(L.lastPose, p, mine) < STILL)
        if same then
          if age > M.SAME_MAX / 2 and not L.replayed then
            L.replayed = true
            for _, r in ipairs(round) do
              pcall(io.stopManual, self.uid, r.e.layer)
              pcall(io.playClip, r.e.clip, r.e.layer)
            end
          end
          return
        end
      end
    end
    if p and age >= M.SAME_MAX then L.alike = (L.alike or 0) + 1 end
    if not p and age > MAX_WAIT + (L.replayed and M.SAME_MAX / 2 or 0) then
      p = cur
      if p then L.unsteady = L.unsteady + 1 end
    end
    if not p then return end
    local all = M.Delta(L.neutral, p)
    L.lastPose, L.replayed = p, nil
    L.moved = all
    for _, it in ipairs(round) do
      local e, d = it.e, {}
      for n, v in pairs(all) do if owns(it, n) then d[n] = v end end
      L.tried[e.clip] = true
      if not next(d) then L.failed = L.failed + 1
      elseif e.adj then L.poses[e.clip] = d  -- worked out at the end, from all of them
      else L.deltas[e.clip] = d end
      pcall(io.stopManual, self.uid, e.layer)
    end
    self:NextStage(L, "rest", now)
    return
  end

  -- rest: wait until what moved is back before the next round
  local done = age > REST_MAX
  if not done and age > 0.02 and not (L.nextRead and now < L.nextRead) then
    L.nextRead = now + READ_EVERY
    local moved = L.moved or {}
    local cur = self:Read()
    done = M.PoseDist(L.neutral, cur, function(n) return moved[n] ~= nil end) < STILL
    L.before = cur
    if not done and age > 0.25 and not L.again2 then
      L.again2 = true
      for _, it in ipairs(round) do pcall(io.stopManual, self.uid, it.e.layer) end
    end
  end
  if not done then return end
  if age > REST_MAX then L.slow = (L.slow or 0) + 1 end
  L.again2 = nil
  L.i = L.i + 1
  local nx = L.rounds[L.i]
  if nx then
    for _, it in ipairs(nx) do pcall(io.playClip, it.e.clip, it.e.layer) end
    self:NextStage(L, "play", now)
    return
  end
  self.log("face: learning took %.0f s (%d rounds, %d slow to go back, %d looked like the one before)", now - (L.started or now), #L.rounds, L.slow or 0, L.alike or 0)
  if L.again then
    self.neutral, self.deltas, self.tried, self.adjRaw = L.neutral, L.deltas, L.tried, {}
  else
    for clip, d in pairs(L.deltas) do self.deltas[clip] = d end
    self.tried = self.tried or {}
    for clip in pairs(L.tried) do self.tried[clip] = true end
  end
  self.neutralNow = L.neutral
  self.adjRaw = self.adjRaw or {}
  for clip, d in pairs(L.poses) do self.adjRaw[clip] = d end
  self:UseAdj()
  local n = 0
  for _ in pairs(L.tried) do n = n + 1 end
  n = n - L.failed
  self.log("face: learned %d expressions (%d showed no change, %d never stood still)", n, L.failed, L.unsteady)
  self.learn = nil
  self:SaveLearned()
  if self.wasHeld then self:Hold(true) end
  self:KeepBlinkOff()
end

------------------------------------------------------------------------------
-- the game side
------------------------------------------------------------------------------

function M.UnityIO(model, opts)
  opts = opts or {}
  local R = require 'ext.utils.reflection'
  local log = opts.log or function() end
  local U32, U16, F32, STR = typeof('System.UInt32'), typeof('System.UInt16'), typeof('System.Single'), typeof('System.String')
  local MgrT = typeof('ECSModel.ECSModelResourceManager')
  local hasT = tolua.getmethod(MgrT, 'HasTransform', U32, STR)
  local isPar = tolua.getmethod(MgrT, 'IsTransformParent', U32, STR, STR)
  local stopL = tolua.getmethod(MgrT, 'StopAnimatorLayer', U32, U16, F32)
  local setR = tolua.getmethod(MgrT, 'SetRotation', U32, typeof('Unity.Mathematics.quaternion'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
  local setP = tolua.getmethod(MgrT, 'SetPosition', U32, typeof('Unity.Mathematics.float3'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
  local setT
  pcall(function()
    local f3, q4 = typeof('Unity.Mathematics.float3'):MakeByRefType(), typeof('Unity.Mathematics.quaternion'):MakeByRefType()
    setT = tolua.getmethod(MgrT, 'SetTransform', U32, f3, q4, f3, typeof('Unity.Entities.Hash128'))
  end)
  local hashM = tolua.getmethod(typeof('ECSModel.FixedStringExtensions'), 'CalculateHash128', STR)
  local qctor = tolua.getconstructor(typeof('Unity.Mathematics.quaternion'), F32, F32, F32, F32)
  local fctor = tolua.getconstructor(typeof('Unity.Mathematics.float3'), F32, F32, F32)
  local BinderT = typeof('ECSModel.BoneTransformBinder')
  local bPos, bRot, bScale, bBound = R.GetPublicMethod(BinderT, 'get_Position'), R.GetPublicMethod(BinderT, 'get_Rotation'),
    R.GetPublicMethod(BinderT, 'get_Scale'), R.GetPublicMethod(BinderT, 'get_IsBound')
  local empty = tolua.toarray({}, typeof(System.Object))
  local comp = tolua.getmethod(model:GetType(), 'get_ModelGoComp'):Call(model)
  local bodyUid = tolua.getmethod(comp:GetType(), 'get_EcsUID'):Call(comp)
  local onBind = R.GetNonPublicMethod(comp:GetType(), 'OnBindTransform')
  local function field(obj, name)
    local f = R.GetNonPublicField(obj:GetType(), name)
    return f:GetValue(obj)
  end
  local head, headUid
  pcall(function()
    head = tolua.getmethod(model:GetType(), 'get_AnimHeadComp'):Call(model)
    headUid = field(field(head, 'controller_'), 'ecsUID_')
  end)
  log("face: body entity %s, head entity %s (%s)", tostring(bodyUid), tostring(headUid), head and tostring(head:GetType()) or "no head component")

  local io = {}
  function io.uids()
    local list = {bodyUid}
    if headUid and headUid ~= bodyUid then list[#list + 1] = headUid end
    return list
  end
  function io.has(uid, name) return hasT:Call(uid, name) == true end
  function io.isParent(uid, name, parent) return isPar:Call(uid, name, parent) == true end
  -- a bone of any model entity (the body component only binds the body's own
  -- skeleton; the face bones live on the head entity)
  local tryBind
  pcall(function() tryBind = tolua.getmethod(MgrT, 'TryBindTransform', U32, STR, BinderT:MakeByRefType()) end)
  local bindNote
  function io.bind(name, uid)
    local b = tolua.createinstance(BinderT)
    if uid and uid ~= bodyUid and tryBind then
      local ok, r, out = pcall(tryBind.Call, tryBind, uid, name, b)
      if ok then
        -- the filled binder may come back as a second value (ref argument)
        if out ~= nil and type(out) ~= "boolean" then b = out end
        if not bindNote then bindNote = true; log("face: binding on entity %s (first: %s -> %s)", tostring(uid), tostring(r), type(out)) end
        return b
      end
      if not bindNote then bindNote = true; log("face: entity bind failed (%s), using the body's", tostring(r)) end
    end
    onBind:Invoke(comp, tolua.toarray({name, b}, typeof(System.Object)))
    return b
  end
  function io.bound(b) return b ~= nil and bBound:Invoke(b, empty) == true end
  function io.world(b)
    local p, r, s = bPos:Invoke(b, empty), bRot:Invoke(b, empty), bScale:Invoke(b, empty)
    return {pos = {x = p.x, y = p.y, z = p.z}, rot = qnorm({x = r.x, y = r.y, z = r.z, w = r.w}),
      scale = s and {x = s.x, y = s.y, z = s.z} or nil}
  end
  function io.hash(name) return hashM:Call(name) end
  function io.setRot(uid, hash, q) setR:Call(uid, qctor:Call(q.x, q.y, q.z, q.w), hash) end
  function io.setPos(uid, hash, p) setP:Call(uid, fctor:Call(p.x, p.y, p.z), hash) end
  local setS
  pcall(function()
    setS = tolua.getmethod(MgrT, 'SetScale', U32, typeof('Unity.Mathematics.float3'):MakeByRefType(), typeof('Unity.Entities.Hash128'):MakeByRefType())
  end)
  if setS then
    function io.setScale(uid, hash, s) setS:Call(uid, fctor:Call(s.x, s.y, s.z), hash) end
  end
  if setT then
    local one = fctor:Call(1, 1, 1)
    function io.setAll(uid, hash, p)
      setT:Call(uid, fctor:Call(p.pos.x, p.pos.y, p.pos.z), qctor:Call(p.rot.x, p.rot.y, p.rot.z, p.rot.w),
        p.scale and fctor:Call(p.scale.x, p.scale.y, p.scale.z) or one, hash)
    end
  end
  function io.stopHead(uid)
    for l = 0, M.HEAD_LAYERS - 1 do pcall(stopL.Call, stopL, headUid or uid, l, 0) end
  end
  function io.stopManual(uid, layer) stopL:Call(headUid or uid, M.MANUAL_LAYER_OFFSET + layer, 0) end
  -- the game's default face (AnimHeadComp.PlayDefault: no emote expression)
  local defM
  if head then
    function io.playDefault()
      defM = defM or tolua.getmethod(head:GetType(), 'PlayDefault', F32, typeof('System.Boolean'))
      defM:Call(head, 0, true)
    end
  end
  function io.restartHead()
    if not head then return end
    tolua.getmethod(head:GetType(), 'PlayCurrentState'):Call(head)
    -- the face shape's own layers were stopped too: start them again
    local ok, err = pcall(function()
      R.GetNonPublicMethod(typeof('Panda.ZGame.AnimHeadCompBase'), 'playAdjDfm'):Invoke(head, empty)
    end)
    if not ok and not io.shapeWarned then io.shapeWarned = true; log("face: can't restart the face shape: %s", tostring(err)) end
  end
  local playM
  function io.playClip(clip, layer)
    playM = playM or tolua.getmethod(head:GetType(), 'PlayManualClip', STR, typeof('System.Int32'), F32, F32, F32, typeof('System.Boolean'))
    playM:Call(head, clip, layer, 1, 0, -1, true)
  end

  function io.now() return UnityEngine.Time.realtimeSinceStartup end

  -- the game's blinking (AnimBlinkComp): off = its timer is kept at zero with
  -- a far-off next blink (call every frame), on = its own interval again
  local blinkComp, curF, intF, blinkInt
  local function findBlink()
    if blinkComp ~= nil then return blinkComp end
    blinkComp = false
    local ok, err = pcall(function()
      local seg = R.GetNonPublicField(typeof('Panda.ZGame.ZModel'), 'compList_'):GetValue(model)
      local T = seg:GetType()
      local arr = tolua.getmethod(T, 'get_Array'):Call(seg)
      local off, n = tolua.getmethod(T, 'get_Offset'):Call(seg), tolua.getmethod(T, 'get_Count'):Call(seg)
      for k = 0, n - 1 do
        local c = arr[off + k]
        if c ~= nil and tostring(c:GetType()) == "Panda.ZGame.AnimBlinkComp" then blinkComp = c end
      end
      local BT = typeof('Panda.ZGame.AnimBlinkComp')
      curF, intF = R.GetNonPublicFieldTolua(BT, 'curTime_'), R.GetNonPublicFieldTolua(BT, 'intervalTime_')
    end)
    log("face: blink component %s", blinkComp and "found" or (ok and "not on this character" or tostring(err)))
    return blinkComp
  end
  function io.blink(on)
    local c = findBlink()
    if not c then return false end
    if on then
      if blinkInt then intF:Set(c, blinkInt); blinkInt = nil end
    else
      if not blinkInt then blinkInt = intF:Get(c) end
      curF:Set(c, 0)
      intF:Set(c, 100000)
    end
    return true
  end

  -- every loaded mesh's bone names (the game's mesh cache)
  function io.meshBoneNames()
    local names = {}
    local MeshMgrT = typeof('Panda.ZGame.ZModelMeshMgr')
    -- ZSingleton<ZModelMeshMgr>.Instance (a System.Type's properties need their getters here)
    local base = tolua.getmethod(typeof('System.Type'), 'get_BaseType'):Call(MeshMgrT)
    local mgr = tolua.getmethod(base, 'get_Instance'):Call()
    assert(mgr, "mesh cache not found")
    local dict = field(mgr, 'modelMeshDict_')
    local GetEnumerator = R.GetPublicMethod(typeof('System.Collections.IEnumerable'), 'GetEnumerator')
    local MoveNext = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'MoveNext')
    local Current = R.GetPublicMethod(typeof('System.Collections.IEnumerator'), 'get_Current')
    local e = GetEnumerator:Invoke(dict, empty)
    local seen = {}
    local guard = 0
    while MoveNext:Invoke(e, empty) and guard < 2000 do
      guard = guard + 1
      local kv = Current:Invoke(e, empty)
      -- the bridge may hand the KeyValuePair over as a Lua value (no GetType)
      local data
      for _, get in ipairs({function() return kv.Value end, function() return kv.value end,
          function() return tolua.getmethod(kv:GetType(), 'get_Value'):Call(kv) end}) do
        local ok, v = pcall(get)
        if ok and v ~= nil then data = v; break end
      end
      if data == nil and guard == 1 then log("face: can't read a mesh cache entry (%s)", tostring(kv)) end
      local cfgs = data and tolua.getmethod(data:GetType(), 'get_ModelBonesConfig'):Call(data)
      if cfgs then
        for i = 0, cfgs.Length - 1 do
          local c = cfgs[i]
          local list = c and tolua.getfield(c:GetType(), 'Bones'):Get(c)
          if list then
            local LT = list:GetType()
            local count = tolua.getmethod(LT, 'get_Count'):Call(list)
            local item = tolua.getmethod(LT, 'get_Item', typeof('System.Int32'))
            for k = 0, count - 1 do
              local n = item:Call(list, k)
              if type(n) == "string" and not seen[n] then seen[n] = true; names[#names + 1] = n end
            end
          end
        end
      end
    end
    return names
  end

  -- clip set per region: the head's clip prefixes; the eyes' also from the
  -- blink clip and the eye base clip the game itself plays
  local function attr(name)
    local ok, v = pcall(function() return model:GetLuaAttr(Z.ModelAttr[name]).Value end)
    if ok and v ~= nil and tostring(v) ~= "" then return tostring(v) end
  end
  function io.parts(family)
    local raw = {base = attr("EModelAnimHeadBasePrefix"), brows = attr("EModelAnimHeadBrowPrefix"),
      eyes = attr("EModelAnimHeadEyePrefix"), mouth = attr("EModelAnimHeadMouthPrefix")}
    pcall(function()
      local c = findBlink()
      if c then raw.blink = tostring(R.GetNonPublicField(typeof('Panda.ZGame.AnimBlinkComp'), 'blinkEyeClipName_'):GetValue(c)) end
    end)
    pcall(function() raw.eyeBase = tostring(tolua.getmethod(typeof('Panda.ZGame.AnimHeadCompBase'), 'GetEyeBaseClipName'):Call(head)) end)
    log("face: clip prefixes: base %s, brows %s, eyes %s, mouth %s; blink clip %s, eye base clip %s", tostring(raw.base),
      tostring(raw.brows), tostring(raw.eyes), tostring(raw.mouth), tostring(raw.blink), tostring(raw.eyeBase))
    return {brows = M.FamilyIn(raw.brows), mouth = M.FamilyIn(raw.mouth),
      eyes = M.FamilyIn(raw.blink) or M.FamilyIn(raw.eyeBase) or M.FamilyIn(raw.eyes)}
  end

  -- {{id, name, emote, sequences = {{id, steps = {{start, duration, pieces = {{layer, clip, weight}}}}}}}}
  function io.emotes()
    local mgrT = typeof('Panda.ZGame.ZBattleDataMgr')
    local mgr
    for _, res in ipairs(R.GetPublicMethods(typeof('Panda.ZGame.DI.DIScopeManager'), 'Resolve')) do
      local ok, v = pcall(function()
        local closed = res:MakeGenericMethod(mgrT)
        local sok, r = pcall(closed.Invoke, closed, nil, empty)
        if sok and r then return r end
        return closed:Invoke(Panda.ZGame.DI.DIScopeManager.Instance, empty)
      end)
      if ok and v then mgr = v; break end
    end
    assert(mgr, "battle data manager not found")
    local get = tolua.getmethod(mgrT, 'GetFaceSeqData', typeof('System.Int64'))
    local I32 = typeof('System.Int32')
    local function items(list)
      local out = {}
      if list == nil then return out end
      local LT = list:GetType()
      local n, item = tolua.getmethod(LT, 'get_Count'):Call(list), tolua.getmethod(LT, 'get_Item', I32)
      for k = 0, n - 1 do out[#out + 1] = item:Call(list, k) end
      return out
    end
    local function f(obj, name) return tolua.getfield(obj:GetType(), name):Get(obj) end
    local firstErr
    -- the extra fields: one that can't be read is left out
    local function get2(obj, name)
      local ok, v = pcall(f, obj, name)
      if ok then return v end
      firstErr = firstErr or (name .. ": " .. tostring(v))
    end
    local function num(obj, name) return tonumber(get2(obj, name)) end
    local function parts(v, names)
      if v == nil then return nil end
      local out = {}
      for _, n in ipairs(names) do
        local ok, x = pcall(function() return v[n] end)
        out[n] = ok and tonumber(x) or nil
      end
      return out
    end
    -- a curve in use, as its values at five times from 0 to 1
    local function curve(obj, flag, name)
      if get2(obj, flag) ~= true then return nil end
      local c = get2(obj, name)
      if c == nil then return nil end
      local ok, out = pcall(function()
        local eval = tolua.getmethod(c:GetType(), 'Evaluate', F32)
        local vals = {}
        for k = 0, 4 do vals[k + 1] = tonumber(eval:Call(c, k / 4)) end
        return vals
      end)
      if ok then return out end
      firstErr = firstErr or (name .. ": " .. tostring(out))
      return nil
    end
    local function sequence(id)
      local src = get:Call(mgr, id)
      if src == nil then return nil end
      local steps = {}
      for _, c in ipairs(items(f(src, 'Clips'))) do
        local data = f(c, 'Data')
        local pieces = {}
        local step = {start = tonumber(f(c, 'StartTime')), duration = tonumber(f(c, 'Duration')), pieces = pieces}
        if data ~= nil then
          step.mouthDefault, step.eyeDefault = num(data, 'MouthDefaultIndex'), num(data, 'EyeDefaultIndex')
          step.mouthAuto, step.eyeAuto = get2(data, 'HasMouthAuto'), get2(data, 'HasEyeAuto')
          for si, st in ipairs(items(f(data, 'States'))) do
            local index = num(st, 'AutoIndex')
            for _, cl in ipairs(items(f(st, 'Clips'))) do
              pieces[#pieces + 1] = {layer = tostring(f(st, 'Layer')), clip = tostring(f(cl, 'ClipName')), weight = tonumber(f(cl, 'Weight')),
                state = si, index = index, curve = curve(cl, 'EnableCurve', 'Curve')}
            end
          end
          local sok, serr = pcall(function()
            for _, sp in ipairs(items(f(data, 'SpecialStates'))) do
              local q = {layer = tostring(get2(sp, 'Layer'))}
              local v, t = get2(sp, 'Vector2'), get2(sp, 'Texture')
              if v ~= nil then
                q.vector = parts(get2(v, 'Vector2'), {"x", "y"})
                q.xCurve, q.yCurve = curve(v, 'EnableCurve', 'XCurve'), curve(v, 'EnableCurve', 'YCurve')
              end
              if t ~= nil then
                local name = get2(t, 'Texture')
                q.texture = {name = name ~= nil and tostring(name) or "", color = parts(get2(t, 'Color'), {"r", "g", "b", "a"}),
                  x = num(t, 'PosX'), y = num(t, 'PosY'), scale = num(t, 'Scale'), rotation = num(t, 'Rotation'), flip = get2(t, 'EnableFlip'),
                  redCurve = curve(t, 'EnableColorRGBCurve', 'ColorRedCurve'), greenCurve = curve(t, 'EnableColorRGBCurve', 'ColorGreenCurve'),
                  blueCurve = curve(t, 'EnableColorRGBCurve', 'ColorBlueCurve'), alphaCurve = curve(t, 'EnableColorAlphaCurve', 'ColorAlphaCurve'),
                  xCurve = curve(t, 'EnablePosCurve', 'PosXCurve'), yCurve = curve(t, 'EnablePosCurve', 'PosYCurve'),
                  scaleCurve = curve(t, 'EnableScaleCurve', 'ScaleCurve'), rotationCurve = curve(t, 'EnableRotationCurve', 'RotationCurve')}
              end
              step.special = step.special or {}
              step.special[#step.special + 1] = q
            end
          end)
          if not sok then firstErr = firstErr or ("special parts: " .. tostring(serr)) end
        end
        steps[#steps + 1] = step
      end
      return {id = id, steps = steps}
    end
    local out = {}
    for _, r in pairs(Z.TableMgr.GetTable("EmoteTableMgr").GetDatas()) do
      if tonumber(r.Type) == 2 then
        local e = {id = tonumber(r.Id), name = tostring(r.Name), sequences = {}}
        pcall(function() e.emote = tostring(r.Emote[1] or r.Emote[0]) end)
        pcall(function()
          local seen = {}
          for _, fid in pairs(r.FaceDataId) do
            fid = tonumber(fid)
            if fid and not seen[fid] then
              seen[fid] = true
              local ok, q = pcall(sequence, fid)
              if ok and q then e.sequences[#e.sequences + 1] = q elseif not ok then firstErr = firstErr or tostring(q) end
            end
          end
        end)
        out[#out + 1] = e
      end
    end
    table.sort(out, function(x, y) return (x.id or 0) < (y.id or 0) end)
    return out, firstErr
  end

  -- face type: the head's clip prefixes, else the face renderer's materials
  function io.family()
    for _, name in ipairs({"EModelAnimHeadBasePrefix", "EModelAnimHeadMouthPrefix", "EModelAnimHeadBrowPrefix", "EModelAnimHeadEyePrefix"}) do
      local f = M.FamilyIn(attr(name))
      if f then return f end
    end
    local found
    pcall(function()
      local rc = model.RenderComp
      local rs = field(rc, 'renderers_')
      local RT = rs:GetType()
      local okc, n = pcall(function() return tolua.getmethod(RT, 'get_Count'):Call(rs) end)
      if not okc then n = rs.Length end
      local okg, getItem = pcall(tolua.getmethod, RT, 'get_Item', typeof('System.Int32'))
      for i = 0, n - 1 do
        local r = (okg and getItem) and getItem:Call(rs, i) or rs[i]
        if r then
          local mats = r.sharedMaterials
          for k = 0, mats.Length - 1 do
            local m = mats[k]
            local f = m and M.FamilyIn(m.name)
            if f then found = f; return end
          end
        end
      end
    end)
    return found or opts.family
  end
  return io
end

return M
