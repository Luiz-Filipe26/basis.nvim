vim.opt.runtimepath:prepend(vim.uv.cwd())
local core = require("basis.core")
local uv = vim.uv
local windows = vim.fn.has("win32") == 1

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

local function read_file(path)
    local fd = assert(uv.fs_open(path, "r", 0))
    local data = assert(uv.fs_read(fd, assert(uv.fs_fstat(fd)).size, 0))
    assert(uv.fs_close(fd))
    return data
end

local function test_files(root)
    local base = root .. "/with space [literal] {aside}"
    assert(uv.fs_mkdir(base, 448))
    assert(uv.fs_mkdir(base .. "/sub", 448))
    local path = base .. "/main.c"
    local canonical_base = assert(core.canonicalize_path("", base))
    equal(core.resolve_absolute_path("../missing", base), base .. "/../missing")
    equal(core.resolve_absolute_path("~", base), assert(uv.os_homedir()):gsub(windows and "\\" or "^$", "/"))
    equal(core.canonicalize_path("missing", base), nil)
    equal(core.get_relative_path(base .. "/sub", base .. "/other"), "../other")
    equal(core.get_relative_path(base .. "/sub/..", base), ".")
    expect_error(core.resolve_absolute_path("a", "relative"))
    expect_error(core.resolve_absolute_path("bad\0path", base))

    if windows then
        equal(core.resolve_absolute_path("C:dir\\file", "C:\\project"), "C:/project/dir/file")
        equal(core.resolve_absolute_path("\\dir\\file", "C:\\project"), "C:/dir/file")
        equal(core.resolve_absolute_path("\\dir", "//server/share/project"), "//server/share/dir")
        equal(core.resolve_absolute_path("\\\\server\\share\\name", base), "//server/share/name")
        equal(core.get_relative_path("C:/ROOT/Left", "c:/root/RIGHT"), "../RIGHT")
        equal(core.get_relative_path("C:/one", "D:/two"), nil)
        equal(core.get_relative_path("//server/share/one", "//server/SHARE/two"), "../two")
        expect_error(core.resolve_absolute_path("D:relative", "C:/base"))
    else
        equal(core.resolve_absolute_path("a\\b", base), base .. "/a\\b")
    end

    assert(core.create_file_exclusively(path, "a\0b"))
    equal(read_file(path), "a\0b")
    local collision, collision_issue = core.create_file_exclusively(path, "other")
    assert(expect_error(collision, collision_issue):match("^EEXIST:"))
    equal(read_file(path), "a\0b")
    assert(core.replace_file_atomically(path, "updated", { mode = 420 }))
    equal(read_file(path), "updated")
    if not windows then
        equal(assert(uv.fs_stat(path)).mode % 512, 420)
    end
    assert(core.create_file_exclusively(base .. "/.hidden", "hidden"))
    equal(core.get_path_info("sub", base).type, "directory")
    equal(core.get_path_info("missing", base), nil)
    assert(core.canonicalize_path("main.c", base) == canonical_base .. "/main.c")
    expect_error(core.replace_file_atomically(base .. "/no-parent/path", "x"))
    expect_error(core.replace_file_atomically(base .. "/sub", "x"))
    expect_error(core.replace_file_atomically(path, "x", { mode = 1000 }))

    expect_error(core.find_path_candidates("bad\0path", base))
    expect_error(core.find_path_candidates("sub/bad\0path", base))
    local candidates = assert(core.find_path_candidates("", base))
    equal(
        vim.tbl_map(function(item)
            return item.name
        end, candidates),
        { "main.c", "sub" }
    )
    equal(candidates[2].path, windows and "sub\\" or "sub/")
    equal(#assert(core.find_path_candidates(".", base)), 1)
    equal(#assert(core.find_path_candidates("M", base)), windows and 1 or 0)
    equal(#assert(core.find_path_candidates("missing/", base)), 0)
    equal(#assert(core.find_path_candidates("sub/", base)), 0)
    local similar = root .. "/with space [literal] xasidey"
    assert(uv.fs_mkdir(similar, 448))
    assert(core.create_file_exclusively(similar .. "/false-match.c", ""))
    local matches = assert(core.expand_glob("*.c", base, { prefer_literal = true }))
    equal(
        vim.tbl_map(function(item)
            return item:gsub("\\", "/")
        end, matches),
        { path }
    )
    equal(assert(core.expand_glob("main.c", base, { prefer_literal = true })), { path })
    equal(assert(core.expand_glob("*.h", base)), {})

    if not windows then
        local link = base .. "/link"
        assert(core.replace_symlink_atomically(link, "missing"))
        equal(uv.fs_readlink(link), "missing")
        equal(core.get_path_info("link", base), nil)
        equal(core.get_path_info("link", base, false).type, "link")
        assert(expect_error(core.create_file_exclusively(link, "x")):match("^EEXIST:"))
        assert(core.replace_symlink_atomically(link, "main.c"))
        equal(read_file(link), "updated")
        expect_error(core.replace_symlink_atomically(path, "missing"))
        assert(core.replace_file_atomically(link, "link replaced"))
        equal(read_file(link), "link replaced")
        equal(read_file(path), "updated")
    end

    with_override(uv, "fs_write", function()
        return 0
    end, function()
        assert(expect_error(core.replace_file_atomically(path, "changed")):match("^EIO:"))
        equal(read_file(path), "updated")
    end)
    with_override(uv, "fs_rename", function()
        return nil, "denied", "EACCES"
    end, function()
        assert(expect_error(core.replace_file_atomically(path, "changed")):match("^EACCES:"))
        equal(read_file(path), "updated")
    end)
    local hardlink = uv.fs_link
    local race_path = base .. "/race"
    with_override(uv, "fs_link", function(staged, destination)
        assert(destination == race_path)
        local fd = assert(uv.fs_open(destination, "wx", 420))
        assert(uv.fs_write(fd, "winner", 0))
        assert(uv.fs_close(fd))
        return hardlink(staged, destination)
    end, function()
        assert(expect_error(core.create_file_exclusively(race_path, "lost")):match("^EEXIST:"))
        equal(read_file(race_path), "winner")
    end)
    local scan = assert(uv.fs_scandir(base))
    while true do
        local name = uv.fs_scandir_next(scan)
        if not name then
            break
        end
        assert(not name:match("^%.basis%-"), name)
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

local root = assert(uv.fs_mkdtemp(vim.fn.tempname() .. "-XXXXXX")):gsub("\\", "/")
local ok, issue = xpcall(function()
    test_files(root)
    test_layout()
    test_random_id()
end, debug.traceback)
assert(vim.fn.delete(root, "rf") == 0)
assert(ok, issue)
print("PASS Core collections, text layout, randomness and filesystem")
