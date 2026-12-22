# Basis

Basis is a Neovim infrastructure library for plugin and configuration authors. It provides common operations for text layout, editor state, filesystem publication, and other technical tasks. Callers own their application state, choose their interaction policies, and decide how to present errors.

## Installation

Add this repository to Neovim's runtimepath with your plugin manager or a native package. Basis requires Neovim 0.11.0 or newer and has no plugin dependencies. Require the modules you need directly.

```lua
local core = require("basis.core")
local filesystem = require("basis.filesystem")
local editor = require("basis.nvim")
```

`basis.core` provides general-purpose operations for collections, text, and visual layout. `basis.filesystem` works with paths, directory entries, and file publication. `basis.nvim` works with the editor and its services, including buffers, windows, input, scheduling, quickfix, and LSP.

## Conventions

- Buffer lines and sequence indices start at **one**. Buffer columns start at **zero** and count **bytes**. Ends of text spans are exclusive. Basis converts row indices where native Neovim APIs expect zero-based rows.
- Display widths count screen cells. Tabs and Unicode widths are measured with Neovim's current display settings. Byte spans identify the original text, even when screen width differs.
- A call with an expected failure returns `nil, error`. An expected absence returns `nil` with no error. A successful mutation with a fallible contract returns `true`. A function without an expected failure can return a value or perform its documented effect without a result.
- Errors are strings. When an error begins with a code such as `EEXIST:`, use that code to distinguish the case and use the remaining text for display. Messages may change. Unexpected errors propagate. Native buffer, window, and namespace APIs retain their requirements for valid handles, options, and execution context.
- The library does not notify, prompt, or install application-level mappings. Operations that affect focus, buffers, or the filesystem document those effects.

## Examples

Format columns and use the same layout to highlight an individual cell.

```lua
local core = require("basis.core")
local nvim = require("basis.nvim")
local layout = assert(core.format_aligned_columns({
    { "Build", "Ready" },
    { "Tests", "Passed" },
}, { separator = "  " }))

local buffer = nvim.create_display_buffer()
nvim.replace_buffer_lines(buffer, layout.lines)
local marks = nvim.create_namespace()
local status = layout.items[2][2]
marks:highlight(buffer, {
    row = 2,
    start_column = status.start_column,
    end_column = status.end_column,
    hl_group = "DiagnosticOk",
})
```

Publish raw bytes while leaving existing destinations intact.

```lua
local filesystem = require("basis.filesystem")
local path = assert(filesystem.resolve_absolute_path("build.sh", "/home/me/project"))
local ok, issue = filesystem.create_file_exclusively(path, "#!/bin/sh\nprintf '%s\\n' ready\n", { mode = 493 })
if not ok then
    local code = issue:match("^([A-Z][A-Z0-9_]*):")
    -- Handle the collision or other failure in the caller.
end
```

## API reference

The [Lua source for basis.core](lua/basis/core.lua) and [Lua source for basis.nvim](lua/basis/nvim.lua) include LuaLS annotations and operation-level contracts.

### `basis.core`

#### Numbers, collections, text, and encoding

| Operation | Contract |
| --- | --- |
| `clamp(value, minimum?, maximum?)` | Apply inclusive bounds. NaN and inverted bounds are errors. |
| `offset_circular_index(index, count, offset)` | Move within a nonempty one-based sequence, wrapping in either direction. The initial index must be in range. |
| `deduplicate_strings(strings)` | Return the distinct strings in first-occurrence order. |
| `create_set_from_list(values)` | Build a membership table using Lua key identity. NaN is an error. |
| `compact_sparse_sequence(entries)` | Read integer keys in increasing order into a dense list. Zero and negative keys are included. |
| `replace_control_characters_with_spaces(text)` | Replace each byte matched by Lua's `%c` with one ASCII space, including tabs and both bytes in CRLF. |
| `is_blank_line(text)` | Test for empty text or whitespace as defined by Lua's `%s` and its locale. |
| `format_decimal_literal(number)` | Write a finite number as a plain decimal with a dot, preserving numeric round trips and negative zero. |
| `decode_hex_color(literal)` · `encode_hex_color(channels)` | Convert between byte channels and `#RRGGBB` or `#RRGGBBAA`. Encoding is uppercase. |
| `composite_rgba(foreground, background)` | Blend straight-alpha RGBA over opaque RGB and round the resulting channels to the nearest byte. |
| `quote_posix_shell_argument(argument)` | Quote one literal shell word, including empty strings and embedded apostrophes. NUL is an error. |
| `quote_batch_argument(argument)` | Quote one argument for direct invocation of a CRT-style executable from a batch file. Use delayed expansion off and a single command expansion pass. CR, LF, and NUL are errors. |

Quoting returns script text. To launch a process from Neovim, pass an argument list directly to `vim.system` or `jobstart`. The batch contract covers arguments to a direct executable invocation. `CALL`, pipelines, additional expansion passes, assignment syntax, and programs with their own command-line parser require their own handling.

#### Randomness

| Operation | Contract |
| --- | --- |
| `generate_random_id()` | Return 32 lowercase hex digits from 16 bytes of libuv randomness, or an error on entropy failure. |

#### Text layout

| Operation | Contract |
| --- | --- |
| `abbreviate_text(text, max_width, prefix?)` | Fit a line from screen column zero, preserving the prefix and adding an ellipsis when needed. Returns `nil` if the prefix and ellipsis cannot fit. Cuts at Neovim character boundaries with combining marks grouped. |
| `pad_right(text, width, fill?)` | Pad with a one-cell character. Text already at or over the width is kept as supplied. |
| `format_aligned_columns(rows, options?)` | Align starting columns across ragged rows, using `separator` and `indent`. Uses actual cell starts to measure tabs and leaves the final cell of each row unpadded. |
| `wrap_items(items, width, separator)` | Pack whole items by screen width. An item wider than the bound occupies its own line intact. |
| `find_text_layout_item(layout, index)` | Look up an original one-based item index and return `{ row, span }`. An index beyond the layout returns `nil`. |
| `get_max_display_width(lines)` | Find the largest width across lines, measuring each from column zero. |

Layout producers return `{ lines, items }`, where `items[row][index]` records `text`, `start_column`, and `end_column`. Text passed to the layout and abbreviation functions must be single-line. Width and offset measurements use Neovim's character and screen model, with the current tab and width settings.

### `basis.filesystem`

| Operation | Contract |
| --- | --- |
| `resolve_absolute_path(path, base)` | Resolve text against an absolute base directory without checking existence. Expands the current user's tilde and preserves dot segments. |
| `canonicalize_path(path, base)` | Resolve the existing physical path through libuv, following symlinks. A missing target returns `nil`. |
| `get_relative_path(base, target)` | Compute a lexical path between absolute paths, including `..` and sibling directories. Different Windows volumes return `nil`. |
| `get_path_info(path, base, follow_links?)` | Return libuv stat information. Pass `false` to inspect the entry itself, including a dangling symlink. ENOENT returns `nil`. |
| `find_path_candidates(prefix, base, options?)` | Match the partial last segment and return sorted `{ name, path, kind }` records. Accepts `kind` and `include_hidden`. Directories are included for file completion. A final `.` or `..` also matches those entries without a trailing separator when the requested kind accepts directories. Missing or non-directory prefixes produce an empty list. |
| `expand_glob(pattern, base, options?)` | Expand using Neovim with an explicitly supplied literal base. `prefer_literal = true` returns a matching literal entry before interpreting the glob. Returns absolute matches and uses Neovim's empty list for no matches. |
| `replace_file_atomically(path, content, options?)` | Publish a regular file at a missing destination or replace a regular file or a symlink entry. |
| `create_file_exclusively(path, content, options?)` | Publish a regular file only if there is no entry at the destination. Uses a hard link to enforce exclusive creation at publication time. |
| `replace_symlink_atomically(path, target, options?)` | Publish a symlink at an unused or symlink destination. Pass `directory = true` when publishing a directory link on Windows. |

On Windows, resolved paths and glob results use forward slashes. Completion preserves the spelling of the typed directory and its final separator. Volume-rooted paths resolve against the base volume or UNC share. Drive-relative paths require a base on that drive. Lookup compares candidate names case-insensitively on Windows and case-sensitively on Unix. Tilde expansion covers `~` and the current user's home prefix. Lexical relativization collapses dot segments and compares path components. Use canonicalization before it when physical identity matters.

Publication takes an absolute destination whose parent already exists. The new entry is staged in a temporary directory under that parent. Replacement uses rename, and exclusive creation links the staged file to the destination. A replaced symlink's target is left intact. Relative symlink targets are stored as supplied and interpreted relative to the final destination's parent. Existing directories and incompatible entries produce an error. Replacement checks the destination type before staging. Callers coordinating competing publishers need their own synchronization if that type must remain unchanged until rename.

Files are created with permission bits `0666` subject to umask, or with the supplied numeric `mode` applied explicitly. The replacement is a new entry with new metadata. Permissions on Windows are subject to host and filesystem semantics. Publication attempts cleanup even after a write or rename failure. If cleanup itself fails after publication, the returned error indicates that the destination may already contain the new entry. Publication avoids exposing partially written content. It does not sync file data or directories to storage. Hard links and symlinks depend on filesystem and host permissions.

### `basis.nvim`

#### Buffers, cursor, and undo

| Operation | Contract |
| --- | --- |
| `get_buffer_text(buffer)` | Join the buffer's logical lines without appending a final newline. |
| `get_buffer_line(buffer, row)` · `get_buffer_prefix(buffer, row, column)` | Read a single line or the document prefix up to an exclusive byte column. |
| `get_cursor_position(window)` · `get_cursor_row(window)` | Read the current position of the given window, or only its row. The position record includes `window`, `row`, and `column`. |
| `get_cursor_line(window)` · `get_cursor_line_prefix(window)` | Read the line at the given window's cursor, or the bytes on that line before the cursor. |
| `move_cursor_to_line_start(window, row)` | Move the cursor without changing the current window. |
| `create_display_buffer()` | Create an unlisted, nonmodifiable scratch buffer, with wipe when hidden. |
| `replace_buffer_lines(buffer, lines)` | Replace the whole contents and restore the original modifiability even if the write throws. |
| `replace_buffer_line(buffer, row, text)` · `replace_buffer_prefix(window, row, column, text)` | Write to a modifiable buffer. A nonmodifiable buffer returns an error. Prefix replacement preserves the suffix and sets the cursor at the end of the new prefix, subject to Neovim's cursor rules. |
| `initialize_editable_buffer(buffer, text)` | Load initial text as the undo baseline, clear modified, and leave the buffer editable. This resets the previous undo history. |
| `close_undo_block(buffer)` | End the active undo block while preserving the configured undo limit. |
| `ensure_blank_line_below(buffer, row)` | Reuse a whitespace-only line below the specified line or insert an empty line and return its row. Insertion requires a modifiable buffer. |
| `render_selection(window, lines, row?)` | Replace display content, position the cursor, and set cursorline when a selected row was supplied. |

#### Windows, observation, and marks

| Operation | Contract |
| --- | --- |
| `get_window_text_width(window)` | Read the width available to text after subtracting the window's text offset. |
| `get_max_rounded_float_width()` | Return the current rounded float's maximum content width in cells. |
| `fit_anchored_float(position, options)` | Fit a rounded float at a visible position. Use the first permitted side that fits, or the side with the most room, breaking ties by preference. |
| `fit_centered_float(options)` | Fit and center a rounded float above the command area. |
| `open_window(buffer, enter, config, options?)` | Open using native config with optional title and local wrap overrides. Window creation events precede applying wrap. If applying wrap throws, close the opened window and propagate the error. |
| `close_window_and_discard_buffer(window?, buffer)` | Close the owned temporary window, then force-delete the buffer if still valid. A close exception interrupts the discard. |
| `on_buffer_wipeout(buffer, callback)` | Invoke a callback once at the first `BufWipeout` for that buffer. |
| `observe_buffer(buffer, observer)` | Observe a loaded buffer, with `on_change` on lines or reload and a single `on_end` on detach or wipeout. Callbacks may be subject to textlock. Defer edits from them. |
| `observe_resize_until_buffer_wipeout(buffer, options, callback)` | Observe editor or explicit window resize events, or both. `scope` is `editor`, `window`, or `window_and_editor`. Only invoke window callbacks for matching IDs. |
| `create_namespace(name?)` | Create a mark context with a native `id` and methods `clear_buffer`, `highlight`, and `set_virtual_lines`. A supplied name is reused. Omit it for an anonymous namespace. |
| `reveal_virtual_lines_above_first_line(window, count)` | Expand the visible top filler when line one is already at the top, reserving at least one row for buffer content. |

Float options require desired content width and height, in cells and screen rows. For anchors, `placement_order` optionally selects from `above` and `below`, in preference order. An anchor needs a valid explicit window ID, an existing buffer row, and a byte column from zero through the line's byte length. Invalid coordinates or dimensions return `nil, error`. A valid anchor outside the visible area, including a different tab or a row hidden inside a closed fold, returns `nil` without an error. Insufficient space also returns `nil` without an error. The layout operations compute geometry only.

The mark context clears only its own namespace. `highlight` accepts `row`, `start_column`, `end_column`, `hl_group`, and optional `clear_buffer`. `set_virtual_lines` accepts `row`, `lines`, and optional `above`, returning the native extmark ID. Supply a stable nonempty name when integrating with `vim.diagnostic`. The native namespace lifetime is the Neovim process.

#### Input, scheduling, and services

| Operation | Contract |
| --- | --- |
| `format_key_for_display(key)` | Normalize Neovim key notation and render a human-readable name such as `Ctrl+S` or `Shift+Tab`. This display value is distinct from the identity of a mapping. |
| `start_insert(window)` · `start_insert_at(position)` · `start_insert_at_buffer_end(window)` | Focus the window and request Insert using the current cursor, an explicit position, or the end of the buffer. The request may complete after a pending mode event. |
| `is_in_insert_mode(mode?)` · `is_editing_line(window, row)` | Check the Insert family of modes, or whether the window is focused and the specified line is being edited in Insert. |
| `enter_normal_mode(window, on_enter?)` | Focus the window and request Normal from Normal, Insert, Replace, Visual, or Select. The optional continuation runs synchronously from plain Normal after focusing the target and cancelling any pending Insert request. Insert and Replace wait for `InsertLeave`. Other supported transitions queue Escape and wait for `ModeChanged` to plain Normal. |
| `queue_keys_without_remapping(keys)` | Put converted key notation ahead of pending typeahead without remapping. |
| `create_coalesced_schedule_request(callback)` | Return a request function with at most one pending scheduled invocation. The callback may schedule another pass. |
| `restart_lsp_client(client, callback)` | Stop and recreate an LSP client and reattach original buffers that are still loaded under the same name. Concurrent requests share an attempt. The callback receives the new ID or an error on the main loop. Success means the client started and the attachment requests succeeded. Initialization follows the client's normal lifecycle. |
| `parse_quickfix_lines(lines, directory, errorformat?)` | Return parsed items using an explicit directory and optional errorformat, without changing cwd or replacing the current quickfix list. Neovim may create buffer entries while resolving filenames. |

A successful mode request acknowledges the request. A pending event can delay the continuation. If a transition is interrupted before the expected event, for example when Ctrl+C leaves Insert without `InsertLeave`, the one-shot continuation may run on a later matching event or never run. The event is global, so callers that require a particular window or live surface should check it before acting.

## Tests

Run from the repository root. The embedded input test uses Python with `pynvim`. The Lua suites run in headless Neovim.

```sh
nvim --headless -u NONE -i NONE -n -l tests/core.lua
nvim --headless -u NONE -i NONE -n -l tests/filesystem.lua
nvim --headless -u NONE -i NONE -n -l tests/nvim.lua
nvim --headless -u NONE -i NONE -n -l tests/lsp.lua
nvim --headless -u NONE -i NONE -n -l tests/quoting.lua
python3 tests/input.py
```

Use the Neovim 0.11.0 executable for the minimum-version checks. Set `NVIM=/path/to/nvim` for the embedded test. The quoting suite runs scripts with `/bin/sh` on Unix and `cmd.exe` on Windows. Filesystem fixtures use the test process's temporary directory and remove their contents after each run.
