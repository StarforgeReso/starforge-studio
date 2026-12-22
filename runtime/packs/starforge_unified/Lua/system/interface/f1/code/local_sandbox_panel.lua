-- All outfit, loadout, and emote changes go through the client-side wardrobe module.
local M = {}
local cjson = require("cjson")
local tabs={{"outfits","Outfits"},{"dyes","Dye Presets"},{"loadouts","Loadouts"},{"emotes","Emotes"}}
local filters={{0,"All"},{2,"Actions"},{1,"Emotes"},{5,"Dances"},{3,"Duo"},{4,"Faces"}}

local loadoutCache = nil
local function loadoutPath()
  local ok, paths = pcall(require, "ext.utils.paths")
  if ok and type(paths) == "table" and type(paths.Runtime) == "function" then
    return paths.Runtime("wardrobe_loadout_slots.json")
  end
  return "wardrobe_loadout_slots.json"
end
local function loadLoadouts()
  if loadoutCache then return loadoutCache end
  loadoutCache = {}
  pcall(function()
    local f = io.open(loadoutPath(), "rb")
    if not f then return end
    local raw = f:read("*a"); f:close()
    local ok, dec = pcall(cjson.decode, raw)
    if ok and type(dec) == "table" then loadoutCache = dec end
  end)
  return loadoutCache
end
local function saveLoadouts()
  pcall(function()
    local f = io.open(loadoutPath(), "wb")
    if f then f:write(cjson.encode(loadLoadouts())); f:close() end
  end)
end
local function captureLoadoutSlot(slotKey, suitName)
  local ok, msg = pcall(function()
    local fdata = Z and Z.DataMgr and Z.DataMgr.Get("fashion_data")
    if not (fdata and type(fdata.GetWears) == "function") then error("Fashion data unavailable") end
    local wears = fdata:GetWears()
    local regions = {}
    if type(wears) == "table" then
      for region, fid in pairs(wears) do regions[tostring(region)] = fid end
    end
    loadLoadouts()[slotKey] = { label = suitName or slotKey, savedAt = os.time(), regions = regions }
    saveLoadouts()
    return "Saved " .. tostring(suitName or "current outfit") .. " -> " .. slotKey
  end)
  return ok, ok and msg or ("Save failed: " .. tostring(msg))
end
local function applyLoadoutSlot(slotKey, sandbox)
  local snap = loadLoadouts()[slotKey]
  if not snap then return false, slotKey .. " is empty" end
  local ok, err = pcall(function()
    local fvm = Z and Z.VMMgr and Z.VMMgr.GetVM("fashion")
    if fvm and type(fvm.SetFashionWear) == "function" then
      for regionStr, fid in pairs(snap.regions or {}) do
        pcall(fvm.SetFashionWear, tonumber(regionStr), fid)
      end
    end
    if sandbox and type(sandbox.ApplyDefaultDyeForOutfit) == "function" then
      pcall(sandbox.ApplyDefaultDyeForOutfit, nil, false)
    end
  end)
  return ok, ok and ("Equipped " .. tostring(snap.label or slotKey)) or ("Equip failed: " .. tostring(err))
end

local function swatches(ctx,x,y,dye)
  -- Both arrays begin with an unused element. Preserve slot positions,
  -- including missing colors, instead of shifting the two attachment dyes.
  local function component(v) return math.max(0,math.min(1,tonumber(v) or 0)) end
  for slot=1,10 do
    local colors=dye and (slot<=8 and dye.base or slot>8 and dye.attach)
    local color=colors and colors[slot<=8 and slot+1 or slot-7]
    local left=x+(slot-1)*19+(slot>8 and 5 or 0)
    ctx.box(ctx.root,left,y,16,16,ctx.ink("focus"))
    local value=type(color)=="table" and ctx.colour(component(color[1]),component(color[2]),component(color[3]),1)
      or ctx.ink("well")
    ctx.box(ctx.root,left+1,y+1,14,14,value)
  end
end

function M.Render(ctx)
  local root,x,top,w=ctx.root,ctx.contentX,ctx.contentTop,ctx.width
  local state,redraw,show=ctx.state,ctx.render,ctx.show
  local ink,box=ctx.ink,ctx.box
  local right,bottom=x+w,ctx.contentBottom
  local function label(px,py,pw,ph,value,size,tone)
    return ctx.text(root,px,py,pw,ph,value,size or 13,ink(tone or "text"),ctx.left)
  end
  local function button(px,py,pw,value,callback,options)
    ctx.button(root,px,py,pw,32,value,callback,options)
  end
  local function run(fn,...)
    local ok,msg=fn(...)
    if msg then show(msg) end
    redraw()
    return ok
  end
  local function open(fn,...)
    local ok,msg=fn(...)
    if msg then show(msg) end
    if ok then ctx.closeMenu() end
  end
  label(x,top,132,32,"Wardrobe",21)
  if not require("ext.activation.selection").IsEffective("ext.misc.local_wardrobe_emotes") then
    label(x,top+50,w,32,"Enable Wardrobe and emotes in Gameplay to get started.",14,"secondary")
    button(x,top+98,182,"Open Gameplay",function()
      state.globalSuiteTab="qol"
      ctx.navigatePage("global_suite")
    end,{selected=true})
    return
  end
  local sandbox=require("ext.misc.local_wardrobe_emotes")
  local st=sandbox.GetStatus()
  local suit=sandbox.GetCurrentSuitInfo()
  label(x+144,top,w-324,32,suit and ("Wearing  ·  "..suit.name) or "No outfit selected",14,suit and "active" or "secondary")
  button(right-170,top,170,st.keepOutfit and "Keep on travel   On" or "Keep on travel   Off",function()
    sandbox.SetKeepOutfit(not sandbox.GetKeepOutfit())
    redraw()
  end,{size=12,textColor=st.keepOutfit and ink("active") or ink("secondary")})

  -- A dye change from the native editor can arrive after F1 opens.
  -- Keep the custom preset name input alive while it is being edited.
  if not state.localSandboxTab or state.localSandboxTab=="outfits" then
    local function signature(item)
      if not item then return "" end
      local fields={tostring(item.fashionId),item.name}
      for _,colors in ipairs({item.base or {},item.attach or {}}) do
        for i=2,#colors do fields[#fields+1]=table.concat(colors[i],",") end
      end
      return table.concat(fields,"|")
    end
    local initial=signature(suit)
    state.liveUpdate=function()
      if signature(sandbox.GetCurrentSuitInfo())~=initial then redraw() end
    end
  end

  local nameInput
  local function save()
    local name=nameInput and nameInput.text or (state.localSandboxTab=="dyes" and state.dyePresetNameInput)
    local ok,msg=sandbox.SaveDyePreset(name or "",nil)
    if ok then state.dyePresetNameInput="";state.dyePage=1 end
    show(msg)
    redraw()
  end
  local function saveDefault()
    local name=nameInput and nameInput.text or (state.localSandboxTab=="dyes" and state.dyePresetNameInput)
    local ok,msg=sandbox.SaveCurrentAsDefaultDye(name or "",nil)
    if ok then state.dyePresetNameInput="";state.dyePage=1 end
    show(msg)
    redraw()
  end
  local step=math.floor((w+8)/4)
  local bar=top+48
  button(x,bar,step-8,"Open Wardrobe",function()open(sandbox.OpenLocalWardrobe)end,{selected=true})
  button(x+step,bar,step-8,"Face Editor",function()open(sandbox.OpenLocalFaceEditor)end)
  button(x+step*2,bar,step-8,"Save as Default",saveDefault,{disabled=not suit})
  button(x+step*3,bar,w-step*3,"Restore Default",function()run(sandbox.RestoreRealOutfit)end,
    {textColor=ink("danger")})

  state.localSandboxTab=state.localSandboxTab or "outfits"
  local current=state.localSandboxTab
  local tabY=bar+54
  local tw=math.floor((w+4)/#tabs)
  for i,tab in ipairs(tabs) do
    local active=tab[1]==current
    local left=x+(i-1)*tw
    local width=i==#tabs and right-left or tw-4
    button(left,tabY,width,tab[2],function()
      state.localSandboxTab=tab[1]
      redraw()
    end,{size=13,background=active and ink("accent",.12) or ink("panel"),
      textColor=active and ink("accent") or ink("secondary")})
    if active then box(root,left,tabY+32,width,2,ink("accent")) end
  end
  local body=tabY+50
  local function paginate(key,count,capacity,caption)
    local pages=math.max(1,math.ceil(count/capacity))
    local page=math.max(1,math.min(state[key] or 1,pages))
    state[key]=page
    local first=(page-1)*capacity+1
    local last=math.min(count,first+capacity-1)
    local foot=bottom-32
    label(x,foot,w-244,32,caption,12,"secondary")
    if pages>1 then
      button(right-228,foot,74,"Prev",function()state[key]=page-1;redraw()end,{disabled=page==1})
      ctx.text(root,right-152,foot,76,32,page.." / "..pages,12,ink("secondary"),ctx.center)
      button(right-74,foot,74,"Next",function()state[key]=page+1;redraw()end,{disabled=page==pages})
    end
    return first,last
  end

  if current=="outfits" then
    local items=sandbox.GetCustomOutfits(false)
    label(x,body,w-124,32,("Custom outfits   ·   %d"):format(#items),15)
    button(right-104,body,104,"Refresh",function()
      sandbox.GetCustomOutfits(true)
      redraw()
    end)
    local grid=body+44
    local stride=60
    local capacity=math.max(1,math.floor((bottom-40-grid+6)/stride))
    local first,last=paginate("outfitPage",#items,capacity,"8 base colors   ·   2 attachment colors")
    if #items==0 then
      box(root,x,grid,w,92,ink("border"))
      box(root,x+1,grid+1,w-2,90,ink("card"))
      box(root,x+1,grid+1,3,90,ink("accent"))
      label(x+16,grid+12,w-240,24,"No custom outfit packs installed",15)
      label(x+16,grid+40,w-240,36,"Your Wardrobe is 100% stock. Download the opt-in Supabase Custom Outfits Pack in Plugins -> Download & Packs.",12,"secondary")
      button(right-214,grid+28,200,"Get Outfits Pack ›",function()
        state.pluginsMode="store"
        state.storeTab="packs"
        state.pluginWorkspaceOpen=false
        ctx.navigatePage("plugins_hub")
      end,{selected=true,size=12})
      return
    end
    for i=first,last do
      local item=items[i]
      local fid=item.fashionId
      local worn=suit and suit.fashionId==fid
      local info=sandbox.GetDyePresetsForOutfit(fid)
      local dye=worn and suit or nil
      if not worn and info.defaultPreset then
        for _,preset in ipairs(info.presets) do
          if preset.name==info.defaultPreset then dye=preset;break end
        end
      end
      local by=grid+(i-first)*stride
      box(root,x,by,w,54,worn and ink("active",.10) or ink("card"))
      if worn then box(root,x,by,3,54,ink("active")) end
      label(x+16,by+4,w-406,24,item.name,15)
      local note=worn and "Worn" or info.defaultPreset or info.hasLastDye and "Last used" or "Default"
      label(x+16,by+31,w-406,18,("%s   ·   %d preset%s   ·   #%d"):format(note,#info.presets,#info.presets==1 and "" or "s",fid),12,worn and "active" or "secondary")
      swatches(ctx,right-376,by+19,dye)
      button(right-162,by+11,78,worn and "Worn" or "Equip",function()
        run(sandbox.EquipCustomOutfit,fid,nil)
      end,{background=ink("border"),textColor=worn and ink("active") or ink("text")})
      button(right-76,by+11,62,"Dye",function()open(sandbox.OpenDyeEditorForOutfit,fid)end,
        {background=ink("border")})
    end
    return
  end

  if current=="loadouts" then
    label(x,body,w,22,"Outfit Loadout Slots (replaces standalone Wardrobe Loadout plugin)",14)
    local slotsData = loadLoadouts()
    local rowY = body + 34
    for idx = 1, 4 do
      local key = "Slot " .. tostring(idx)
      local snap = slotsData[key]
      box(root, x, rowY, w, 54, ink("card"))
      if snap then box(root, x, rowY, 3, 54, ink("active")) end
      label(x + 16, rowY + 6, w - 280, 22, key .. (snap and ("  ·  " .. tostring(snap.label or "Saved")) or "  ·  Empty"), 14)
      label(x + 16, rowY + 30, w - 280, 18, snap and "Auto-applies saved default dyes on equip" or "Wear any outfit and click Save to store it here", 12, "secondary")
      button(right - 252, rowY + 11, 78, "Save", function()
        local _, msg = captureLoadoutSlot(key, suit and suit.name or key)
        show(msg); redraw()
      end, { background = ink("border") })
      button(right - 166, rowY + 11, 82, "Equip", function()
        local _, msg = applyLoadoutSlot(key, sandbox)
        show(msg); redraw()
      end, { disabled = not snap, selected = snap ~= nil })
      button(right - 76, rowY + 11, 64, "Clear", function()
        slotsData[key] = nil; saveLoadouts(); show("Cleared " .. key); redraw()
      end, { disabled = not snap, textColor = ink("danger") })
      rowY = rowY + 62
    end
    return
  end

  if current=="dyes" then
    swatches(ctx,x,body+8,suit)
    button(right-250,body,114,"Dye Wheel",function()open(sandbox.OpenLocalWardrobe)end)
    button(right-128,body,128,"Reset Colors",function()run(sandbox.ResetOutfitToDefaultColors,nil)end,
      {disabled=not suit,textColor=ink("danger")})
    nameInput=ctx.input(root,x,body+42,w-316,32,state.dyePresetNameInput or "","Preset name (optional)",function(value)
      state.dyePresetNameInput=tostring(value or "")
    end)
    button(right-308,body+42,148,"Save Preset",save,{disabled=not suit})
    button(right-152,body+42,152,"Save as Default",saveDefault,{disabled=not suit,selected=true})
    local all=state.dyeShowAllOutfits==true
    local list={}
    if all then
      list=sandbox.GetAllDyePresets()
    elseif suit then
      local info=sandbox.GetDyePresetsForOutfit(suit.fashionId)
      for _,p in ipairs(info.presets) do
        list[#list+1]={fashionId=suit.fashionId,presetName=p.name,base=p.base,attach=p.attach,
          isDefault=info.defaultPreset==p.name}
      end
    end
    label(x,body+88,w-250,32,"Saved presets   ·   "..#list,15)
    for i,title in ipairs({"This Outfit","All Outfits"}) do
      button(right-232+(i-1)*120,body+88,112,title,function()
        state.dyeShowAllOutfits,state.dyePage=i==2,1
        redraw()
      end,{size=12,selected=all==(i==2)})
    end
    local grid=body+130
    local capacity=math.max(1,math.floor((bottom-40-grid+6)/60))
    local first,last=paginate("dyePage",#list,capacity,"A default preset is applied when you equip its outfit.")
    if #list==0 then label(x,grid,w,44,"No saved dyes for this selection.",14,"secondary") end
    for i=first,last do
      local p=list[i]
      local by=grid+(i-first)*60
      box(root,x,by,w,54,ink("card"))
      local title=(p.isDefault and "Default  ·  " or "")..p.presetName..(all and "  /  "..p.outfitName or "")
      label(x+14,by+4,w-286,22,title,13,p.isDefault and "accent" or "text")
      swatches(ctx,x+14,by+30,p)
      local function apply(fn) return function()run(fn,p.fashionId,p.presetName)end end
      button(right-260,by+11,74,"Apply",apply(sandbox.ApplyDyePreset))
      button(right-178,by+11,86,p.isDefault and "Unset" or "Default",apply(sandbox.SetDefaultDyePreset),{selected=p.isDefault})
      button(right-84,by+11,74,"Delete",apply(sandbox.DeleteDyePreset),{textColor=ink("danger")})
    end
    return
  end

  state.localEmoteSearch=state.localEmoteSearch or ""
  state.localEmoteType=state.localEmoteType or 0
  state.localEmoteSearchInput=ctx.input(root,x,body,w-306,32,state.localEmoteSearch,"Search name or ID",function(value)
    value=tostring(value or "")
    if value~=state.localEmoteSearch then state.localEmoteSearch,state.localEmotePage=value,1;redraw() end
  end)
  button(right-296,body,166,st.unlockActionMenu and "Emote wheel   On" or "Emote wheel   Off",function()
    sandbox.SetUnlockActionMenu(not sandbox.GetUnlockActionMenu())
    redraw()
  end,{selected=st.unlockActionMenu})
  button(right-122,body,122,"Stop Emote",function()run(sandbox.StopLocalEmote)end,{textColor=ink("danger")})
  local fw=math.floor((w+6)/#filters)
  for i,f in ipairs(filters) do
    button(x+(i-1)*fw,body+42,fw-6,f[2],function()
      state.localEmoteType,state.localEmotePage=f[1],1
      redraw()
    end,{size=12,selected=f[1]==state.localEmoteType})
  end
  local q=state.localEmoteSearch:lower():match("^%s*(.-)%s*$")
  local catalog=sandbox.GetEmoteCatalog(false) or {}
  local list={}
  for _,item in ipairs(catalog) do
    local search=item.search or (item.name.." "..item.id):lower()
    if (state.localEmoteType==0 or state.localEmoteType==item.type) and search:find(q,1,true) then
      list[#list+1]=item
    end
  end
  local grid=body+88
  local capacity=2*math.max(1,math.floor((bottom-40-grid+6)/48))
  local caption=#list.." matches"..(st.lastEmoteName and "   ·   Last played   "..st.lastEmoteName or "")
  local first,last=paginate("localEmotePage",#list,capacity,caption)
  local cw=math.floor((w-10)/2)
  if #list==0 then label(x,grid,w,44,#catalog==0 and "Enter the world and reopen F1." or "No matching emotes.",14,"secondary") end
  for i=first,last do
    local item=list[i]
    local bx,by=x+(i-first)%2*(cw+10),grid+math.floor((i-first)/2)*48
    box(root,bx,by,cw,42,ink("card"))
    label(bx+12,by,cw-86,42,item.name.."   ·   #"..item.id.."   "..item.typeLabel,13)
    button(bx+cw-68,by+5,62,"Play",function()run(sandbox.PlayLocalEmote,item.id)end,
      {selected=st.lastEmoteId==item.id})
  end
end
return M
