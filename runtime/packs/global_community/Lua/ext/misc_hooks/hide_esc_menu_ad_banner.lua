local wrap = require("ext.utils.wrap")

local Mainui_funcs_listView = require("ui.view.mainui_funcs_list_view")
wrap.hook(Mainui_funcs_listView, "refreshIchibankujiList", function(f, self)
  self:hideIchibankuji()
end)
