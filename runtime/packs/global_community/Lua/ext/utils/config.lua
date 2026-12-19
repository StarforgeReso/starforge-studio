local M = {}

function M.get(name)
  local config = M.getdefault(name)
  local success, override = pcall(require, "config.override." .. name)
  if success then
    if type(override) == "function" then
      config = override(config)
    else
      config = override
    end
  end
  return config
end

function M.getdefault(name)
  return require("config.default." .. name)
end

setmetatable(M, {
  __call = function(self, ...)
    return self.get(...)
  end
})

return M
