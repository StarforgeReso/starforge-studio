local unload = require("ext.utils.unload")

local function new(self, ...)
  local o = {}
  setmetatable(o, self)
  self.__index = self
  o:init(...)
  return o
end

local Wrapper = { new = new }

function Wrapper:init(wrapped_fn, wrapper_fn)
  self.wrapped_fn = wrapped_fn
  self.wrapper_fn = wrapper_fn
end

function Wrapper:__call(...)
  return self.wrapper_fn(self.wrapped_fn, ...)
end

local M = {}

function M.wrap(table, index, wrapper_fn)
  local wrapper = Wrapper:new(rawget(table, index), wrapper_fn)
  rawset(table, index, wrapper)
  return wrapper
end

function M.unwrap(table, index)
  local wrapper = rawget(table, index)
  if getmetatable(wrapper) ~= Wrapper then return end
  rawset(table, index, wrapper.wrapped_fn)
end

function M.hook(table, index, wrapper_fn)
  local wrapper = M.wrap(table, index, wrapper_fn)
  unload.AddUnloadHook(function() M.unwrap(table, index) end)
  return wrapper
end

return M
