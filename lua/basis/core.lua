local uv = vim.uv
local ELLIPSIS = "…"

---@alias BasisRgb [integer, integer, integer]
---@alias BasisRgba [integer, integer, integer, integer]

---@class BasisTextSpan
---@field text string Exact bytes of the item, excluding padding.
---@field start_column integer Zero-based byte offset.
---@field end_column integer Exclusive zero-based byte offset.

---@class BasisTextLayout
---@field lines string[]
---@field items BasisTextSpan[][] Spans indexed by one-based output line and item position.

---@class BasisTextLayoutItem
---@field row integer One-based output line.
---@field span BasisTextSpan

---@class BasisColumnOptions
---@field separator? string Defaults to one space.
---@field indent? string Defaults to an empty string.

local M, P

---@class BasisCore
M = {
    ---Limit a number to the supplied bounds. Omitted bounds have no effect.
    ---@param value number
    ---@param minimum? number
    ---@param maximum? number
    ---@return number? value
    ---@return string? error If a bound is NaN, the value is NaN, or minimum exceeds maximum.
    clamp = function(value, minimum, maximum)
        if value ~= value or minimum ~= minimum or maximum ~= maximum then
            return nil, "Clamp does not accept NaN"
        end
        if minimum and maximum and minimum > maximum then
            return nil, "Minimum exceeds maximum"
        end
        if minimum then
            value = math.max(value, minimum)
        end
        if maximum then
            value = math.min(value, maximum)
        end
        return value
    end,

    ---Advance a one-based index in a nonempty sequence, wrapping at either end.
    ---@param index integer
    ---@param count integer
    ---@param offset integer
    ---@return integer? index
    ---@return string? error If index is outside 1..count.
    offset_circular_index = function(index, count, offset)
        if index < 1 or index > count then
            return nil, "Index is outside the sequence"
        end
        return (index - 1 + offset % count) % count + 1
    end,

    ---Return distinct strings in first-occurrence order without mutating the list.
    ---@param strings string[]
    ---@return string[]
    deduplicate_strings = function(strings)
        local unique, seen = {}, {}
        for _, value in ipairs(strings) do
            if not seen[value] then
                unique[#unique + 1] = value
                seen[value] = true
            end
        end
        return unique
    end,

    ---Index a dense list by Lua table-key identity.
    ---@generic T
    ---@param values T[]
    ---@return table<T, true>? set
    ---@return string? error If a value is NaN, which cannot be a table key.
    create_set_from_list = function(values)
        local set = {}
        for _, value in ipairs(values) do
            if value ~= value then
                return nil, "NaN cannot be a set key"
            end
            set[value] = true
        end
        return set
    end,

    ---Copy values at integer keys in numeric order, including zero and negative keys.
    ---@generic T
    ---@param entries table<integer, T>
    ---@return T[]
    compact_sparse_sequence = function(entries)
        local indices = {}
        for index in pairs(entries) do
            indices[#indices + 1] = index
        end
        table.sort(indices)
        local sequence = {}
        for index, key in ipairs(indices) do
            sequence[index] = entries[key]
        end
        return sequence
    end,

    ---Replace each Lua %c control byte with one ASCII space.
    ---@param text string
    ---@return string
    replace_control_characters_with_spaces = function(text)
        return (text:gsub("%c", " "))
    end,

    ---Check for empty text or whitespace as classified by Lua's %s in the current locale.
    ---@param text string
    ---@return boolean
    is_blank_line = function(text)
        return not text:find("%S")
    end,

    ---Format a finite number in plain decimal with a dot, preserving numeric round trips.
    ---@param value number
    ---@return string? literal
    ---@return string? error If the value is not finite.
    format_decimal_literal = function(value)
        if not (value > -math.huge and value < math.huge) then
            return nil, "A decimal literal requires a finite number"
        end
        if value == 0 and 1 / value == -math.huge then
            return "-0.0"
        end

        local literal = tostring(value)
        if tonumber(literal) ~= value then
            literal = string.format("%.17g", value)
        end
        local decimal_mark = string.format("%.1f", 1.5):sub(2, -2)
        if decimal_mark ~= "." then
            local position = literal:find(decimal_mark, 1, true)
            if position then
                literal = literal:sub(1, position - 1) .. "." .. literal:sub(position + #decimal_mark)
            end
        end
        local sign, integer_digits, fraction, exponent = literal:match("^([+-]?)(%d+)%.?(%d*)[eE]([+-]?%d+)$")
        if not sign then
            return literal
        end

        local digits = integer_digits .. fraction
        local point = #integer_digits + tonumber(exponent)
        if point <= 0 then
            return sign .. "0." .. string.rep("0", -point) .. digits
        end
        if point >= #digits then
            return sign .. digits .. string.rep("0", point - #digits)
        end
        return sign .. digits:sub(1, point) .. "." .. digits:sub(point + 1)
    end,

    ---Decode #RRGGBB or #RRGGBBAA. Invalid syntax returns nil and an error.
    ---@param literal string
    ---@return BasisRgb|BasisRgba|nil channels
    ---@return string? error
    decode_hex_color = function(literal)
        if (#literal ~= 7 and #literal ~= 9) or not literal:match("^#%x+$") then
            return nil, "Expected #RRGGBB or #RRGGBBAA"
        end
        local channels = {}
        for index = 2, #literal, 2 do
            channels[#channels + 1] = tonumber(literal:sub(index, index + 1), 16)
        end
        ---@cast channels BasisRgb|BasisRgba
        return channels
    end,

    ---Encode RGB or RGBA byte channels in uppercase hexadecimal.
    ---@param channels BasisRgb|BasisRgba
    ---@return string? literal
    ---@return string? error If a channel is outside 0..255.
    encode_hex_color = function(channels)
        if not P.has_byte_channels(channels) then
            return nil, "Color channels must be within 0..255"
        end
        local digits = {}
        for index, channel in ipairs(channels) do
            digits[index] = ("%02X"):format(channel)
        end
        return "#" .. table.concat(digits)
    end,

    ---Composite straight-alpha RGBA over opaque RGB, rounding to nearest byte.
    ---@param foreground BasisRgba
    ---@param background BasisRgb
    ---@return BasisRgb? channels
    ---@return string? error If a channel is outside 0..255.
    composite_rgba = function(foreground, background)
        if not P.has_byte_channels(foreground) or not P.has_byte_channels(background) then
            return nil, "Color channels must be within 0..255"
        end
        local alpha = foreground[4] / 255
        local result = {}
        for index = 1, 3 do
            result[index] = math.floor(foreground[index] * alpha + background[index] * (1 - alpha) + 0.5)
        end
        ---@cast result BasisRgb
        return result
    end,

    ---Quote one literal word for a POSIX shell script. The result includes quotes.
    ---@param argument string
    ---@return string? word
    ---@return string? error If the argument contains NUL.
    quote_posix_shell_argument = function(argument)
        if argument:find("%z") then
            return nil, "A process argument cannot contain NUL"
        end
        return "'" .. argument:gsub("'", "'\\''") .. "'"
    end,

    ---Quote one argument on a direct batch-script invocation of a CRT-style executable.
    ---Requires delayed expansion off and no CALL, pipe, or additional expansion pass.
    ---@param argument string
    ---@return string? word
    ---@return string? error If the argument contains CR, LF, or NUL.
    quote_batch_argument = function(argument)
        if argument:find("[\r\n%z]") then
            return nil, "A batch argument cannot contain CR, LF, or NUL"
        end
        local escaped = argument
            :gsub('(\\*)"', function(backslashes)
                return backslashes .. backslashes .. '\\"'
            end)
            :gsub("(\\+)$", "%1%1")
        local word = ('"' .. escaped .. '"'):gsub("%%", "%%%%")
        if not argument:find('"', 1, true) then
            return word
        end
        return (word:gsub('[ %^&|<>!()"]', "^%0"))
    end,

    -- Text layout

    ---Fit the text and optional preserved prefix in a line measured from cell zero.
    ---Returns nil without error when prefix plus ellipsis cannot fit.
    ---@param text string
    ---@param max_width integer
    ---@param prefix? string
    ---@return string? line
    ---@return string? error If the width is negative or text spans logical lines.
    abbreviate_text = function(text, max_width, prefix)
        prefix = prefix or ""
        local full_line = prefix .. text
        if max_width < 0 or P.has_line_break(full_line) then
            return nil, "Abbreviation requires a nonnegative width and single-line text"
        end
        if vim.fn.strdisplaywidth(full_line) <= max_width then
            return full_line
        end
        if vim.fn.strdisplaywidth(prefix .. ELLIPSIS) > max_width then
            return nil
        end

        local first, last = 0, vim.fn.strchars(text, true)
        while first < last do
            local middle = math.floor((first + last + 1) / 2)
            local preview = vim.fn.strcharpart(text, 0, middle, true)
            if vim.fn.strdisplaywidth(prefix .. preview .. ELLIPSIS) <= max_width then
                first = middle
            else
                last = middle - 1
            end
        end
        return prefix .. vim.fn.strcharpart(text, 0, first, true) .. ELLIPSIS
    end,

    ---Right-pad to a screen-cell width. Wider text is returned intact.
    ---@param text string
    ---@param width integer Measured from screen column zero.
    ---@param fill? string One codepoint occupying one cell. Defaults to a space.
    ---@return string? line
    ---@return string? error
    pad_right = function(text, width, fill)
        fill = fill or " "
        if width < 0 or P.has_line_break(text) then
            return nil, "Padding requires a nonnegative width and single-line text"
        end
        if
            vim.str_utfindex(fill, "utf-32") ~= 1
            or fill:find("%c")
            or vim.fn.strdisplaywidth(fill) ~= 1
            or vim.fn.strdisplaywidth(" " .. fill) ~= 2
        then
            return nil, "Padding character must occupy exactly one screen cell"
        end
        return text .. string.rep(fill, math.max(0, width - vim.fn.strdisplaywidth(text)))
    end,

    ---Render ragged rows with common cell starts and no padding after the last cell.
    ---Uses the actual screen column to measure tabs in cells, indent, and separator.
    ---@param rows string[][]
    ---@param options? BasisColumnOptions
    ---@return BasisTextLayout? layout
    ---@return string? error If any input spans logical lines.
    format_aligned_columns = function(rows, options)
        options = options or {}
        local separator, indent = options.separator or " ", options.indent or ""
        if P.has_line_break(separator) or P.has_line_break(indent) then
            return nil, "Expected single-line layout text"
        end
        local columns = 0
        for _, row in ipairs(rows) do
            columns = math.max(columns, #row)
        end

        local layout = { lines = {}, items = {} }
        local fragments, byte_offsets = {}, {}
        for index in ipairs(rows) do
            fragments[index], layout.items[index], byte_offsets[index] = { indent }, {}, #indent
        end
        local start_cell = vim.fn.strdisplaywidth(indent)
        for column = 1, columns do
            local end_cell = start_cell
            local cell_widths = {}
            for index, row in ipairs(rows) do
                local cell = row[column]
                if cell then
                    if P.has_line_break(cell) then
                        return nil, "Expected single-line layout text"
                    end
                    local width = vim.fn.strdisplaywidth(cell, start_cell)
                    cell_widths[index] = width
                    end_cell = math.max(end_cell, start_cell + width)
                end
            end
            for index, row in ipairs(rows) do
                local cell = row[column]
                if cell then
                    local row_fragments = fragments[index]
                    local span = P.create_text_span(cell, byte_offsets[index])
                    layout.items[index][column] = span
                    row_fragments[#row_fragments + 1] = cell
                    if column < #row then
                        local padding = string.rep(" ", end_cell - start_cell - cell_widths[index]) .. separator
                        row_fragments[#row_fragments + 1] = padding
                        byte_offsets[index] = span.end_column + #padding
                    end
                end
            end
            start_cell = end_cell + vim.fn.strdisplaywidth(separator, end_cell)
        end
        for index, parts in ipairs(fragments) do
            layout.lines[index] = table.concat(parts)
        end
        return layout
    end,

    ---Wrap single-line items to fit by display width. Oversized items stay intact.
    ---@param items string[]
    ---@param width integer
    ---@param separator string
    ---@return BasisTextLayout? layout
    ---@return string? error
    wrap_items = function(items, width, separator)
        if width < 0 or P.has_line_break(separator) then
            return nil, "Invalid wrap width or separator"
        end
        local layout = { lines = {}, items = {} }
        local row, texts, row_cells, row_bytes = {}, {}, 0, 0
        for _, text in ipairs(items) do
            if P.has_line_break(text) then
                return nil, "Expected single-line layout text"
            end
            local has_previous = #row > 0
            local start_cell = row_cells + (has_previous and vim.fn.strdisplaywidth(separator, row_cells) or 0)
            local end_cell = start_cell + vim.fn.strdisplaywidth(text, start_cell)
            if has_previous and end_cell > width then
                layout.lines[#layout.lines + 1] = table.concat(texts, separator)
                layout.items[#layout.items + 1] = row
                row, texts, row_bytes = {}, {}, 0
                has_previous = false
                end_cell = vim.fn.strdisplaywidth(text)
            end
            local span = P.create_text_span(text, row_bytes + (has_previous and #separator or 0))
            row[#row + 1], texts[#texts + 1] = span, text
            row_cells, row_bytes = end_cell, span.end_column
        end
        if #row > 0 then
            layout.lines[#layout.lines + 1] = table.concat(texts, separator)
            layout.items[#layout.items + 1] = row
        end
        return layout
    end,

    ---Find an item by its original one-based index. An index beyond the layout returns nil.
    ---@param layout BasisTextLayout
    ---@param index integer
    ---@return BasisTextLayoutItem? item
    ---@return string? error If index is below one.
    find_text_layout_item = function(layout, index)
        if index < 1 then
            return nil, "Layout indices start at one"
        end
        for row, items in ipairs(layout.items) do
            if items[index] then
                return { row = row, span = items[index] }
            end
            index = index - #items
        end
    end,

    ---Measure the widest line in screen cells, starting each line at column zero.
    ---@param lines string[]
    ---@return integer
    get_max_display_width = function(lines)
        local width = 0
        for _, line in ipairs(lines) do
            width = math.max(width, vim.fn.strdisplaywidth(line))
        end
        return width
    end,

    -- Randomness

    ---Generate 16 random bytes with libuv, returned as 32 lowercase hex digits.
    ---@return string? id
    ---@return string? error
    generate_random_id = function()
        local bytes, message, code = uv.random(16)
        if not bytes then
            return nil, P.format_native_error(message, code)
        end
        return (bytes:gsub(".", function(byte)
            return ("%02x"):format(byte:byte())
        end))
    end,
}

P = {
    ---@param text string
    ---@return boolean
    has_line_break = function(text)
        return text:find("[\r\n]") ~= nil
    end,

    ---@param text string
    ---@param start_column integer
    ---@return BasisTextSpan
    create_text_span = function(text, start_column)
        return { text = text, start_column = start_column, end_column = start_column + #text }
    end,

    ---@param message? string
    ---@param code? string
    ---@return string
    format_native_error = function(message, code)
        message = message or "Operation failed"
        if code and not vim.startswith(message, code .. ":") then
            return code .. ": " .. message
        end
        return message
    end,

    ---@param channels BasisRgb|BasisRgba
    ---@return boolean
    has_byte_channels = function(channels)
        for _, channel in ipairs(channels) do
            if channel < 0 or channel > 255 then
                return false
            end
        end
        return true
    end,
}

return M
