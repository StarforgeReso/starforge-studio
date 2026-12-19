local unloadHooks = {}
local function addUnloadHook(fun)
  table.insert(unloadHooks, fun)
end
local function callUnloadHooks()
  -- call hooks in reverse order
  for i = #unloadHooks, 1, -1 do
    local hook = unloadHooks[i]
    hook()
  end
  unloadHooks = {}
end

if GetGlobal('CurUnloadHook') ~= nil and CurUnloadHook ~= false then
  CurUnloadHook()
end
DeclareGlobal('CurUnloadHook', callUnloadHooks)


return {
  AddUnloadHook = addUnloadHook,
  CallUnloadHooks = callUnloadHooks,
}