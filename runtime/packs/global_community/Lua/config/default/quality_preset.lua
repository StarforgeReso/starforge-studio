return {
  [1] = {
    Quality = {
      FrameRate = "E120",
    },
  },
  [2] = {
    Quality = {
      FrameRate = "E30",
    },
    Tweak = {
      FrameRate = 15,
    },
  },
  [3] = {
    Quality = {
      CharDetailGrade = "ELow",
      EffectDetailGrade = "ELow",
      PostEffectGrade = "ELow",
      RenderScale = "E50Percent",
      ResolutionHeight = "ENone",
      SceneDetailGrade = "ELow",
      ShadowGrade = "ELow",
      TextureQuality = "EVeryHigh",
      UpScaleGrade = "ENone",
    },
  },
  -- Set `enabled = true` to switch preset when application focus changes.
  focus = {
    enabled = false,
    on = 1,
    off = 2,
    -- Enable switching to "off" when a menu is open, which may cause visual glitches.
    enableOffInNonMainUIView = false,
  },
}
