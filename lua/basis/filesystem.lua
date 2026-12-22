local uv = vim.uv
local IS_WINDOWS = vim.fn.has("win32") == 1
local FILE_MODE = tonumber("666", 8)

---@class BasisPathCandidate
---@field name string Entry basename.
---@field path string Completed input in the caller's notation. Traversable entries end in a separator, except "." and "..".
---@field kind string libuv file type, following readable symlinks.

---@class BasisPathCandidateOptions
---@field kind? "file"|"directory" With file, include directories for traversal.
---@field include_hidden? boolean Include dot names even when the partial entry does not start with a dot.

---@class BasisGlobOptions
---@field prefer_literal? boolean Return the existing literal entry alone before attempting glob expansion.

---@class BasisFilePublicationOptions
---@field mode? integer Exact POSIX permission bits for the new file. When absent, use 0666 subject to umask.

---@class BasisSymlinkOptions
---@field directory? boolean Mark the symlink as a directory link on Windows.

local M, P

---@class BasisFilesystem
M = {
    ---Resolve a path against an explicit absolute directory without checking existence.
    ---Expands ~ and ~/; preserves dot segments; returns slash separators on Windows.
    ---A drive-relative Windows path requires a base on that same drive.
    ---@param path string Empty means the base directory.
    ---@param base string Absolute path using this host's path syntax.
    ---@return string? path
    ---@return string? error
    resolve_absolute_path = function(path, base)
        local resolved, issue = P.resolve_path_parts(path, base)
        return resolved, issue
    end,

    ---Resolve a path and ask the filesystem for its canonical existing target.
    ---Returns nil without error for ENOENT, including dangling links.
    ---@param path string
    ---@param base string Absolute base directory.
    ---@return string? canonical_path
    ---@return string? error
    canonicalize_path = function(path, base)
        local absolute, issue = M.resolve_absolute_path(path, base)
        if not absolute then
            return nil, issue
        end
        local realpath, message, code = uv.fs_realpath(absolute)
        if not realpath then
            if code == "ENOENT" then
                return nil
            end
            return nil, P.format_native_error(message, code)
        end
        return IS_WINDOWS and (realpath:gsub("\\", "/")) or realpath
    end,

    ---Return the lexical path from an absolute base directory to an absolute target.
    ---Collapses dot segments lexically; returns nil without error across volumes.
    ---Canonicalize both paths first when filesystem identity matters.
    ---@param base string
    ---@param target string
    ---@return string? relative_path
    ---@return string? error
    get_relative_path = function(base, target)
        local from, base_issue = P.split_lexical_path(base)
        if not from then
            return nil, base_issue
        end
        local to, target_issue = P.split_lexical_path(target)
        if not to then
            return nil, target_issue
        end
        if P.get_path_comparison_key(from.root) ~= P.get_path_comparison_key(to.root) then
            return nil
        end

        local base_parts, target_parts = from.segments, to.segments
        local common = 0
        while
            common < #base_parts
            and common < #target_parts
            and P.get_path_comparison_key(base_parts[common + 1])
                == P.get_path_comparison_key(target_parts[common + 1])
        do
            common = common + 1
        end
        local relative = {}
        for _ = common + 1, #base_parts do
            relative[#relative + 1] = ".."
        end
        for index = common + 1, #target_parts do
            relative[#relative + 1] = target_parts[index]
        end
        return #relative == 0 and "." or table.concat(relative, "/")
    end,

    ---Inspect a path relative to base. Missing entries return nil without error.
    ---Use follow_links=false to inspect the directory entry even if its link target is missing.
    ---@param path string
    ---@param base string Absolute base directory.
    ---@param follow_links? boolean Defaults to true.
    ---@return uv.fs_stat.result? stat
    ---@return string? error
    get_path_info = function(path, base, follow_links)
        local absolute, issue = M.resolve_absolute_path(path, base)
        if not absolute then
            return nil, issue
        end
        local stat_path = follow_links == false and uv.fs_lstat or uv.fs_stat
        local stat, message, code = stat_path(absolute)
        if not stat and code ~= "ENOENT" then
            return nil, P.format_native_error(message, code)
        end
        return stat
    end,

    ---List entries matching the final partial segment. Preserve the typed separator style.
    ---A final "." or ".." prefix also matches those directory paths when the requested kind allows them.
    ---Matches case-insensitively on Windows. Missing directories yield an empty list.
    ---@param prefix string
    ---@param base string Absolute base directory.
    ---@param options? BasisPathCandidateOptions
    ---@return BasisPathCandidate[]? candidates
    ---@return string? error If the prefix or base is invalid or scanning fails.
    find_path_candidates = function(prefix, base, options)
        if prefix:find("%z") then
            return nil, "Paths cannot contain NUL"
        end
        local directory, partial = P.split_path_prefix(prefix)
        local absolute, issue = M.resolve_absolute_path(directory, base)
        if not absolute then
            return nil, issue
        end
        local candidates = {}
        local scan, message, code = uv.fs_scandir(absolute)
        if not scan then
            if code == "ENOENT" or code == "ENOTDIR" then
                return candidates
            end
            return nil, P.format_native_error(message, code)
        end
        local separator = directory:match(IS_WINDOWS and "([/\\])$" or "(/)$") or (IS_WINDOWS and "\\" or "/")
        local match_prefix = P.get_path_comparison_key(partial)
        local show_hidden = (options and options.include_hidden) or partial:sub(1, 1) == "."
        local kind = options and options.kind

        if (partial == "." or partial == "..") and (not kind or kind == "directory") then
            for _, name in ipairs({ ".", ".." }) do
                if vim.startswith(name, partial) then
                    local path = directory .. name
                    local stat, stat_issue = M.get_path_info(path, base)
                    if stat_issue then
                        return nil, stat_issue
                    end
                    if stat and stat.type == "directory" then
                        candidates[#candidates + 1] = { name = name, path = path, kind = "directory" }
                    end
                end
            end
        end

        while true do
            local name, entry_type, scan_code = uv.fs_scandir_next(scan)
            if not name then
                if entry_type then
                    return nil, P.format_native_error(entry_type, scan_code)
                end
                break
            end
            if
                vim.startswith(P.get_path_comparison_key(name), match_prefix) and (show_hidden or name:sub(1, 1) ~= ".")
            then
                if not entry_type or entry_type == "link" then
                    local stat, stat_message, stat_code = uv.fs_stat(P.join_path(absolute, name))
                    if not stat and stat_code ~= "ENOENT" then
                        return nil, P.format_native_error(stat_message, stat_code)
                    end
                    entry_type = stat and stat.type or entry_type
                end
                if entry_type and (not kind or entry_type == kind or entry_type == "directory") then
                    local suffix = entry_type == "directory" and separator or ""
                    candidates[#candidates + 1] = { name = name, path = directory .. name .. suffix, kind = entry_type }
                end
            end
        end
        table.sort(candidates, function(left, right)
            return left.path < right.path
        end)
        return candidates
    end,

    ---Expand a native Neovim glob with a literal base directory and return absolute matches.
    ---Returns an empty list for no matches, using Neovim's globbing and symlink semantics.
    ---@param pattern string
    ---@param base string Absolute base directory.
    ---@param options? BasisGlobOptions
    ---@return string[]? matches
    ---@return string? error
    expand_glob = function(pattern, base, options)
        local absolute, issue, literal_prefix, tail = P.resolve_path_parts(pattern, base)
        if not absolute then
            return nil, issue
        end
        if options and options.prefer_literal then
            local entry, message, code = uv.fs_lstat(absolute)
            if entry then
                return { absolute }
            end
            if code ~= "ENOENT" and code ~= "ENOTDIR" and not (IS_WINDOWS and code == "EINVAL") then
                return nil, P.format_native_error(message, code)
            end
        end
        assert(literal_prefix and tail)
        return P.expand_native_glob(literal_prefix, tail)
    end,

    ---Atomically publish a new regular file or replace a regular file or symlink.
    ---The parent must exist. Replaces the directory entry, not a symlink target.
    ---@param path string Absolute destination path.
    ---@param content string Raw bytes.
    ---@param options? BasisFilePublicationOptions
    ---@return true? published
    ---@return string? error
    replace_file_atomically = function(path, content, options)
        return P.publish_file(path, content, options, false)
    end,

    ---Atomically create a regular file, failing if any entry occupies the destination.
    ---The filesystem must support hard links in the parent directory.
    ---@param path string Absolute destination path.
    ---@param content string Raw bytes.
    ---@param options? BasisFilePublicationOptions
    ---@return true? published
    ---@return string? error
    create_file_exclusively = function(path, content, options)
        return P.publish_file(path, content, options, true)
    end,

    ---Atomically create or replace a symlink. A non-symlink destination is an error.
    ---The target is stored as supplied. Relative targets refer to the destination's parent.
    ---@param path string Absolute destination path.
    ---@param target string
    ---@param options? BasisSymlinkOptions
    ---@return true? published
    ---@return string? error
    replace_symlink_atomically = function(path, target, options)
        if target == "" or target:find("%z") then
            return nil, "Invalid symlink target"
        end
        return P.stage_and_publish_entry(path, "symlink", function(temporary)
            local flags = options and options.directory and { dir = true } or nil
            local created, message, code = uv.fs_symlink(target, temporary, flags)
            if not created then
                return nil, P.format_native_error(message, code)
            end
            return true
        end)
    end,
}

P = {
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

    ---@param base string
    ---@param segment string
    ---@return string
    join_path = function(base, segment)
        if base == "" then
            return segment
        end
        if segment == "" then
            return base
        end
        return base .. (base:sub(-1) == "/" and "" or "/") .. segment
    end,

    ---@param prefix string Literal prefix, with slash separators on Windows.
    ---@param pattern string Native glob syntax.
    ---@return string[]
    expand_native_glob = function(prefix, pattern)
        if not IS_WINDOWS then
            local escaped = vim.fn.escape(prefix, "*?[]{}\\")
            return vim.fn.glob(P.join_path(escaped, pattern), true, true)
        end

        -- Windows treats backslash as a separator. Native globbing also interprets braces
        -- inside bracket expressions. Match those characters broadly, then retain only
        -- results with the requested literal directory prefix.
        local escaped = prefix:gsub("[%[%]{}]", { ["["] = "[[]", ["]"] = "[]]", ["{"] = "?", ["}"] = "?" })
        local directory_prefix = prefix:sub(-1) == "/" and prefix or prefix .. "/"
        local require_literal_prefix = prefix:find("[{}]") ~= nil
        local matches = {}
        for _, native in ipairs(vim.fn.glob(P.join_path(escaped, pattern), true, true)) do
            local path = native:gsub("\\", "/")
            if
                not require_literal_prefix
                or vim.startswith(P.get_path_comparison_key(path), P.get_path_comparison_key(directory_prefix))
            then
                matches[#matches + 1] = path
            end
        end
        return matches
    end,

    ---@param path string
    ---@return string
    get_path_comparison_key = function(path)
        return IS_WINDOWS and vim.fn.tolower(path) or path
    end,

    ---@param path string
    ---@return string? root
    ---@return string? tail
    split_absolute_path = function(path)
        if IS_WINDOWS then
            local root, tail = path:match("^(%a:/)(.*)$")
            if root then
                return root, tail
            end
            root, tail = path:match("^(//[^/]+/[^/]+)/*(.*)$")
            return root, tail
        end
        if path:sub(1, 1) == "/" then
            return "/", (path:gsub("^/+", ""))
        end
    end,

    ---@param path string
    ---@return boolean
    is_absolute_path = function(path)
        if IS_WINDOWS then
            path = path:gsub("\\", "/")
        end
        return P.split_absolute_path(path) ~= nil
    end,

    ---Return the resolved spelling and the separate literal prefix for native glob escaping.
    ---@param path string
    ---@param base string
    ---@return string? absolute
    ---@return string? error
    ---@return string? literal_prefix
    ---@return string? tail
    resolve_path_parts = function(path, base)
        if path:find("%z") or base:find("%z") then
            return nil, "Paths cannot contain NUL"
        end
        if IS_WINDOWS then
            path, base = path:gsub("\\", "/"), base:gsub("\\", "/")
        end
        local base_root = P.split_absolute_path(base)
        if not base_root then
            return nil, "Base path must be absolute"
        end
        if path == "~" or path:sub(1, 2) == "~/" then
            local home, message, code = uv.os_homedir()
            if not home then
                return nil, P.format_native_error(message, code)
            end
            if IS_WINDOWS then
                home = home:gsub("\\", "/")
            end
            local tail = path:sub(3)
            return P.join_path(home, tail), nil, home, tail
        end
        if P.split_absolute_path(path) then
            return path, nil, "", path
        end
        if IS_WINDOWS then
            if path:sub(1, 2) == "//" then
                return nil, "UNC path requires a server and share"
            end
            if path:sub(1, 1) == "/" then
                local tail = path:gsub("^/+", "")
                return P.join_path(base_root, tail), nil, base_root, tail
            end
            local drive, tail = path:match("^(%a:)(.*)$")
            if drive then
                if P.get_path_comparison_key(drive .. "/") ~= P.get_path_comparison_key(base_root) then
                    return nil, "Drive-relative path requires a base on the same drive"
                end
                path = tail
            end
        end
        return P.join_path(base, path), nil, base, path
    end,

    ---@param path string
    ---@return { root: string, segments: string[] }? path
    ---@return string? error
    split_lexical_path = function(path)
        if path:find("%z") then
            return nil, "Paths cannot contain NUL"
        end
        if IS_WINDOWS then
            path = path:gsub("\\", "/")
        end
        local root, tail = P.split_absolute_path(path)
        if not root or not tail then
            return nil, "Both paths must be absolute"
        end
        local parts = {}
        for segment in tail:gmatch("[^/]+") do
            if segment == ".." then
                parts[#parts] = nil
            elseif segment ~= "." then
                parts[#parts + 1] = segment
            end
        end
        return { root = root, segments = parts }
    end,

    ---@param prefix string
    ---@return string directory
    ---@return string partial
    split_path_prefix = function(prefix)
        if not IS_WINDOWS then
            return prefix:match("^(.-)([^/]*)$")
        end
        local directory, partial = prefix:match("^(.-)([^/\\]*)$")
        if directory == "" then
            local drive, tail = prefix:match("^(%a:)(.*)$")
            if drive then
                return drive, tail
            end
        end
        return directory, partial
    end,

    ---@param path string
    ---@param content string
    ---@param options? BasisFilePublicationOptions
    ---@param exclusive boolean
    ---@return true? published
    ---@return string? error
    publish_file = function(path, content, options, exclusive)
        local mode = options and options.mode
        if mode and (mode < 0 or mode > tonumber("777", 8)) then
            return nil, "Permission bits must be within 0000..0777"
        end
        return P.stage_and_publish_entry(path, exclusive and "exclusive" or "file", function(temporary)
            local fd, message, code = uv.fs_open(temporary, "wx", FILE_MODE)
            if not fd then
                return nil, P.format_native_error(message, code)
            end
            local called, written, issue = pcall(P.write_file_contents, fd, content, mode)
            local closed, close_message, close_code = uv.fs_close(fd)
            if not called then
                error(written, 0)
            end
            if not written then
                return nil, issue
            end
            if not closed then
                return nil, P.format_native_error(close_message, close_code)
            end
            return true
        end)
    end,

    ---@param fd integer
    ---@param content string
    ---@param mode? integer
    ---@return true? written
    ---@return string? error
    write_file_contents = function(fd, content, mode)
        local count, message, code = uv.fs_write(fd, content, 0)
        if not count then
            return nil, P.format_native_error(message, code)
        end
        if count ~= #content then
            return nil, "EIO: Incomplete file write"
        end
        if mode then
            local changed, chmod_message, chmod_code = uv.fs_fchmod(fd, mode)
            if not changed then
                return nil, P.format_native_error(chmod_message, chmod_code)
            end
        end
        return true
    end,

    ---@param path string
    ---@param policy "exclusive"|"file"|"symlink"
    ---@param stage fun(temporary: string): true?, string?
    ---@return true? published
    ---@return string? error
    stage_and_publish_entry = function(path, policy, stage)
        if not P.is_absolute_path(path) or path:find("%z") or path:match(IS_WINDOWS and "[/\\]$" or "/$") then
            return nil, "Publication requires an absolute destination with a final filename"
        end
        local entry, message, code = uv.fs_lstat(path)
        if not entry and code ~= "ENOENT" then
            return nil, P.format_native_error(message, code)
        end
        if entry then
            local compatible = entry.type == "link" or (policy == "file" and entry.type == "file")
            if policy == "exclusive" or not compatible then
                return nil, "EEXIST: Incompatible destination entry"
            end
        end
        local parent = vim.fs.dirname(path)
        local staging, staging_message, staging_code = uv.fs_mkdtemp(P.join_path(parent, ".basis-XXXXXX"))
        if not staging then
            return nil, P.format_native_error(staging_message, staging_code)
        end
        ---@cast staging string
        local temporary = P.join_path(staging, "entry")
        local called, published, issue = pcall(function()
            local staged, stage_issue = stage(temporary)
            if not staged then
                return nil, stage_issue
            end
            local publish = policy == "exclusive" and uv.fs_link or uv.fs_rename
            local ok, publish_message, publish_code = publish(temporary, path)
            if not ok then
                return nil, P.format_native_error(publish_message, publish_code)
            end
            return true
        end)
        local removed, unlink_message, unlink_code = uv.fs_unlink(temporary)
        local cleaned, cleanup_message, cleanup_code = uv.fs_rmdir(staging)
        local cleanup_error
        if not removed and unlink_code ~= "ENOENT" then
            cleanup_error = P.format_native_error(unlink_message, unlink_code)
        elseif not cleaned then
            cleanup_error = P.format_native_error(cleanup_message, cleanup_code)
        end
        if not called then
            error(published, 0)
        end
        if cleanup_error then
            if issue then
                return nil, issue .. "\nStaging cleanup failed: " .. cleanup_error
            end
            return nil, cleanup_error .. (published and " (destination was published)" or "")
        end
        return published, issue
    end,
}

return M
