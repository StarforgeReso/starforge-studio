-- Stellar Photo Studio Essentials (Pure-Reflection Port of JP/SEA StellarPhotoStudioPlugin)
-- Uses ONLY the StarForge Reflection SDK (`api.ModelVisibility`, `api.SceneHides`, `api.Lights`,
-- `api.Quality`, `api.TimeLook`, `api.Poser`) — ZERO raw memory offsets or native patches.

local Plugin = {}
local api = nil

function Plugin.OnLoad(a)
  api = a

  api.RegisterAction("Toggle Poser (F6)", function()
    local poser = api.Poser()
    if not poser then return "Poser Studio not loaded" end
    if poser.enabled then
      pcall(poser.Disable, poser)
      return "Poser Studio: OFF"
    else
      pcall(poser.Enable, poser)
      return "Poser Studio: ON"
    end
  end, "stellar_photo.toggle_poser")

  api.RegisterAction("Toggle Hide Me", function()
    local mv = api.ModelVisibility()
    if not mv then return "ModelVisibility unavailable" end
    local want = not mv.IsHideMe()
    local ok, err = mv.SetHideMe(want)
    if not ok then return "Hide Me failed: " .. tostring(err) end
    return "Hide Me: " .. (want and "ON" or "OFF")
  end, "stellar_photo.hide_me")

  api.RegisterAction("Fix Clone Ghosts", function()
    local mv = api.ModelVisibility()
    if not mv then return "ModelVisibility unavailable" end
    local n = mv.FixCameraMembers({ track = true })
    return string.format("Visibility pass applied to %d camera actor(s)", n)
  end, "stellar_photo.fix_ghosts")

  api.RegisterAction("3-Pt Warm Lights", function()
    local sl = api.Lights()
    if not sl then return "StudioLights unavailable" end
    local ok, label = sl.ApplyPreset("warm_portrait")
    return ok and ("Applied " .. tostring(label)) or tostring(label)
  end, "stellar_photo.warm_lights")

  api.RegisterAction("3-Pt Soft Anime", function()
    local sl = api.Lights()
    if not sl then return "StudioLights unavailable" end
    local ok, label = sl.ApplyPreset("soft_anime")
    return ok and ("Applied " .. tostring(label)) or tostring(label)
  end, "stellar_photo.anime_lights")

  api.RegisterAction("Clear Lights", function()
    local sl = api.Lights()
    if not sl then return "StudioLights unavailable" end
    sl.ClearAll()
    return "Cleared all studio lights"
  end, "stellar_photo.clear_lights")

  api.RegisterAction("Photo 1.5x SSAA", function()
    local rq = api.Quality()
    if not rq then return "RenderQuality unavailable" end
    local ok, msg = rq.ApplyPreset("ultra_photo")
    return ok and ("Quality: " .. tostring(msg)) or tostring(msg)
  end, "stellar_photo.photo_ssaa")

  api.RegisterAction("Restore Quality", function()
    local rq = api.Quality()
    if not rq then return "RenderQuality unavailable" end
    local _, msg = rq.Restore()
    return msg or "Restored quality"
  end, "stellar_photo.restore_quality")

  api.SetStatusProvider(function()
    local mv = api.ModelVisibility()
    local sl = api.Lights()
    local rq = api.Quality()
    local hideMe = mv and mv.IsHideMe() and "Hidden" or "Visible"
    local lamps = sl and sl.GetStatus().count or 0
    local scale = rq and rq.GetStatus().renderScale or 1.0
    return string.format("Self: %s | Lamps: %d/8 | Scale: %.2fx", hideMe, lamps, scale)
  end)

  api.Log("Stellar Photo Studio Essentials loaded (100% pure reflection)")
end

function Plugin.OnUnload() end

return Plugin
