-- The game's own Windows file window (WindowsFilePicker), for choosing a file
-- to load. It waits for the answer, so the game stands still meanwhile. It is
-- an Open window: it can't name a new file to save.
--
-- No timing here: the game's clock stands still too while the window is up,
-- so a cancel looked like "never showed" and the window came back (3 times).
-- Asked to throw on errors instead: an error is "failed", no path "cancelled".
local plog = require 'ext.camera.poser_log'

local M = {}

local function try(title, filter, dir)
  local T = typeof('WindowsFilePicker')
  local dlg = tolua.createinstance(T)
  local function set(name, kind, v)
    if v ~= nil then tolua.getmethod(T, 'set_' .. name, typeof(kind)):Call(dlg, v) end
  end
  set('Title', 'System.String', title)
  set('Filter', 'System.String', filter)
  set('InputPath', 'System.String', dir and (dir:gsub("/", "\\")))
  set('ForceFileSystem', 'System.Boolean', true)
  local show = tolua.getmethod(T, 'ShowFilePicker', typeof('System.Boolean'))
  local ok, err = pcall(function() return show:Call(dlg, true) end)
  local _, path = pcall(function() return tolua.getmethod(T, 'get_ResultPath'):Call(dlg) end)
  if type(path) == "string" and path ~= "" then return "picked", path end
  if ok then return "cancelled" end
  -- (a cancel that comes back as an error is still a cancel)
  local e = tostring(err)
  if e:find("2147023673", 1, true) or e:find("800704C7", 1, true) or e:lower():find("cancel", 1, true) then return "cancelled" end
  return "failed", e
end

-- "picked", path | "cancelled" | "failed"
function M.Open(title, filter, dir)
  local why
  -- the window is shown once; only if it couldn't open are the settings it
  -- may object to left out
  for _, a in ipairs({{title, filter, dir}, {title, filter}, {title}}) do
    local ok, what, v = pcall(try, a[1], a[2], a[3])
    if ok and what ~= "failed" then return what, v end
    why = ok and v or what
  end
  plog.log("file window: the game's own doesn't work: %s", tostring(why))
  return "failed"
end

return M
