local KeyCode = require("ext.utils.keyboard").KeyCode

return {
  modifierKey = KeyCode.Quote,
  presets = {
    -- Which key loads this preset (with modifierKey held down)
    [KeyCode.Alpha6] = {
      -- Slots may be omitted, in which case they remain unchanged
      -- false = Auto
      -- true = Manual
      [1] = false,
      [2] = false,
      [3] = true,
      [4] = true,
      [5] = true,
      [6] = true,
      [7] = true,
      [8] = true,
      [9] = true,
    },
    [KeyCode.Alpha7] = {
      [1] = false,
      [2] = false,
      [3] = false,
      [4] = false,
      [5] = false,
      [6] = false,
      [7] = false,
      [8] = false,
      [9] = false,
    }
  }
}
