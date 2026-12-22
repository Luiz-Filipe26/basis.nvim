vim.opt.runtimepath:prepend(vim.uv.cwd())
local basis = require("basis.nvim")
local uv = vim.uv

local function equal(actual, expected)
    assert(vim.deep_equal(actual, expected), vim.inspect({ actual = actual, expected = expected }))
end

local function expect_error(result, issue)
    assert(result == nil and type(issue) == "string" and #issue > 0, vim.inspect({ result, issue }))
    return issue
end

local function with_override(object, key, replacement, callback)
    local original = object[key]
    object[key] = replacement
    local ok, issue = xpcall(callback, debug.traceback)
    object[key] = original
    assert(ok, issue)
end

local function test_quickfix(root)
    local base = root .. "/with space [literal] {aside}"
    assert(uv.fs_mkdir(base, 448))
    local path = base .. "/main.c"
    assert(vim.fn.writefile({ "source" }, path) == 0)
    local canonical_path = assert(uv.fs_realpath(path))
    local cwd, before = uv.cwd(), vim.fn.getqflist({ id = 0 })
    local items = assert(basis.parse_quickfix_lines({ "main.c:3:4:message" }, base, "%f:%l:%c:%m"))
    equal(#items, 1)
    equal(items[1].lnum, 3)
    equal(items[1].col, 4)
    equal(items[1].text, "message")
    equal(uv.fs_realpath(vim.api.nvim_buf_get_name(items[1].bufnr)), canonical_path)
    equal(uv.cwd(), cwd)
    equal(vim.fn.getqflist({ id = 0 }), before)
    expect_error(basis.parse_quickfix_lines({}, "relative"))
    expect_error(basis.parse_quickfix_lines({}, base .. "\n"))
end

local function test_editor()
    local buffer = basis.create_display_buffer()
    local window =
        basis.open_window(buffer, true, assert(basis.fit_centered_float({ width = 20, height = 5 })), { wrap = false })
    assert(not vim.bo[buffer].buflisted and not vim.bo[buffer].modifiable and not vim.wo[window].wrap)
    assert(vim.bo[buffer].bufhidden == "wipe")
    basis.replace_buffer_lines(buffer, { "display" })
    expect_error(basis.replace_buffer_line(buffer, 1, "replacement"))
    expect_error(basis.replace_buffer_prefix(window, 1, 0, "replacement"))
    expect_error(basis.ensure_blank_line_below(buffer, 1))
    equal(basis.get_buffer_text(buffer), "display")
    basis.replace_buffer_lines(buffer, { "display", " " })
    equal(basis.ensure_blank_line_below(buffer, 1), 2)
    assert(not vim.bo[buffer].modifiable)
    expect_error(basis.replace_buffer_lines(buffer, { "invalid\nline" }))
    with_override(vim.api, "nvim_buf_set_lines", function()
        error("unexpected write failure")
    end, function()
        assert(not pcall(basis.replace_buffer_lines, buffer, { "failed" }))
        assert(not pcall(basis.initialize_editable_buffer, buffer, "failed"))
    end)
    assert(not vim.bo[buffer].modifiable)
    basis.initialize_editable_buffer(buffer, "aé\n漢 suffix")
    assert(vim.bo[buffer].modifiable and not vim.bo[buffer].modified)
    equal(basis.get_buffer_text(buffer), "aé\n漢 suffix")
    expect_error(basis.get_buffer_line(buffer, 0))
    expect_error(basis.get_buffer_prefix(buffer, 2, 100))
    equal(basis.get_buffer_prefix(buffer, 2, 3), "aé\n漢")
    assert(basis.replace_buffer_prefix(window, 2, 3, "β"))
    equal(basis.get_buffer_text(buffer), "β suffix")
    equal(basis.get_cursor_position(window), { window = window, row = 1, column = #"β" })
    equal(basis.get_cursor_line_prefix(window), "β")
    basis.close_undo_block(buffer)
    assert(basis.replace_buffer_line(buffer, 1, "edited"))
    vim.cmd("silent undo")
    equal(basis.get_buffer_text(buffer), "β suffix")
    vim.cmd("silent undo")
    equal(basis.get_buffer_text(buffer), "aé\n漢 suffix")
    equal(basis.ensure_blank_line_below(buffer, 2), 3)
    equal(basis.ensure_blank_line_below(buffer, 2), 3)
    assert(basis.render_selection(window, { "漢字", "x" }, 1))
    assert(vim.wo[window].cursorline)
    expect_error(basis.render_selection(window, { "x" }, 2))

    local namespace = basis.create_namespace("basis-tests")
    equal(namespace.id, basis.create_namespace("basis-tests").id)
    assert(basis.create_namespace().id ~= namespace.id)
    assert(namespace:highlight(buffer, { row = 1, start_column = 0, end_column = 3, hl_group = "Title" }))
    expect_error(
        namespace:highlight(
            buffer,
            { row = 1, start_column = 4, end_column = 3, hl_group = "Title", clear_buffer = true }
        )
    )
    assert(namespace:set_virtual_lines(buffer, { row = 1, above = true, lines = { { { "first", "Comment" } } } }))
    expect_error(namespace:set_virtual_lines(buffer, { row = 0, lines = {} }))
    equal(#vim.api.nvim_buf_get_extmarks(buffer, namespace.id, 0, -1, {}), 2)
    assert(basis.reveal_virtual_lines_above_first_line(window, 1))
    namespace:clear_buffer(buffer)
    equal(#vim.api.nvim_buf_get_extmarks(buffer, namespace.id, 0, -1, {}), 0)
    expect_error(basis.fit_centered_float({ width = 0, height = 1 }))
    local float_size = { width = 20, height = 4 }
    for _, anchor in ipairs({
        { window = window, row = 0, column = 0 },
        { window = window, row = 3, column = 0 },
        { window = window, row = 1, column = -1 },
        { window = window, row = 1, column = #"漢字" + 1 },
        { window = 0, row = 1, column = 0 },
    }) do
        expect_error(basis.fit_anchored_float(anchor, float_size))
    end
    assert(basis.get_window_text_width(window) > 0)
    equal(basis.format_key_for_display("<c-s>"), "Ctrl+S")
    equal(basis.format_key_for_display("<S-Tab>"), "Shift+Tab")
    equal(basis.format_key_for_display("hH"), "hH")

    local changes, ends, resizes = 0, 0, 0
    assert(basis.observe_buffer(buffer, {
        on_change = function()
            changes = changes + 1
        end,
        on_end = function()
            ends = ends + 1
        end,
    }))
    expect_error(basis.observe_resize_until_buffer_wipeout(buffer, { scope = "window" }, function() end))
    assert(basis.observe_resize_until_buffer_wipeout(buffer, { scope = "editor" }, function()
        resizes = resizes + 1
    end))
    vim.api.nvim_exec_autocmds("VimResized", {})
    equal(resizes, 1)
    local windows_resized = 0
    assert(basis.observe_resize_until_buffer_wipeout(buffer, { scope = "window", window_id = window }, function()
        windows_resized = windows_resized + 1
    end))
    vim.api.nvim_exec_autocmds("WinResized", {})
    equal(windows_resized, 0)
    assert(basis.replace_buffer_line(buffer, 1, "change"))
    equal(changes, 1)
    expect_error(basis.close_window_and_discard_buffer(0, buffer))
    assert(vim.api.nvim_win_is_valid(window) and vim.api.nvim_buf_is_valid(buffer))
    assert(basis.close_window_and_discard_buffer(window, buffer))
    equal(ends, 1)
    assert(not vim.api.nvim_buf_is_valid(buffer))
    expect_error(basis.fit_anchored_float({ window = window, row = 1, column = 0 }, float_size))
    vim.api.nvim_exec_autocmds("VimResized", {})
    equal(resizes, 1)

    local detached = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(detached, "basis-detach-fixture")
    assert(basis.observe_buffer(detached, {
        on_end = function()
            ends = ends + 1
        end,
    }))
    vim.cmd.bunload({ args = { tostring(detached) }, bang = true })
    equal(ends, 2)
    assert(not vim.api.nvim_buf_is_loaded(detached))
    expect_error(basis.observe_buffer(detached, { on_end = function() end }))
end

local function test_async()
    local calls = 0
    local request
    request = basis.create_coalesced_schedule_request(function()
        calls = calls + 1
        if calls == 1 then
            request()
            request()
        end
    end)
    request()
    request()
    equal(calls, 0)
    assert(vim.wait(1000, function()
        return calls == 2
    end))
end

local root = assert(uv.fs_mkdtemp(vim.fn.tempname() .. "-XXXXXX")):gsub("\\", "/")
local ok, issue = xpcall(function()
    test_quickfix(root)
    test_editor()
    test_async()
end, debug.traceback)
assert(vim.fn.delete(root, "rf") == 0)
assert(ok, issue)
print("PASS Neovim quickfix, buffers, observers and scheduled callbacks")
