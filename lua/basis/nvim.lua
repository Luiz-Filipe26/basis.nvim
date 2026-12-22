local core = require("basis.core")
local filesystem = require("basis.filesystem")
local uv = vim.uv
local LSP_STOP_TIMEOUT_MS = 5000
local LSP_STOP_POLL_MS = 50
local DISPLAY_MODIFIERS = { C = "Ctrl", S = "Shift", M = "Alt", A = "Alt", D = "Super" }
local DISPLAY_KEYS = { CR = "Enter", BS = "Backspace", Del = "Delete", Bslash = "\\", lt = "<" }

---@type table<integer, BasisLspRestartCallback[]>
local restarting_clients = {}

local ROUNDED_BORDER_SIZE = 2

---@alias BasisLspRestartCallback fun(client_id: integer?, error: string?)

---@class BasisPosition
---@field window integer Explicit window ID.
---@field row integer One-based buffer line.
---@field column integer Zero-based byte column.

---@alias BasisFloatPlacement "above"|"below"

---@class BasisAnchoredFloatOptions
---@field width integer Desired content width in screen cells.
---@field height integer Desired content height in screen rows.
---@field placement_order? BasisFloatPlacement[] Allowed sides in order of preference. Defaults to above, then below.

---@class BasisCenteredFloatOptions
---@field width integer Desired content width in screen cells.
---@field height integer Desired content height in screen rows.

---@class BasisBufferObserver
---@field on_change? fun() Invoked after text changes or reload, possibly under textlock.
---@field on_end fun() Invoked once on detach or wipeout. Defer editor changes from this callback.

---@class BasisWindowOptions
---@field title? string Overrides the title in the native window config.
---@field wrap? boolean Applied to the new window after it opens.

---@class BasisHighlight
---@field row integer One-based buffer line.
---@field start_column integer Zero-based byte column.
---@field end_column integer Exclusive zero-based byte column on the same line.
---@field hl_group string
---@field clear_buffer? boolean Clear this namespace in the buffer before highlighting. Defaults to false.

---@class BasisVirtualLines
---@field row integer One-based buffer line.
---@field lines [string, string][][]
---@field above? boolean Render above the anchor line. Defaults to false.

---@class BasisNamespace
---@field id integer Native Neovim namespace ID.
---@field clear_buffer fun(self: BasisNamespace, buffer_id: integer)
---@field highlight fun(self: BasisNamespace, buffer_id: integer, config: BasisHighlight): integer?, string?
---@field set_virtual_lines fun(self: BasisNamespace, buffer_id: integer, config: BasisVirtualLines): integer?, string?

---@alias BasisResizeScope "editor"|"window"|"window_and_editor"

---@class BasisResizeOptions
---@field scope BasisResizeScope
---@field window_id? integer Required for scopes that observe WinResized.

local DEFAULT_PLACEMENT_ORDER = { "above", "below" }
local RESIZE_EVENTS_BY_SCOPE = {
    editor = { "VimResized" },
    window = { "WinResized" },
    window_and_editor = { "WinResized", "VimResized" },
}
local running_insert_leave_callback = false
local M, P

---@class BasisNvim
M = {
    -- Scheduling

    ---Return a request function with at most one scheduled invocation pending.
    ---The callback can request a new invocation. Arguments to the request are ignored.
    ---@param callback fun()
    ---@return fun()
    create_coalesced_schedule_request = function(callback)
        local pending = false
        return function()
            if pending then
                return
            end
            pending = true
            vim.schedule(function()
                pending = false
                callback()
            end)
        end
    end,

    -- LSP and quickfix

    ---Restart a live LSP client with its configuration, reattaching still-open original buffers.
    ---Concurrent requests on the same client share the attempt. Results are delivered on the main loop.
    ---@param client vim.lsp.Client
    ---@param callback BasisLspRestartCallback Called with a new client ID or nil and an error.
    restart_lsp_client = function(client, callback)
        local id = client.id
        local pending = restarting_clients[id]
        if pending then
            pending[#pending + 1] = callback
            return
        end
        if not vim.lsp.get_client_by_id(id) then
            vim.schedule(function()
                callback(nil, "LSP client is not running")
            end)
            return
        end

        local buffers = {}
        for buffer in pairs(client.attached_buffers) do
            buffers[buffer] = vim.api.nvim_buf_get_name(buffer)
        end
        restarting_clients[id] = { callback }
        local deadline = uv.hrtime() + LSP_STOP_TIMEOUT_MS * 1e6
        client:stop()

        local function restart_after_exit()
            if vim.v.exiting ~= vim.NIL then
                P.finish_lsp_restart(id, nil, "Neovim is exiting")
            elseif vim.lsp.get_client_by_id(id) then
                if uv.hrtime() >= deadline then
                    P.finish_lsp_restart(id, nil, "ETIMEDOUT: LSP client did not stop")
                else
                    vim.defer_fn(restart_after_exit, LSP_STOP_POLL_MS)
                end
            else
                P.start_lsp_replacement(client, buffers)
            end
        end
        vim.schedule(restart_after_exit)
    end,

    ---Parse quickfix items against a directory without changing cwd or the current list.
    ---@param lines string[]
    ---@param directory string Absolute directory used for relative filenames.
    ---@param errorformat? string Neovim errorformat. Defaults to the current option.
    ---@return vim.quickfix.entry[]? items
    ---@return string? error
    parse_quickfix_lines = function(lines, directory, errorformat)
        if directory:find("[\r\n%z]") or not filesystem.resolve_absolute_path("", directory) then
            return nil, "Quickfix directory must be absolute and fit in one line"
        end
        local input = vim.list_extend({ "BasisQuickfixRoot: " .. directory }, lines)
        local items = vim.fn.getqflist({
            lines = input,
            efm = "%DBasisQuickfixRoot: %f," .. (errorformat or vim.o.errorformat),
        }).items
        table.remove(items, 1)
        return items
    end,

    -- Key notation and window presentation

    ---Format Neovim key notation for display, preserving literal letter case.
    ---@param key string
    ---@return string
    format_key_for_display = function(key)
        return (vim.fn.keytrans(vim.keycode(key)):gsub("<([^<>]+)>", P.format_display_key_chord))
    end,

    ---Replace display lines and position the row cursor. Enable cursorline only when row is given.
    ---@param window integer
    ---@param lines string[]
    ---@param row? integer
    ---@return true? rendered
    ---@return string? error If row is outside the resulting buffer or an element spans lines.
    render_selection = function(window, lines, row)
        if row and (row < 1 or row > math.max(1, #lines)) then
            return nil, "Selection row is outside the buffer"
        end
        local written, issue = M.replace_buffer_lines(vim.api.nvim_win_get_buf(window), lines)
        if not written then
            return nil, issue
        end
        vim.wo[window].cursorline = row ~= nil
        M.move_cursor_to_line_start(window, row or 1)
        return true
    end,

    ---Reveal virtual lines above line one when line one is already at the top of the view.
    ---@param window integer
    ---@param count integer Number of virtual lines above the first line.
    ---@return true? updated
    ---@return string? error If count is negative.
    reveal_virtual_lines_above_first_line = function(window, count)
        if count < 0 then
            return nil, "Virtual line count cannot be negative"
        end
        vim.api.nvim_win_call(window, function()
            local view = vim.fn.winsaveview()
            if view.topline == 1 then
                view.topfill = math.min(count, vim.api.nvim_win_get_height(window) - 1)
                vim.fn.winrestview(view)
            end
        end)
        return true
    end,

    -- Buffer and cursor reads

    ---Read all buffer lines joined by newlines, without appending a final newline.
    ---@param buffer_id integer
    ---@return string
    get_buffer_text = function(buffer_id)
        return table.concat(vim.api.nvim_buf_get_lines(buffer_id, 0, -1, true), "\n")
    end,

    ---Read from the start of the buffer up to, but excluding, the given byte column.
    ---@param buffer_id integer
    ---@param row integer One-based buffer line.
    ---@param column integer Zero-based byte column.
    ---@return string? text
    ---@return string? error If the position is outside the buffer.
    get_buffer_prefix = function(buffer_id, row, column)
        local _, issue = P.get_line_at_position(buffer_id, row, column)
        if issue then
            return nil, issue
        end
        local lines = vim.api.nvim_buf_get_lines(buffer_id, 0, row, true)
        lines[row] = lines[row]:sub(1, column)
        return table.concat(lines, "\n")
    end,

    ---Read an existing buffer line by its one-based line number.
    ---@param buffer_id integer
    ---@param row integer
    ---@return string? text
    ---@return string? error If the row is outside the buffer.
    get_buffer_line = function(buffer_id, row)
        if row < 1 or row > vim.api.nvim_buf_line_count(buffer_id) then
            return nil, "Row is outside the buffer"
        end
        return vim.api.nvim_buf_get_lines(buffer_id, row - 1, row, true)[1]
    end,

    ---Read the cursor position in buffer coordinates.
    ---@param window_id integer Explicit window ID.
    ---@return BasisPosition
    get_cursor_position = function(window_id)
        local position = vim.api.nvim_win_get_cursor(window_id)
        return { window = window_id, row = position[1], column = position[2] }
    end,

    ---Read the cursor's one-based buffer line.
    ---@param window_id integer
    ---@return integer
    get_cursor_row = function(window_id)
        return vim.api.nvim_win_get_cursor(window_id)[1]
    end,

    ---Read the full line under the cursor of the given window.
    ---@param window_id integer
    ---@return string
    get_cursor_line = function(window_id)
        return assert(M.get_buffer_line(vim.api.nvim_win_get_buf(window_id), M.get_cursor_row(window_id)))
    end,

    ---Read the bytes before the cursor on its current line.
    ---@param window_id integer
    ---@return string
    get_cursor_line_prefix = function(window_id)
        local position = M.get_cursor_position(window_id)
        local line = assert(M.get_buffer_line(vim.api.nvim_win_get_buf(window_id), position.row))
        return line:sub(1, position.column)
    end,

    ---Move the cursor to byte column zero of a one-based buffer line.
    ---@param window_id integer
    ---@param row integer
    ---@return true? moved
    ---@return string? error If the row is outside the buffer.
    move_cursor_to_line_start = function(window_id, row)
        local buffer = vim.api.nvim_win_get_buf(window_id)
        if row < 1 or row > vim.api.nvim_buf_line_count(buffer) then
            return nil, "Row is outside the buffer"
        end
        vim.api.nvim_win_set_cursor(window_id, { row, 0 })
        return true
    end,

    -- Insert requests

    ---Focus a writing surface and begin inserting at its current cursor.
    ---@param window integer
    start_insert = function(window)
        vim.api.nvim_set_current_win(window)
        P.request_insert_mode(window, false)
    end,

    ---Focus a writing surface and begin inserting at the given byte column.
    ---At the end of the line, append after its last character.
    ---@param position BasisPosition
    ---@return true? requested
    ---@return string? error If the position is outside the buffer.
    start_insert_at = function(position)
        local buffer = vim.api.nvim_win_get_buf(position.window)
        local line, issue = P.get_line_at_position(buffer, position.row, position.column)
        if not line then
            return nil, issue
        end
        vim.api.nvim_set_current_win(position.window)
        vim.api.nvim_win_set_cursor(position.window, { position.row, position.column })
        P.request_insert_mode(position.window, position.column == #line)
        return true
    end,

    ---Focus the window and begin inserting at the end of its buffer.
    ---@param window integer
    start_insert_at_buffer_end = function(window)
        local buffer = vim.api.nvim_win_get_buf(window)
        local row = vim.api.nvim_buf_line_count(buffer)
        local line = assert(M.get_buffer_line(buffer, row))
        assert(M.start_insert_at({ window = window, row = row, column = #line }))
    end,

    -- Window measurement and geometry

    ---Return the maximum content width of a rounded float in screen cells.
    ---@return integer
    get_max_rounded_float_width = function()
        return math.max(0, vim.o.columns - ROUNDED_BORDER_SIZE)
    end,

    ---Return the window's text width in screen cells, excluding its left margin.
    ---@param window_id integer
    ---@return integer
    get_window_text_width = function(window_id)
        local info = vim.fn.getwininfo(window_id)[1]
        return info.width - info.textoff
    end,

    ---Fit a rounded float around a visible buffer position.
    ---Prefer the first side that fits the full height. Otherwise use the side with
    ---the most room, breaking ties by preference. Return nil for hidden anchors or lack of room.
    ---@param anchor BasisPosition Column may range from zero through the line's byte length.
    ---@param options BasisAnchoredFloatOptions
    ---@return vim.api.keyset.win_config? config
    ---@return string? error If the dimensions or the anchor window, row, or column are invalid.
    fit_anchored_float = function(anchor, options)
        if options.width < 1 or options.height < 1 then
            return nil, "Float dimensions must be positive"
        end
        local window = anchor.window
        if window <= 0 or not vim.api.nvim_win_is_valid(window) then
            return nil, "Anchor requires a valid explicit window ID"
        end
        local buffer = vim.api.nvim_win_get_buf(window)
        local _, issue = P.get_line_at_position(buffer, anchor.row, anchor.column)
        if issue then
            return nil, issue
        end
        if vim.api.nvim_win_get_tabpage(window) ~= vim.api.nvim_get_current_tabpage() then
            return nil
        end

        local position = vim.fn.screenpos(window, anchor.row, anchor.column + 1)
        local max_width = M.get_max_rounded_float_width()
        local width = math.min(options.width, max_width)
        if position.row == 0 or position.col == 0 or width < 1 then
            return nil
        end
        local fold_start = vim.api.nvim_win_call(window, function()
            return vim.fn.foldclosed(anchor.row)
        end)
        if fold_start ~= -1 and fold_start < anchor.row then
            return nil
        end

        local last_screen_row = vim.o.lines - math.max(1, vim.o.cmdheight)
        local available_height = {
            above = position.row - 1 - ROUNDED_BORDER_SIZE,
            below = last_screen_row - position.row - ROUNDED_BORDER_SIZE,
        }
        local side, height = P.choose_float_placement(
            options.height,
            available_height,
            options.placement_order or DEFAULT_PLACEMENT_ORDER
        )
        if not side then
            return nil
        end

        return {
            relative = "editor",
            row = side == "above" and (position.row - 1 - height - ROUNDED_BORDER_SIZE) or position.row,
            col = math.min(position.col - 1, max_width - width),
            width = width,
            height = height,
            border = "rounded",
            style = "minimal",
        }
    end,

    ---Center a rounded float in the editor above the command area.
    ---Clamp its content dimensions and return nil if no content fits.
    ---@param options BasisCenteredFloatOptions
    ---@return vim.api.keyset.win_config? config
    ---@return string? error If the dimensions are not positive.
    fit_centered_float = function(options)
        if options.width < 1 or options.height < 1 then
            return nil, "Float dimensions must be positive"
        end
        local available_rows = vim.o.lines - math.max(1, vim.o.cmdheight)
        local width = math.min(options.width, M.get_max_rounded_float_width())
        local height = math.min(options.height, available_rows - ROUNDED_BORDER_SIZE)
        if width < 1 or height < 1 then
            return nil
        end

        return {
            relative = "editor",
            row = math.floor((available_rows - height - ROUNDED_BORDER_SIZE) / 2),
            col = math.floor((vim.o.columns - width - ROUNDED_BORDER_SIZE) / 2),
            width = width,
            height = height,
            border = "rounded",
            style = "minimal",
        }
    end,

    ---Open a window with optional title and local wrap overrides, preserving both input tables.
    ---Opening events run before wrap is applied. If applying wrap fails, close the window
    ---and raise the error. The caller remains responsible for the buffer.
    ---@param buffer_id integer
    ---@param enter boolean
    ---@param config vim.api.keyset.win_config
    ---@param options? BasisWindowOptions
    ---@return integer window_id
    open_window = function(buffer_id, enter, config, options)
        if options and options.title ~= nil then
            config = vim.tbl_extend("force", config, { title = options.title })
        end
        local window_id = vim.api.nvim_open_win(buffer_id, enter, config)
        if options and options.wrap ~= nil then
            local applied, failure = pcall(vim.api.nvim_set_option_value, "wrap", options.wrap, {
                win = window_id,
                scope = "local",
            })
            if not applied then
                if vim.api.nvim_win_is_valid(window_id) then
                    local closed, close_failure = pcall(vim.api.nvim_win_close, window_id, true)
                    if not closed then
                        error(("%s\nCould not close window %d: %s"):format(failure, window_id, close_failure), 0)
                    end
                end
                error(failure, 0)
            end
        end
        return window_id
    end,

    -- Buffer mutation and undo

    ---Create an unlisted scratch buffer that is wiped when no window displays it.
    ---@return integer buffer_id
    create_display_buffer = function()
        local buffer_id = vim.api.nvim_create_buf(false, true)
        vim.bo[buffer_id].bufhidden = "wipe"
        vim.bo[buffer_id].modifiable = false
        return buffer_id
    end,

    ---Replace all lines and restore the original modifiable option before returning or raising.
    ---@param buffer_id integer
    ---@param lines string[]
    ---@return true? replaced
    ---@return string? error If an element contains a newline.
    replace_buffer_lines = function(buffer_id, lines)
        for _, line in ipairs(lines) do
            if line:find("\n", 1, true) then
                return nil, "Expected individual buffer lines"
            end
        end
        local was_modifiable = vim.bo[buffer_id].modifiable
        if was_modifiable then
            vim.api.nvim_buf_set_lines(buffer_id, 0, -1, true, lines)
            return true
        end

        vim.bo[buffer_id].modifiable = true
        local written, failure = pcall(vim.api.nvim_buf_set_lines, buffer_id, 0, -1, true, lines)
        if vim.api.nvim_buf_is_valid(buffer_id) then
            vim.bo[buffer_id].modifiable = false
        end
        if not written then
            error(failure, 0)
        end
        return true
    end,

    ---Replace one existing line in an editable buffer.
    ---@param buffer_id integer
    ---@param row integer One-based buffer line.
    ---@param text string
    ---@return true? replaced
    ---@return string? error If the buffer is not modifiable, row is out of range, or text spans lines.
    replace_buffer_line = function(buffer_id, row, text)
        if row < 1 or row > vim.api.nvim_buf_line_count(buffer_id) then
            return nil, "Row is outside the buffer"
        end
        if text:find("\n", 1, true) then
            return nil, "Expected one buffer line"
        end
        if not vim.bo[buffer_id].modifiable then
            return nil, "Buffer is not modifiable"
        end
        vim.api.nvim_buf_set_lines(buffer_id, row - 1, row, true, { text })
        return true
    end,

    ---Replace the prefix of the window's editable buffer and move the cursor to the end of the replacement.
    ---@param window_id integer
    ---@param row integer One-based buffer line.
    ---@param column integer Exclusive zero-based byte column.
    ---@param text string
    ---@return true? replaced
    ---@return string? error If the buffer is not modifiable or the position is outside the buffer.
    replace_buffer_prefix = function(window_id, row, column, text)
        local buffer_id = vim.api.nvim_win_get_buf(window_id)
        local _, issue = P.get_line_at_position(buffer_id, row, column)
        if issue then
            return nil, issue
        end
        local lines = vim.split(text, "\n", { plain = true })
        if not vim.bo[buffer_id].modifiable then
            return nil, "Buffer is not modifiable"
        end
        vim.api.nvim_buf_set_text(buffer_id, 0, 0, row - 1, column, lines)
        vim.api.nvim_win_set_cursor(window_id, { #lines, #lines[#lines] })
        return true
    end,

    ---Load initial text into an editable buffer as the baseline for undo.
    ---@param buffer_id integer
    ---@param text string
    initialize_editable_buffer = function(buffer_id, text)
        local was_modifiable = vim.bo[buffer_id].modifiable
        vim.bo[buffer_id].modifiable = true
        local previous_undolevels = vim.bo[buffer_id].undolevels
        vim.bo[buffer_id].undolevels = -1
        local written, failure = pcall(M.replace_buffer_lines, buffer_id, vim.split(text, "\n", { plain = true }))
        if vim.api.nvim_buf_is_valid(buffer_id) then
            vim.bo[buffer_id].undolevels = previous_undolevels
            if not written then
                vim.bo[buffer_id].modifiable = was_modifiable
            end
        end
        if not written then
            error(failure, 0)
        end
        vim.bo[buffer_id].modified = false
    end,

    ---End the current undo block without changing the buffer's undo limit.
    ---@param buffer_id integer
    close_undo_block = function(buffer_id)
        -- Assigning even the same value makes Neovim close the current undo block.
        vim.bo[buffer_id].undolevels = vim.bo[buffer_id].undolevels
    end,

    ---Reuse a blank line below the given row, or insert one there.
    ---@param buffer_id integer
    ---@param row integer One-based buffer line.
    ---@return integer? blank_row
    ---@return string? error If row is outside the buffer or insertion requires a modifiable buffer.
    ensure_blank_line_below = function(buffer_id, row)
        local line_count = vim.api.nvim_buf_line_count(buffer_id)
        if row < 1 or row > line_count then
            return nil, "Row is outside the buffer"
        end
        local next_row = row + 1
        if row == line_count or not core.is_blank_line(assert(M.get_buffer_line(buffer_id, next_row))) then
            if not vim.bo[buffer_id].modifiable then
                return nil, "Buffer is not modifiable"
            end
            vim.api.nvim_buf_set_lines(buffer_id, row, row, true, { "" })
        end
        return next_row
    end,

    ---Discard an owned temporary window and buffer, even if either is already gone.
    ---Pass nil for the window if opening it failed. Use explicit, positive IDs.
    ---@param window_id integer?
    ---@param buffer_id integer
    ---@return true? discarded
    ---@return string? error If an implicit or negative ID was supplied.
    close_window_and_discard_buffer = function(window_id, buffer_id)
        if buffer_id <= 0 or (window_id and window_id <= 0) then
            return nil, "Discard requires explicit positive window and buffer IDs"
        end
        if window_id and vim.api.nvim_win_is_valid(window_id) then
            vim.api.nvim_win_close(window_id, true)
        end
        if vim.api.nvim_buf_is_valid(buffer_id) then
            vim.api.nvim_buf_delete(buffer_id, { force = true })
        end
        return true
    end,

    -- Observation and marks

    ---Call on_wipeout once on BufWipeout for this buffer, which also fires before a rename.
    ---@param buffer_id integer
    ---@param on_wipeout fun()
    on_buffer_wipeout = function(buffer_id, on_wipeout)
        vim.api.nvim_create_autocmd("BufWipeout", {
            buffer = buffer_id,
            once = true,
            callback = function()
                on_wipeout()
            end,
        })
    end,

    ---Observe a loaded buffer until its first detach or wipeout.
    ---@param buffer_id integer
    ---@param observer BasisBufferObserver
    ---@return true? attached
    ---@return string? error If the buffer is unloaded.
    observe_buffer = function(buffer_id, observer)
        if not vim.api.nvim_buf_is_loaded(buffer_id) then
            return nil, "Cannot observe an unloaded buffer"
        end
        local ended = false
        local wipeout = vim.api.nvim_create_autocmd("BufWipeout", {
            buffer = buffer_id,
            once = true,
            callback = function()
                ended = true
                observer.on_end()
            end,
        })
        local attached = vim.api.nvim_buf_attach(buffer_id, false, {
            on_lines = function()
                if ended then
                    return true
                end
                if observer.on_change then
                    observer.on_change()
                end
            end,
            on_reload = function()
                if not ended and observer.on_change then
                    observer.on_change()
                end
            end,
            on_detach = function()
                if not ended then
                    ended = true
                    vim.api.nvim_del_autocmd(wipeout)
                    observer.on_end()
                end
            end,
        })
        if not attached then
            vim.api.nvim_del_autocmd(wipeout)
            return nil, "Cannot observe an unloaded buffer"
        end
        return true
    end,

    ---Observe the selected resize events until the buffer's first observed BufWipeout.
    ---For WinResized, only react when the specified window is in the affected batch.
    ---Each matching event invokes the callback independently.
    ---@param buffer_id integer
    ---@param options BasisResizeOptions
    ---@param callback fun()
    ---@return true? attached
    ---@return string? error If a window scope lacks a valid explicit window ID.
    observe_resize_until_buffer_wipeout = function(buffer_id, options, callback)
        local window_id = options.window_id
        if
            options.scope ~= "editor" and (not window_id or window_id <= 0 or not vim.api.nvim_win_is_valid(window_id))
        then
            return nil, "Window resize observation requires a valid explicit window ID"
        end

        local resize_autocmd
        M.on_buffer_wipeout(buffer_id, function()
            vim.api.nvim_del_autocmd(resize_autocmd)
        end)
        resize_autocmd = vim.api.nvim_create_autocmd(RESIZE_EVENTS_BY_SCOPE[options.scope], {
            callback = function(event)
                if event.event == "VimResized" or vim.tbl_contains(vim.v.event.windows or {}, window_id) then
                    callback()
                end
            end,
        })
        return true
    end,

    ---Create or reuse a named namespace, or create an anonymous one when name is omitted.
    ---When clear_buffer is requested, existing marks are cleared before adding the highlight.
    ---@param name? string Needed for diagnostics. Reusing a name shares its marks.
    ---@return BasisNamespace
    create_namespace = function(name)
        return {
            id = vim.api.nvim_create_namespace(name or ""),
            clear_buffer = function(self, buffer_id)
                vim.api.nvim_buf_clear_namespace(buffer_id, self.id, 0, -1)
            end,
            highlight = function(self, buffer_id, config)
                local line, issue = P.get_line_at_position(buffer_id, config.row, config.start_column)
                if not line then
                    return nil, issue
                end
                if config.end_column < config.start_column or config.end_column > #line then
                    return nil, "Highlight byte interval is outside the line"
                end
                if config.clear_buffer then
                    self:clear_buffer(buffer_id)
                end
                return vim.api.nvim_buf_set_extmark(buffer_id, self.id, config.row - 1, config.start_column, {
                    end_col = config.end_column,
                    hl_group = config.hl_group,
                })
            end,
            set_virtual_lines = function(self, buffer_id, config)
                if config.row < 1 or config.row > vim.api.nvim_buf_line_count(buffer_id) then
                    return nil, "Virtual line anchor is outside the buffer"
                end
                return vim.api.nvim_buf_set_extmark(buffer_id, self.id, config.row - 1, 0, {
                    virt_lines = config.lines,
                    virt_lines_above = config.above,
                })
            end,
        }
    end,

    -- Mode queries and typeahead

    ---Report whether the given mode, or the current mode if omitted, is Insert.
    ---@param mode? string
    ---@return boolean
    is_in_insert_mode = function(mode)
        return (mode or vim.api.nvim_get_mode().mode):sub(1, 1) == "i"
    end,

    ---Check whether the focused window is editing the given line in Insert mode.
    ---@param window_id integer
    ---@param row integer One-based buffer line.
    ---@return boolean
    is_editing_line = function(window_id, row)
        return vim.api.nvim_get_current_win() == window_id
            and M.is_in_insert_mode()
            and M.get_cursor_row(window_id) == row
    end,

    ---Focus the target window, enter Normal, and optionally continue after the mode changes.
    ---Supports Normal, Insert, Replace, Visual, and Select modes.
    ---After focusing the target, plain Normal cancels any pending Insert request and
    ---runs the continuation synchronously. Insert and Replace wait for InsertLeave.
    ---Other supported modes wait for ModeChanged to plain Normal after queuing Escape.
    ---Pending mode events may delay execution. If interrupted before the expected
    ---event, including leaving Insert with Ctrl+C, the continuation may run on a
    ---later matching event or never run. The event is not tied to a particular window.
    ---@param window integer
    ---@param on_enter? fun() Invoked at most once for this request.
    ---@return true? requested Acknowledges the request, not completion.
    ---@return string? error If the current mode does not support this transition.
    enter_normal_mode = function(window, on_enter)
        local mode = vim.api.nvim_get_mode().mode
        if not mode:match("^[niRvVsS]") and mode ~= "\22" and mode ~= "\19" then
            return nil, "Cannot enter Normal mode from " .. mode
        end
        vim.api.nvim_set_current_win(window)
        mode = vim.api.nvim_get_mode().mode
        local leaving_insert = M.is_in_insert_mode(mode) or mode:sub(1, 1) == "R"
        if on_enter and leaving_insert then
            -- ModeChanged fires before InsertLeave. Keep the editing window focused for both.
            vim.api.nvim_create_autocmd("InsertLeave", {
                once = true,
                nested = true,
                callback = function()
                    running_insert_leave_callback = true
                    local ok, failure = pcall(on_enter)
                    running_insert_leave_callback = false
                    if not ok then
                        error(failure, 0)
                    end
                end,
            })
        elseif on_enter and mode ~= "n" then
            vim.api.nvim_create_autocmd("ModeChanged", {
                pattern = "*:n",
                once = true,
                nested = true,
                callback = on_enter,
            })
        end
        if mode == "n" or leaving_insert then
            -- This also cancels a startinsert request that has yet to take effect.
            vim.cmd.stopinsert()
        else
            M.queue_keys_without_remapping("<Esc>")
        end
        if on_enter and mode == "n" then
            on_enter()
        end
        return true
    end,

    ---Put a sequence in Neovim key notation at the front of the typeahead queue.
    ---The queued keys are processed without remapping.
    ---@param keys string
    queue_keys_without_remapping = function(keys)
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "in", false)
    end,
}

---@class BasisNvimPrivate
P = {
    ---@param id integer
    ---@param replacement? integer
    ---@param issue? string
    finish_lsp_restart = function(id, replacement, issue)
        local callbacks = restarting_clients[id]
        restarting_clients[id] = nil
        for _, callback in ipairs(callbacks) do
            vim.schedule(function()
                callback(replacement, issue)
            end)
        end
    end,

    ---@param client vim.lsp.Client
    ---@param buffers table<integer, string>
    start_lsp_replacement = function(client, buffers)
        local open_buffers = {}
        for buffer, name in pairs(buffers) do
            if vim.api.nvim_buf_is_loaded(buffer) and vim.api.nvim_buf_get_name(buffer) == name then
                open_buffers[#open_buffers + 1] = buffer
            end
        end
        if #open_buffers == 0 then
            P.finish_lsp_restart(client.id, nil, "No original LSP buffers remain open")
            return
        end
        local id, issue = vim.lsp.start(client.config, {
            attach = false,
            bufnr = open_buffers[1],
            reuse_client = function()
                return false
            end,
            silent = true,
        })
        if not id then
            P.finish_lsp_restart(client.id, nil, issue or "Could not start replacement LSP client")
            return
        end
        for _, buffer in ipairs(open_buffers) do
            if not vim.lsp.buf_attach_client(buffer, id) then
                local replacement = vim.lsp.get_client_by_id(id)
                if replacement then
                    replacement:stop()
                end
                P.finish_lsp_restart(client.id, nil, "Could not reattach an original LSP buffer")
                return
            end
        end
        P.finish_lsp_restart(client.id, id)
    end,

    ---@param chord string
    ---@return string
    format_display_key_chord = function(chord)
        local parts = {}
        local modifier, key = chord:match("^([CMSAD])%-(.+)$")
        while modifier do
            parts[#parts + 1] = DISPLAY_MODIFIERS[modifier]
            chord = key
            modifier, key = chord:match("^([CMSAD])%-(.+)$")
        end
        parts[#parts + 1] = DISPLAY_KEYS[chord] or chord
        return table.concat(parts, "+")
    end,

    ---@param buffer integer
    ---@param row integer
    ---@param column integer
    ---@return string? line
    ---@return string? error
    get_line_at_position = function(buffer, row, column)
        local line, issue = M.get_buffer_line(buffer, row)
        if not line then
            return nil, issue
        end
        if column < 0 or column > #line then
            return nil, "Byte column is outside the line"
        end
        return line
    end,

    ---@param window integer
    ---@param append boolean
    request_insert_mode = function(window, append)
        local event = vim.v.event
        ---@cast event { new_mode?: string }
        if running_insert_leave_callback or event.new_mode == "n" then
            -- Run after the mode event unwinds, ahead of pending input for this window.
            local command = append and "startinsert!" or "startinsert"
            M.queue_keys_without_remapping(("<Cmd>if win_getid() == %d | %s | endif<CR>"):format(window, command))
        else
            vim.cmd.startinsert({ bang = append })
        end
    end,

    ---@param desired_height integer
    ---@param available_height table<BasisFloatPlacement, integer>
    ---@param placement_order BasisFloatPlacement[]
    ---@return BasisFloatPlacement?, integer
    choose_float_placement = function(desired_height, available_height, placement_order)
        local best_side, best_height = nil, 0
        for _, side in ipairs(placement_order) do
            local height = math.min(desired_height, available_height[side])
            if height > 0 and height == desired_height then
                return side, height
            end
            if height > best_height then
                best_side, best_height = side, height
            end
        end
        return best_side, best_height
    end,
}

return M
