-- Loads ext.camera.poser and records any load error in poser.log,
-- so a broken poser doesn't silently stop the rest of the mods from loading.
local plog = require 'ext.camera.poser_log'

plog.log("==== loading poser (log file: %s)", plog.path)
local ok, err = xpcall(require, debug.traceback, 'ext.camera.poser')
if ok then
  plog.log("poser loaded, press F6 in photo mode")
else
  plog.log("POSER FAILED TO LOAD:\n%s", tostring(err))
  plog.tip("Poser failed to load, see " .. plog.where)
end
