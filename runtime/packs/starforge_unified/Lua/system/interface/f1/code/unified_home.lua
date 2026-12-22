-- Home reads the modules already loaded by the pack. Opening F1 never enables one.
local M = {}

local function snapshot(ctx)
  local sandbox = package.loaded["ext.misc.local_wardrobe_emotes"]
  local suit, status
  if type(sandbox) == "table" then
    if sandbox.GetCurrentSuitInfo then
      local ok, current = pcall(sandbox.GetCurrentSuitInfo)
      if ok then suit = current end
    end
    if sandbox.GetStatus then
      local ok, value = pcall(sandbox.GetStatus)
      if ok then status = value end
    end
  end
  local counts = ctx.header
  local poser = package.loaded["ext.camera.poser"]
  local lights = package.loaded["ext.reflection.studio_lights"]
  local lightCount
  if type(lights) == "table" and lights.GetStatus then
    local ok, result = pcall(lights.GetStatus)
    if ok and result then lightCount = result.count end
  end
  local dance = ctx.pageAvailable("dance")
  local camera = ctx.pageAvailable("capture")
  local emotes = status and status.catalogCount
  local ok,enabled,total = pcall(function()return require("ext.ui.global_suite_panel").Count() end)
  return {
    {"plugins","Plugins","plugins_hub",counts.active and
      ("%d active  ·  %d installed"):format(counts.active,counts.installed) or "Check plugin status"},
    {"wardrobe","Wardrobe & Dyes","local_sandbox",suit and suit.name or "No outfit selected"},
    {"capture","Poser & Photo","reflection_studio",type(poser)=="table" and
      (poser.enabled and "Poser active  ·  F6" or "Poser on standby  ·  F6") or "Poser not loaded"},
    {"appearance","Dances & Emotes",dance and "dance" or "local_sandbox",
      emotes and ("%d emotes in library"):format(emotes) or (dance and "Dance menu  ·  Photo mode" or "Browse local emotes")},
    {"light","Camera & Lights",camera and "capture" or "reflection_studio",
      lightCount and ("%d studio lights"):format(lightCount) or (camera and "Camera and visibility" or "Studio lighting")},
    {"tools","Gameplay & HUD","global_suite",ok and ("%d of %d modules on"):format(enabled,total) or "View modules"},
  }
end

function M.Render(ctx)
  local root,x,top,w = ctx.root,ctx.contentX,ctx.contentTop,ctx.width
  local box,text,button,ink = ctx.box,ctx.text,ctx.button,ctx.ink
  local fg,muted,gold = ink("text"),ink("secondary"),ink("accent")
  local cards = snapshot(ctx)
  text(root,x,top,w,32,"Home",22,fg)
  text(root,x,top+48,w,18,"GRAPHICS PRESET (OPT-IN)",11,muted)
  local tiers = {
    {id="custom", label="Stock"},
    {id="low",    label="Low"},
    {id="medium", label="Medium"},
    {id="high",   label="High"},
    {id="max",    label="Max"},
  }
  local step = (w+8)/#tiers
  local activeTier = ctx.header.tier or "custom"
  for i,item in ipairs(tiers) do
    local offset = math.floor((i-1)*step)
    button(root,x+offset,top+74,math.floor(i*step)-offset-8,38,item.label,function()
      local ov = require("ext.ui.fps_overlay")
      if item.id == "custom" then
        local ok,why = ov.DisablePresets()
        ctx.show(ok==false and tostring(why or "Restore failed") or "Graphics · Stock (Game Defaults)")
      else
        local ok,why = ov.ApplyTier(item.id)
        ctx.show(ok==false and tostring(why or "Preset unavailable") or "Graphics · "..item.label)
      end
      ctx.render()
    end,{size=14,selected=(activeTier==item.id)})
  end

  text(root,x,top+138,w,18,"QUICK ACCESS",11,muted)
  local grid,footer = top+166,ctx.contentBottom-38
  local gap = 12
  local cw = math.floor((w-gap)/2)
  local ch = math.floor((footer-grid-20-2*gap)/3)
  local function navigate(item)
    if item[1]=="wardrobe" then
      ctx.state.localSandboxTab="outfits"
    elseif item[1]=="appearance" and item[3]=="local_sandbox" then
      ctx.state.localSandboxTab="emotes"
    elseif item[1]=="capture" then
      ctx.state.reflectionStudioTab="poser"
    elseif item[1]=="light" and item[3]=="reflection_studio" then
      ctx.state.reflectionStudioTab="lights"
    end
    ctx.navigatePage(item[3])
  end
  local labels = {}
  for i,item in ipairs(cards) do
    local bx = x+(i-1)%2*(cw+gap)
    local by = grid+math.floor((i-1)/2)*(ch+gap)
    local mid = by+math.floor(ch/2)
    box(root,bx,by,cw,ch,ink("border"))
    button(root,bx+1,by+1,cw-2,ch-2,"",function()navigate(item)end,{background=ink("card")})
    box(root,bx+18,mid-19,38,38,ink("accent",.10))
    ctx.icon(root,item[1],bx+29,mid-8,gold)
    text(root,bx+72,mid-24,cw-112,24,item[2],17,fg)
    labels[i]=text(root,bx+72,mid+3,cw-112,22,item[4],13,muted)
    text(root,bx+cw-36,mid-16,20,32,"›",22,muted,ctx.center)
  end
  ctx.state.liveUpdate=function()
    for i,item in ipairs(snapshot(ctx)) do
      if labels[i] and cards[i][4]~=item[4] then
        labels[i].text=item[4]
        cards[i][4]=item[4]
      end
    end
  end
  box(root,x,footer,w,1,ink("border"))
  text(root,x,footer+10,w,28,"F1   Menu       ·       F4   Reload       ·       F6   Poser",13,muted,ctx.center)
end
return M
