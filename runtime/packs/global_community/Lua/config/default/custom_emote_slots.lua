-- Custom emote slots - hold the modifier and press a digit to play the
-- combination action (saved emote combo) bound to that key.
--
-- Emote packs can override this file with `config.override.custom_emote_slots`
-- (a table or a function returning one) to bind their combination group ids to
-- slots automatically.
local KeyCode = require("ext.utils.keyboard").KeyCode

return {
  enabled = true,
  -- Hold this key while pressing a slot digit.
  modifierKey = KeyCode.LeftAlt,
  -- Hold the modifier and press this key to dump your combination actions to the log.
  listKey = KeyCode.F10,
  -- Print the combination API surface to the game log on load (first-time setup).
  discover = false,
  -- Slot bindings: [key] = combination action group id
  -- Use the in-game emote combo editor to create a combo, then put its group id
  -- here (the discovery log / handbook dump lists ids).
  slots = {
    -- [KeyCode.Alpha1] = 10001,
    -- [KeyCode.Alpha2] = 10002,
  },
}
