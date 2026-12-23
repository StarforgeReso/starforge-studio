-- StarForge In-Client Plugin & Pack Store (`ext.ui.plugin_store`)
-- Fetches the live unified StarForge + StellarResonance catalog from GitHub
-- (`StarforgeReso/StarForgePlugins/plugins.json`) via UnityWebRequest (non-blocking),
-- statically audits downloaded Lua code before saving, and hot-loads new plugins live.
local cjson = require("cjson")
local paths = require("ext.utils.paths")

local M = {}

local CATALOG_URL = "https://raw.githubusercontent.com/StarforgeReso/StarForgePlugins/main/plugins.json"
local SUPABASE_URL = "https://ahoppodutvkznenvpqqa.supabase.co"
local SUPABASE_KEY = "sb_publishable_k9FD9al79sF79R599gptiw_eEVzOcPm"
local CACHE_FILE = "plugin_catalog_cache.json"

local FORBIDDEN_PATTERNS = {
  { "os.execute",        "os%s*%.%s*execute" },
  { "io.popen",          "io%s*%.%s*popen" },
  { "package.loadlib",   "package%s*%.%s*loadlib" },
  { "ffi.load/C/cdef",   "ffi%s*%.%s*load" },
  { "ffi.C",             "ffi%s*%.%s*C%f[%W]" },
  { "ffi.cdef",          "ffi%s*%.%s*cdef" },
  { "os.remove/rename",  "os%s*%.%s*remove" },
  { "os.rename",         "os%s*%.%s*rename" },
  { "debug.getregistry", "debug%s*%.%s*getregistry" },
  { "loadfile",          "%f[%w_]loadfile%s*%(" },
  { "dofile",            "%f[%w_]dofile%s*%(" },
}

local FALLBACK_PACKS = {
  {
    id = "starforge_outfits_pack",
    name = "Custom Outfits Pack (Supabase)",
    kind = "supabase_outfits",
    plugin_id = "starforge_cloud_outfits",
    description = "Opt-in additive custom outfits (10-slot & 4-slot Wardrobe items, zero stock replacements) synced from Supabase.",
    workspace_page = "local_sandbox",
    repo_url = "https://github.com/StarforgeReso/StarForgeCloudOutfitsPlugin",
  },
  {
    id = "starforge_emotes_pack",
    name = "Custom Emotes & Dances Pack (Supabase)",
    kind = "supabase_emotes",
    plugin_id = "starforge_cloud_outfits",
    description = "Opt-in standalone custom dances & emotes (ActionID 99001+ in Camera Mode -> Local Dance Solo; zero stock replacements; syncs via Supabase).",
    workspace_page = "local_sandbox",
    repo_url = "https://github.com/StarforgeReso/StarForgeCloudOutfitsPlugin",
  },
  {
    id = "stage_dance_packs",
    name = "Multi-Dancer Stage Dance Packs",
    kind = "stage_dances",
    description = "Optional multi-character choreography packs (.zip). Only installed packs appear in F1 -> Dance.",
    workspace_page = "dance",
    repo_url = "https://github.com/StarforgeReso/starforge-studio",
  },
}

local FALLBACK_STELLAR = {
  { id = "combatmeter",      name = "CombatMeter",      desc = "Real-time party DPS/HPS combat overlay.",                    starforge_port_id = "stellar_combat_meter",      repo_url = "https://github.com/StellarProtocol/StellarCombatMeterPlugin" },
  { id = "raidmanager",      name = "RaidManager",      desc = "Raid pull timers, warnings & mechanic alerts.",              starforge_port_id = "stellar_raid_manager",      repo_url = "https://github.com/StellarProtocol/StellarRaidManagerPlugin" },
  { id = "dungeonhub",       name = "DungeonHub",       desc = "One window for every dungeon, raid & fast confirm.",         starforge_port_id = "stellar_dungeon_hub",       repo_url = "https://github.com/StellarProtocol/StellarDungeonHubPlugin" },
  { id = "multitool",        name = "MultiTool",        desc = "Band mute, auto-accept invites & QoL toggles.",              starforge_port_id = "stellar_multitool",         repo_url = "https://github.com/StellarProtocol/StellarMultiToolPlugin" },
  { id = "photostudio",      name = "PhotoStudio",      desc = "Photo mode posing, lighting & visibility studio.",           starforge_port_id = "stellar_photo_essentials",  repo_url = "https://github.com/StellarProtocol/StellarPhotoStudioPlugin" },
  { id = "moduleoptimizer",  name = "ModuleOptimizer",  desc = "Module optimizer (StarForge uses 5-Slot Auto-Locker).",      starforge_port_id = "starforge_module_locker",   repo_url = "https://github.com/StellarProtocol/StellarModuleOptimizerPlugin" },
  { id = "wardrobeloadout",  name = "WardrobeLoadout",  desc = "Saved outfit loadouts (built into StarForge Wardrobe).",     starforge_port_id = "stellar_wardrobe_loadout",  repo_url = "https://github.com/StellarProtocol/StellarWardrobeLoadout" },
  { id = "targetlens",       name = "TargetLens",       desc = "Target HP, shields, buffs/debuffs & cast bar.",              starforge_port_id = "stellar_target_lens",       repo_url = "https://github.com/StellarProtocol/StellarTargetLensPlugin" },
  { id = "statinspector",    name = "StatInspector",    desc = "Live character combat stats overlay.",                       starforge_port_id = "stellar_stat_inspector",    repo_url = "https://github.com/StellarProtocol/StellarStatInspectorPlugin" },
  { id = "cooldownbar",      name = "CooldownBar",      desc = "Skill cooldowns & active buff timers.",                      starforge_port_id = "stellar_cooldown_bar",      repo_url = "https://github.com/StellarProtocol/StellarCooldownBarPlugin" },
  { id = "chattools",        name = "ChatTools",        desc = "Chat timestamps, quick phrases & message tools.",            starforge_port_id = "stellar_chat_tools",        repo_url = "https://github.com/StellarProtocol/StellarChatToolsPlugin" },
  { id = "loadoutswitcher",  name = "LoadoutSwitcher",  desc = "Quick combat build & talent preset switcher.",               starforge_port_id = "stellar_loadout_switcher",  repo_url = "https://github.com/StellarProtocol/StellarLoadoutSwitcherPlugin" },
  { id = "entityinspector",  name = "EntityInspector",  desc = "Inspect nearby player gear, stats & coordinates.",           starforge_port_id = "stellar_entity_inspector",  repo_url = "https://github.com/StellarProtocol/StellarEntityInspectorPlugin" },
  { id = "minimalnameplate", name = "MinimalNameplate", desc = "Clean class-badge overhead nameplates.",                     starforge_port_id = "stellar_minimal_nameplate", repo_url = "https://github.com/StellarProtocol/StellarMinimalNameplatePlugin" },
  { id = "atlas",            name = "Atlas",            desc = "Shared map of chests, collectibles & magical creatures.",    starforge_port_id = nil,                         repo_url = "https://github.com/StellarProtocol/StellarAtlasPlugin" },
  { id = "maestro",          name = "Maestro",          desc = "MIDI auto-player for band instruments with ensemble sync.",  starforge_port_id = nil,                         repo_url = "https://github.com/StellarProtocol/StellarMaestroPlugin" },
  { id = "playerhud",        name = "PlayerHUD",        desc = "Custom compact player HP/resource HUD overlay.",             starforge_port_id = nil,                         repo_url = "https://github.com/StellarProtocol/StellarPlayerHUDPlugin" },
  { id = "customprofleimage",name = "CustomProfileImage",desc = "Custom PNG avatar & namecard display.",                     starforge_port_id = nil,                         repo_url = "https://github.com/StellarProtocol/StellaCustomProfileImagePlugin" },
  { id = "autofishing",      name = "AutoFishing",      desc = "Automated fishing minigame loop (Stellar C# only).",         starforge_port_id = nil,                         repo_url = "https://github.com/StellarProtocol/StellarAutoFishingPlugin" },
  { id = "autogather",       name = "AutoGather",       desc = "Resource node navigation & gathering (Stellar C# only).",    starforge_port_id = nil,                         repo_url = "https://github.com/StellarProtocol/StellarAutoGather" },
}

local store = {
  catalog = nil,
  stageDances = nil,
  fetching = false,
  downloading = nil,
  downloadProgress = nil,
  statusText = "Ready",
  lastError = nil,
  fetchedAt = 0,
  activeReq = nil,
}

local function getLuaRoot()
  local root = rawget(_G, "__EXT_LUA_ROOT")
  if type(root) == "string" and root ~= "" then return root:gsub("[/\\]+$", "") end
  local ok, p = pcall(function() return paths.LuaRoot() end)
  if ok and type(p) == "string" and p ~= "" then return p:gsub("[/\\]+$", "") end
  return "Lua"
end

local function ensureDir(dir)
  pcall(function()
    if Z and Z.LuaBridge and type(Z.LuaBridge.MakeDirectoryExist) == "function" then
      Z.LuaBridge.MakeDirectoryExist(dir)
    end
  end)
  pcall(function()
    local dType = typeof("System.IO.Directory")
    if dType then
      local m = tolua.getmethod(dType, "CreateDirectory", typeof("System.String"))
      if m then m:Call(dir) end
    end
  end)
end

local function writeFile(path, data)
  local f = io.open(path, "wb")
  if not f then return false end
  local ok = f:write(data)
  local closed = f:close()
  return ok ~= nil and closed == true
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()
  return data
end

function M.AuditLuaSource(src, filename)
  if type(src) ~= "string" or #src == 0 then return false, "Empty Lua file: " .. tostring(filename) end
  for _, rule in ipairs(FORBIDDEN_PATTERNS) do
    if src:find(rule[2]) then
      return false, "Security audit blocked " .. tostring(filename) .. ": forbidden API " .. rule[1]
    end
  end
  local chunk, err = load(src, "@" .. tostring(filename or "plugin.lua"), "t")
  if not chunk then
    return false, "Lua syntax error in " .. tostring(filename) .. ": " .. tostring(err)
  end
  return true
end

-- Async HTTPS GET (text or binary) using UnityWebRequest with optional headers.
local function startHttpGet(url, onDone, opts)
  opts = opts or {}
  local okAsync, started = pcall(function()
    pcall(tolua.loadassembly, "UnityEngine.UnityWebRequestModule")
    local uwrType = typeof("UnityEngine.Networking.UnityWebRequest")
    if not uwrType then return false end
    local mGet = tolua.getmethod(uwrType, "Get", typeof("System.String"))
    local mSetHeader = tolua.getmethod(uwrType, "SetRequestHeader", typeof("System.String"), typeof("System.String"))
    local mSend = tolua.getmethod(uwrType, "SendWebRequest")
    local mTimeout = tolua.getmethod(uwrType, "set_timeout", typeof("System.Int32"))
    local mDone = tolua.getmethod(uwrType, "get_isDone")
    local mErr = tolua.getmethod(uwrType, "get_error")
    local mHandler = tolua.getmethod(uwrType, "get_downloadHandler")
    local mDispose = tolua.getmethod(uwrType, "Dispose")
    if not (mGet and mSend and mDone and mHandler) then return false end

    local req = mGet:Call(url)
    if not req then return false end
    if mSetHeader and type(opts.headers) == "table" then
      for hk, hv in pairs(opts.headers) do
        pcall(function() mSetHeader:Call(req, tostring(hk), tostring(hv)) end)
      end
    end
    if mTimeout then pcall(function() mTimeout:Call(req, tonumber(opts.timeout) or 30) end) end
    mSend:Call(req)

    local beat = UpdateBeat
    if not beat then return false end
    local listener
    listener = beat:CreateListener(function()
      local done = false
      pcall(function() done = mDone:Call(req) == true end)
      if not done then return end
      pcall(beat.RemoveListener, beat, listener)
      local errStr, payload = nil, nil
      pcall(function()
        if mErr then errStr = mErr:Call(req) end
        local dh = mHandler:Call(req)
        if dh then
          local dhType = typeof("UnityEngine.Networking.DownloadHandler")
          if opts.saveToFile then
            local mData = dhType and tolua.getmethod(dhType, "get_data")
            local bytes = mData and mData:Call(dh)
            if bytes then
              local fileT = typeof("System.IO.File")
              local mWrite = fileT and tolua.getmethod(fileT, "WriteAllBytes", typeof("System.String"), typeof("System.Byte[]"))
              if mWrite then mWrite:Call(opts.saveToFile, bytes); payload = opts.saveToFile end
            end
          else
            local mText = dhType and tolua.getmethod(dhType, "get_text")
            if mText then payload = mText:Call(dh) end
          end
        end
      end)
      if mDispose then pcall(function() mDispose:Call(req) end) end
      if errStr and tostring(errStr) ~= "" then
        onDone(false, tostring(errStr))
      elseif payload ~= nil and (opts.saveToFile or (type(payload) == "string" and #payload > 0)) then
        onDone(true, payload)
      else
        onDone(false, "Empty HTTP response")
      end
    end, nil)
    beat:AddListener(listener)
    return true
  end)

  if okAsync and started == true then return true end

  -- Fallback: System.Net.WebClient
  local okWc, bodyOrErr = pcall(function()
    pcall(tolua.loadassembly, "System")
    local wcType = assert(typeof("System.Net.WebClient"))
    local wc = assert(tolua.createinstance(wcType))
    if type(opts.headers) == "table" then
      local mHdrs = tolua.getmethod(wcType, "get_Headers")
      local hdrs = mHdrs and mHdrs:Call(wc)
      local nhcT = typeof("System.Net.WebHeaderCollection")
      local mAdd = hdrs and nhcT and tolua.getmethod(nhcT, "Add", typeof("System.String"), typeof("System.String"))
      if mAdd then for hk, hv in pairs(opts.headers) do pcall(function() mAdd:Call(hdrs, tostring(hk), tostring(hv)) end) end end
    end
    local res
    if opts.saveToFile then
      local mDlFile = assert(tolua.getmethod(wcType, "DownloadFile", typeof("System.String"), typeof("System.String")))
      mDlFile:Call(wc, url, opts.saveToFile)
      res = opts.saveToFile
    else
      local mDl = assert(tolua.getmethod(wcType, "DownloadString", typeof("System.String")))
      res = tostring(mDl:Call(wc, url) or "")
    end
    pcall(function() local mDisp = tolua.getmethod(wcType, "Dispose"); if mDisp then mDisp:Call(wc) end end)
    return res
  end)
  if okWc and bodyOrErr then
    onDone(true, bodyOrErr)
  else
    onDone(false, tostring(bodyOrErr or "HTTPS client unavailable in Lua runtime"))
  end
  return true
end

local function loadCachedCatalog()
  local raw = readFile(paths.Runtime(CACHE_FILE))
  if not raw then return nil end
  local ok, dec = pcall(cjson.decode, raw)
  if ok and type(dec) == "table" and type(dec.plugins) == "table" then return dec end
  return nil
end

function M.GetCatalog()
  if not store.catalog then
    store.catalog = loadCachedCatalog() or {
      schema_version = 2,
      plugins = {},
      packs = FALLBACK_PACKS,
      stellar_ecosystem = FALLBACK_STELLAR,
    }
  end
  if type(store.catalog.packs) ~= "table" or #store.catalog.packs == 0 then
    store.catalog.packs = FALLBACK_PACKS
  end
  if type(store.catalog.stellar_ecosystem) ~= "table" or #store.catalog.stellar_ecosystem == 0 then
    store.catalog.stellar_ecosystem = FALLBACK_STELLAR
  end
  return store.catalog
end

function M.GetState()
  return {
    fetching = store.fetching,
    downloading = store.downloading,
    statusText = store.statusText,
    lastError = store.lastError,
    fetchedAt = store.fetchedAt,
  }
end

function M.GetStageDances()
  return store.stageDances or {
    {
      id = "dance-snowhalation",
      song_id = "snow",
      name = "Snow halation",
      people = 9,
      version = "1.0.0",
      total_size_bytes = 192661368,
      description = "9-dancer Love Live! Snow halation stage choreography with synced music bank & stage lighting.",
      required_modules = { "ext.dances.snow", "ext.camera_hooks.dance_cast" },
      storage_bucket = "stage-dance-packs",
      chunks = {},
    },
  }
end

function M.IsStageDanceInstalled(pack)
  local songId = pack and tostring(pack.song_id or "") or ""
  local packId = pack and tostring(pack.id or "") or ""
  if songId == "" then return false end
  local metaPath = getLuaRoot() .. "/features/dance/playback/data/library/package_metadata/" .. packId .. ".json"
  local f = io.open(metaPath, "rb")
  if f then f:close(); return true end
  return false
end

function M.RefreshStageDances(onDone)
  local url = SUPABASE_URL .. "/rest/v1/stage_dance_packs?select=*&status=eq.published&order=name.asc"
  startHttpGet(url, function(ok, body)
    if ok then
      local dok, dec = pcall(cjson.decode, body)
      if dok and type(dec) == "table" then
        store.stageDances = dec
      end
    end
    if onDone then pcall(onDone, ok) end
  end, { headers = { apikey = SUPABASE_KEY, Accept = "application/json" } })
end

local function scheduleHotReload(nextSnap)
  local beat = UpdateBeat
  if not beat then
    pcall(function() require("ext.loader"):ReloadFiles(nextSnap, true) end)
    return
  end
  local listener
  listener = beat:CreateListener(function()
    pcall(beat.RemoveListener, beat, listener)
    pcall(function() require("ext.loader"):ReloadFiles(nextSnap, true) end)
  end, nil)
  beat:AddListener(listener)
end

local function toggleDanceModules(addList, removeList, doReload)
  local okSel, selection = pcall(require, "ext.activation.selection")
  if not (okSel and type(selection) == "table") then return false, "selection module unavailable" end
  local okCat, catalog = pcall(require, "config.default.lua_catalog")
  local entries = (okCat and type(catalog) == "table" and type(catalog.entries) == "table") and catalog.entries or nil

  local snap = selection.Applied()
  local cur = {}
  for _, m in ipairs(snap.explicit or {}) do
    local e = entries and entries[m]
    if not entries or (e and e.selectable == true and not e.retired) then
      cur[m] = true
    end
  end
  for _, m in ipairs(addList or {}) do
    local id = tostring(m)
    local e = entries and entries[id]
    if not entries or (e and e.selectable == true and not e.retired) then
      cur[id] = true
    end
  end
  for _, m in ipairs(removeList or {}) do
    cur[tostring(m)] = nil
  end
  local list = {}
  for m in pairs(cur) do list[#list + 1] = m end
  table.sort(list)
  local nextSnap, err = selection.Resolve(list, snap.options)
  if not nextSnap then
    return false, tostring(err or "selection.Resolve failed")
  end
  selection.Persist(nextSnap)
  selection.Commit(nextSnap)
  -- Immediately rediscover dance bundles in memory if registry is already running
  local reg = package.loaded["ext.dances.registry"]
  if type(reg) == "table" then
    if type(reg.Rediscover) == "function" then pcall(reg.Rediscover)
    elseif type(reg.Discover) == "function" then pcall(reg.Discover) end
  end
  -- Hot-reload Lua modules on the next tick so song controller/stage scripts bind cleanly
  if doReload ~= false then
    scheduleHotReload(nextSnap)
  end
  return true
end

function M.IsStageDanceEnabled(pack)
  local okSel, selection = pcall(require, "ext.activation.selection")
  if not (okSel and type(selection) == "table") then return false end
  local songId = pack and tostring(pack.song_id or "") or ""
  if songId == "" then return false end
  return selection.IsEffective("ext.dances." .. songId) == true
end

function M.EnsureStageDanceActive(pack)
  if not pack then return false, "Missing stage dance pack" end
  local songId = tostring(pack.song_id or "")
  local mods = {}
  for _, m in ipairs(pack.required_modules or {}) do mods[#mods + 1] = m end
  if songId ~= "" then mods[#mods + 1] = "ext.dances." .. songId end
  mods[#mods + 1] = "ext.camera_hooks.dance_cast"
  mods[#mods + 1] = "ext.camera_hooks.local_dances"
  local ok, err = toggleDanceModules(mods, nil, true)
  if not ok then
    store.lastError = "Enable failed: " .. tostring(err)
    return false, store.lastError
  end
  store.statusText = "Activated " .. tostring(pack.name or songId) .. " in Dance"
  return true, store.statusText
end

-- Live In-Client Stage Dance Downloader from Supabase Storage CDN (chunked + ZipFile extraction!)
function M.DownloadStageDance(pack, onProgress, onDone)
  if store.downloading then
    if onDone then onDone(false, "Another download is already running") end
    return false
  end
  local chunks = type(pack.chunks) == "table" and pack.chunks or {}
  if #chunks == 0 then
    -- Refresh live Supabase manifest first, then retry!
    store.statusText = "Fetching Supabase chunk manifest for " .. tostring(pack.name) .. "…"
    M.RefreshStageDances(function(ok)
      local fresh = nil
      for _, p in ipairs(M.GetStageDances()) do if p.id == pack.id then fresh = p; break end end
      if ok and fresh and type(fresh.chunks) == "table" and #fresh.chunks > 0 then
        M.DownloadStageDance(fresh, onProgress, onDone)
      else
        if onDone then onDone(false, "Chunk manifest unavailable — click Refresh List or sync via StarForge Studio") end
      end
    end)
    return true
  end

  local pid = tostring(pack.id)
  local bucket = tostring(pack.storage_bucket or "stage-dance-packs")
  local base = SUPABASE_URL .. "/storage/v1/object/public/" .. bucket .. "/"
  local cacheDir = getLuaRoot() .. "/runtime/pack_cache/" .. pid
  ensureDir(cacheDir)

  store.downloading = pid
  store.lastError = nil
  local idx = 1
  local partPaths = {}

  local function finishExtract()
    store.statusText = "Assembling & extracting " .. tostring(pack.name) .. "…"
    if onProgress then pcall(onProgress, store.statusText) end

    local zipPath = cacheDir .. "/" .. pid .. ".zip"
    local okAsm, asmErr = pcall(function()
      local outF = assert(io.open(zipPath, "wb"), "Cannot open temp zip")
      for _, pp in ipairs(partPaths) do
        local inF = assert(io.open(pp, "rb"), "Missing chunk " .. pp)
        while true do
          local blk = inF:read(1048576)
          if not blk then break end
          outF:write(blk)
        end
        inF:close()
      end
      outF:close()

      -- Extract Lua/* entries directly via .NET System.IO.Compression.ZipFile!
      pcall(tolua.loadassembly, "System.IO.Compression")
      pcall(tolua.loadassembly, "System.IO.Compression.FileSystem")
      local zfT = assert(typeof("System.IO.Compression.ZipFile"), "System.IO.Compression.ZipFile unavailable")
      local mOpen = assert(tolua.getmethod(zfT, "OpenRead", typeof("System.String")))
      local archive = assert(mOpen:Call(zipPath))
      local zaT = typeof("System.IO.Compression.ZipArchive")
      local zeT = typeof("System.IO.Compression.ZipArchiveEntry")
      local zfeT = typeof("System.IO.Compression.ZipFileExtensions")
      local mEntries = assert(tolua.getmethod(zaT, "get_Entries"))
      local mFullName = assert(tolua.getmethod(zeT, "get_FullName"))
      local mExtract = assert(tolua.getmethod(zfeT, "ExtractToFile", zeT, typeof("System.String"), typeof("System.Boolean")))
      local entries = mEntries:Call(archive)
      local count = entries.Count
      local luaRoot = getLuaRoot():gsub("\\", "/")
      for i = 0, count - 1 do
        local entry = entries[i]
        local fn = tostring(mFullName:Call(entry) or ""):gsub("\\", "/")
        if fn ~= "" and fn:sub(-1) ~= "/" and not fn:find("%.%.") then
          local dest = nil
          if fn:sub(1, 4):lower() == "lua/" then
            dest = luaRoot .. "/" .. fn:sub(5)
          elseif fn:match("^dance%-pack%-.*%.json$") then
            dest = luaRoot .. "/features/dance/playback/data/library/" .. fn
          end
          if dest then
            local parentDir = dest:match("^(.*)/[^/]+$")
            if parentDir then ensureDir(parentDir) end
            mExtract:Call(entry, dest, true)
          end
        end
      end
      pcall(function() local mD = tolua.getmethod(zaT, "Dispose"); if mD then mD:Call(archive) end end)
    end)

    -- Clean up temp chunk files
    pcall(function()
      local fileT = typeof("System.IO.File")
      local mDel = fileT and tolua.getmethod(fileT, "Delete", typeof("System.String"))
      if mDel then
        for _, pp in ipairs(partPaths) do pcall(function() mDel:Call(pp) end) end
        pcall(function() mDel:Call(zipPath) end)
      end
    end)

    store.downloading = nil
    if not okAsm then
      store.lastError = "Extract failed: " .. tostring(asmErr)
      store.statusText = store.lastError
      if onDone then pcall(onDone, false, store.lastError) end
      return
    end

    local mods = {}
    for _, m in ipairs(pack.required_modules or {}) do mods[#mods + 1] = m end
    mods[#mods + 1] = "ext.dances." .. tostring(pack.song_id)
    mods[#mods + 1] = "ext.camera_hooks.dance_cast"
    mods[#mods + 1] = "ext.camera_hooks.local_dances"
    local tok, terr = toggleDanceModules(mods, nil, true)
    if not tok then
      store.lastError = "Installed files, but module activation failed: " .. tostring(terr)
      store.statusText = store.lastError
      if onDone then pcall(onDone, false, store.lastError) end
      return
    end
    store.statusText = "Installed " .. tostring(pack.name) .. "! Reloading Dance…"
    if onDone then pcall(onDone, true, store.statusText) end
  end

  local function fetchChunk()
    if idx > #chunks then
      finishExtract()
      return
    end
    local ch = chunks[idx]
    local partFile = cacheDir .. "/part" .. string.format("%02d", idx - 1) .. ".bin"
    partPaths[idx] = partFile
    store.statusText = string.format("Downloading %s (%d / %d chunks from Supabase)…", tostring(pack.name), idx, #chunks)
    if onProgress then pcall(onProgress, store.statusText) end
    local spath = tostring(ch.storage_path or ""):gsub("^/+", "")
    idx = idx + 1
    startHttpGet(base .. spath, function(ok, res)
      if not ok then
        store.downloading = nil
        store.lastError = "Supabase download failed (chunk " .. tostring(idx - 1) .. "): " .. tostring(res)
        store.statusText = store.lastError
        if onDone then pcall(onDone, false, store.lastError) end
        return
      end
      fetchChunk()
    end, { saveToFile = partFile, timeout = 90 })
  end

  fetchChunk()
  return true
end

function M.RemoveStageDance(pack)
  local songId = tostring(pack.song_id or "")
  local packId = tostring(pack.id or "")
  local luaRoot = getLuaRoot():gsub("\\", "/")
  pcall(function()
    local dirT = typeof("System.IO.Directory")
    local mDelDir = dirT and tolua.getmethod(dirT, "Delete", typeof("System.String"), typeof("System.Boolean"))
    if mDelDir and songId ~= "" then
      mDelDir:Call(luaRoot .. "/features/dance/playback/data/library/local_multi/" .. songId, true)
    end
    local fileT = typeof("System.IO.File")
    local mDelFile = fileT and tolua.getmethod(fileT, "Delete", typeof("System.String"))
    if mDelFile and packId ~= "" then
      mDelFile:Call(luaRoot .. "/features/dance/playback/data/library/package_metadata/" .. packId .. ".json")
    end
  end)
  toggleDanceModules(nil, { "ext.dances." .. songId })
  store.statusText = "Removed " .. tostring(pack.name) .. " (reloading Dance…)"
  return true, store.statusText
end

function M.RefreshCatalog(onDone)
  if store.fetching then return false end
  store.fetching = true
  store.lastError = nil
  store.statusText = "Fetching StarForgePlugins & Supabase packs…"
  M.RefreshStageDances()

  startHttpGet(CATALOG_URL, function(ok, body)
    store.fetching = false
    if not ok then
      store.lastError = "Catalog fetch failed: " .. tostring(body)
      store.statusText = store.lastError
      if onDone then pcall(onDone, false, store.lastError) end
      return
    end
    local dok, dec = pcall(cjson.decode, body)
    if not (dok and type(dec) == "table" and type(dec.plugins) == "table") then
      store.lastError = "Invalid catalog JSON"
      store.statusText = store.lastError
      if onDone then pcall(onDone, false, store.lastError) end
      return
    end
    store.catalog = dec
    store.fetchedAt = os.time()
    store.lastError = nil
    store.statusText = string.format("Loaded %d StarForge plugins · %d packs · %d Stellar listings",
      #(dec.plugins or {}), #(dec.packs or {}), #(dec.stellar_ecosystem or {}))
    pcall(writeFile, paths.Runtime(CACHE_FILE), body)
    if onDone then pcall(onDone, true, store.statusText) end
  end)
  return true
end

function M.InstallPlugin(entry, onDone)
  if store.downloading then
    if onDone then onDone(false, "Another download is already in progress") end
    return false
  end
  if type(entry) ~= "table" or not entry.id or not entry.raw_base_url then
    if onDone then onDone(false, "Invalid plugin entry (missing raw_base_url)") end
    return false
  end
  local pid = tostring(entry.id)
  if not pid:match("^[a-z0-9_]+$") or #pid < 3 or #pid > 48 then
    if onDone then onDone(false, "Invalid plugin id: " .. pid) end
    return false
  end
  local baseUrl = tostring(entry.raw_base_url):gsub("/+$", "")
  if not baseUrl:match("^https://raw%.githubusercontent%.com/") then
    if onDone then onDone(false, "Blocked non-GitHub raw download URL") end
    return false
  end

  local files = (type(entry.files) == "table" and #entry.files > 0) and entry.files or { "plugin.json", "main.lua" }
  store.downloading = pid
  store.lastError = nil
  store.statusText = "Downloading " .. tostring(entry.name or pid) .. "…"

  local fetched = {}
  local idx = 1

  local function finishInstall()
    store.downloading = nil
    -- 1. Validate plugin.json
    local rawManifest = fetched["plugin.json"]
    local mok, manifest = pcall(cjson.decode, rawManifest or "")
    if not (mok and type(manifest) == "table" and manifest.id == pid) then
      store.lastError = "Invalid plugin.json manifest for " .. pid
      store.statusText = store.lastError
      if onDone then pcall(onDone, false, store.lastError) end
      return
    end
    local entryFile = tostring(manifest.entrypoint or "main.lua")
    if not fetched[entryFile] then
      store.lastError = "Missing entrypoint " .. entryFile
      store.statusText = store.lastError
      if onDone then pcall(onDone, false, store.lastError) end
      return
    end
    -- 2. Static Lua security audit on every downloaded .lua file
    for fname, content in pairs(fetched) do
      if fname:sub(-4):lower() == ".lua" then
        local aok, aerr = M.AuditLuaSource(content, fname)
        if not aok then
          store.lastError = aerr
          store.statusText = aerr
          if onDone then pcall(onDone, false, aerr) end
          return
        end
      end
    end
    -- 3. Write files into <LuaRoot>/plugins/<pid>/
    local pluginDir = getLuaRoot() .. "/plugins/" .. pid
    ensureDir(pluginDir)
    for fname, content in pairs(fetched) do
      if not writeFile(pluginDir .. "/" .. fname, content) then
        store.lastError = "Failed to write " .. fname
        store.statusText = store.lastError
        if onDone then pcall(onDone, false, store.lastError) end
        return
      end
    end
    -- 4. Update <LuaRoot>/plugins/registry.json and live-reload plugin host!
    local regPath = getLuaRoot() .. "/plugins/registry.json"
    local reg = { schema_version = 1, plugins = {} }
    local rawReg = readFile(regPath)
    if rawReg then
      local rok, decReg = pcall(cjson.decode, rawReg)
      if rok and type(decReg) == "table" and type(decReg.plugins) == "table" then reg = decReg end
    end
    local updated = false
    local defaultCfg = {}
    if type(manifest.config_schema) == "table" then
      for ck, cv in pairs(manifest.config_schema) do
        if type(cv) == "table" and cv.default ~= nil then defaultCfg[ck] = cv.default end
      end
    end
    local newRec = {
      id = pid,
      name = manifest.name or pid,
      version = manifest.version or "1.0.0",
      author = manifest.author or "Community",
      category = manifest.category or "qol",
      description = manifest.description or "",
      entrypoint = entryFile,
      enabled = true,
      config = defaultCfg,
    }
    for i, r in ipairs(reg.plugins) do
      if r.id == pid then
        newRec.config = r.config or defaultCfg
        reg.plugins[i] = newRec
        updated = true
        break
      end
    end
    if not updated then reg.plugins[#reg.plugins + 1] = newRec end
    writeFile(regPath, cjson.encode(reg))

    -- Reload plugin host live so it's usable immediately without restarting!
    pcall(function()
      local host = require("ext.plugins.host")
      if host and type(host.Shutdown) == "function" and type(host.Init) == "function" then
        host.Shutdown()
        host.Init()
      end
    end)

    store.statusText = "Installed & loaded " .. tostring(newRec.name) .. " v" .. tostring(newRec.version)
    if onDone then pcall(onDone, true, store.statusText) end
  end

  local function fetchNext()
    if idx > #files then
      finishInstall()
      return
    end
    local fname = tostring(files[idx])
    if fname:find("%.%.") or fname:find("[/\\]") then
      store.downloading = nil
      store.lastError = "Blocked unsafe filename: " .. fname
      if onDone then pcall(onDone, false, store.lastError) end
      return
    end
    idx = idx + 1
    startHttpGet(baseUrl .. "/" .. fname, function(ok, content)
      if not ok then
        store.downloading = nil
        store.lastError = "Download failed (" .. fname .. "): " .. tostring(content)
        store.statusText = store.lastError
        if onDone then pcall(onDone, false, store.lastError) end
        return
      end
      fetched[fname] = content
      fetchNext()
    end)
  end

  fetchNext()
  return true
end

-- Live Installed Status for Content Packs
function M.GetPackStatus(pack)
  local kind = pack and pack.kind
  if kind == "supabase_outfits" then
    local sb = package.loaded["ext.misc.local_wardrobe_emotes"]
    local n = 0
    if type(sb) == "table" and type(sb.GetCustomOutfits) == "function" then
      local ok, list = pcall(sb.GetCustomOutfits, false)
      if ok and type(list) == "table" then n = #list end
    end
    return { installed = n > 0, count = n, label = n > 0 and (n .. " outfits installed") or "Not installed (Wardrobe stays stock)" }
  elseif kind == "supabase_emotes" then
    local n = 0
    pcall(function()
      local tbl = Z and Z.TableMgr and Z.TableMgr.GetTable("EmoteTableMgr")
      if tbl and type(tbl.GetRow) == "function" then
        for aid = 99001, 99060 do
          if tbl.GetRow(aid, true) ~= nil then n = n + 1 end
        end
      end
    end)
    return { installed = n > 0, count = n, label = n > 0 and (n .. " custom emotes installed") or "Not installed (Dances stay stock)" }
  elseif kind == "stage_dances" then
    local n = 0
    local reg = package.loaded["ext.dances.registry"]
    if type(reg) == "table" and type(reg.Discover) == "function" then pcall(reg.Discover) end
    local cast = package.loaded["ext.dances.dance_cast"]
    if type(cast) == "table" and type(cast.Presets) == "function" then
      local ok, presets = pcall(cast.Presets, false)
      if ok and type(presets) == "table" then
        for _, p in ipairs(presets) do
          if not p.unavailable then n = n + 1 end
        end
      end
    end
    return { installed = n > 0, count = n, label = n > 0 and (n .. " stage dance packs installed") or "0 stage packs installed" }
  end
  return { installed = false, count = 0, label = "Optional pack" }
end

function M.OpenStudioOrUrl(fallbackUrl)
  local studioUrl = readFile(paths.Runtime("studio_url.txt"))
  if studioUrl then
    studioUrl = studioUrl:gsub("^%s+", ""):gsub("%s+$", "")
    if studioUrl:match("^http://127%.0%.0%.1:%d+") then
      pcall(function() UnityEngine.Application.OpenURL(studioUrl) end)
      return true, "Opened StarForge Studio (" .. studioUrl .. ")"
    end
  end
  if fallbackUrl then
    pcall(function() UnityEngine.Application.OpenURL(fallbackUrl) end)
    return true, "Opened " .. tostring(fallbackUrl)
  end
  return false, "Open StarForge Studio to download this pack"
end

function M.OpenDanceInputFolder()
  local parent = getLuaRoot():gsub("\\", "/"):match("^(.*)/[^/]+$")
  if not parent then return false, "Game folder unavailable" end
  local dir = parent .. "/input"
  ensureDir(dir)
  pcall(function() UnityEngine.Application.OpenURL("file:///" .. dir:gsub(" ", "%%20")) end)
  return true, "Opened input/ folder — drop dance pack .zip files here"
end

return M
