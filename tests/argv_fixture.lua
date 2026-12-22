local arguments = {}
for index, value in ipairs(arg) do
    arguments[index] = value
end
io.stdout:write(vim.json.encode(arguments))
io.stdout:flush()
