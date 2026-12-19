-- Audio track for the timeline: a WAV file that plays along with replays.
--
-- The game's own sound goes through Wwise and its Unity build can't decode
-- mp3/ogg at runtime, so the file is read and decoded here (WAV: 8/16/24/32
-- bit PCM or 32 bit float) and handed to a Unity AudioClip in one-second
-- chunks spread over frames. It plays from a 2D AudioSource that follows the
-- timeline's playhead (seeks, pauses, playback speed as pitch).
--
-- The WAV code is pure Lua (Lua 5.1 / LuaJIT compatible) and tested offline;
-- Unity calls go through an adapter that tests replace.

local M = {}

local function u16(s, i) local a, b = s:byte(i, i + 1); return a + b * 256 end
local function u32(s, i) local a, b, c, d = s:byte(i, i + 3); return a + b * 256 + c * 65536 + d * 16777216 end

-- {channels, rate, bits, float, off (1-based byte of the first sample),
-- frames, bpf (bytes per frame), duration} or nil, why
function M.ParseWav(s)
  if type(s) ~= "string" or #s < 12 or s:sub(1, 4) ~= "RIFF" or s:sub(9, 12) ~= "WAVE" then
    return nil, "not a WAV file (convert it to .wav)"
  end
  local pos, fmt, data = 13, nil, nil
  while pos + 7 <= #s do
    local id, len = s:sub(pos, pos + 3), u32(s, pos + 4)
    if id == "fmt " and len >= 16 then
      fmt = {tag = u16(s, pos + 8), channels = u16(s, pos + 10), rate = u32(s, pos + 12), bits = u16(s, pos + 22)}
      if fmt.tag == 65534 and len >= 26 then fmt.tag = u16(s, pos + 32) end  -- extensible: its subformat
    elseif id == "data" then
      data = {off = pos + 8, len = math.min(len, #s - pos - 7)}
      if fmt then break end
    end
    pos = pos + 8 + len + (len % 2)
  end
  if not fmt then return nil, "WAV file without a format chunk" end
  if not data then return nil, "WAV file without sound data" end
  local float = fmt.tag == 3
  if not ((fmt.tag == 1 and (fmt.bits == 8 or fmt.bits == 16 or fmt.bits == 24 or fmt.bits == 32))
      or (float and fmt.bits == 32)) then
    return nil, string.format("unsupported WAV encoding (format %d, %d bit): save it as 16-bit PCM", fmt.tag, fmt.bits)
  end
  if fmt.channels < 1 or fmt.channels > 8 or fmt.rate < 1000 then return nil, "WAV file with a bad header" end
  local bpf = fmt.channels * fmt.bits / 8
  local frames = math.floor(data.len / bpf)
  return {channels = fmt.channels, rate = fmt.rate, bits = fmt.bits, float = float, off = data.off,
    frames = frames, bpf = bpf, duration = frames / fmt.rate}
end

local function f32(a, b, c, d)
  local sign = d >= 128 and -1 or 1
  local exp = (d % 128) * 2 + math.floor(c / 128)
  local mant = (c % 128) * 65536 + b * 256 + a
  if exp == 0 then return sign * mant * 2 ^ -149 end
  if exp == 255 then return 0 end
  return sign * (1 + mant / 8388608) * 2 ^ (exp - 127)
end

-- interleaved samples (-1..1) of frames [from, from + count), 0-based
function M.Decode(s, w, from, count)
  count = math.max(0, math.min(count, w.frames - from))
  local out, n = {}, 0
  local bps = w.bits / 8
  local i = w.off + from * w.bpf
  local last = i + count * w.bpf - 1
  local block = bps * 1500  -- whole samples, few enough return values
  local b = i
  while b <= last do
    local t = {s:byte(b, math.min(b + block - 1, last))}
    local m = #t
    if bps == 2 then
      for j = 1, m - 1, 2 do
        local v = t[j] + t[j + 1] * 256
        if v >= 32768 then v = v - 65536 end
        n = n + 1; out[n] = v / 32768
      end
    elseif bps == 1 then
      for j = 1, m do n = n + 1; out[n] = (t[j] - 128) / 128 end
    elseif bps == 3 then
      for j = 1, m - 2, 3 do
        local v = t[j] + t[j + 1] * 256 + t[j + 2] * 65536
        if v >= 8388608 then v = v - 16777216 end
        n = n + 1; out[n] = v / 8388608
      end
    elseif w.float then
      for j = 1, m - 3, 4 do n = n + 1; out[n] = f32(t[j], t[j + 1], t[j + 2], t[j + 3]) end
    else
      for j = 1, m - 3, 4 do
        local v = t[j] + t[j + 1] * 256 + t[j + 2] * 65536 + t[j + 3] * 16777216
        if v >= 2147483648 then v = v - 4294967296 end
        n = n + 1; out[n] = v / 2147483648
      end
    end
    b = b + block
  end
  return out
end

-- the file name without folders
function M.BaseName(path)
  return (tostring(path or ""):match("([^/\\]+)$") or tostring(path))
end

------------------------------------------------------------------------------
-- Unity side
------------------------------------------------------------------------------

local function unityAdapter()
  local function m(tn, name, ...) return tolua.getmethod(typeof(tn), name, ...) end
  local A = {}
  local go
  function A.createClip(name, frames, channels, rate)
    return m('UnityEngine.AudioClip', 'Create', typeof('System.String'), typeof('System.Int32'), typeof('System.Int32'),
      typeof('System.Int32'), typeof('System.Boolean')):Call(name, frames, channels, rate, false)
  end
  local setData
  function A.setData(clip, samples, offset)
    local arr = tolua.toarray(samples, typeof(System.Single))
    if not setData then
      local ok, t = pcall(typeof, 'System.Single[]')
      if not (ok and t) then t = arr:GetType() end
      setData = m('UnityEngine.AudioClip', 'SetData', t, typeof('System.Int32'))
    end
    setData:Call(clip, arr, offset)
  end
  function A.newSource()
    go = UnityEngine.GameObject.New("PoserAudio")
    pcall(UnityEngine.Object.DontDestroyOnLoad, go)
    local src = go:AddComponent(typeof('UnityEngine.AudioSource'))
    local function set(n, v) tolua.getproperty(typeof('UnityEngine.AudioSource'), n):Set(src, v, nil) end
    set('playOnAwake', false)
    set('spatialBlend', 0)
    set('loop', false)
    -- the game plays its sound through Wwise: there may be no Unity listener
    local find = m('UnityEngine.Object', 'FindObjectOfType', typeof('System.Type'))
    local listener = find:Call(typeof('UnityEngine.AudioListener'))
    if listener == nil then go:AddComponent(typeof('UnityEngine.AudioListener')); A.addedListener = true end
    return src
  end
  local function prop(n) return tolua.getproperty(typeof('UnityEngine.AudioSource'), n) end
  function A.set(src, n, v) prop(n):Set(src, v, nil) end
  function A.get(src, n) return prop(n):Get(src, nil) end
  function A.call(src, n) m('UnityEngine.AudioSource', n):Call(src) end
  function A.destroy(src, clip)
    if go then UnityEngine.Object.Destroy(go); go = nil end
    if clip ~= nil then UnityEngine.Object.Destroy(clip) end
  end
  return A
end

local Player = {}
Player.__index = Player

-- opts.adapter: Unity calls (tests); opts.readFile(path) -> string or nil, why
function M.NewPlayer(opts)
  opts = opts or {}
  return setmetatable({adapter = opts.adapter, readFile = opts.readFile, log = opts.log or function() end}, Player)
end

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil, "can't open " .. tostring(path) end
  local s = f:read("*a"); f:close()
  return s
end

-- start loading a file; true or nil, why
function Player:Load(path)
  local s, err = (self.readFile or readFile)(path)
  if not s then return nil, err end
  local w, why = M.ParseWav(s)
  if not w then return nil, why end
  if w.frames == 0 then return nil, "the WAV file is empty" end
  self:Unload()
  self.adapter = self.adapter or unityAdapter()
  local ok, clip = pcall(self.adapter.createClip, M.BaseName(path), w.frames, w.channels, w.rate)
  if not ok or clip == nil then return nil, "can't make an audio clip: " .. tostring(clip) end
  self.path, self.name, self.wav, self.bytes, self.clip = path, M.BaseName(path), w, s, clip
  self.done, self.ready, self.err = 0, false, nil
  self.log("audio: loading %s (%d Hz, %d ch, %d bit, %.1f s)", self.name, w.rate, w.channels, w.bits, w.duration)
  return true
end

function Player:Duration() return self.wav and self.wav.duration or 0 end
function Player:Loading() return self.wav ~= nil and not self.ready and not self.err end
function Player:Progress() return self.wav and self.done / math.max(1, self.wav.frames) or 0 end

-- decode and upload up to maxSeconds of sound (call every frame)
function Player:TickLoad(maxSeconds)
  if not self:Loading() then return end
  local w = self.wav
  local count = math.max(1, math.floor(w.rate * (maxSeconds or 1)))
  local ok, err = pcall(function()
    local samples = M.Decode(self.bytes, w, self.done, count)
    self.adapter.setData(self.clip, samples, self.done)
    self.done = math.min(w.frames, self.done + count)
  end)
  if not ok then
    self.err = tostring(err)
    self.bytes = nil
    self.log("audio: loading failed: %s", self.err)
    return
  end
  if self.done >= w.frames then
    self.bytes = nil  -- the clip has it now
    self.ready = true
    local sok, src = pcall(function()
      self.src = self.src or self.adapter.newSource()
      self.adapter.set(self.src, 'clip', self.clip)
      return self.src
    end)
    if not sok then self.err = tostring(src); self.ready = false; self.log("audio: no audio source: %s", self.err)
    else self.log("audio: %s loaded%s", self.name, self.adapter.addedListener and " (added a Unity audio listener)" or "") end
  end
end

-- follow the timeline: at = seconds into the sound, playing, speed (pitch),
-- volume 0..1
function Player:Sync(at, playing, speed, volume)
  if not (self.ready and self.src) then return end
  local A = self.adapter
  local ok, err = pcall(function()
    local inside = at >= 0 and at < self.wav.duration - 0.02
    if not (playing and inside and volume > 0) then
      if self.playing then A.call(self.src, 'Pause'); self.playing = false end
      return
    end
    if self.vol ~= volume then A.set(self.src, 'volume', volume); self.vol = volume end
    if self.pitch ~= speed then A.set(self.src, 'pitch', speed); self.pitch = speed end
    if not self.playing then
      A.set(self.src, 'time', at)
      A.call(self.src, 'Play')
      self.playing = true
      return
    end
    local cur = A.get(self.src, 'time')
    if type(cur) == "number" and math.abs(cur - at) > 0.1 then A.set(self.src, 'time', at) end
  end)
  if not ok and not self.syncErr then self.syncErr = true; self.log("audio: %s", tostring(err)) end
end

function Player:Stop()
  if self.playing and self.src then pcall(self.adapter.call, self.src, 'Pause') end
  self.playing = false
end

function Player:Unload()
  self:Stop()
  if self.src or self.clip then pcall(self.adapter.destroy, self.src, self.clip) end
  self.src, self.clip, self.wav, self.bytes, self.ready, self.err = nil, nil, nil, nil, false, nil
  self.vol, self.pitch = nil, nil
end

return M
