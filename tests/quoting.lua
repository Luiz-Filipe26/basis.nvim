vim.opt.runtimepath:prepend(vim.uv.cwd())
local core = require("basis.core")
local filesystem = require("basis.filesystem")
local windows = vim.fn.has("win32") == 1
local root = assert(vim.uv.fs_mkdtemp(vim.fn.tempname() .. "-XXXXXX"))
local ok, issue = xpcall(function()
    local arguments = {
        "",
        "plain",
        "two words",
        "single'quote",
        'double"quote',
        "with & | < > ( ) ^",
        "expansion %PATH% !PATH!",
        [[end\]],
        [[two\end\]],
        [[quote\" followed by space & more]],
        'tab\twith"quote',
        "tab\twithout quote",
    }
    if not windows then
        arguments[#arguments + 1] = "line one\nline two"
    end
    local quote = windows and core.quote_batch_argument or core.quote_posix_shell_argument
    local command = {
        vim.v.progpath,
        "--headless",
        "-u",
        "NONE",
        "-i",
        "NONE",
        "-n",
        "-l",
        vim.fn.fnamemodify("tests/argv_fixture.lua", ":p"),
    }
    vim.list_extend(command, arguments)
    command = table.concat(
        vim.tbl_map(function(argument)
            return assert(quote(argument))
        end, command),
        " "
    )
    local function check(script)
        local invocation = windows and { "cmd.exe", "/d", "/c", script } or { "/bin/sh", script }
        local result = vim.system(invocation, { cwd = root, text = true }):wait(10000)
        assert(result.code == 0, vim.inspect(result))
        local actual = vim.json.decode(result.stdout)
        assert(vim.deep_equal(actual, arguments), vim.inspect({ expected = arguments, actual = actual }))
    end
    if windows then
        for _, script in ipairs({ "quote.cmd", "quote.bat" }) do
            local content = table.concat({ "@echo off", "setlocal DisableDelayedExpansion", command, "" }, "\r\n")
            assert(filesystem.create_file_exclusively(vim.fs.joinpath(root, script), content))
            check(script)
        end
    else
        assert(filesystem.create_file_exclusively(vim.fs.joinpath(root, "quote.sh"), "#!/bin/sh\nexec " .. command .. "\n"))
        check("quote.sh")
    end
end, debug.traceback)
assert(vim.fn.delete(root, "rf") == 0)
assert(ok, issue)
print(windows and "PASS cmd/bat argument round trips" or "PASS POSIX shell argument round trips")
