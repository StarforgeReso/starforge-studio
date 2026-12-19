-- Custom emote slots.
--
-- Turns the game's own "combination action" (saved emote combo) system into
-- addressable slots: hold the modifier and press a digit to play the combo
-- bound to that slot. Emote packs (e.g. shared .bpsrdance packs) can ship a
-- config override binding their clips' combination group to a slot, so every
-- player running the same pack sees the same custom emote choreography.
--
-- Because each step of a combination action is a normal action id, the slot
-- itself is synchronized for everyone; only the animation CONTENT needs the
-- matching pack installed on the other player's client.
local keyboard = require("ext.utils.keyboard")
local KeyCode = keyboard.KeyCode
local config = require("ext.utils.config")("custom_emote_slots")
local unload = require("ext.utils.unload")

local CustomEmoteSlots = {}
local CustomEmoteSlots_mt = { __index = CustomEmoteSlots }

local CANCEL_SOURCE = 1

function CustomEmoteSlots.New()
  return setmetatable({ slots = {} }, CustomEmoteSlots_mt)
end

local function actionVM()
  local vm = nil
  pcall(function()
    vm = Z.VMMgr.GetVM("action")
  end)
  return vm
end

local function actionHandbookVM()
  local vm = nil
  pcall(function()
    vm = Z.VMMgr.GetVM("action_handbook")
  end)
  return vm
end

local function log(msg)
  pcall(function()
    logError("[custom_emote_slots] " .. tostring(msg))
  end)
end

function CustomEmoteSlots:Resolve(groupId)
  local vm = actionVM()
  if not vm then
    return nil
  end
  local fn = vm.PlayCombinationAction
  if type(fn) == "function" then
    return function()
      return vm:PlayCombinationAction(groupId, CANCEL_SOURCE)
    end
  end
  -- Slot may hold a plain emote/action id instead of a combination group.
  if type(vm.PlayAction) == "function" then
    return function()
      return vm:PlayAction(groupId, CANCEL_SOURCE)
    end
  end
  -- Fall back to tolua method lookup (VM methods can be non-Lua surface).
  local ok, wrapped = pcall(function()
    return tolua.getmethod(vm:GetType(), "PlayCombinationAction", typeof("System.Int32"))
  end)
  if ok and wrapped then
    return function()
      return wrapped:Call(vm, groupId)
    end
  end
  return nil
end

function CustomEmoteSlots:Play(groupId, label)
  local play = self:Resolve(groupId)
  if not play then
    log("PlayCombinationAction not available (game build mismatch?)")
    return false
  end
  local ok, err = pcall(play)
  if not ok then
    log(("play failed for %s: %s"):format(tostring(label or groupId), tostring(err)))
  end
  return ok
end

function CustomEmoteSlots:Update()
  if not config.enabled then
    return
  end
  if config.modifierKey == nil or not keyboard.GetKey(config.modifierKey) then
    return
  end
  if config.listKey and keyboard.GetKeyDown(config.listKey) then
    self:List()
  end
  for key, groupId in pairs(self.slots) do
    if keyboard.GetKeyDown(key) then
      self:Play(groupId, key)
    end
  end
end

-- Dump the player's combination actions (id + label) to the log so slots can
-- be bound. F10 by default.
function CustomEmoteSlots:List()
  local vm = actionHandbookVM()
  if not vm then
    log("action_handbook VM not available")
    return
  end
  local data = nil
  for _, args in ipairs({ { vm }, { vm, 1 }, { vm, false }, { vm, 0 } }) do
    local ok, res = pcall(function()
      return vm:GetCombinationActionShowData(table.unpack(args))
    end)
    if ok and res ~= nil then
      data = res
      break
    end
  end
  if not data then
    log("GetCombinationActionShowData unavailable (enable discover and check API dump)")
    return
  end
  local count = 0
  pcall(function()
    for i = 0, data.Count - 1 do
      local item = data[i]
      local id = item.actionGroupId or item.Id or item.id
      local label = item.actionGroupName or item.Name or item.name
      log(("combo %s = %s"):format(tostring(id), tostring(label)))
      count = count + 1
    end
  end)
  log(("listed %d combination action(s)"):format(count))
end

function CustomEmoteSlots:Start()
  self.slots = config.slots or {}
  if not self.timerHandle then
    self.timerHandle = UpdateBeat:CreateListener(self.Update, self)
  end
  UpdateBeat:AddListener(self.timerHandle)
  if config.discover then
    self:DumpApi()
  end
end

function CustomEmoteSlots:Stop()
  if self.timerHandle then
    UpdateBeat:RemoveListener(self.timerHandle)
  end
end

-- Diagnostic: list the action / action_handbook VM surface so bindings can be
-- verified without source access. Enable `discover = true` in the config.
function CustomEmoteSlots:DumpApi()
  local R = require("ext.utils.reflection")
  for _, name in ipairs({ "action", "action_handbook" }) do
    local ok, vm = pcall(function()
      return Z.VMMgr.GetVM(name)
    end)
    if ok and vm then
      local ok2, methods = pcall(function()
        return R.Type.GetMethods_pub:Call(vm:GetType(), R.BFNonPublicInstance)
      end)
      if ok2 and methods then
        for i = 0, methods.Length - 1 do
          local mname = pcall(R.MethodBase.get_Name.Call, R.MethodBase.get_Name, methods[i])
          if mname and tostring(mname):lower():find("combination") then
            log(("%s VM: %s"):format(name, tostring(mname)))
          end
        end
      end
    end
  end
end

local instance = CustomEmoteSlots.New()

-- Other modules in this pack self-start at require time; match that pattern.
instance:Start()
unload.AddUnloadHook(function()
  instance:Stop()
end)

return instance
