-- StarForge FPS Lite — Zero-Bloat Minimal FPS Pill HUD (`fps_lite.hud`)
-- Fixed layout, no layout groups, raycastTarget = false, updated at 4 Hz ONLY when text changes.

local M = {}

local ui = {
  root = nil,
  label = nil,
  accentImg = nil,
  visible = true,
  lastText = "",
  lastBucket = "",
}

local function safeType(name)
  local ok, t = pcall(typeof, name)
  return (ok and t ~= nil) and t or nil
end

function M.Destroy()
  if ui.root then
    pcall(function() ui.root:SetActive(false) end)
    pcall(UnityEngine.Object.Destroy, ui.root)
  end
  ui.root = nil
  ui.label = nil
  ui.accentImg = nil
  ui.lastText = ""
  ui.lastBucket = ""
end

function M.Create(visible)
  M.Destroy()
  ui.visible = (visible ~= false)

  local ok = pcall(function()
    pcall(tolua.loadassembly, "UnityEngine.UI")
    pcall(tolua.loadassembly, "UnityEngine.UIModule")
    pcall(tolua.loadassembly, "UnityEngine.TextRenderingModule")

    local tGo = safeType("UnityEngine.GameObject")
    local tRect = safeType("UnityEngine.RectTransform")
    local tCanvas = safeType("UnityEngine.Canvas")
    local tScaler = safeType("UnityEngine.UI.CanvasScaler")
    local tImg = safeType("UnityEngine.UI.Image")
    local tTxt = safeType("UnityEngine.UI.Text")
    if not (tGo and tCanvas and tImg and tTxt) then return end

    local root = UnityEngine.GameObject.New("StarForgeFpsLiteHUD")
    UnityEngine.Object.DontDestroyOnLoad(root)

    local canvas = root:AddComponent(tCanvas)
    canvas.renderMode = UnityEngine.RenderMode.ScreenSpaceOverlay
    canvas.overrideSorting = true
    canvas.sortingOrder = 32750

    if tScaler then
      local sc = root:AddComponent(tScaler)
      sc.uiScaleMode = UnityEngine.UI.CanvasScaler.ScaleMode.ConstantPixelSize
    end

    local function makeBox(parent, name, x, y, w, h, color)
      local go = UnityEngine.GameObject.New(name)
      go.transform:SetParent(parent.transform, false)
      local rt = go:AddComponent(tRect)
      rt.anchorMin = Vector2.New(1, 1)
      rt.anchorMax = Vector2.New(1, 1)
      rt.pivot = Vector2.New(1, 1)
      rt.anchoredPosition = Vector2.New(-x, -y)
      rt.sizeDelta = Vector2.New(w, h)
      local img = go:AddComponent(tImg)
      img.color = color
      img.raycastTarget = false
      return go, img
    end

    local pillW, pillH = 330, 30
    local pad = 14
    makeBox(root, "Border", pad - 1, pad - 1, pillW + 2, pillH + 2, Color.New(0.22, 0.25, 0.32, 0.90))
    makeBox(root, "Bg", pad, pad, pillW, pillH, Color.New(0.06, 0.07, 0.10, 0.86))
    local _, accentImg = makeBox(root, "Accent", pad + pillW - 3, pad, 3, pillH, Color.New(0.24, 0.88, 0.62, 1.0))

    local txtGo = UnityEngine.GameObject.New("Label")
    txtGo.transform:SetParent(root.transform, false)
    local trt = txtGo:AddComponent(tRect)
    trt.anchorMin = Vector2.New(1, 1)
    trt.anchorMax = Vector2.New(1, 1)
    trt.pivot = Vector2.New(1, 1)
    trt.anchoredPosition = Vector2.New(-(pad + 6), -pad)
    trt.sizeDelta = Vector2.New(pillW - 12, pillH)

    local lbl = txtGo:AddComponent(tTxt)
    lbl.raycastTarget = false
    lbl.fontSize = 13
    lbl.alignment = UnityEngine.TextAnchor.MiddleCenter
    lbl.color = Color.New(0.95, 0.96, 0.98, 1.0)
    pcall(function()
      lbl.font = UnityEngine.Resources.GetBuiltinResource(typeof("UnityEngine.Font"), "Arial.ttf")
    end)
    lbl.text = "FPS LITE · -- FPS"

    root:SetActive(ui.visible)
    ui.root = root
    ui.label = lbl
    ui.accentImg = accentImg
  end)

  return ok and ui.root ~= nil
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

function M.Update(badge, fps, frametimeMs, low1pct)
  if not ui.visible or not ui.label then return end
  local txt = string.format("%s  %d FPS  ·  %.1f ms  ·  1%% %d  (F8/F9)",
    badge, fps, frametimeMs, low1pct)
  if txt ~= ui.lastText then
    ui.label.text = txt
    ui.lastText = txt
  end
  if ui.accentImg then
    local bucket = (fps >= 180 and "hi") or (fps >= 110 and "mid") or (fps >= 60 and "warn") or "low"
    if bucket ~= ui.lastBucket then
      ui.lastBucket = bucket
      if bucket == "hi" then ui.accentImg.color = Color.New(0.24, 0.88, 0.62, 1.0)
      elseif bucket == "mid" then ui.accentImg.color = Color.New(0.32, 0.68, 0.98, 1.0)
      elseif bucket == "warn" then ui.accentImg.color = Color.New(0.96, 0.74, 0.24, 1.0)
      else ui.accentImg.color = Color.New(0.95, 0.30, 0.32, 1.0) end
    end
  end
end

return M
