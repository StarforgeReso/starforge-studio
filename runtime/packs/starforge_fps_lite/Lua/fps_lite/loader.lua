-- StarForge FPS Lite — Single-Listener Runtime (`fps_lite.loader`)
-- Exactly 1 UpdateBeat listener, 0 LateUpdateBeat listeners, 0 idle disk I/O, 0 per-frame table/closure allocs.

local presets = require("fps_lite.presets")
local bridge = require("fps_lite.bridge")
local hud = require("fps_lite.hud")
local combat = require("fps_lite.combat_boost")

local M = {}

local OWNER_KEY = "__STARFORGE_FPS_LITE_OWNER"
local floor = math.floor

local luaRoot = ""
local activePreset = "raid"
local activeBadge = "RAID"
local activeCombatPreset = "stock"
local xrayIdx = 0
local hudVisible = true
local listener = nil
local alive = false

-- Preallocated 240-sample ring buffer (zero per-frame allocations!)
local samples = {}
for i = 1, 240 do samples[i] = 0.0042 end
local sampleIdx = 0
local sampleCount = 0

local elapsed = 0
local nextHudAt = 0.25
local nextSceneAt = 2.0
local nextGcAt = 1.0
local gcReady = false
local gcAttempts = 0
local lastSceneId = 0
local pendingReapplyAt = -1
local snapWritten = false

local function writeOneShotSnap(fps, ftMs, low1, peakFps)
  if not luaRoot or luaRoot == "" then return end
  local f = io.open(luaRoot .. "/fps_lite_snap.txt", "wb")
  if not f then return end
  local cap = bridge.ReadCapStatus()
  f:write(string.format("preset=%s\nbadge=%s\nhud=%s\nfps=%d\npeak_fps=%d\nft_ms=%.2f\nlow_1pct=%d\nsamples=%d\nlua_kb=%d\nscene=%s\ntargetFps=%s\nvSyncCount=%s\npandaVSync=%s\npandaFrameRate=%s\nfsMode=%s\npassesOff=%s\ntime=%d\n",
    tostring(activePreset), tostring(activeBadge), tostring(hudVisible),
    fps or 0, peakFps or 0, ftMs or 0, low1 or 0, sampleCount, floor(collectgarbage("count")), tostring(lastSceneId),
    cap.targetFps, cap.vSync, cap.pandaVSync, cap.pandaRate, cap.fsMode, cap.passesOff, os.time()))
  f:close()
end

local function clearSamples()
  sampleIdx = 0
  sampleCount = 0
end

local function computeHudStats()
  if sampleCount == 0 then return 0, 0, 0, 0 end
  local sum, first, second, third, minDt = 0, 0, 0, 0, 999
  for i = 1, sampleCount do
    local dt = samples[i]
    sum = sum + dt
    if dt < minDt then minDt = dt end
    if dt >= first then
      first, second, third = dt, first, second
    elseif dt >= second then
      second, third = dt, second
    elseif dt > third then
      third = dt
    end
  end
  local rank = sampleCount - math.ceil(sampleCount * 0.99)
  local p99 = (rank == 2 and third) or (rank == 1 and second) or first
  local fps = floor(sampleCount / sum + 0.5)
  local ftMs = (1000.0 * sum) / sampleCount
  local low1 = p99 > 0 and floor(1.0 / p99 + 0.5) or 0
  local peak = (minDt > 0 and minDt < 999) and floor(1.0 / minDt + 0.5) or 0
  return fps, ftMs, low1, peak
end

local COMBAT_BADGES = {
  stock = "STK",
  raid_safe = "SAFE",
  combat_med = "CMED",
  solo_max = "CMAX",
}

local function currentExtraTag()
  local cst = combat.GetStatus()
  if cst and cst.profActive then
    return string.format("PROF %.0fs", math.ceil(tonumber(cst.profRemaining) or 0))
  end
  return COMBAT_BADGES[activeCombatPreset] or "STK"
end

local function cycleCombatPreset()
  local order = combat.COMBAT_PRESET_ORDER
  local curIdx = 1
  for i = 1, #order do
    if order[i] == activeCombatPreset then curIdx = i; break end
  end
  local nextId = order[(curIdx % #order) + 1]
  local ok, p = combat.ApplyCombatPreset(nextId)
  if ok and p then
    activeCombatPreset = p.id
    clearSamples()
    bridge.Toast("F6 Combat -> " .. p.label, 5.5)
  end
end

local function cyclePreset()
  local curIdx = 1
  for i = 1, #presets.ORDER do
    if presets.ORDER[i] == activePreset then curIdx = i; break end
  end
  local nextId = presets.ORDER[(curIdx % #presets.ORDER) + 1]
  local ok, prof, passesOff = bridge.ApplyPreset(nextId)
  if ok and prof then
    activePreset = prof.id
    activeBadge = prof.badge
    if prof.restoreOnly then
      activeCombatPreset = "stock"
      pcall(combat.RestoreAll)
    end
    clearSamples()
    bridge.SaveState(luaRoot, activePreset, hudVisible)
    bridge.Toast(string.format("Preset -> %s (%d passes OFF)", prof.label, tonumber(passesOff) or 0), 5.5)
  end
end

local function reloadLite()
  M.Stop(false)
  for _, mod in ipairs({ "fps_lite.loader", "fps_lite.hud", "fps_lite.bridge", "fps_lite.presets", "fps_lite.combat_boost" }) do
    package.loaded[mod] = nil
  end
  local ok, err = xpcall(function()
    require("fps_lite.loader").Start(luaRoot)
  end, debug.traceback)
  if ok then
    local cap = require("fps_lite.bridge").ReadCapStatus()
    require("fps_lite.bridge").Toast(string.format("Reloaded FPS Lite (%s passes OFF)", tostring(cap.passesOff or "?")), 5.5)
  elseif type(logError) == "function" then
    pcall(logError, "[StarForge FPS Lite] reload error: " .. tostring(err))
  end
end

-- Ultra-lean per-frame hot loop: 0 allocations, 0 require(), 0 disk I/O!
local function onUpdate()
  if not alive then return end

  if bridge.IsKeyDown("F4") then
    reloadLite()
    return
  end
  if bridge.IsKeyDown("F6") then
    cycleCombatPreset()
  elseif bridge.IsKeyDown("F7") then
    local ok, label = bridge.CycleUpscaler(activePreset)
    clearSamples()
    snapWritten = false
    bridge.Toast(ok and ("Upscaler -> " .. tostring(label)) or tostring(label))
  elseif bridge.IsKeyDown("F8") then
    cyclePreset()
  elseif bridge.IsKeyDown("F9") then
    hudVisible = not hudVisible
    hud.SetVisible(hudVisible)
    bridge.SaveState(luaRoot, activePreset, hudVisible)
  elseif bridge.IsKeyDown("F10") then
    local ok, mode = bridge.ToggleExclusiveFullscreen()
    clearSamples()
    snapWritten = false
    bridge.Toast(ok and ("Display -> " .. tostring(mode)) or "Display toggle unavailable")
  elseif bridge.IsKeyDown("F11") then
    local cst = combat.GetStatus()
    if cst.profActive then
      local _, sum = combat.StopCombatProfile()
      bridge.Toast("Profile: " .. tostring(sum), 9.0)
    else
      local outPath = (luaRoot ~= "" and (luaRoot .. "/fps_lite_combat_profile.json")) or nil
      local _, msg = combat.StartCombatProfile(10.0, outPath, function(_, sum)
        bridge.Toast("Done: " .. tostring(sum), 10.0)
      end)
      bridge.Toast(tostring(msg), 5.0)
    end
  elseif bridge.IsKeyDown("F12") then
    local cst = combat.GetStatus()
    if cst.profActive then
      local _, sum = combat.StopCombatProfile()
      bridge.Toast("X-Ray Stopped: " .. tostring(sum), 9.0)
    else
      local order = combat.XRAY_ORDER
      xrayIdx = (xrayIdx % #order) + 1
      local arm = order[xrayIdx]
      local outPath = (luaRoot ~= "" and (luaRoot .. "/fps_lite_combat_profile.json")) or nil
      local _, msg = combat.StartCombatProfile(10.0, outPath, function(_, sum)
        bridge.Toast("X-Ray Done: " .. tostring(sum), 10.0)
      end, arm)
      bridge.Toast(tostring(msg), 6.0)
    end
  end

  local dt = UnityEngine.Time.unscaledDeltaTime
  if not dt or dt <= 0 or dt >= 10 then return end

  elapsed = elapsed + dt
  combat.Tick(dt, elapsed)
  if hudVisible then
    sampleIdx = (sampleIdx % 240) + 1
    samples[sampleIdx] = dt
    if sampleCount < 240 then sampleCount = sampleCount + 1 end
    if elapsed >= nextHudAt then
      nextHudAt = elapsed + 0.25
      local fps, ftMs, low1, peak = computeHudStats()
      hud.Update(activeBadge, fps, ftMs, low1, currentExtraTag())
      if (not snapWritten) and sampleCount >= 180 then
        snapWritten = true
        pcall(writeOneShotSnap, fps, ftMs, low1, peak)
      end
    end
  end

  if (not gcReady) and elapsed >= nextGcAt then
    nextGcAt = elapsed + 1.0
    gcAttempts = gcAttempts + 1
    if bridge.TryTuneLuaGC() or gcAttempts >= 30 then
      gcReady = true
    end
  end

  if pendingReapplyAt > 0 and elapsed >= pendingReapplyAt then
    pendingReapplyAt = -1
    bridge.ReapplyPassesOnly(activePreset)
  elseif elapsed >= nextSceneAt then
    nextSceneAt = elapsed + 2.0
    if activePreset ~= "stock" then
      bridge.EnforceUncap(activePreset)
    end
    local sid = bridge.ReadSceneKey()
    if sid ~= 0 and sid ~= lastSceneId then
      lastSceneId = sid
      clearSamples()
      if activePreset ~= "stock" then
        pendingReapplyAt = elapsed + 1.5
      end
    end
  end
end

function M.Stop(restoreSettings)
  alive = false
  if listener and UpdateBeat then
    pcall(UpdateBeat.RemoveListener, UpdateBeat, listener)
    listener = nil
  end
  hud.Destroy()
  if restoreSettings then
    pcall(combat.Destroy)
    pcall(bridge.RestoreAll)
  end
  if rawget(_G, OWNER_KEY) == M then
    rawset(_G, OWNER_KEY, nil)
  end
end

function M.Start(root)
  local prev = rawget(_G, OWNER_KEY)
  if type(prev) == "table" and prev ~= M and type(prev.Stop) == "function" then
    pcall(prev.Stop, false)
  end

  luaRoot = root or rawget(_G, "__EXT_LUA_ROOT") or ""
  bridge.Init()

  local savedPreset, savedHud = bridge.LoadSavedState(luaRoot)
  activePreset = savedPreset
  hudVisible = savedHud

  local ok, prof = bridge.ApplyPreset(activePreset)
  if ok and prof then
    activeBadge = prof.badge
  else
    activeBadge = "STOCK"
  end

  hud.Create(hudVisible)
  lastSceneId = bridge.ReadSceneKey()
  elapsed = 0
  nextHudAt = 0.25
  nextSceneAt = 2.0
  nextGcAt = 1.0
  gcReady = bridge.TryTuneLuaGC()
  gcAttempts = 0
  pendingReapplyAt = -1
  snapWritten = false
  clearSamples()

  alive = true
  if UpdateBeat then
    listener = UpdateBeat:CreateListener(onUpdate, nil)
    UpdateBeat:AddListener(listener)
  end
  rawset(_G, OWNER_KEY, M)
  return true
end

return M
