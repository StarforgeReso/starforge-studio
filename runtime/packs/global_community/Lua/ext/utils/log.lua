return function(filename)
  return function(...)
    local format_args = { ... }
    format_args[1] = tostring(format_args[1])
    local f = assert(io.open(filename, "a"))
    local time = os.date("%Y-%m-%d %H:%M:%S")
    f:write(string.format("%s %s\n", time, string.format(table.unpack(format_args))))
    f:close()
  end
end
