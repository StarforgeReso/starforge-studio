local R = require 'ext.utils.reflection'
local F_GetMouseButton = tolua.getmethod(typeof('UnityEngine.Input'), 'GetMouseButton', typeof('System.Int32'))
local F_GetMouseButtonDown = tolua.getmethod(typeof('UnityEngine.Input'), 'GetMouseButtonDown', typeof('System.Int32'))
local F_get_mousePosition = tolua.getmethod(typeof('UnityEngine.Input'), 'get_mousePosition')

local function getMouseButton(button)
  return F_GetMouseButton:Call(button)
end

local function getMouseButtonDown(button)
  return F_GetMouseButtonDown:Call(button)
end

local function getMousePosition()
  return F_get_mousePosition:Call()
end

local EventSystem_get_current = tolua.getmethod(typeof('UnityEngine.EventSystems.EventSystem'), 'get_current')
--local EventSystem_IsPointerOverGameObject = tolua.getmethod(typeof('UnityEngine.EventSystems.EventSystem'), 'IsPointerOverGameObject', typeof('System.Int32'))
local EventSystem_get_currentInputModule = tolua.getmethod(typeof('UnityEngine.EventSystems.EventSystem'), 'get_currentInputModule')
local PlayerInputModule_GetLastPointerEventData = R.GetNonPublicMethod(typeof('UnityEngine.EventSystems.PointerInputModule'), 'GetLastPointerEventData')
local PointerEventData_hovered = tolua.getfield(typeof('UnityEngine.EventSystems.PointerEventData'), 'hovered')

local arrPointerId = tolua.toarray({0}, typeof(System.Object))
R.SetArrayInt(arrPointerId, 0, -1)
local function getHoveredObjects()
  local eventSystem = EventSystem_get_current:Call()
  local inputModule = EventSystem_get_currentInputModule:Call(eventSystem)
  local data = PlayerInputModule_GetLastPointerEventData:Invoke(inputModule, arrPointerId)
  local hovered = PointerEventData_hovered:Get(data)
  return hovered
end

return {
  GetMouseButton = getMouseButton,
  GetMouseButtonDown = getMouseButtonDown,
  GetMousePosition = getMousePosition,
  GetHoveredObjects = getHoveredObjects
}