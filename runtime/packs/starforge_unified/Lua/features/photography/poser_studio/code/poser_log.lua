-- Small file logger for the poser: writes <mod folder>/poser.log (<game>/Mod)
-- (the game's own log doesn't show logError output).

local function luaRoot()
  local ok, dir = pcall(function() return require('ext.utils.mod_root').Get() end)
  return ok and dir or "."
end

local M = {}
M.path = luaRoot() .. "/poser.log"
-- the log's real place, for messages ("see <where>"), in Windows form
M.where = (M.path:gsub("/", "\\"))

function M.log(fmt, ...)
  local ok, msg = pcall(string.format, tostring(fmt), ...)
  if not ok then msg = tostring(fmt) end
  local f = io.open(M.path, "a")
  if f then
    f:write(os.date("%Y-%m-%d %H:%M:%S "), msg, "\n")
    f:close()
  end
  pcall(logError, "[poser] " .. msg)
end

-- saves copied over from the old Lua folder, the first time
do
  local ok, MR = pcall(require, 'ext.utils.mod_root')
  if ok and (MR.copied or 0) > 0 then M.log("copied %d saved files from the old Lua folder into %s", MR.copied, MR.Get()) end
end

-- on-screen game tip
function M.tip(msg)
  pcall(function() Z.TipsVM.ShowTips(msg) end)
end

return M
