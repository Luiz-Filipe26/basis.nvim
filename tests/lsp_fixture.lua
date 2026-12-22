local function write(message)
    local json = vim.json.encode(message)
    io.write(("Content-Length: %d\r\n\r\n%s"):format(#json, json))
    io.flush()
end

while true do
    local header = io.read("*l")
    if not header then
        break
    end
    local length = tonumber(header:match("^Content%-Length: (%d+)"))
    if length then
        repeat
            header = io.read("*l")
        until not header or header == "" or header == "\r"
        local payload = io.read(length)
        if not payload then
            break
        end
        local message = vim.json.decode(payload)
        if message.method == "exit" then
            break
        end
        if message.id then
            local result = vim.NIL
            if message.method == "initialize" then
                result = { capabilities = { textDocumentSync = 1 } }
            end
            write({ jsonrpc = "2.0", id = message.id, result = result })
        end
    end
end
