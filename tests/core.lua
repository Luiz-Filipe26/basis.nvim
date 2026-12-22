vim.opt.runtimepath:prepend(vim.uv.cwd())
local core = require("basis.core")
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

assert(core.clamp(3, 4) == 4)
assert(core.clamp(3, nil, 2) == 2)
assert(core.clamp(3, 1, 5) == 3)
assert(core.clamp(3, 0, 0) == 0)
expect_error(core.clamp(3, 10, 0))
expect_error(core.clamp(0 / 0))
assert(core.offset_circular_index(3, 3, 1) == 1)
assert(core.offset_circular_index(1, 3, -1) == 3)
assert(core.offset_circular_index(1, 3, -100) == 3)
expect_error(core.offset_circular_index(1, 0, 2))

local original = { "second", "first", "second", "" }
assert(table.concat(core.deduplicate_strings(original), "/") == "second/first/")
assert(#original == 4)
local key = {}
local set = assert(core.create_set_from_list({ key, false, "a", "a" }))
assert(set[key] and set[false] and set.a and not set.b)
expect_error(core.create_set_from_list({ 0 / 0 }))
local compact = core.compact_sparse_sequence({ [2] = false, [10] = "last", [-2] = "first", [0] = "second" })
assert(#compact == 4 and compact[1] == "first" and compact[2] == "second" and compact[3] == false)
assert(core.replace_control_characters_with_spaces("é\t\r\n\0x") == "é    x")
assert(core.is_blank_line("") and core.is_blank_line("  \t\r\n") and not core.is_blank_line(" "))

for _, number in ipairs({ 0, -0.0, -178, 0.1, 1e-300, -1.234567890123456e26, 1.7976931348623157e308 }) do
    local literal = assert(core.format_decimal_literal(number))
    assert(not literal:find("[eE]") and tonumber(literal) == number, literal)
end
assert(core.format_decimal_literal(-1 / math.huge) == "-0.0")
expect_error(core.format_decimal_literal(math.huge))
expect_error(core.format_decimal_literal(0 / 0))
local rgb = assert(core.decode_hex_color("#01A0ff"))
assert(rgb[1] == 1 and rgb[2] == 160 and rgb[3] == 255 and #rgb == 3)
local rgba = assert(core.decode_hex_color("#FF000080"))
assert(core.encode_hex_color(rgba) == "#FF000080")
assert(core.encode_hex_color(assert(core.composite_rgba(rgba, { 0, 0, 255 }))) == "#80007F")
expect_error(core.decode_hex_color("#abc"))
expect_error(core.encode_hex_color({ 256, 0, 0 }))

assert(core.quote_posix_shell_argument("a'b") == "'a'\\''b'")
assert(core.quote_posix_shell_argument("") == "''")
expect_error(core.quote_posix_shell_argument("a\0b"))
assert(core.quote_batch_argument("") == '""')
assert(core.quote_batch_argument("a%PATH%") == '"a%%PATH%%"')
assert(core.quote_batch_argument("C:\\some path\\") == '"C:\\some path\\\\"')
expect_error(core.quote_batch_argument("a\nb"))
expect_error(core.quote_batch_argument("a\0b"))

local function check_spans(layout)
    for row, spans in ipairs(layout.items) do
        for _, span in ipairs(spans) do
            equal(layout.lines[row]:sub(span.start_column + 1, span.end_column), span.text)
        end
    end
end

local function test_layout()
    equal(core.get_max_display_width({}), 0)
    equal(core.get_max_display_width({ "漢字", "éx" }), 4)
    local layout = assert(
        core.format_aligned_columns(
            { { "a", "\tx", "!" }, { "aaaa", "12345", "!" }, { "短", "b" }, {} },
            { separator = "\t", indent = "  " }
        )
    )
    check_spans(layout)
    for column = 2, 3 do
        local first = vim.fn.strdisplaywidth(layout.lines[1]:sub(1, layout.items[1][column].start_column))
        local second = vim.fn.strdisplaywidth(layout.lines[2]:sub(1, layout.items[2][column].start_column))
        equal(first, second)
    end
    assert(layout.lines[3]:sub(-1) == "b")
    local wrapped = assert(core.wrap_items({ "漢", "é", "oversized" }, 4, " • "))
    equal(wrapped.lines, { "漢", "é", "oversized" })
    check_spans(wrapped)
    equal(core.find_text_layout_item(wrapped, 2).span.text, "é")
    equal(core.find_text_layout_item(wrapped, 4), nil)
    expect_error(core.find_text_layout_item(wrapped, 0))
    equal(core.abbreviate_text("漢漢", 3, "ab"), "ab…")
    equal(core.abbreviate_text("漢漢", 2, "ab"), nil)
    equal(core.abbreviate_text("éxxxx", 2), "é…")
    equal(core.pad_right("漢", 4, "."), "漢..")
    expect_error(core.pad_right("x", 4, "漢"))
    expect_error(core.wrap_items({ "a\nb" }, 6, " "))
    expect_error(core.format_aligned_columns({ { "x" } }, { separator = "\n" }))
end

local function test_random_id()
    equal(#assert(core.generate_random_id()), 32)
    with_override(uv, "random", function()
        return nil, "unavailable", "EIO"
    end, function()
        assert(expect_error(core.generate_random_id()):match("^EIO:"))
    end)
end

test_layout()
test_random_id()
print("PASS Core collections, text layout and randomness")
