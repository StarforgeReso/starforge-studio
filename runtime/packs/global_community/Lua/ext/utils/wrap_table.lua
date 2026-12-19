local unpack = unpack or table.unpack
local function createWrapperTable(orig_table)
  local wrap = setmetatable({}, {
    __index = function(table, key)
      local orig = orig_table[key]
      return function(...)
        local arg = {...}
        if arg[1] == table then
          arg[1] = orig_table
        end
        return orig(unpack(arg))
      end
    end
  })
  return wrap
end

return {
    CreateWrapperTable = createWrapperTable
}