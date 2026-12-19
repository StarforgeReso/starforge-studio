-- The name and the on/off switch have separate hit rectangles. Selections
-- follow plugin IDs, even when a filter or reload changes the visible page.
local M = {}
local function badge(plugin)
  if not plugin.enabled then return "OFF","secondary" end
  if not plugin.active or plugin.lastError then return "ERR","danger" end
  return "ON","active"
end

function M.Render(ctx)
  local root,x,top,w = ctx.root,ctx.contentX,ctx.contentTop,ctx.width
  local state,redraw = ctx.state,ctx.render
  local ink,box = ctx.ink,ctx.box
  local host = require("ext.plugins.host")
  local installed = host.List()
  local filter = state.pluginsFilter or "All"
  local active,filtered = 0,{}
  for _,p in ipairs(installed) do
    if p.active then active=active+1 end
    if filter=="All" or (filter=="Active" and p.active) or (filter=="Disabled" and not p.enabled) then
      filtered[#filtered+1]=p
    end
  end

  local function label(x,y,w,h,value,size,role,align)
    return ctx.text(root,x,y,w,h,value,size or 13,ink(role or "text"),align or ctx.left)
  end
  local function button(x,y,w,title,callback,options)
    ctx.button(root,x,y,w,32,title,callback,options)
  end
  local function reset()
    state.pluginKeyCapture,state.pluginsNotice,state.bindingAction=nil,nil,nil
    state.pluginsActionPage=1
  end
  local function result(ok,message)
    state.pluginKeyCapture,state.bindingAction=nil,nil
    state.pluginsNotice={ok=ok,message=message or (ok and "Done" or "Action failed")}
    redraw()
  end
  local function toggle(p)
    reset()
    state.selectedPluginId=p.id
    local enable=not p.enabled
    local ok,why=host.SetEnabled(p.id,enable)
    result(ok,why or (p.name..(enable and " enabled" or " disabled")))
  end

  label(x,top,w-396,26,"Plugins",21)
  label(x,top+28,w-396,20,("%d active  ·  %d installed"):format(active,#installed),13,"secondary")
  local offset=x+w-390
  for i,name in ipairs({"All","Active","Disabled"}) do
    button(offset,top+8,i==1 and 48 or 74,name,function()
      reset()
      state.pluginsPage,state.pluginsFilter=nil,name
      redraw()
    end,{selected=filter==name,size=12})
    offset=offset+(i==1 and 54 or 80)
  end
  button(x+w-166,top+8,76,"Refresh",function()reset();redraw()end,{size=12})
  button(x+w-84,top+8,84,"Reload All",function()
    reset()
    local called,ok,why=pcall(function()host.Shutdown();return host.Init()end)
    if not called then result(false,ok) else result(ok,why or "Plugins reloaded") end
  end,{size=12})
  local issue=host.RegistryError()
  local body,bottom=top+64,ctx.contentBottom
  if issue or #filtered==0 then
    box(root,x,body,w,88,ink("card"))
    local msg=issue or (#installed==0 and "Sync plugins from Studio to get started."
      or "No "..filter:lower().." plugins. Choose All to see the full list.")
    label(x+18,body+12,w-36,64,msg,14,issue and "danger" or "secondary")
    return
  end

  local listW=math.floor((w-14)*.42)
  local dx,dw=x+listW+14,w-listW-14
  local footer=bottom-32
  local stride=48
  local capacity=math.max(1,math.floor((footer-body-6)/stride))
  local pages=math.ceil(#filtered/capacity)
  local selected
  for index,p in ipairs(filtered) do
    if p.id==state.selectedPluginId then selected=index;break end
  end
  local page=math.max(1,math.min(pages,state.pluginsPage or math.ceil((selected or 1)/capacity)))
  local first=(page-1)*capacity+1
  if not selected or selected<first or selected>=first+capacity then
    selected=first
    state.pluginsActionPage,state.pluginKeyCapture,state.bindingAction=1,nil,nil
  end
  local current=filtered[selected]
  state.selectedPluginId,state.pluginsPage=current.id,page

  local function pager(px,py,pw,n,total,change)
    if total<=1 then return end
    button(px,py,64,"Prev",function()change(n-1)end,{disabled=n<=1,size=12})
    label(px+68,py,pw-136,32,n.." / "..total,12,"secondary",ctx.center)
    button(px+pw-64,py,64,"Next",function()change(n+1)end,{disabled=n>=total,size=12})
  end
  for i=first,math.min(#filtered,first+capacity-1) do
    local p=filtered[i]
    local by=body+(i-first)*stride
    local picked=p.id==current.id
    local tag,tone=badge(p)
    local rowColor=picked and ink("accent",.13) or ink("card")
    ctx.button(root,x,by,listW-78,42,"",function()
      reset()
      state.selectedPluginId=p.id
      redraw()
    end,{background=rowColor})
    box(root,x,by+6,3,30,ink(tone))
    label(x+8,by,36,42,tag,11,tone,ctx.center)
    label(x+50,by,listW-134,42,p.name,14,picked and "accent" or "text")
    button(x+listW-72,by+5,72,p.enabled and "Turn off" or "Turn on",function()toggle(p)end,
      {size=12,textColor=p.enabled and ink("text") or ink("active")})
  end
  pager(x,footer,listW,page,pages,function(n)
    reset()
    state.pluginsPage=n
    redraw()
  end)

  box(root,dx,body,dw,bottom-body,ink("border"))
  box(root,dx+1,body+1,dw-2,bottom-body-2,ink("card"))
  dx,dw=dx+16,dw-32
  local tag,tone=badge(current)
  label(dx,body+12,dw-62,26,current.name,18)
  label(dx,body+39,dw-62,18,"Version "..tostring(current.version or "—"),12,"secondary")
  box(root,dx+dw-50,body+16,50,24,ink(tone,.12))
  label(dx+dw-50,body+16,50,24,tag,12,tone,ctx.center)
  local half=math.floor((dw-8)/2)
  button(dx,body+68,half,current.enabled and "Disable" or "Enable",function()toggle(current)end,
    {selected=not current.enabled,background=current.enabled and ink("border") or nil})
  button(dx+half+8,body+68,dw-half-8,"Reload",function()
    reset()
    local ok,why=host.ReloadPlugin(current.id)
    result(ok,why or "Plugin reloaded")
  end,{disabled=not current.enabled,background=ink("border")})

  local detail,role=host.GetStatusText(current),"secondary"
  local initialError=current.lastError
  local notice=state.pluginsNotice
  if current.lastError or tag=="ERR" then role="danger"
  elseif host.ShortcutsError() then detail,role=host.ShortcutsError(),"danger" end
  if notice and (not notice.ok or tag~="ERR") then
    detail,role=tostring(notice.message),notice.ok and "text" or "danger"
  end
  if state.pluginKeyCapture then
    detail,role="Press A–Z or 0–9. Esc cancels. Backspace clears.","accent"
  end
  local readout=label(dx,body+106,dw,44,detail,12,role)
  state.liveUpdate=function()
    if initialError~=current.lastError then redraw();return end
    if not notice and not initialError and not state.pluginKeyCapture and not host.ShortcutsError() then
      local value=host.GetStatusText(current)
      if readout and value~=detail then readout.text=value;detail=value end
    end
  end
  box(root,dx,body+154,dw,1,ink("border"))
  local actions=current.actions or {}
  label(dx,body+162,dw,18,"ACTIONS",11,"secondary")
  if not current.active or #actions==0 then
    label(dx,body+186,dw,44,not current.enabled and "Enable this plugin to use its actions."
      or (tag=="ERR" and "Check Logs for the load error." or "This plugin has no actions."),13,"secondary")
    return
  end
  local count=math.ceil(#actions/8)
  local n=math.max(1,math.min(count,state.pluginsActionPage or 1))
  state.pluginsActionPage=n
  local start=(n-1)*8+1
  local bindable=false
  for i=start,math.min(start+7,#actions) do
    if actions[i].bindable then bindable=true end
  end
  for i=start,math.min(start+7,#actions) do
    local action=actions[i]
    local slot=i-start
    local col=bindable and 0 or slot%2
    local row=bindable and slot or math.floor(slot/2)
    local left=dx+col*(half+8)
    local by=body+188+row*(bindable and 37 or 42)
    local width=bindable and dw or half
    local bindW=math.min(118,math.floor(dw*.44))
    button(left,by,width-(action.bindable and bindW+6 or 0),action.label,function()
      result(host.RunAction(current.id,action.id))
    end,{size=13,background=ink("border"),align=bindable and ctx.left or ctx.center})
    if action.bindable then
      local binding=host.GetBinding(current.id,action.id)
      local capturing=state.pluginKeyCapture and state.bindingAction==action.id
      local title=capturing and "Listening…" or binding and ("Ctrl+Shift+"..binding) or "Bind"
      button(dx+dw-bindW,by,bindW,title,function()
        state.bindingAction=action.id
        state.pluginKeyCapture=function()
          local verb,key=host.CaptureBindingKey()
          if not verb then return false end
          state.pluginKeyCapture,state.bindingAction=nil,nil
          if verb=="cancel" then redraw() else result(host.SetBinding(current.id,action.id,key)) end
          return true
        end
        redraw()
      end,{size=12,selected=capturing,textColor=not capturing and ink("accent") or nil})
    end
  end
  pager(dx,bottom-42,dw,n,count,function(nextPage)
    reset()
    state.pluginsActionPage=nextPage
    redraw()
  end)
end
return M
