local function unload()
  local unloadHooks = require("ext.utils.unload").CallUnloadHooks
  unloadHooks()
  for name, _ in pairs(package.loaded) do
    if name:sub(1, 4) == "ext." or name:sub(1, 12) == "ext_private." or name:sub(1, 7) == "config." then
      package.loaded[name] = nil
    end
  end
end
local function reload()
  -- logError('!!! RELOAD !!!')
  unload()
  require "ext.entry"
end

return {
  Unload = unload,
  Reload = reload,
}
