local autoDisableDash = require "ext.camera.auto_disable_dash"

autoDisableDash:Start()

for _, ext in ipairs(require("ext.utils.config")("load")) do
  require(ext)
end
