vim.opt.runtimepath:prepend(vim.uv.cwd())
local basis = require("basis.nvim")
local function wait_for(predicate)
    assert(vim.wait(5000, predicate, 10), "Timed out waiting for LSP")
end

local current = vim.api.nvim_get_current_buf()
local original = vim.api.nvim_create_buf(true, false)
local renamed = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(current, vim.fs.joinpath(vim.uv.cwd(), "test-one.c"))
vim.api.nvim_buf_set_name(original, vim.fs.joinpath(vim.uv.cwd(), "test-two.c"))
vim.api.nvim_buf_set_name(renamed, vim.fs.joinpath(vim.uv.cwd(), "test-three.c"))
local cmd = { vim.v.progpath, "--headless", "-u", "NONE", "-i", "NONE", "-n", "-l", "tests/lsp_fixture.lua" }
local id = assert(vim.lsp.start({ name = "basis-test", cmd = cmd, root_dir = vim.uv.cwd() }))
wait_for(function()
    local client = vim.lsp.get_client_by_id(id)
    return client and client.initialized
end)
assert(vim.lsp.buf_attach_client(original, id))
assert(vim.lsp.buf_attach_client(renamed, id))
local first_result, second_result
local client = assert(vim.lsp.get_client_by_id(id))
basis.restart_lsp_client(client, function(new_id, issue)
    assert(not issue, issue)
    first_result = new_id
end)
basis.restart_lsp_client(client, function(new_id, issue)
    assert(not issue, issue)
    second_result = new_id
end)
vim.api.nvim_buf_set_name(renamed, vim.fs.joinpath(vim.uv.cwd(), "test-renamed.c"))
wait_for(function()
    return first_result and second_result
end)
assert(first_result == second_result and first_result ~= id)
wait_for(function()
    local replacement = vim.lsp.get_client_by_id(first_result)
    return replacement and replacement.initialized
end)
assert(vim.lsp.buf_is_attached(current, first_result))
assert(vim.lsp.buf_is_attached(original, first_result))
assert(not vim.lsp.buf_is_attached(renamed, first_result))
local absent
basis.restart_lsp_client(client, function(new_id, issue)
    absent = not new_id and issue
end)
wait_for(function()
    return absent ~= nil
end)
assert(type(absent) == "string")

local replacement = assert(vim.lsp.get_client_by_id(first_result))
replacement.config.cmd = { vim.fs.joinpath(vim.uv.cwd(), "missing-executable") }
local failure
basis.restart_lsp_client(replacement, function(new_id, issue)
    failure = not new_id and issue
end)
wait_for(function()
    return failure ~= nil
end)
assert(type(failure) == "string")
print("PASS real LSP restart, buffer identity and startup failure")
