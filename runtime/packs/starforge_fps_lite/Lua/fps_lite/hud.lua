-- StarForge FPS Lite — Zero-Bloat Minimal FPS Pill HUD (`fps_lite.hud`)
-- Uses BPSR's proven ToLua reflection API (same as ext.ui.core), raycastTarget = false,
-- updated at 4 Hz ONLY when text changes.

local M = {}

local ui = {
  api = nil,
  root = nil,
  label = nil,
  accentImg = nil,
  toastGo = nil,
  toastLabel = nil,
  toastUntil = 0,
  visible = true,
  lastText = "",
  lastBucket = "",
  sw = 0,
  sh = 0,
}

local function optionalMethod(t, name, ...)
  local ok, m = pcall(tolua.getmethod, t, name, ...)
  return ok and m or nil
end

local function ensureApi()
  if ui.api ~= nil then return ui.api end
  local ok, apiOrErr = pcall(function()
    pcall(require, "tolua.reflection")
    pcall(tolua.loadassembly, "UnityEngine")
    pcall(tolua.loadassembly, "UnityEngine.CoreModule")
    pcall(tolua.loadassembly, "UnityEngine.UI")
    pcall(tolua.loadassembly, "UnityEngine.UIModule")
    pcall(tolua.loadassembly, "UnityEngine.TextRenderingModule")

    local api = {}
    api.tGo = typeof("UnityEngine.GameObject")
    api.tRect = typeof("UnityEngine.RectTransform")
    api.tCanvas = typeof("UnityEngine.Canvas")
    api.tScaler = typeof("UnityEngine.UI.CanvasScaler")
    api.tImg = typeof("UnityEngine.UI.Image")
    api.tTxt = typeof("UnityEngine.UI.Text")
    api.tFont = typeof("UnityEngine.Font")

    api.gameObjectCtor = tolua.getconstructor(api.tGo, typeof(System.String))
    api.rectGameObjectCtor = tolua.getconstructor(api.tGo, typeof(System.String), typeof(System.Type):MakeArrayType())
    api.rectTransformTypes = tolua.toarray({ api.tRect }, typeof(System.Type))
    api.addComponent = tolua.getmethod(api.tGo, "AddComponent", typeof(System.Type))
    api.getBuiltinResource = tolua.getmethod(
      typeof("UnityEngine.Resources"),
      "GetBuiltinResource",
      typeof(System.Type),
      typeof(System.String)
    )

    pcall(function() api.font = api.getBuiltinResource:Call(api.tFont, "Arial.ttf") end)
    if not api.font then
      pcall(function() api.font = api.getBuiltinResource:Call(api.tFont, "LegacyRuntime.ttf") end)
    end
    pcall(function()
      api.mono = UnityEngine.Font.CreateDynamicFontFromOSFont("Consolas", 13)
    end)

    local renderModeType = typeof("UnityEngine.RenderMode")
    local scaleModeType = typeof("UnityEngine.UI.CanvasScaler+ScaleMode")
    local anchorType = typeof("UnityEngine.TextAnchor")

    api.overlay = System.Enum.ToObject(renderModeType, 0)
    api.constantPixel = System.Enum.ToObject(scaleModeType, 0)
    api.center = System.Enum.ToObject(anchorType, 4)

    api.setCanvasRenderMode = optionalMethod(api.tCanvas, "set_renderMode", renderModeType)
    api.setCanvasOverrideSorting = optionalMethod(api.tCanvas, "set_overrideSorting", typeof("System.Boolean"))
    api.setCanvasSortingOrder = optionalMethod(api.tCanvas, "set_sortingOrder", typeof("System.Int32"))
    api.setCanvasScaleMode = optionalMethod(api.tScaler, "set_uiScaleMode", scaleModeType)
    return api
  end)
  if not ok or type(apiOrErr) ~= "table" then
    if type(logError) == "function" then
      pcall(logError, "[StarForge FPS Lite HUD] api init failed: " .. tostring(apiOrErr))
    end
    return nil
  end
  ui.api = apiOrErr
  return ui.api
end

local function newObj(api, name)
  local ok, obj = pcall(function() return api.rectGameObjectCtor:Call(name, api.rectTransformTypes) end)
  if not ok or obj == nil then
    ok, obj = pcall(function() return api.gameObjectCtor:Call(name) end)
  end
  if ok and obj ~= nil then
    pcall(function() obj.layer = 5 end)
    return obj
  end
  return nil
end

local function addComp(api, obj, t)
  if not obj or not t then return nil end
  local ok, comp = pcall(function() return api.addComponent:Call(obj, t) end)
  return (ok and comp ~= nil) and comp or nil
end

local function setProp(target, setter, propName, val)
  if not target then return false end
  if setter then
    local ok = pcall(function() setter:Call(target, val) end)
    if ok then return true end
  end
  return pcall(function() target[propName] = val end)
end

local function setRect(api, obj, x, y, w, h)
  local ok, rt = pcall(function() return obj:GetComponent(api.tRect) end)
  if not ok or rt == nil then rt = addComp(api, obj, api.tRect) end
  if not rt then return nil end
  rt.anchorMin = Vector2.New(0, 1)
  rt.anchorMax = Vector2.New(0, 1)
  rt.pivot = Vector2.New(0, 1)
  rt.anchoredPosition = Vector2.New(x, -y)
  rt.sizeDelta = Vector2.New(w, h)
  return rt
end

local function colour(r, g, b, a)
  return UnityEngine.Color.New(r, g, b, a or 1)
end

function M.Destroy()
  if ui.root then
    pcall(function() ui.root:SetActive(false) end)
    pcall(UnityEngine.Object.Destroy, ui.root)
  end
  ui.root = nil
  ui.label = nil
  ui.accentImg = nil
  ui.toastGo = nil
  ui.toastLabel = nil
  ui.toastUntil = 0
  ui.lastText = ""
  ui.lastBucket = ""
end

function M.Create(visible)
  M.Destroy()
  ui.visible = (visible ~= false)

  local api = ensureApi()
  if not api then return false end

  local ok, err = pcall(function()
    local root = newObj(api, "StarForgeFpsLiteHUD")
    if not root then error("failed to create root GameObject") end
    pcall(UnityEngine.Object.DontDestroyOnLoad, root)

    local canvas = addComp(api, root, api.tCanvas)
    if canvas then
      setProp(canvas, api.setCanvasRenderMode, "renderMode", api.overlay)
      setProp(canvas, api.setCanvasOverrideSorting, "overrideSorting", true)
      setProp(canvas, api.setCanvasSortingOrder, "sortingOrder", 32750)
    end
    local scaler = addComp(api, root, api.tScaler)
    if scaler then
      setProp(scaler, api.setCanvasScaleMode, "uiScaleMode", api.constantPixel)
    end

    local sw = tonumber(UnityEngine.Screen.width) or 1920
    local sh = tonumber(UnityEngine.Screen.height) or 1080
    setRect(api, root, 0, 0, sw, sh)

    local pillW, pillH = 420, 32
    local pad = 14
    local px, py = sw - pillW - pad, pad

    local function makeBox(name, x, y, w, h, col, parent)
      local go = newObj(api, name)
      if not go then return nil, nil end
      go.transform:SetParent((parent or root).transform, false)
      setRect(api, go, x, y, w, h)
      local img = addComp(api, go, api.tImg)
      if img then
        img.color = col
        img.raycastTarget = false
      end
      return go, img
    end

    makeBox("Border", px - 1, py - 1, pillW + 2, pillH + 2, colour(0.24, 0.28, 0.36, 0.90))
    makeBox("Bg", px, py, pillW, pillH, colour(0.06, 0.07, 0.10, 0.86))
    local _, accentImg = makeBox("Accent", px, py, 3, pillH, colour(0.24, 0.88, 0.62, 1.0))

    local txtGo = newObj(api, "Label")
    if not txtGo then error("failed to create Label GameObject") end
    txtGo.transform:SetParent(root.transform, false)
    setRect(api, txtGo, px + 8, py, pillW - 14, pillH)
    local lbl = addComp(api, txtGo, api.tTxt)
    if not lbl then error("failed to add UnityEngine.UI.Text") end
    lbl.text = "FPS LITE  -- FPS"
    lbl.font = api.mono or api.font
    lbl.fontSize = 13
    lbl.color = colour(0.95, 0.96, 0.98, 1.0)
    lbl.alignment = api.center
    lbl.supportRichText = false
    lbl.raycastTarget = false

    -- Zero-error built-in toast strip directly below the FPS pill (never calls broken Z.TipsVM!)
    local toastW, toastH = 540, 26
    local tx, ty = sw - toastW - pad, py + pillH + 6
    local toastGo = newObj(api, "ToastRoot")
    if toastGo then
      toastGo.transform:SetParent(root.transform, false)
      setRect(api, toastGo, tx, ty, toastW, toastH)
      makeBox("ToastBorder", -1, -1, toastW + 2, toastH + 2, colour(0.24, 0.68, 0.92, 0.88), toastGo)
      makeBox("ToastBg", 0, 0, toastW, toastH, colour(0.05, 0.07, 0.11, 0.92), toastGo)
      local tTxtGo = newObj(api, "ToastLabel")
      if tTxtGo then
        tTxtGo.transform:SetParent(toastGo.transform, false)
        setRect(api, tTxtGo, 8, 0, toastW - 16, toastH)
        local tLbl = addComp(api, tTxtGo, api.tTxt)
        if tLbl then
          tLbl.text = ""
          tLbl.font = api.mono or api.font
          tLbl.fontSize = 12
          tLbl.color = colour(0.94, 0.97, 1.0, 1.0)
          tLbl.alignment = api.center
          tLbl.supportRichText = false
          tLbl.raycastTarget = false
          ui.toastLabel = tLbl
        end
      end
      toastGo:SetActive(false)
      ui.toastGo = toastGo
    end

    root:SetActive(ui.visible)
    ui.root = root
    ui.label = lbl
    ui.accentImg = accentImg
    ui.sw = sw
    ui.sh = sh
  end)

  if not ok then
    if type(logError) == "function" then
      pcall(logError, "[StarForge FPS Lite HUD] Create failed: " .. tostring(err))
    end
    M.Destroy()
    return false
  end
  return ui.root ~= nil
end

function M.SetVisible(v)
  ui.visible = (v == true)
  if ui.root then
    pcall(function() ui.root:SetActive(ui.visible) end)
  elseif ui.visible then
    M.Create(true)
  end
end

function M.IsVisible()
  return ui.visible == true
end

function M.ShowToast(msg, durationSec)
  if not ui.toastGo or not ui.toastLabel then return end
  local now = (UnityEngine and UnityEngine.Time and tonumber(UnityEngine.Time.realtimeSinceStartup)) or os.clock()
  ui.toastLabel.text = tostring(msg or "")
  ui.toastUntil = now + (tonumber(durationSec) or 5.0)
  pcall(function() ui.toastGo:SetActive(true) end)
end

function M.Update(badge, fps, frametimeMs, low1pct, extraTag)
  if ui.toastGo and ui.toastUntil > 0 then
    local now = (UnityEngine and UnityEngine.Time and tonumber(UnityEngine.Time.realtimeSinceStartup)) or os.clock()
    if now >= ui.toastUntil then
      ui.toastUntil = 0
      pcall(function() ui.toastGo:SetActive(false) end)
    end
  end
  if not ui.visible then return end
  if not ui.label then
    M.Create(true)
    if not ui.label then return end
  end
  local sw = tonumber(UnityEngine.Screen.width) or ui.sw
  local sh = tonumber(UnityEngine.Screen.height) or ui.sh
  if sw ~= ui.sw or sh ~= ui.sh then
    M.Create(true)
    if not ui.label then return end
  end
  local tag = (extraTag and extraTag ~= "") and (badge .. "·" .. extraTag) or badge
  local txt = string.format("%s  %d FPS  ·  %.1f ms  ·  1%% %d  (F6-F11)",
    tag, fps, frametimeMs, low1pct)
  if txt ~= ui.lastText then
    ui.label.text = txt
    ui.lastText = txt
  end
  if ui.accentImg then
    local bucket = (fps >= 180 and "hi") or (fps >= 110 and "mid") or (fps >= 60 and "warn") or "low"
    if bucket ~= ui.lastBucket then
      ui.lastBucket = bucket
      if bucket == "hi" then ui.accentImg.color = colour(0.24, 0.88, 0.62, 1.0)
      elseif bucket == "mid" then ui.accentImg.color = colour(0.32, 0.68, 0.98, 1.0)
      elseif bucket == "warn" then ui.accentImg.color = colour(0.96, 0.74, 0.24, 1.0)
      else ui.accentImg.color = colour(0.95, 0.30, 0.32, 1.0) end
    end
  end
end

return M
