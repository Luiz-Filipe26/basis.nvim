vim.opt.runtimepath:prepend(vim.uv.cwd())
local filesystem = require("basis.filesystem")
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
    local canonical_base = assert(filesystem.canonicalize_path("", base))
    equal(filesystem.resolve_absolute_path("../missing", base), base .. "/../missing")
    equal(filesystem.resolve_absolute_path("~", base), assert(uv.os_homedir()):gsub(windows and "\\" or "^$", "/"))
    equal(filesystem.canonicalize_path("missing", base), nil)
    equal(filesystem.get_relative_path(base .. "/sub", base .. "/other"), "../other")
    equal(filesystem.get_relative_path(base .. "/sub/..", base), ".")
    expect_error(filesystem.resolve_absolute_path("a", "relative"))
    expect_error(filesystem.resolve_absolute_path("bad\0path", base))

    if windows then
        equal(filesystem.resolve_absolute_path("C:dir\\file", "C:\\project"), "C:/project/dir/file")
        equal(filesystem.resolve_absolute_path("\\dir\\file", "C:\\project"), "C:/dir/file")
        equal(filesystem.resolve_absolute_path("\\dir", "//server/share/project"), "//server/share/dir")
        equal(filesystem.resolve_absolute_path("\\\\server\\share\\name", base), "//server/share/name")
        equal(filesystem.get_relative_path("C:/ROOT/Left", "c:/root/RIGHT"), "../RIGHT")
        equal(filesystem.get_relative_path("C:/one", "D:/two"), nil)
        equal(filesystem.get_relative_path("//server/share/one", "//server/SHARE/two"), "../two")
        expect_error(filesystem.resolve_absolute_path("D:relative", "C:/base"))
    else
        equal(filesystem.resolve_absolute_path("a\\b", base), base .. "/a\\b")
    end

    assert(filesystem.create_file_exclusively(path, "a\0b"))
    equal(read_file(path), "a\0b")
    local collision, collision_issue = filesystem.create_file_exclusively(path, "other")
    assert(expect_error(collision, collision_issue):match("^EEXIST:"))
    equal(read_file(path), "a\0b")
    assert(filesystem.replace_file_atomically(path, "updated", { mode = 420 }))
    equal(read_file(path), "updated")
    if not windows then
        equal(assert(uv.fs_stat(path)).mode % 512, 420)
    end
    assert(filesystem.create_file_exclusively(base .. "/.hidden", "hidden"))
    equal(filesystem.get_path_info("sub", base).type, "directory")
    equal(filesystem.get_path_info("missing", base), nil)
    assert(filesystem.canonicalize_path("main.c", base) == canonical_base .. "/main.c")
    expect_error(filesystem.replace_file_atomically(base .. "/no-parent/path", "x"))
    expect_error(filesystem.replace_file_atomically(base .. "/sub", "x"))
    expect_error(filesystem.replace_file_atomically(path, "x", { mode = 1000 }))

    expect_error(filesystem.find_path_candidates("bad\0path", base))
    expect_error(filesystem.find_path_candidates("sub/bad\0path", base))
    local candidates = assert(filesystem.find_path_candidates("", base))
    equal(
        vim.tbl_map(function(item)
            return item.name
        end, candidates),
        { "main.c", "sub" }
    )
    equal(candidates[2].path, windows and "sub\\" or "sub/")
    equal(assert(filesystem.find_path_candidates(".", base)), {
        { name = ".", path = ".", kind = "directory" },
        { name = "..", path = "..", kind = "directory" },
        { name = ".hidden", path = ".hidden", kind = "file" },
    })
    equal(assert(filesystem.find_path_candidates("..", base, { kind = "directory" })), {
        { name = "..", path = "..", kind = "directory" },
    })
    local directory = windows and "sub\\" or "sub/"
    equal(assert(filesystem.find_path_candidates(directory .. ".", base, { kind = "directory" })), {
        { name = ".", path = directory .. ".", kind = "directory" },
        { name = "..", path = directory .. "..", kind = "directory" },
    })
    equal(assert(filesystem.find_path_candidates(".", base, { kind = "file" })), {
        { name = ".hidden", path = ".hidden", kind = "file" },
    })
    equal(#assert(filesystem.find_path_candidates("M", base)), windows and 1 or 0)
    equal(#assert(filesystem.find_path_candidates("missing/", base)), 0)
    equal(#assert(filesystem.find_path_candidates("sub/", base)), 0)
    local similar = root .. "/with space [literal] xasidey"
    assert(uv.fs_mkdir(similar, 448))
    assert(filesystem.create_file_exclusively(similar .. "/false-match.c", ""))
    local matches = assert(filesystem.expand_glob("*.c", base, { prefer_literal = true }))
    equal(
        vim.tbl_map(function(item)
            return item:gsub("\\", "/")
        end, matches),
        { path }
    )
    equal(assert(filesystem.expand_glob("main.c", base, { prefer_literal = true })), { path })
    equal(assert(filesystem.expand_glob("*.h", base)), {})

    if not windows then
        local link = base .. "/link"
        assert(filesystem.replace_symlink_atomically(link, "missing"))
        equal(uv.fs_readlink(link), "missing")
        equal(filesystem.get_path_info("link", base), nil)
        equal(filesystem.get_path_info("link", base, false).type, "link")
        assert(expect_error(filesystem.create_file_exclusively(link, "x")):match("^EEXIST:"))
        assert(filesystem.replace_symlink_atomically(link, "main.c"))
        equal(read_file(link), "updated")
        expect_error(filesystem.replace_symlink_atomically(path, "missing"))
        assert(filesystem.replace_file_atomically(link, "link replaced"))
        equal(read_file(link), "link replaced")
        equal(read_file(path), "updated")
    end

    with_override(uv, "fs_write", function()
        return 0
    end, function()
        assert(expect_error(filesystem.replace_file_atomically(path, "changed")):match("^EIO:"))
        equal(read_file(path), "updated")
    end)
    with_override(uv, "fs_rename", function()
        return nil, "denied", "EACCES"
    end, function()
        assert(expect_error(filesystem.replace_file_atomically(path, "changed")):match("^EACCES:"))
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
        assert(expect_error(filesystem.create_file_exclusively(race_path, "lost")):match("^EEXIST:"))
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

local root = assert(uv.fs_mkdtemp(vim.fn.tempname() .. "-XXXXXX")):gsub("\\", "/")
local ok, issue = xpcall(function()
    test_files(root)
end, debug.traceback)
assert(vim.fn.delete(root, "rf") == 0)
assert(ok, issue)
print("PASS Filesystem paths, candidates, globs and atomic publication")
